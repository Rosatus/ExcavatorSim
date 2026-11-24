# Electronic fence

## Confirmed contract (v2.1)

Source: `.neo-trellis/prds/active/2026-10-23-electronic-fence/prd.md`; full revision confirmed by user on 2026-11-16 with 「按照PRD进行开发」.
- Four independent constraints: angle, front, upper, lower. Full outline means boom, arm, linkages and mounted attachment only, excluding chassis/cab/counterweight. Lower plane uses bucket/attachment subtree only.
- Angle uses the farthest full-outline projection onto the chassis plane. Chassis forward is zero, clockwise from above is positive, [0,360). The clockwise start-to-end arc is allowed; equal endpoints are invalid, wrap across zero is supported.
- Front plane (v2.1, confirmed 2026-11-16): passes through the radial farthest world-horizontal projected outline point, with normal from the UPPER structure forward projected horizontally. Initial penetration is allowed and preserved; never shift the plane to remove it. The v2 radial-normal and zero-initial-clearance rules are superseded. Safety side is fixed at capture; signed minimum distance across the full outline is negative on penetration. Its direction angle is the chassis-plane projection of the outward wall normal, [-180,180).
- Upper and lower planes are WORLD FIXED, captured at world highest full-outline / lowest bucket point. Relative heights are separately measured from a chassis-rigid bottom datum, positive above. Do not confuse relative height with remaining wall clearance.
- Warning-only never changes motion. Blocking covers articulation, slew, local axes, attachments and active travel. Existing penetration may retreat but cannot deepen or introduce another violation. Passive physics remains Jolt-owned.
- Restart, scene and model change do not restore enablement. Saved world walls are scoped by scene path plus MapCatalog.active_map_id. Legacy config is backed up, never interpreted as world planes.

Superseded: the 2026-10-23 v1.1 chassis cylinder, chassis-normal height/depth, selectable side-wall vertical, two-point construction and AABB sampling. Historical definition/evidence retained in `prds/active/2026-10-23-electronic-fence/prd-v1.1-superseded.md`; it is not a current contract or v2 acceptance evidence.

## Implementation and interfaces

- `electronic_fence.gd` owns config, transactions, geometry and guards. Config is `user://electronic_fence.cfg`, schema `version=2`. Old file copied to `.v1.bak`; failed backup blocks saving over the original.
- `get_measurements()` returns `valid`, `reason`, `state`, per-constraint `boundary_states`, current `angle_deg`, `front_angle_deg`, `high_m`, `deep_m`, raw `front_distance_m`, `upper_margin_m`, `lower_margin_m`, `angular_margin_deg`, saved `boundaries`, and active `clearances`.
- `clearances: Vector4`: x upper metres, y lower metres, z front metres, w angle DEGREES. Disabled constraints use +INF; unavailable enabled constraints use -INF and refuse motion. Raw absent readings use NAN, displayed as an em dash. No wire protocol changes.
- `set_angle_range(start,end)` commits atomically; `set_height(high/deep, relative_m)` captures current bottom world height plus input; `capture_limit` accepts high/deep/angle_start/angle_end; `sample_wall` then `confirm_wall` handles front-plane preview.
- `boxes()` retains its integration name but now gathers actual unique mesh vertices, cached per Mesh resource and transformed live. It traverses visible boom descendants, tags bucket descendants, and excludes fill/diagnostic meshes. Mesh discovery is refreshed for every query and cache cleared on model replacement. Stable traversal/vertex order resolves tied farthest points.
- Bottom datum: chassis physics descriptor `shape.center_m.y - shape.size_m.y/2`; x/z are the slew center in rigid chassis coordinates. Visual base rest transform is removed before applying this physical datum. This uses existing per-model configured geometry, not a terrain ray or real-machine calibration. Forward uses that descriptor's `tracks.local_forward_axis` (-Z default, SY205 +Z).
- `MotionPresentation.project_fence_frames` predicts visual pivots including folded/offset joints. Existing Jolt acceptance hook filters before bucket-passthrough acceptance, with no second pose writer. Independent joint sweeps <=0.25 degrees, combined <=0.1 degree summed motion, 14 bisection iterations. Braking uses 0.20 m / 5 degrees separately.
- Local-axis and attachment owners use reversible candidate setters, eight path samples and 12 bisections. Travel checks translated/rotated geometry against all enabled planes. Velocity limiting projects only closing planar/yaw motion and checks the combined path so multiple wall projections do not silently restore closing demand. Passive normal velocity/pitch/roll remain physics-owned.
- Absolute crossing tolerance: 0.00001 m and 0.00001 degrees, never cumulative per frame. Contact display thresholds 0.002 m / 0.01 degrees. Warning defaults 0.3 m / 5 degrees.
- Superseded presentation fact (2026-11-16): the dashboard was only a right-side scrollable panel. The confirmed 2026-11-17 UI/HUD revision below replaces its composition; its non-modal semicolon entry, explicit numeric commit, pause preview and protection independence remain binding. World grids and angle arc/rays use the same saved parameters/readings as the guard. Alarm respects pause and MachineFeedback mute.

