# Game menu and driving HUD

## Current product contract (2026-09-09)

CAN menu extension (confirmed 2026-11-06): panel1 toggles the main menu, left stick navigates (center <0.3,
deflect >=0.5, one move until recentered), right-handle left button confirms. Physical bindings use existing
remote_mode/horn IPC field names without assigning their old equipment meanings. OperatorUI uses a separate
`can_menu_input.gd` gate and local GUI dispatch while paused; OptionButton dropdowns retain native item-selected
callbacks. Confirm dialogs default Cancel and panel1 cancels the dialog first. Motion arming resets on menu
transitions; UI requires valid release/center after disconnect or focus loss. Tests: can_menu_input_test.gd;
hardware acceptance pending. Shipped in ExcavatorLauncher-r4 with packaged headless lifecycle verified. Existing keyboard/XInput navigation remains unchanged.

The runtime earthform editor uses the same menu gate while paused. Panel 1 switches its map and sidebar. Map focus enables a continuous two-axis survey cursor after neutral. Sidebar rows and confirmation dialogs use the ordinary one-move-per-deflection rule. [Runtime trench and ramp editor](runtime-earthforms.md)

Startup model (confirmed 2026-11-03): the product main scene defaults to
`sy135neo`. `main_map.gd` still applies a nonempty `MapCatalog.retained_model_id`
when reloading/switching maps, preserving the operator's current model within
the session. Low-level standalone MotionClient defaults are not product entry defaults.

`MotionOperatorUI` owns the product entry point: deferred local start after model initialization, a hidden menu on entry and no blocking onboarding. Low-level `ProductSession.request_reset()` still returns stopped; confirmed product UI reset resumes gameplay. F6/F7 have no product UI handler or buttons.

Earthwork advanced control (2026-11-05): “修坡面凸起（切换后重置地图）” is
available only on the earthwork grading map under local authority. It reuses
destructive reset confirmation, initially focusing Cancel, and shows the actual
world state while confirmation is pending. Confirm resets through ProductSession
and the ordinary UI reset/resume path; Cancel changes neither generation nor
preferences. `ui.earthwork_roughness_enabled` defaults true and is read before
zone initialization. Theme recomposition must not reset terrain. Focused proof:
`earthwork_toggle_test.gd`; see optional-map-packs.md for terrain ownership.

Esc / gamepad Start toggles the menu. The UI processes while SceneTree is paused, clears camera drag and blocks camera input, clears MotionClient focus before pausing, and requests local lifecycle pause. Closing restores only lifecycle/tree pause changes owned by the menu. Existing neutral arming remains authoritative. B cancels a confirmation before closing the menu. The previous confirmation rule for model changes is superseded. Choosing a model now applies immediately through the existing authority, keeps the equipment page, focus and menu-owned pause, and produces no success dialog or message. The operator explicitly returns to driving. Reset and map changes still open confirmation with Cancel initially focused.

Navigation: Up/Down, D-pad, or the left stick (latched per deflection so held input cannot skip entries; stick events are consumed so the engine ui_* actions never double-navigate) traverse the curated visible enabled controls; Tab/Shift+Tab follows the same order; A/Enter activates (JOY_BUTTON_A is bound onto `ui_accept` at UI init — the engine default ships keyboard-only); B returns (bound onto `ui_cancel` and handled explicitly for menu back); LB/RB changes pages. Scroll containers follow focused controls. Keyboard/mouse and meaningful controller input switch prompts; analog noise does not.

Navigation regression (2026-11-11): `_menu_navigation_direction` consumes the
native stick latch, so `_input` must evaluate it once per event and reuse the
returned direction. Calling it again to perform the focus move returns zero and
silently breaks analog navigation while keyboard/D-pad continue working.
`menu_navigation_test.gd` sends real viewport events and covers one-entry motion,
held-stick suppression, recentering, keyboard and D-pad navigation.

The main scene stores only the OperatorUI owner and ControlInputHUD. `operator_menu_controls.tscn` supplies runtime-only controls instantiated before onready binding; do not instance the pre-composition menu layout into main.tscn, where it would expose obsolete panels in the editor.

