from __future__ import annotations

import json
from unittest.mock import patch

import numpy as np
import pytest

from babylon_sim.model import ExcavatorModel
from babylon_sim.model_registry import ModelRegistryError, load_model_registry
from babylon_sim.runtime_types import RuntimeProfile
from babylon_sim.session_manager import ModelSelectionError, RuntimeSessionManager


def test_registry_resolves_two_reviewed_models_with_sy205_default() -> None:
    registry = load_model_registry()
    assert registry.default_model_id == "sy205"
    assert registry.model_ids == ("sy205", "sy135", "sy135neo", "sy80u", "sy155w")
    assert registry.resolve().model_version == "sy205-glb-urdf-v4"
    assert registry.resolve("sy135").model_version == "sy135-reference-urdf-v1"
    assert registry.resolve("sy135neo").model_version == "sy135-reference-urdf-v1"
    assert registry.resolve("sy80u").model_version == "sy80u-reference-urdf-v1"
    assert registry.resolve("sy155w").model_version == "sy155w-source-urdf-v1"
    with pytest.raises(ModelRegistryError) as error:
        registry.resolve("unknown")
    assert error.value.code == "unknown_model"


def test_sy155w_source_authority_matches_visual_fixture() -> None:
    descriptor = load_model_registry().resolve("sy155w")
    model = ExcavatorModel.from_urdf(descriptor.urdf_path, model_version=descriptor.model_version)
    fixture = json.loads(descriptor.parity_fixture_path.read_text(encoding="utf-8"))
    for pose in fixture["poses"].values():
        frames = model.frame_transforms(pose["joint_angles"])
        for frame, expected in pose["frame_transforms"].items():
            np.testing.assert_allclose(frames[frame], expected, atol=1e-7)


def test_backend_registry_and_godot_catalog_agree() -> None:
    registry = load_model_registry()
    catalog_path = (
        next(iter(registry.models.values())).visual_manifest_path.parents[1]
        / "models"
        / "model_catalog.json"
    )
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    assert catalog["default_model_id"] == registry.default_model_id
    by_id = {item["model_id"]: item for item in catalog["models"]}
    for model_id, descriptor in registry.models.items():
        item = by_id[model_id]
        assert item["model_version"] == descriptor.model_version
        assert item["visual_model_version"] == descriptor.visual_model_version
        assert item["glb_path"] == descriptor.godot_glb_resource
        assert item["manifest_path"] == descriptor.visual_manifest_resource
        assert item["parity_fixture_path"] == descriptor.parity_fixture_resource


def test_manager_switches_only_after_established_sessions_leave() -> None:
    manager = RuntimeSessionManager(model_id="sy205", profile="motion-only")
    manager.start()
    try:
        first = manager.acquire("session-a", "sy205")
        first_epoch = first.stream_epoch
        with pytest.raises(ModelSelectionError) as error:
            manager.acquire("session-b", "sy135")
        assert error.value.code == "model_switch_busy"
        assert manager.model_id == "sy205"

        manager.release("session-a")
        second = manager.acquire("session-b", "sy135")
        assert second is not first
        assert manager.model_id == "sy135"
        assert second.model.model_version == "sy135-reference-urdf-v1"
        assert second.stream_epoch != first_epoch
        assert second.model.urdf_path.name == "sy135_reference.urdf"
        manager.release("session-b")

        third = manager.acquire("session-c", "sy205")
        assert third is not second
        assert manager.model_id == "sy205"
        manager.release("session-c")
    finally:
        manager.stop()


def test_legacy_replay_uses_selected_model_identity() -> None:
    manager = RuntimeSessionManager(model_id="sy135", profile="legacy")
    try:
        assert manager.runtime.replay is not None
        assert manager.runtime.replay.replay_model.model_version == "sy135-reference-urdf-v1"
    finally:
        manager.stop()


@pytest.mark.parametrize("profile", ["gateway-only", "motion-only", "legacy"])
def test_failed_model_construction_preserves_running_session(profile: RuntimeProfile) -> None:
    manager = RuntimeSessionManager(model_id="sy135", profile=profile)
    manager.start()
    original = manager.runtime
    original_epoch = original.stream_epoch
    try:
        with (
            patch.object(
                manager, "_build_runtime", side_effect=ValueError("invalid model calibration")
            ),
            pytest.raises(ModelSelectionError) as error,
        ):
            manager.acquire("failed-switch", "sy205")
        assert error.value.code == "model_contract_mismatch"
        assert manager.established_session_count == 0
        assert manager.runtime is original
        assert manager.model_id == "sy135"
        assert original.stream_epoch == original_epoch
        assert original.is_running()

        reconnected = manager.acquire("reconnected", "sy135")
        assert reconnected is original
        result = reconnected.submit_command("reconnected", "resume", "start").result(timeout=1.0)
        assert result.lifecycle == "running"
        manager.release("reconnected")

        replacement = manager.acquire("successful-switch", "sy205")
        assert replacement is not original
        assert replacement.is_running()
        assert not original.is_running()
        assert manager.model_id == "sy205"
    finally:
        manager.stop()
