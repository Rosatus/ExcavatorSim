from __future__ import annotations

import asyncio
import hashlib
from dataclasses import replace

import pytest
from aiohttp.test_utils import TestClient, TestServer

from babylon_sim import runtime as runtime_module
from babylon_sim.calibration import MachineCalibration
from babylon_sim.model import ExcavatorModel
from babylon_sim.recording import ChunkedRecordingBuffer
from babylon_sim.replay_contract import SourceMode
from babylon_sim.runtime import RuntimeController
from babylon_sim.terrain import default_terrain_spec, generate_terrain
from babylon_sim.terrain_excavation import (
    TerrainEditInput,
    TerrainRevisionUnavailableError,
    TerrainTimeline,
)
from babylon_sim.web import create_app


def test_timeline_pruned_revision_is_typed_and_retained_bytes_are_unchanged() -> None:
    timeline = TerrainTimeline(generate_terrain(default_terrain_spec()), start_sample_sequence=0)
    timeline.reset(1, 1)
    before = timeline.materialize_revision(1)
    timeline.prune_before(4)
    for revision in (-1, 0, 2):
        with pytest.raises(TerrainRevisionUnavailableError):
            timeline.materialize_revision(revision)
    after = timeline.materialize_revision(1)
    assert after.heights.tobytes() == before.heights.tobytes()
    assert after.stable_heights.tobytes() == before.stable_heights.tobytes()
    assert after.loose_depths.tobytes() == before.loose_depths.tobytes()
    assert after.layered_state_sha256 == before.layered_state_sha256


async def test_pruned_snapshot_http_returns_prompt_404_then_retained_revision(
    model: ExcavatorModel, calibration: MachineCalibration, monkeypatch: pytest.MonkeyPatch
) -> None:
    recording = ChunkedRecordingBuffer(chunk_samples=2, max_samples=4)
    monkeypatch.setattr(runtime_module, "ChunkedRecordingBuffer", lambda: recording)
    runtime = RuntimeController(model, calibration, clock=lambda: 0.0)
    terrain = runtime.terrain
    assert terrain is not None
    app = create_app(runtime)
    # Keep sample publication deterministic; the real terrain edit worker still runs.
    app.on_startup.clear()
    client = TestClient(TestServer(app))
    await client.start_server()
    try:

        async def wait_processed(count: int) -> None:
            async with asyncio.timeout(2):
                while terrain.processed_edit_inputs < count:
                    await asyncio.sleep(0.005)

        await wait_processed(1)
        epoch = recording.recording_epoch
        terrain_epoch = terrain.view_for(epoch, 0, SourceMode.LIVE).terrain_epoch
        initial_state = runtime.latest.read().state

        def append(sequence: int) -> None:
            recording.append(
                replace(initial_state, sequence_number=sequence, timestamp=sequence / 100),
                simulation_epoch=runtime.stream_epoch,
                lifecycle="stopped",
                last_input_sequence=None,
                monotonic_ns=sequence,
            )

        append(1)
        terrain.reset(
            "reset",
            expected_recording_epoch=epoch,
            expected_terrain_epoch=terrain_epoch,
            selected_sample_sequence=1,
        )
        retained_view, retained_bytes = terrain.snapshot_for(epoch, terrain_epoch, 1)
        for sequence in range(2, 8):
            append(sequence)
        assert recording.snapshot().chunks[0].sample_sequence[0] == 4
        teeth = ((0.0, -0.25, 1.0), (0.0, 0.0, 1.0), (0.0, 0.25, 1.0))
        terrain.submit_live_edit(
            TerrainEditInput(
                recording_epoch=epoch,
                sample_sequence=7,
                recording_time_ns=7,
                stream_epoch=runtime.stream_epoch,
                previous_teeth=teeth,
                current_teeth=teeth,
                bucket_joint_normalized=0.2,
            )
        )
        await wait_processed(2)
        assert terrain.edit_fault is None
        headers = {"X-Godot-Pinocchio-Session": "retention-http"}
        params = {
            "recording_epoch": epoch,
            "terrain_epoch": terrain_epoch,
            "terrain_revision": "0",
            "request_id": "pruned",
        }
        for revision in (0, 2):
            params["terrain_revision"] = str(revision)
            async with asyncio.timeout(2):
                response = await client.get("/api/terrain/snapshot", params=params, headers=headers)
                assert response.status == 404
                assert (await response.text()).startswith("terrain_snapshot_unavailable:")
        params.update(terrain_revision="1", request_id="retained")
        async with asyncio.timeout(2):
            response = await client.get("/api/terrain/snapshot", params=params, headers=headers)
            assert response.status == 200
            payload = await response.read()
        assert payload == retained_bytes
        assert response.headers["X-Terrain-Revision"] == "1"
        assert response.headers["X-Terrain-SHA256"] == retained_view.snapshot_sha256
        assert hashlib.sha256(payload).hexdigest() == retained_view.snapshot_sha256
    finally:
        await client.close()