Since the 2026-11-27 menu revision, `game_menu_layout.gd` composes six task pages with the same native tab navigation in all three themes. 作业现场 contains map selection, F4 earthforms, soil behavior and the separate reset action. 设备与操控 groups machine, attachment and input configuration. 作业辅助 holds DTM, electronic fence, elevation, clearance and assists. 画面与声音 holds video, camera, theme and sound. 操作指南 contains bindings and 工程诊断 contains instrumentation. Scrollable pages switch from two columns to one below 800 logical pixels of page width. `MenuLayout.Page` is the semantic navigation API. Changing a theme on the display page keeps the active page and restores the selector focus. The static GLB portraits introduced on 2026-11-27 are superseded by an interactive 3D assembly. Wide panels (1150 logical pixels or more) show the exhibit on all pages; narrower panels embed it in 设备与操控. Drag to orbit, scroll to zoom (Ctrl+scroll inside the scrolling equipment page), and double-click to reset. The private viewport snapshots visible meshes, transforms and materials from the mounted product assembly in chassis space on menu entry and after model/attachment activation. This includes compatible-tool substitution and empty sockets. The cab camera tags its faded shell materials with their original exterior material; the preview copies that exterior material while retaining the original glass and decal alpha. Orbit and zoom move only its camera, with rendering requested on changes. The header also shows the active page and lifecycle. The fixed footer holds the input hint, completion feedback and the initially focused return-to-driving action. The illustrated terrain entry is one native Button for mouse, keyboard, gamepad and cab navigation. Cancelled destructive dialogs restore the invoking control when available.

`game_ui_theme.gd` supplies cached control themes, typography and instrument plates. A fresh profile uses the industrial amber accent. Explicit debug and SANY preferences remain effective. The debug driving hardware dock and the console variants' header lamp/diagnostic actions retain their original ownership. Window mode and FPS remain stored as requested under `[video]` and applied by `_apply_saved_video_settings`. `physics/common/physics_interpolation` is enabled project-wide so >60 fps caps render smooth physics-driven motion; `CameraRig` opts out (`PHYSICS_INTERPOLATION_MODE_OFF`) since it re-places the camera every render frame, and `MotionPresentation._activate_model` calls `reset_physics_interpolation` on the new asset root to prevent a teleport smear. Because the rig reads its anchors per render frame it must use `get_global_transform_interpolated()` on the frame nodes (and `MotionPresentation.get_bucket_contact_world` answers the same way) — the raw `global_transform` steps at the physics rate, which made cab/operator views visibly stutter while slewing even though the meshes rendered smoothly.

The compact-by-default HUD from the first 2026-11-27 revision is superseded. The expanded lower-right HUD restores the pre-redesign `4e1f1d89` ISO layout, including the original keyboard/pad geometry, four-key travel bank, type, colors, transparent orientation diagram and console-theme press animation. A fresh profile uses the original debug HUD appearance while the menu uses industrial; explicit theme choices apply to both. F1 and the display-page switch toggle compact mode. An explicit `ui.expanded_input_guide` preference survives restarts and theme changes. The compact readout includes the current action, bucket percent and cubic metres from the existing excavation snapshot. Only the expanded guide samples live input for highlighting. A Forward+ comparison of the neutral default keyboard HUD against the November 24 source produced identical 670 × 440 RGBA layers. The SY135 preview also produced identical pixels when entering from chase or cab with three faded driving-camera surfaces. The expanded HUD switches between two device-specific subtrees. Keyboard mode keeps the classic key-tile crosses (WASD, IJKL) with a key letter plus a small function caption per tile, and a 2x2 travel keycap grid (R/Y over F/H). Gamepad mode replaces the crosses with drawn widgets (`_PadWidget`): the D-pad is a plus silhouette with pressed-arm accent fill and per-direction layer captions (up fold, down tiltrotator, left boom swing, right reserved); each analog stick is an octagonal gate with four direction petals and a nub that tilts with live `Input.get_axis` values, surrounded by function captions. Travel keycaps are shared (pad mode shows LT/RT over LB/RB, wheeled RT/LT drive + LB/RB steer). While a D-pad modifier is held the borrowed right-stick captions relabel to the layer's functions. Per-mode `_kb_reg`/`_pad_reg` registries feed `_tiles`/`_keys`/`_captions`; pad anchors are zero-size Controls carrying highlight meta, so all twelve base actions plus four pad-layer actions keep highlight and test hooks in both modes. Tests use `get_control_for_test(id)` semantic lookups because layout reparents controls after binding.

Superseded on 2026-11-27: the former debug compact dialog and numbered console rail have been replaced by the shared task pages above.

