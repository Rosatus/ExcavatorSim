from __future__ import annotations

import asyncio
import threading
from collections.abc import Callable, Iterator
from concurrent.futures import Future, wait

import pytest

from babylon_sim.calibration import MachineCalibration
from babylon_sim.model import ExcavatorModel
from babylon_sim.recording import BufferSnapshot
from babylon_sim.replay import (
    AuthoritativeViewState,
    PlaybackApplied,
    ReplayCommandError,
    ReplayWorker,
)
from babylon_sim.replay_contract import PlaybackState, SourceMode
from babylon_sim.runtime import RuntimeController


@pytest.fixture
def replay(model: ExcavatorModel, calibration: MachineCalibration) -> Iterator[ReplayWorker]:
    runtime = RuntimeController(model, calibration)
    try:
        yield runtime.replay
    finally:
        runtime.stop()


def request(
    replay: ReplayWorker, kind: str, request_id: str = "request"
) -> Future[PlaybackApplied]:
    epoch = replay.recording.recording_epoch
    if kind == "import":
        return replay.install_imported(request_id, epoch, replay.recording.snapshot().materialize())
    if kind == "seek":
        return replay.submit(request_id, epoch, "seek", recording_time_ns=0)
    return replay.submit(request_id, epoch, "pause")


async def cancel_waiter(future: Future[PlaybackApplied]) -> None:
    async def wait() -> PlaybackApplied:
        return await asyncio.wrap_future(future)

    waiter = asyncio.create_task(wait())
    await asyncio.sleep(0)
    waiter.cancel()
    with pytest.raises(asyncio.CancelledError):
        await waiter


def assert_shutdown(future: Future[PlaybackApplied]) -> None:
    with pytest.raises(ReplayCommandError) as error:
        future.result(timeout=1.0)
    assert error.value.code == "server_shutting_down"


@pytest.mark.parametrize("kind", ["pause", "seek", "import"])
async def test_cancelled_waiter_before_claim_skips_mutation_and_preserves_worker(
    replay: ReplayWorker, kind: str
) -> None:
    initial = replay.latest.read()
    cancelled = request(replay, kind)
    await cancel_waiter(cancelled)
    assert cancelled.cancelled()

    # This fence completes only after queued work (or the cancelled seek slot)
    # can be consumed. A live request publishes exactly one new revision.
    replay.start()
    following = replay.submit("following", initial.recording_epoch, "go_live").result(timeout=1.0)
    assert following.playback_state is PlaybackState.FOLLOWING
    assert following.source_mode is SourceMode.LIVE
    assert following.recording_epoch == initial.recording_epoch
    assert following.view_revision == initial.view_revision + 1
    assert replay.is_running()


def block_publication(
    replay: ReplayWorker, monkeypatch: pytest.MonkeyPatch
) -> tuple[threading.Event, threading.Event]:
    entered, release = threading.Event(), threading.Event()
    original = replay._publish_historical

    def publish(snapshot: BufferSnapshot, cursor: int) -> AuthoritativeViewState:
        entered.set()
        assert release.wait(timeout=3.0), "test did not release in-flight command"
        return original(snapshot, cursor)

    monkeypatch.setattr(replay, "_publish_historical", publish)
    return entered, release


@pytest.mark.parametrize("kind", ["pause", "seek", "import"])
async def test_waiter_cancellation_cannot_cancel_claimed_work(
    replay: ReplayWorker, monkeypatch: pytest.MonkeyPatch, kind: str
) -> None:
    entered, release = block_publication(replay, monkeypatch)
    future = request(replay, kind)
    replay.start()
    try:
        assert entered.wait(timeout=1.0)
        assert future.running()
        await cancel_waiter(future)
        assert not future.cancelled()
        assert not future.cancel()
    finally:
        release.set()
    applied = future.result(timeout=1.0)
    assert applied.playback_state is PlaybackState.PAUSED
    assert applied.source_mode is (SourceMode.IMPORTED if kind == "import" else SourceMode.LIVE)
    assert request(replay, "pause", "subsequent").result(timeout=1.0).id == "subsequent"
    assert replay.is_running()


