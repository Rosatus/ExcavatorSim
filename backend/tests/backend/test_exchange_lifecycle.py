from __future__ import annotations

import asyncio
import contextlib
import threading
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

import pytest
from aiohttp import web
from aiohttp.test_utils import TestClient, TestServer

from babylon_sim import rrd
from babylon_sim.calibration import MachineCalibration
from babylon_sim.exchange import ExchangeError
from babylon_sim.model import ExcavatorModel
from babylon_sim.replay_contract import SourceMode
from babylon_sim.runtime import RuntimeController
from babylon_sim.session_manager import RuntimeSessionManager
from babylon_sim.web import _recording_operation, create_app

HEADERS = {"X-Godot-Pinocchio-Session": "owner"}


@pytest.fixture
def runtime(model: ExcavatorModel, calibration: MachineCalibration) -> Iterator[RuntimeController]:
    instance = RuntimeController(model, calibration)
    instance.start()
    try:
        yield instance
    finally:
        instance.stop()


def _rrd_bytes(runtime: RuntimeController) -> bytes:
    exchange = runtime.exchange
    path = exchange.begin_export(source_mode=SourceMode.LIVE)
    try:
        return path.read_bytes()
    finally:
        exchange.finish_export(path)


async def _eventually(predicate: Callable[[], bool]) -> None:
    async with asyncio.timeout(5):
        while not predicate():
            await asyncio.sleep(0.005)


async def test_foreign_http_commit_preserves_owner_token(runtime: RuntimeController) -> None:
    client = TestClient(TestServer(create_app(runtime)))
    await client.start_server()
    try:
        epoch = runtime.recording.recording_epoch
        response = await client.post(
            "/api/recording/import/validate",
            headers=HEADERS,
            params={"expected_recording_epoch": epoch},
            data=_rrd_bytes(runtime),
        )
        assert response.status == 200
        token = (await response.json())["token"]
        payload = {"token": token, "expected_recording_epoch": epoch}
        foreign = await client.post(
            "/api/recording/import/commit",
            headers={"X-Godot-Pinocchio-Session": "foreign"},
            json=payload,
        )
        assert foreign.status == 409
        assert "another session" in await foreign.text()
        assert runtime.recording.recording_epoch == epoch
        assert runtime.exchange._staged[token].path.exists()
        owner = await client.post("/api/recording/import/commit", headers=HEADERS, json=payload)
        assert owner.status == 200
        assert (await owner.json())["source_mode"] == "imported"
        repeated = await client.post("/api/recording/import/commit", headers=HEADERS, json=payload)
        assert repeated.status == 409
        assert "missing, used, or expired" in await repeated.text()
    finally:
        await client.close()


async def test_cancel_after_worker_completion_before_delivery_discards_export(
    runtime: RuntimeController, monkeypatch: pytest.MonkeyPatch
) -> None:
    exchange = runtime.exchange
    original_to_thread = asyncio.to_thread
    waiter: asyncio.Task[Path]
    paths: list[Path] = []

    async def cancel_before_delivery(operation: Callable[[], Path]) -> Path:
        path = await original_to_thread(operation)
        paths.append(path)
        waiter.cancel()
        return path

    monkeypatch.setattr(asyncio, "to_thread", cancel_before_delivery)
    waiter = asyncio.create_task(
        _recording_operation(
            lambda: exchange.begin_export(source_mode=SourceMode.LIVE), exchange.finish_export
        )
    )
    with pytest.raises(asyncio.CancelledError):
        await waiter
    assert len(paths) == 1
    assert not paths[0].exists()
    assert not exchange._operation_lock.locked()
    assert _rrd_bytes(runtime)


def test_runtime_stop_defers_cleanup_until_export_reader_closes(runtime: RuntimeController) -> None:
    exchange = runtime.exchange
    path = exchange.begin_export(source_mode=SourceMode.LIVE)
    try:
        with path.open("rb") as reader:
            runtime.stop()
            assert exchange.root.exists()
            assert reader.read(16)
            with pytest.raises(ExchangeError, match="closed"):
                exchange.begin_export(source_mode=SourceMode.LIVE)
    finally:
        exchange.finish_export(path)
    assert not exchange.root.exists()
    exchange.finish_export(path)
    exchange.close()