CAN supervision runs while paused: heartbeat, shutdown/start deadlines and ICT replies continue. The previous rule suppressing physical telemetry during pause is superseded by the user's 2026-11-16 requirement: all modes continue publishing the frozen physical pose at the normal telemetry cadence, with fresh transport timestamps and zero track speeds. Physics remains paused; producer readiness and demo model readiness still gate transmission. Launcher full/simulation share wire mode `can`; demo uses `demo`; standalone uses the same bridge. The menu refreshes hardware status at 5 Hz.

Focused evidence: producer_session_bridge_test asserts actual scoped UDP telemetry while paused; demo_gateway_supervision_test covers paused demo/can/standalone and absent-model suppression. Source change awaits the next game/Launcher distribution.

## Verification

The four-page order in the 2026-11-04 video contract was superseded by the 2026-11-27 menu revision above. The display page exposes performance/low/balanced/high plus independent
100/85/75/67/50 percent 3D render scale. Selecting a preset resets scale to
75 percent for performance, 100 percent otherwise; reselecting the current
preset also resets it. Performance uses existing low effects without test-grid
terrain. Canvas/HUD/window resolution remains native; RenderingDevice uses
spatial FSR below 100 percent, with bilinear for headless/Compatibility or
100 percent. **Superseded for reconstruction selection by the FSR 2 contract
below**; this describes the original accepted video-settings behavior.
Physics, soil and optional-map far-plane contracts are unchanged.

`operator_ui.cfg` retains `ui.quality_profile` and `ui.quality_before_test`;
`video.render_scale` and `video.render_scale_before_test` preserve independent
scales across restart/reload. Missing legacy scales use 100 percent; invalid
scales use preset defaults. Test mode keeps its own actual scale visible but
disables the scale selector; leaving it restores the saved ordinary pair.
Selecting an ordinary preset exits test mode. Video save failures are visible
in the video page and advanced warnings. Performance captures include the
quality snapshot initially and in periodic contexts. User acceptance was
confirmed on 2026-11-04 ("验收完毕，归档"); raw target-machine performance
measurements were not supplied, so no numerical speedup is claimed. See the
[archived performance video PRD](../../prds/archive/2026-11-04-performance-video-settings/prd.md).

### FSR 2 reconstruction (2026-11-04)

Confirmed contract: [FSR 2 PRD](../../prds/archive/2026-11-04-fsr2/prd.md).
Video adds `auto` / `fsr1` / `fsr2` reconstruction, independently persisted as
`video.reconstruction_mode`. Missing/invalid values become `auto`. Forward+
auto below 100% uses FSR 2; auto/FSR 1 at 100% use native rendering. Explicit
FSR 2 also runs at 100%, without promising a speedup or enabling separate TAA.
Presets reset scale as before but retain algorithm preference. Test mode
disables both selectors and retains the algorithm, so leaving/reloading it
restores the ordinary preference without a second algorithm backup field.
Unsupported temporal requests fall back to FSR 1 on Mobile below 100%, otherwise
bilinear/native; headless always uses bilinear. The request is preserved and
fallback displayed. Quality snapshots (and existing capture metadata/contexts)
include `reconstruction_mode`, actual `upscaler` (`bilinear`, legacy `fsr`, or
`fsr2`) and `fallback_reason`. Target-machine image quality/performance review
is explicitly deferred; functional verification does not establish a speedup.

User preferences in `operator_ui.cfg` survive map scene reloads: audio mute
(fresh-install default true), camera mode, quality profile and pre-test profile,
level assist, unlimited bucket, cutting diagnostics, plus the existing theme,
video, race, relaxed assist, simple digging and performance overlay choices.
Save explicit menu changes, and save level-assist changes from the controller
picker only when the value changes. Theme rebuild synchronizes the mute checkbox
from runtime state. Quality changes must restore the selected FPS limit.

Video persistence correction (2026-11-11): the UI loads the requested window/FPS
pair once per scene and retains it in memory. FPS and quality changes save that
pair, never reconstruct the requested mode from DisplayServer's observed state.
Every video save retries the entire pending pair plus quality settings before
clearing a save warning; a refused/deferred mode change or failed file write must
not be replaced by an observed window mode or stale disk preference. The selector
still reflects the actual display state. `video_settings_test.gd` covers requested
fullscreen plus FPS changes/reload, pending pair recovery through a later quality
save, unrelated config preservation and the shared failure indication.