## Verification and remaining acceptance

2026-11-16 Agent automated: `electronic_fence_test.gd` PASS for pure geometry plus SY135 and SY135NEO actual mesh/FK guards, ceiling/reverse, both slew directions, compound overlap, attachment replacement/local joints, fixed-wall travel/velocity, passive displacement, persistence and old-config backup. Actual full-outline vertex counts: 191 / 1362. `electronic_fence_scene_test.gd` PASS for actual scene, passthrough guard, non-modal UI, 1280x720 and 1920x1080 layout, pause and audio resources. Logs: `output/fence-v2-test*.log`, `output/fence-v2-scene*.log`. Existing Terrain3D interpolation deprecation warning remains.
Human manual pending: grid/arc readability, numeric card clarity, audible warnings and combined driving feel on slopes. PRD remains active. Subsequent user-requested full distribution r25 includes this implementation; source/export parity, 151 release hashes and packaged telemetry/stop smoke passed. See ../release-tooling.md.

## Traps

- Whole outline is not whole vehicle, and lower-plane outline is not the whole work equipment.
- AABB corners can shift both angle and tangent plane; use the actual model vertices.
- Height measurement follows the rigid bottom reference; the saved wall must NOT follow it.
- Do not compare degree clearance to metre warning/braking thresholds.
- A guard inside soil contact logic is bypassed by bucket passthrough; retain the shared pre-acceptance hook.
- Endpoint-only FK misses intermediate crossing. A per-tick penetration tolerance permits creeping; retain absolute overlap thresholds.
## 2026-11-16 r25 启用反馈修正（源码待分发）
现场诊断 launcher-20261116-155701-37d829.zip：演示 sy135neo 正常 running，无围墙脚本异常；本机 electronic_fence.cfg 四项 *_on 均 false，虽有有效上/下墙高度及角度区间，总启用仍按规则拒绝。原提示位于滚动面板底部，造成“按钮点不开”。面板现于总开关紧邻处显示启用拒绝原因及“设置值不等于打开限制”说明，不自动开启未知边界，不改用户配置。electronic_fence_test.gd 覆盖空选择点击与即时错误反馈，通过 SY135/NEO。r25 不包含此反馈修正。

## v2.1 display and capture implementation (pending distribution)
`sample_wall` uses upper_structure_link forward with the descriptor forward sign and zero world-Y component. Radial extreme selects only the point. Degenerate heading uses existing transactional rejection. Existing saved planes are unchanged until explicitly sampled again.
`electronic_fence_line.gdshader` expands triangle ribbons in clip space with viewport-scaled 2px normal / 3px integer-metre lines. Grid step 0.5m, opacity 0.55, depth occlusion preserved. No platform-dependent native line width. Human visual acceptance remains pending.