async def test_model_switch_during_http_stream_finishes_original_exchange(
    runtime: RuntimeController, monkeypatch: pytest.MonkeyPatch
) -> None:
    manager = RuntimeSessionManager(runtime)
    exchange = runtime.exchange
    client = TestClient(TestServer(create_app(manager)))
    await client.start_server()
    original_write = web.StreamResponse.write
    switched = False

    async def switch_with_reader_open(response: web.StreamResponse, data: bytes) -> None:
        nonlocal switched
        if not switched:
            switched = True
            manager.acquire("replacement", "sy135")
            assert manager.runtime is not runtime
            assert exchange.root.exists()
        await original_write(response, data)

    monkeypatch.setattr(web.StreamResponse, "write", switch_with_reader_open)
    try:
        response = await client.get("/api/recording/export", headers=HEADERS)
        assert response.status == 200
        assert await response.read()
        assert switched
        await _eventually(lambda: not exchange.root.exists())
        assert not exchange._operation_lock.locked()
        response = await client.get("/api/recording/export", headers=HEADERS)
        assert response.status == 200
        assert await response.read()
        replacement_exchange = manager.runtime.exchange
        await _eventually(lambda: not replacement_exchange._operation_lock.locked())
    finally:
        await client.close()


def test_duplicate_export_completion_cannot_release_next_operation(
    runtime: RuntimeController,
) -> None:
    exchange = runtime.exchange
    old_path = exchange.begin_export(source_mode=SourceMode.LIVE)
    exchange.finish_export(old_path)
    path = exchange.begin_export(source_mode=SourceMode.LIVE)
    try:
        exchange.finish_export(old_path)
        assert path.exists()
        with pytest.raises(ExchangeError, match="another RRD operation"):
            exchange.begin_export(source_mode=SourceMode.LIVE)
    finally:
        exchange.finish_export(path)


def test_close_during_export_generation_cleans_after_writer_finishes(
    runtime: RuntimeController, monkeypatch: pytest.MonkeyPatch
) -> None:
    exchange = runtime.exchange
    entered, release = threading.Event(), threading.Event()
    original = rrd.export_rrd

    def held_export(*args: Any, **kwargs: Any) -> None:
        entered.set()
        assert release.wait(5)
        original(*args, **kwargs)

    monkeypatch.setattr(rrd, "export_rrd", held_export)
    with ThreadPoolExecutor(max_workers=1) as executor:
        future = executor.submit(exchange.begin_export, source_mode=SourceMode.LIVE)
        try:
            assert entered.wait(5)
            exchange.close()
            assert exchange.root.exists()
        finally:
            release.set()
        with pytest.raises(ExchangeError, match="closed"):
            future.result(timeout=5)
    assert not exchange.root.exists()
    assert not exchange._operation_lock.locked()


@pytest.mark.parametrize("action", ["close", "cancel_session", "replace"])
def test_validation_cannot_publish_after_lifecycle_change(
    runtime: RuntimeController, monkeypatch: pytest.MonkeyPatch, action: str
) -> None:
    exchange = runtime.exchange
    path = exchange.upload_path()
    path.write_bytes(_rrd_bytes(runtime))
    epoch = runtime.recording.recording_epoch
    replacement = None
    if action == "replace":
        replacement_path = exchange.upload_path()
        replacement_path.write_bytes(path.read_bytes())
        replacement = exchange.stage_import(
            replacement_path, expected_recording_epoch=epoch, session_id="owner"
        )
    entered, release = threading.Event(), threading.Event()
    original = rrd.import_rrd

    def held_import(*args: Any, **kwargs: Any) -> rrd.ImportedRecording:
        with path.open("rb"):
            entered.set()
            assert release.wait(5)
            return original(*args, **kwargs)

    monkeypatch.setattr(rrd, "import_rrd", held_import)
    with ThreadPoolExecutor(max_workers=1) as executor:
        future = executor.submit(
            exchange.stage_import, path, expected_recording_epoch=epoch, session_id="owner"
        )
        try:
            assert entered.wait(5)
            if action == "close":
                exchange.close()
            elif action == "cancel_session":
                exchange.cancel_session("owner")
            else:
                assert replacement is not None
                exchange.commit_import(
                    replacement.token, expected_recording_epoch=epoch, session_id="owner"
                ).result(timeout=2)
            assert path.exists()
        finally:
            release.set()
        with pytest.raises(ExchangeError, match=r"closed|cancelled|changed"):
            future.result(timeout=5)
    assert not path.exists()
    assert not exchange._staged
    assert not exchange._operation_lock.locked()
    assert (runtime.recording.recording_epoch != epoch) == (action == "replace")


def test_upload_reservation_survives_close_with_open_handle(runtime: RuntimeController) -> None:
    exchange = runtime.exchange
    with exchange.upload(session_id="owner") as (path, _generation), path.open("xb") as handle:
        exchange.close()
        assert exchange.root.exists()
        handle.write(b"unfinished upload")
    assert not exchange.root.exists()


