# Electronic fence

## Confirmed contract

Source: `.neo-trellis/prds/active/2026-10-23-electronic-fence/prd.md`, user confirmed 2026-10-23.
Protect the entire work equipment from boom to mounted attachment, not just its tooth; exclude chassis/cab/counterweight.
2D is a chassis-following cylinder about the slew pivot/axis. Height/depth always follow the current chassis normal.
3D side wall is world-fixed; construction vertical is user-selectable world up or the sampled chassis normal. Never silently replace this choice with height/depth up.
Warning-only never modifies motion. Blocking covers manual/automatic articulation, slew, local axes, attachments and active travel. Allow retreat from existing overlap without introducing/worsening another violation.
Scene changes/restarts never restore enablement. World walls are keyed by scene path plus MapCatalog.active_map_id.

## Observed implementation

- `electronic_fence.gd`: group `electronic_fence`, main-scene owner, config `user://electronic_fence.cfg`, setup transactions, geometry and motion queries.
- `electronic_fence_geometry.gd`: signed interior clearances, three extrema, wall construction and initial-overlap comparison.
- `electronic_fence_dashboard.gd` hosts `electronic_fence_panel.gd` in a right-side scrollable, non-modal floating panel owned by OperatorUI. Semicolon (`;`) toggles it without pausing or changing protection. Main/assist menus temporarily hide it; theme rebuilds preserve it. The original Advanced-menu placement is superseded by the user's 2026-10-23 instruction. `electronic_fence_view.gd`: line-grid world preview, sampling markers, driving status and warning audio honoring MachineFeedback mute.
- Queries use live mesh-local AABB corners under the boom hierarchy, including mounted tool children. This is a conservative enclosure, not a triangle-accurate shell; it can stop before visible surfaces touch. Mesh discovery refreshes for every query, including tool replacement and passive/local pose changes.
- `MotionPresentation.project_fence_frames` predicts named visual pivots, including folded/offset local joints. `JoltChassisTrackRuntime._update_joint_actuators` filters joint proposals before both ordinary contact and bucket-passthrough acceptance. It does not add another pose writer.
- Joint proposals use independent coordinate acceptance followed by simultaneous joint-space path checking. Approach slows over 0.20 m. Coordinate samples <=0.25 degrees; combined samples <=0.1 degree summed joint motion; near-boundary coordinate bisection uses 14 iterations.
- Local-axis/tiltrotator owners supply reversible candidate setters for eight path samples and 12 bisection iterations. Independent tilt/rotation are checked before their combined path. These checks operate before the physics snapshot/soil transaction.
- Travel demand slows over 0.5 m; the existing Jolt owner caps only wall-closing planar and yaw velocity. Passive pitch/roll/gravity remain under Jolt; external motion can still cause an alarmed violation, per PRD.
- Numeric overlap allowance is absolute 0.00001 m, not a fresh per-tick allowance. Contact indication and deterministic position assertions use 0.002 m. Sampling rejects <0.02 m separation and a line/vertical sine <0.01; chassis movement >0.002 m or rotation >0.001 rad invalidates an unfinished pair.
- Fence/view process while the menu is paused so edits preview immediately; audible warnings are suspended while paused. The guard itself is called only by motion owners.

## Verification and limits

Agent: `electronic_fence_test.gd` covers signed geometry, tilt, degeneracy, actual SY135 mesh/rig prediction, ceiling stop/reversal/compound overlap, tool replacement, local tilt/rotate, fixed-wall travel demand/momentum, persistence and menu construction. `electronic_fence_scene_test.gd` covers actual main-scene wiring, the passthrough hook, paused preview and warning resources. Existing `jolt_articulated_equipment_test.gd` guards disabled-fence hybrid behavior.
Human: actual Forward+ boundary readability, audio, sampled-wall workflow, driving/braking feel and high-speed combined operation still require user review; headless results are not proof of those acceptance items. The PRD remains active until accepted.

The focused test also injects a passive translation into the actual SY135 visual chassis: violation status updates, closing drive is suppressed, retreat remains possible, and the fence never teleports the displaced pose. Actual terrain-driven pitch/roll remains a manual scenario.

## Traps

- Tooth-only checks miss boom/linkage collisions. Use the complete work-equipment enclosure.
- A fence inside the soil contact branch is bypassed by bucket passthrough. Filter the shared candidate before that branch.
- Endpoint-only FK may miss intermediate crossing. Check the actual joint interpolation path after independent-axis resolution.
- A tolerance added to the previous penetration every tick permits unbounded creeping; compare against a fixed absolute floor or the existing deeper overlap.
- Render-interpolated/native tooth queries are unsuitable for two-point samples after attachment changes. `reference_point()` uses the active tool's cutting-edge contract and current soil-frame transform.
