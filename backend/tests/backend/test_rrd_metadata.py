from __future__ import annotations

import json
from pathlib import Path
from typing import Any
from unittest.mock import patch

import numpy as np
import pytest
from aiohttp.test_utils import TestClient, TestServer
from test_rrd import _recording

from babylon_sim import rrd
from babylon_sim.calibration import MachineCalibration
from babylon_sim.model import ExcavatorModel
from babylon_sim.replay_contract import SourceMode
from babylon_sim.runtime import RuntimeController
from babylon_sim.web import create_app

INVALID_EPOCHS = (
    "null",
    "[[]]",
    "{bad-json",
    "[]",
    '"simulation-a"',
    '{"simulation-a":0}',
    '["simulation-a",null]',
    '["simulation-a",""]',
    '["simulation-a","simulation-a","simulation-b"]',
)


def _write_rrd(path: Path, calibration_version: str, encoded_epochs: str | None) -> None:
    original_dumps = json.dumps

    def replace_epochs(value: object, *args: Any, **kwargs: Any) -> str:
        if encoded_epochs is not None and value == ("simulation-a", "simulation-b"):
            return encoded_epochs
        return original_dumps(value, *args, **kwargs)

    with patch.object(rrd.json, "dumps", side_effect=replace_epochs):
        rrd.export_rrd(
            _recording().snapshot(),
            path,
            calibration_version=calibration_version,
            source_mode=SourceMode.LIVE,
        )


@pytest.mark.parametrize("encoded_epochs", INVALID_EPOCHS)
def test_malformed_epoch_metadata_is_a_profile_error(tmp_path: Path, encoded_epochs: str) -> None:
    path = tmp_path / "invalid.rrd"
    _write_rrd(path, "test-calibration", encoded_epochs)
    with pytest.raises(rrd.RrdProfileError, match="simulation_epochs"):
        rrd.import_rrd(path)


@pytest.mark.asyncio
async def test_invalid_epoch_uploads_leave_recording_and_exchange_usable(
    model: ExcavatorModel, calibration: MachineCalibration, tmp_path: Path
) -> None:
    runtime = RuntimeController(model, calibration)
    client = TestClient(TestServer(create_app(runtime)))
    await client.start_server()
    try:
        assert runtime.recording is not None and runtime.exchange is not None
        # The live runtime may append while HTTP validation runs. Existing
        # samples and their timeline identity must remain unchanged.
        before = runtime.recording.snapshot().materialize()
        epoch = runtime.recording.recording_epoch
        headers = {"X-Godot-Pinocchio-Session": "invalid-epochs"}
        for index, encoded in enumerate((*INVALID_EPOCHS, None)):
            path = tmp_path / f"upload-{index}.rrd"
            _write_rrd(path, runtime.exchange.calibration_version, encoded)
            response = await client.post(
                "/api/recording/import/validate",
                params={"expected_recording_epoch": epoch},
                headers=headers,
                data=path.read_bytes(),
            )
            if encoded is None:
                assert response.status == 200, await response.text()
                assert (await response.json())["sample_count"] == 7
            else:
                assert response.status == 400, await response.text()
                assert (await response.text()).startswith("invalid_rrd:")
            assert runtime.recording.recording_epoch == epoch
            after = runtime.recording.snapshot().materialize()
            assert after.simulation_epochs == before.simulation_epochs
            assert after.events == before.events
            assert len(after) >= len(before)
            assert runtime.replay.latest.read().source_mode is SourceMode.LIVE
            for name in (
                "recording_time_ns",
                "simulation_time_s",
                "sample_sequence",
                "joint_position",
                "joint_velocity",
                "joint_acceleration",
            ):
                np.testing.assert_array_equal(
                    getattr(after, name)[: len(before)], getattr(before, name)
                )
    finally:
        await client.close()