def test_cancelled_seek_can_be_superseded_and_shutdown_is_idempotent(replay: ReplayWorker) -> None:
    first = request(replay, "seek")
    assert first.cancel()
    second = request(replay, "seek", "replacement")
    paused = request(replay, "pause")
    imported = request(replay, "import")
    assert paused.cancel()
    replay.stop()
    replay.stop()
    assert first.cancelled() and paused.cancelled()
    assert_shutdown(second)
    assert_shutdown(imported)
    assert not wait([first, second, paused, imported], timeout=0).not_done
    assert replay.latest.read().source_mode is SourceMode.LIVE
    for kind in ("pause", "seek", "import"):
        with pytest.raises(ReplayCommandError) as error:
            request(replay, kind)
        assert error.value.code == "server_shutting_down"


@pytest.mark.parametrize("kind", ["pause", "import"])
def test_admission_and_stop_cannot_strand_a_future(
    replay: ReplayWorker, monkeypatch: pytest.MonkeyPatch, kind: str
) -> None:
    entered, release = threading.Event(), threading.Event()
    stop_entered, stop_done = threading.Event(), threading.Event()
    original = replay._commands.put_nowait
    accepted: list[Future[PlaybackApplied]] = []

    def enqueue(command: object) -> None:
        entered.set()
        assert release.wait(timeout=3.0)
        original(command)

    def stop() -> None:
        stop_entered.set()
        replay.stop()
        stop_done.set()

    monkeypatch.setattr(replay._commands, "put_nowait", enqueue)
    submitter = threading.Thread(target=lambda: accepted.append(request(replay, kind)))
    stopper = threading.Thread(target=stop)
    submitter.start()
    try:
        assert entered.wait(timeout=1.0)
        stopper.start()
        assert stop_entered.wait(timeout=1.0)
    finally:
        release.set()
        submitter.join(timeout=2.0)
        if stopper.ident is not None:
            stopper.join(timeout=2.0)
    assert not submitter.is_alive() and not stopper.is_alive()
    assert stop_done.is_set()
    assert len(accepted) == 1
    assert_shutdown(accepted[0])
    assert replay._commands.empty()


def test_stop_finishes_claimed_command_but_rejects_queued_import_and_seek(
    replay: ReplayWorker, monkeypatch: pytest.MonkeyPatch
) -> None:
    epoch = replay.recording.recording_epoch
    entered, release = block_publication(replay, monkeypatch)
    running = request(replay, "pause")
    replay.start()
    stopper = threading.Thread(target=replay.stop)
    try:
        assert entered.wait(timeout=1.0)
        imported = request(replay, "import")
        seek = request(replay, "seek")
        # Re-enter submission from completion to prove callbacks run unlocked.
        callback_errors: list[str] = []

        def callback(_future: Future[PlaybackApplied]) -> None:
            try:
                request(replay, "pause")
            except ReplayCommandError as exc:
                callback_errors.append(exc.code)

        imported.add_done_callback(callback)
        stopper.start()
        assert_shutdown(imported)
        assert_shutdown(seek)
        assert callback_errors == ["server_shutting_down"]
        assert running.running() and not running.cancel()
    finally:
        release.set()
        if stopper.ident is not None:
            stopper.join(timeout=2.0)
    assert running.result(timeout=1.0).playback_state is PlaybackState.PAUSED
    assert not stopper.is_alive() and not replay.is_running()
    assert replay.recording.recording_epoch == epoch
    assert replay.latest.read().source_mode is SourceMode.LIVE


def test_shutdown_claim_wins_or_loses_cancellation_atomically(
    replay: ReplayWorker, monkeypatch: pytest.MonkeyPatch
) -> None:
    pending = request(replay, "pause")
    original: Callable[[], bool] = pending.set_running_or_notify_cancel

    def cancel_then_claim() -> bool:
        # Reproduce cancellation between a done() check and completion without
        # depending on scheduler timing. Future's claim must observe the cancel.
        assert pending.cancel()
        return original()

    monkeypatch.setattr(pending, "set_running_or_notify_cancel", cancel_then_claim)
    replay.stop()
    assert pending.cancelled()