An explicit `ui.bucket_ground_mode` overrides the map's initial policy; absent
that preference, training still defaults to passthrough and work maps to normal.
Do not persist world-space slope targets or attachment joint poses as preferences.
Camera mode persists but camera placement still resets to each machine's preset.
Attachment combinations retain the existing machine compatibility/default rules
(SY155W default remains XTR13 + GB12); these are not global preferences yet.
Focused transition test: `menu_preferences_test.gd` uses a fresh config, checks
model/map/theme transitions and restores the original user config afterward.

The unbacked slew indicator sits 20 px left of the compact readout or expanded input guide, bottom-aligned,
and inherits its visibility. The chassis silhouette stays fixed (tracks or four
wheels); the themed upper arrow and shortest arc show relative rotation in
[-180, 180] degrees. `MotionOperatorUI` reads the interpolated `base_link` and
`upper_structure_link` bases, cancelling chassis attitude before projecting the
heading. Missing frames display an unavailable mark. This is presentation-only.

Focused contracts: `operator_ui_test.gd`, `control_input_hud_test.gd`, `camera_workflow_test.gd`, `ict_status_indicator_test.gd`, `gateway_restart_ui_test.gd`. UI bounds cover 1280x720, 1920x1080 and 2560x1080. Smaller phone-sized viewports are outside this desktop product target.

Manual acceptance: restart the main scene, drive immediately, open/close with Esc and controller Start; navigate all pages and reset dialog using only gamepad; reset and drive again; inspect HUD readability over bright and dark terrain. Aesthetic and control-feel acceptance remains human-owned per validation-budget.md.

## Assist picker and overlays

The former animation, scanline and hazard chrome of the paused menu and T picker was superseded by the 2026-11-27 static presentation. All themes use a centered picker with the selected row marked at its left edge and a device-specific footer. T/Y opens it, W/S or the stick moves, and Enter/A activates. Chassis input suspension still owns machine-axis gating. The picker, slope preview and performance overlay yield to the paused menu. `SlopeSideView` uses the shared dark surface, themed title, metre grid and a separate drawing area. Its terrain, target, cut/fill and tooth colors retain their survey meaning. The `d` dimension stays horizontal regardless of the smoothed-relax knee height.

## Performance recording (2026-09-10)

`PerformanceCapture` is an opt-in root observer. 工程诊断 and F12 start/stop
a bounded capture; F10 marks a hitch without changing gameplay. The small recording
badge is visible only while recording and ignores mouse input. Existing menu pause,
controller focus and destructive confirmation ownership remain unchanged. Recording
enables lightweight clocks, without additional diagnostic SDF reads. It preserves
the full-diagnostics setting and locks its checkbox during capture. Focus-transition
signals exclude the affected interval, including changes between process callbacks.
Save errors retain the buffer and expose retry rather than silently
starting over. Normal scene exit saves; abrupt termination cannot guarantee a trace.

No per-frame world snapshots, JSON serialization or file writes: late `_process`
captures numeric rows, a signal observes all voxel physics steps, and context polling
is capped at four Hz. Diagnostics remain observational and cannot become authority
time. Main-viewport GPU/CPU reports may lag; wall frame interval includes waits.
See [capture schema and usage](../../../docs/performance-capture.md).

Focused checks: `performance_capture_test.gd`, recording assertions in
`operator_ui_test.gd`, and `tools/tests/test_analyze_performance_capture.py`.

When the performance panel and elevation guidance are both visible, elevation sits to its left with a 12 px gutter and returns to its usual edge when the performance panel closes.

The optional performance overlay is owned by OperatorUI, persisted under
ui.performance_overlay and rebuilt independently of theme menus. It ignores mouse
input; recording badge occupies the row above it. A 40-bin ring holds FPS and
peak frame intervals, redrawn at 4 Hz. Off disables processing; PerformanceCapture
arbitrates viewport timing between recording and overlay, so stopping either
consumer cannot disable the other. Native Jolt integration is not included in
chassis/track script clocks; never label wall frame interval as GPU latency.

