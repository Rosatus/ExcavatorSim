# Godot tests

Deterministic fixtures and focused Godot-side checks belong here. Tests should cover scene contracts, motion decoding, generation guards and world-state repeatability as those milestones land.

Run the complete standalone matrix from PowerShell. It resolves the pinned
Godot 4.7.2 custom editor + Voxel Tools 1.7 from
`tools/godot_voxel_toolchain.json` and verifies its hash/version before launch:

```powershell
.\tests\run_standalone_matrix.ps1
```

Use `GODOT_VOXEL_ROOT` or `-ToolchainRoot` when the four pinned binaries are
installed outside the lock's default root. `-GodotExe` is retained for an
explicit editor path but does not bypass the pinned hash/version checks.

For one focused contract, run the same executable from `godot/client/`:

```powershell
& $GodotExe --headless --path . --script res://tests/foundation_scene_test.gd
```

Track compaction admission and its dedicated fixture/tests have been removed.
The excavation authority test retains dumping, idle-terrain and re-cut conservation coverage.

Validate the Terrain3D product default and an actual Windows export from the
repository root:

```powershell
.\godot\client\tests\run_terrain3d_release_validation.ps1
```

This uses an isolated temporary project to select
`terrain3d_export_smoke.tscn` as the exported entry. It does not modify the
product main scene. Structured source/export evidence and the staged package
are written under `output/terrain3d_phase4/`.

The release-candidate matrix is:

```text
voxel_module_smoke.gd
foundation_scene_test.gd
operator_ui_test.gd
camera_workflow_test.gd
machine_feedback_test.gd
jolt_capability_probe.gd
jolt_bucket_query_spike.gd
jolt_chassis_track_test.gd
jolt_articulated_equipment_test.gd
authority_shadow_test.gd
sensor_telemetry_test.gd
sy205_glb_test.gd
motion_client_test.gd
model_switch_test.gd
tracked_chassis_locomotion_test.gd
bucket_ground_lift_test.gd
construction_site_terrain_test.gd
terrain3d_adapter_test.gd
terrain_state_test.gd
excavation_gameplay_test.gd
visual_pass_test.gd
release_candidate_test.gd
offline_product_test.gd
```

These scripts are standalone `SceneTree` checks rather than an addon test
framework. They use fake transport or local seams and never require a running
Python service. The MCP add-on discovers only `res://tests/test_*.gd` classes
that extend `McpTestSuite`, so these files are intentionally run by the
PowerShell matrix instead of `test_run`; MCP remains a development-time scene
and runtime smoke tool.

`jolt_bucket_query_spike.gd` is the permanent real-Jolt query contract: it
asserts translational cast/endpoint overlap/rest-info behavior, exact terrain
collider ownership, initial overlap, bounded query cost, and teardown. The
articulated/runtime tests then assert the product hybrid shape: one chassis body,
four accepted kinematic frames, no work-equipment physics bodies, payload
slowdown, query identity, and bounded next-tick support wrench.

`offline_product_test.gd` is the default-product contract: it starts the real
main scene with Gateway disabled, exercises local lifecycle/reset and model
switching, and asserts that no Python listener is required.

The standalone matrix does not replace the live service probes:

```powershell
cd E:\projects\ExcavatorSim
pixi run backend-smoke
pixi run verify
```

Game menu and HUD: run `operator_ui_test.gd` and `control_input_hud_test.gd` for auto-entry, modal pause ownership, gamepad focus, confirmed reset and desktop viewport bounds. `camera_workflow_test.gd`, `ict_status_indicator_test.gd` and `gateway_restart_ui_test.gd` cover the relocated controls. Human acceptance covers visual clarity and gamepad feel.

`video_settings_test.gd` uses an isolated preference file to check the video-before-advanced page order in all themes, quality presets, independent render scales, FPS/window preferences, scene reloads, diagnostic-mode restoration, legacy/invalid settings and visible save failures. It verifies that the real user preferences remain unchanged. Headless assertions do not establish upscaler image quality or GPU performance; compare medium/100%, low/100% and performance/75% on the target Vulkan machine for those criteria.

The same test checks auto/FSR 1/FSR 2 across all five scales, actual Viewport
settings, algorithm persistence/migration, preset preservation and test-mode
locking. A normal Vulkan Forward+ invocation supplies functional GPU smoke
coverage (including FSR 2 at 100%); it does not judge image quality or speed.
`performance_quality_test.gd` covers backend fallback policy and requested/actual
reconstruction metadata in captures. Target-machine FSR 2 comparisons are deferred.

`performance_quality_test.gd` checks low-effect consumers, preset scaling defaults, scale validation, native UI/window dimensions, physics frequency, optional-map camera range and performance-capture quality metadata with isolated lightweight fixtures.

Training ground: `training_ground_collision_test.gd` checks visible native and fallback exterior support, exact sampled heights, voxel-hole exclusion, actual chassis grounding beyond the logical grid, incremental edge synchronization, reset, hidden-map isolation and flat non-colliding boundary lines. `voxel_work_zone_scene_test.gd` retains soil readiness/reset checks. `terrain_state_test.gd` covers the level six-metre apron and deterministic terrain state. `dressing_geometry_test.gd` checks hollow pipe geometry/winding, connected prop parts, non-overlapping pipe placement and quality budgets. Human review owns seam appearance and improved prop appearance while driving in the training map.