V2.1 focused evidence: electronic_fence_test.gd checks captured upper-heading normal, radial anchor, synthetic initial -3m penetration (no plane shifting), 49 ribbons per grid direction and 2/3px encoded widths; SY135/NEO guards and main-scene checks pass. Logs output/fence-v21*.log. First mesh-only fixture leaked unparented view children; fixture cleanup corrected. Human rendered appearance pending; no release rebuild.

2026-11-16 distribution update: r26 now includes the pending fence v2.1 / activation-feedback / HUD pop fixes above. 151 hashes, source/export parity and packaged telemetry/stop smoke passed. Rendered appearance and human acceptance remain pending.

## Settings and work HUD (2026-11-17, source implemented)

Confirmed requirement: [E-fence UI/HUD PRD](../../prds/active/2026-11-17-efence-ui-hud/prd.md). User authorized implementation and direct UI/UX improvements without secondary confirmation. Geometry/guard v2.1 remains unchanged by this UI revision.

- `electronic_fence_dashboard.gd` owns semicolon visibility and explicit settings/HUD switching. `operator_ui.cfg` stores only `ui.fence_hud_mode`, never protection enablement. Closing/reopening retains mode; first use selects settings.
- `electronic_fence_panel.gd` shares the same master state, immediate feedback and four stable cards between modes. Settings supplies accordion editors and secondary warning thresholds; HUD supplies a compact plan instrument and four non-scrolling cards. All numeric settings explicitly Apply; sample/confirm remain owner transactions. Missing quick-toggle boundaries are rejected even with master off. No toggle silently samples a wall.
- `electronic_fence_ui.gd` formats signed raw margins in independent metres/degrees and supplies invariant safety/near/contact/breach/invalid colors. `electronic_fence_instrument.gd` draws the read-only angular plan. Disabled readings remain visibly disabled; missing/invalid values use an em dash. Alarm summaries sort by severity, never compare metres with degrees.
- World selection uses `ui_selected` metadata, pale-blue focus, purple unconfirmed preview; existing alarm colors take priority. `ui_dashboard_visible`/`ui_menu_visible` suppress duplicate passive status banners; protection and audible warnings remain fence-owned.
- HUD passive descendants ignore pointer input. Settings editors suspend the named router reason `fence_numeric_edit` and release it on blur, hide and teardown. Native T/assist shortcuts also ignore LineEdit focus. Hiding, changing mode or changing model discards unapplied widget edits and unconfirmed wall previews, never committed boundaries.
- Fence normally docks right. With DTM visible it docks left, DTM receives a reserved left extent, debug hardware dock yields, and the main-menu button moves above the left instrument. Input HUD and performance visualization yield to the instruments without changing their preferences or capture ownership.

Confirmed implementation trap: an unfocusable pointer Apply button does not necessarily blur a SpinBox LineEdit. Apply must commit its typed text before reading `SpinBox.value`; focused regression exercises typing 218.0 then clicking Apply. Viewport `gui_focus_changed` alone does not reliably announce null focus; explicit `focus_exited` releases the named suspension. These are UI contracts, not changes to machine authority.

Agent automated: `electronic_fence_scene_test.gd` passes live safe/near/contact/breach states, failed unset toggles, preview/edit discard, numeric focus/T/P ownership, pointer Apply, mode persistence, three themes × three resolutions × two modes × DTM co-visibility, all four HUD cards without scrolling, menu reachability and production passthrough guard. `electronic_fence_test.gd` passes SY135/NEO geometry/protection/lifecycle; `dtm_test.gd` passes existing DTM behavior/layout. Logs: `output/efence-ui-scene.log`, `output/efence-ui-geometry.log`, `output/efence-ui-dtm.log`. Existing Terrain3D interpolation deprecation warning remains.

Human manual: actual GPU readability, world color contrast, camera interaction and workflow feel remain pending. This is source-only delivery; no distribution rebuild or PRD archival.