Assist side-view viewport (2026-09-18): latch a world-space swing-pivot anchor
on entry/mode change; clear it when hidden or empty. Project this same anchor
through the snapshot origin so the tooth-relative level origin cannot pan the
HUD. Keep a fixed 17 x 12 m view; terrain edits and joint motion never auto-fit
the camera. Actual vehicle translation remains visible. The machine symbol follows the live swing pin horizontally; its tread bottom
rests on interpolated terrain beneath the machine center in both assist modes.
The terrain sample interval includes the chassis. Its schematic height is
independent of the model-specific slew-pivot height; real equipment joints and
the tooth keep their measured positions. The silhouette uses a
centered capsule track, separate counterweight/cab outlines and real work-joint
links with a bucket outline. Reserve the header above the drawing.
Focused regression: `slope_preview_v2_test.gd` checks stationary pose under
origin/tooth/terrain changes, real travel and relatching. Human review: enable
level assist, extend/retract with tracks stopped, then travel and re-enter;
inspect the outline and tooth/target readability at 1280x720 and 1920x1080.


Performance overlay readability (2026-09-18): 360 x 372 px top-right panel.
Current FPS/mean frame interval lead; ten-second minimum bin-average FPS and
maximum single-frame interval are separate prominent fields (never label the
minimum as 1% low). Timestamped 40-bin history expires at ten seconds. Reference
lines are 60 FPS/33.3 ms, labelled outside the plots. CPU frame/physics single
tick/GPU are secondary non-additive timings. Pause/background clears history
and suspends sampling; resume begins fresh. Headless overlay tests cover window
expiry, focus exclusion, bounded storage, 720p/1080p bounds and capture ownership.
Human review: toggle the performance panel in 工程诊断 and inspect labels/graphs over
actual gameplay at those resolutions; subjective readability remains unverified.

## Elevation guidance HUD

作业辅助 contains the opt-in 高程引导 switch persisted in operator_ui.cfg. `elevation_guidance_hud.gd` polls gateway status asynchronously at 5 Hz, renders signed relative tooth height in metres, and requests 高度校准 with the current gateway/model instance ID. Calculation and reference height remain in gateway. Offline/stale/invalid readings clear the number; calibration is disabled. Menu and DTM/fence dashboards hide this driving HUD. Theme rebuild preserves the setting. No CAN recording is required. See `docs/elevation-guidance.md` and `tests/elevation_guidance_ui_test.gd`.

Elevation HUD presentation uses a large signed metre readout, explicit calibration/data status, and a vertical ±1 m indicator against a dashed zero datum. Heights beyond that scale clamp only the marker and carry an overflow label; the numeric value remains exact to three decimals. Invalid/stale data clears both number and marker. Values rounding to zero display +0.000 consistently. Calibration remains gateway-owned. Visual acceptance remains pending human review.

## 齿尖离地标尺（2026-11-16，源码已实施）

已确认PRD：`.neo-trellis/prds/active/2026-11-16-tooth-ground-clearance/prd.md`。作业辅助提供独立开关 `tooth_clearance`，默认关闭，跨启动/主题重建保存。场景投影的竖直标尺、地表圈、随行标签不截获输入；暂停继续显示。实际切削刃/SDF测量不依赖高程引导或Gateway。详见 [实现及验证](../../../docs/tooth-ground-clearance.md)。

纠正：`get_soil_contract()`在无附件合约时会回退原生斗，测量不能照搬此行为。新的只读 `get_measurable_cutting_edge()` 在无有效切削刃的附件上返回空值；实际附件上下文与恢复原生斗的回归已覆盖。PRD仍active，视觉/动态人工验收待完成；未打包。

## 2026-11-16 HUD initial pop metadata fix (pending distribution)
Diagnostic launcher-20261116-155701-37d829.zip repeatedly reported missing `pop` metadata. The original console input-tile animation queried the prior Tween before one existed. `control_input_hud.gd` now checks has_meta before reading, preserving the existing animation and replacement behavior.

2026-11-16 distribution update: r26 now includes the pending fence v2.1 / activation-feedback / HUD pop fixes above. 151 hashes, source/export parity and packaged telemetry/stop smoke passed. Rendered appearance and human acceptance remain pending.

## E-fence work instrument (2026-11-17, source only)

Semicolon opens E-fence settings/HUD; `ui.fence_hud_mode` persists mode without enabling protection. See [Electronic fence](electronic-fence.md#settings-and-work-hud-2026-11-17-source-implemented) and its confirmed UI PRD. When both DTM and fence are visible, fence docks left and DTM reserves that extent; the debug hardware dock hides and the menu button moves to top-left. The input HUD and performance visualization yield while work instruments are visible; performance sampling/preference remains intact. Numeric fence editing owns the named router suspension and P/semicolon shortcuts until blur; chassis native assist shortcuts respect LineEdit focus. Three-theme/three-resolution layout and focused input tests pass; rendered clarity and control feel remain pending human review.
