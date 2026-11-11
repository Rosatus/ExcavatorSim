from __future__ import annotations

import asyncio
import threading
from concurrent.futures import Future, wait

import pytest

from babylon_sim.calibration import MachineCalibration
from babylon_sim.model import ExcavatorModel
from babylon_sim.runtime import CommandResult, RuntimeCommandError, RuntimeController


async def cancel_waiter(future: Future[CommandResult]) -> None:
    wrapped = asyncio.wrap_future(future)
    wrapped.cancel()
    await asyncio.sleep(0)


@pytest.mark.parametrize("profile", ["legacy", "motion-only"])
async def test_cancel_before_claim_skips_reset_without_killing_runtime(
    model: ExcavatorModel, calibration: MachineCalibration, profile: str
) -> None:
    runtime = RuntimeController(model, calibration, profile=profile)
    epoch = runtime.stream_epoch
    cancelled = runtime.submit_command("session", "cancelled", "reset")
    await cancel_waiter(cancelled)
    assert cancelled.cancelled()
    try:
        runtime.start()
        result = runtime.submit_command("session", "start", "start").result(timeout=1)
        assert result.lifecycle == "running"
        assert runtime.stream_epoch == epoch
        assert runtime.is_running()
        assert wait([cancelled], timeout=0).done == {cancelled}
        # The same ID keeps its original terminal outcome, never replays reset.
        assert runtime.submit_command("session", "cancelled", "reset") is cancelled
    finally:
        runtime.stop()


@pytest.mark.parametrize("profile", ["legacy", "motion-only"])
async def test_cancel_during_reset_preserves_completion_and_duplicate_result(
    model: ExcavatorModel,
    calibration: MachineCalibration,
    monkeypatch: pytest.MonkeyPatch,
    profile: str,
) -> None:
    runtime = RuntimeController(model, calibration, profile=profile)
    entered, release = threading.Event(), threading.Event()
    original = runtime._apply_command
    applied: list[str] = []

    def apply(command: str) -> bool:
        entered.set()
        assert release.wait(timeout=3)
        applied.append(command)
        return original(command)

    monkeypatch.setattr(runtime, "_apply_command", apply)
    epoch = runtime.stream_epoch
    future = runtime.submit_command("session", "reset", "reset")
    runtime.start()
    try:
        assert entered.wait(timeout=1)
        await cancel_waiter(future)
        assert future.running() and not future.cancel()
        assert runtime.submit_command("session", "reset", "reset") is future
        release.set()
        assert future.result(timeout=1).lifecycle == "stopped"
        new_epoch = runtime.stream_epoch
        assert new_epoch != epoch
        assert (
            runtime.submit_command("session", "start", "start").result(timeout=1).lifecycle
            == "running"
        )
        assert runtime.stream_epoch == new_epoch
        assert applied == ["reset", "start"]
        assert runtime.is_running()
    finally:
        release.set()
        runtime.stop()


def test_shutdown_claim_observes_cancellation_and_runs_callbacks_unlocked(
    model: ExcavatorModel, calibration: MachineCalibration, monkeypatch: pytest.MonkeyPatch
) -> None:
    runtime = RuntimeController(model, calibration, profile="motion-only")
    cancelled = runtime.submit_command("session", "cancelled", "reset")
    pending = runtime.submit_command("session", "pending", "reset")
    original = cancelled.set_running_or_notify_cancel

    def cancel_then_claim() -> bool:
        assert cancelled.cancel()
        return original()

    monkeypatch.setattr(cancelled, "set_running_or_notify_cancel", cancel_then_claim)
    callback_errors: list[str] = []

    def callback(_future: Future[CommandResult]) -> None:
        try:
            runtime.submit_command("session", "late", "start")
        except RuntimeCommandError as exc:
            callback_errors.append(exc.code)

    pending.add_done_callback(callback)
    runtime.stop()
    assert wait([cancelled], timeout=0).done == {cancelled}
    with pytest.raises(RuntimeCommandError) as error:
        pending.result(timeout=1)
    assert error.value.code == "server_shutting_down"
    assert callback_errors == ["server_shutting_down"]