def test_session_cancelled_during_upload_cannot_stage_later(runtime: RuntimeController) -> None:
    exchange = runtime.exchange
    data = _rrd_bytes(runtime)
    epoch = runtime.recording.recording_epoch
    with exchange.upload(session_id="owner") as (path, generation):
        path.write_bytes(data)
        exchange.cancel_session("owner")
        with pytest.raises(ExchangeError, match="cancelled"):
            exchange.stage_import(
                path,
                expected_recording_epoch=epoch,
                session_id="owner",
                session_generation=generation,
            )
    assert not path.exists()
    assert not exchange._staged
    assert runtime.recording.recording_epoch == epoch


def test_session_generation_expires_only_after_last_upload(runtime: RuntimeController) -> None:
    exchange = runtime.exchange
    data = _rrd_bytes(runtime)
    epoch = runtime.recording.recording_epoch
    with exchange.upload(session_id="owner") as (path, generation):
        with exchange.upload(session_id="owner") as (_other_path, other_generation):
            assert other_generation is generation
            exchange.cancel_session("owner")
        path.write_bytes(data)
        with pytest.raises(ExchangeError, match="cancelled"):
            exchange.stage_import(
                path,
                expected_recording_epoch=epoch,
                session_id="owner",
                session_generation=generation,
            )
    assert not exchange._session_generations
    for index in range(100):
        exchange.cancel_session(f"disconnected-{index}")
    assert not exchange._session_generations
    with exchange.upload(session_id="owner") as (path, generation):
        path.write_bytes(data)
        summary = exchange.stage_import(
            path,
            expected_recording_epoch=epoch,
            session_id="owner",
            session_generation=generation,
        )
    assert not exchange._session_generations
    assert exchange.cancel(summary.token, session_id="owner")


@pytest.mark.parametrize("operation", ["export", "validate"])
async def test_cancelled_http_worker_eventually_releases_files_and_operation(
    runtime: RuntimeController, monkeypatch: pytest.MonkeyPatch, operation: str
) -> None:
    exchange = runtime.exchange
    data = _rrd_bytes(runtime)
    epoch = runtime.recording.recording_epoch
    entered, release = threading.Event(), threading.Event()
    request_tasks: list[asyncio.Task[Any]] = []
    paths: list[Path] = []
    route = "/api/recording/export" if operation == "export" else "/api/recording/import/validate"

    @web.middleware
    async def capture(request: web.Request, handler: Any) -> web.StreamResponse:
        if request.path == route:
            task = asyncio.current_task()
            assert task is not None
            request_tasks.append(task)
        return await handler(request)

    app = create_app(runtime)
    app.middlewares.append(capture)
    client = TestClient(TestServer(app))
    await client.start_server()
    # A cancelled server handler should not cause the test client to retry GET.
    client.session._retry_connection = False
    original_export, original_import = rrd.export_rrd, rrd.import_rrd

    def held_export(snapshot: Any, path: Path, **kwargs: Any) -> None:
        paths.append(path)
        entered.set()
        assert release.wait(5)
        original_export(snapshot, path, **kwargs)

    def held_import(path: Path, **kwargs: Any) -> rrd.ImportedRecording:
        paths.append(path)
        with path.open("rb"):
            entered.set()
            assert release.wait(5)
            return original_import(path, **kwargs)

    pending: asyncio.Task[Any] | None = None
    try:
        if operation == "export":
            monkeypatch.setattr(rrd, "export_rrd", held_export)
            pending = asyncio.create_task(client.get(route, headers=HEADERS))
        else:
            monkeypatch.setattr(rrd, "import_rrd", held_import)
            pending = asyncio.create_task(
                client.post(
                    route, headers=HEADERS, params={"expected_recording_epoch": epoch}, data=data
                )
            )
        assert await asyncio.to_thread(entered.wait, 5)
        request_tasks[0].cancel()
        await asyncio.gather(request_tasks[0], return_exceptions=True)
        if operation == "validate":
            assert paths[0].exists()
        release.set()
        await _eventually(lambda: not exchange._operation_lock.locked())
        await _eventually(lambda: not paths[0].exists() and not exchange._staged)
        with contextlib.suppress(Exception):
            await pending
        monkeypatch.setattr(rrd, "export_rrd", original_export)
        monkeypatch.setattr(rrd, "import_rrd", original_import)
        response = await client.get("/api/recording/export", headers=HEADERS)
        assert response.status == 200
        assert await response.read()
        await _eventually(lambda: not list(exchange.root.glob("*.rrd")))
        assert runtime.recording.recording_epoch == epoch
    finally:
        release.set()
        if pending is not None and not pending.done():
            pending.cancel()
            await asyncio.gather(pending, return_exceptions=True)
        await client.close()
