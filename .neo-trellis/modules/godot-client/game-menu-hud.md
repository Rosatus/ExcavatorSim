# Game menu and driving HUD

## Current product contract (2026-09-09)

CAN menu extension (confirmed 2026-11-06): panel1 toggles the main menu, left stick navigates (center <0.3,
deflect >=0.5, one move until recentered), right-handle left button confirms. Physical bindings use existing
remote_mode/horn IPC field names without assigning their old equipment meanings. OperatorUI uses a separate
`can_menu_input.gd` gate and local GUI dispatch while paused; OptionButton dropdowns retain native item-selected
callbacks. Confirm dialogs default Cancel and panel1 cancels the dialog first. Motion arming resets on menu
transitions; UI requires valid release/center after disconnect or focus loss. Tests: can_menu_input_test.gd;
hardware acceptance pending. Shipped in ExcavatorLauncher-r4 with packaged headless lifecycle verified. Existing keyboard/XInput navigation remains unchanged.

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

Esc / gamepad Start toggles the menu. The UI processes while SceneTree is paused, clears camera drag and blocks camera input, clears MotionClient focus before pausing, and requests local lifecycle pause. Closing restores only lifecycle/tree pause changes owned by the menu. Existing neutral arming remains authoritative. B cancels a confirmation before closing the menu. Destructive model/reset actions require confirmation, with cancel focused initially.

Navigation: Up/Down, D-pad, or the left stick (latched per deflection so held input cannot skip entries; stick events are consumed so the engine ui_* actions never double-navigate) traverse the curated visible enabled controls; Tab/Shift+Tab follows the same order; A/Enter activates (JOY_BUTTON_A is bound onto `ui_accept` at UI init — the engine default ships keyboard-only); B returns (bound onto `ui_cancel` and handled explicitly for menu back); LB/RB changes pages. Scroll containers follow focused controls. Keyboard/mouse and meaningful controller input switch prompts; analog noise does not.

Navigation regression (2026-11-11): `_menu_navigation_direction` consumes the
native stick latch, so `_input` must evaluate it once per event and reuse the
returned direction. Calling it again to perform the focus move returns zero and
silently breaks analog navigation while keyboard/D-pad continue working.
`menu_navigation_test.gd` sends real viewport events and covers one-entry motion,
held-stick suppression, recentering, keyboard and D-pad navigation.

The main scene stores only the OperatorUI owner and ControlInputHUD. `operator_menu_controls.tscn` supplies runtime-only controls instantiated before onready binding; do not instance the pre-composition menu layout into main.tscn, where it would expose obsolete panels in the editor.

`game_menu_layout.gd` owns composition and `game_ui_theme.gd` owns the visual tokens. Three switchable UI themes (`debug` default, `industrial`, `sany`) are selected from the Settings page and persisted in `user://operator_ui.cfg`; switching rebuilds the composed UI in place because the variants differ structurally. `industrial` and `sany` are *console variants* (`GameSkin.is_console_variant`): identical console layout and chrome, differing only in palette accent — amber `efb64d` vs SANY brand red `e82e24` (`accent_for`/`on_accent_for` pick accent and on-accent lettering; the red SANY plate takes paper-white lettering where amber takes dark ink). In all themes the open menu hides the HardwareDock and centers the panel on the viewport; under `debug` the dock stays in the upper-left while driving. Under console variants the dock never exists: a slim PC001 connection lamp sits in the menu header, CAN recording/Gateway restart live in the Advanced page (focusable), and driving shows only the lower-right HUD plus the menu button. Settings, controls, engineering tools and video settings are separate scrollable pages — the 视频设置 tab hosts the window-mode selector (windowed / borderless fullscreen / exclusive fullscreen → `DisplayServer.window_set_mode`) and the fps-cap selector (60/120/uncapped → `Engine.max_fps`), both persisted under `[video]` in `operator_ui.cfg` and applied once at startup via `_apply_saved_video_settings`; the saved pair records the *requested* state so a refused window change cannot rewrite user intent. `physics/common/physics_interpolation` is enabled project-wide so >60 fps caps render smooth physics-driven motion; `CameraRig` opts out (`PHYSICS_INTERPOLATION_MODE_OFF`) since it re-places the camera every render frame, and `MotionPresentation._activate_model` calls `reset_physics_interpolation` on the new asset root to prevent a teleport smear. Because the rig reads its anchors per render frame it must use `get_global_transform_interpolated()` on the frame nodes (and `MotionPresentation.get_bucket_contact_world` answers the same way) — the raw `global_transform` steps at the physics rate, which made cab/operator views visibly stutter while slewing even though the meshes rendered smoothly. Driving HUD is mouse-transparent; the lower-right HUD is prompt-aware with two separate subtrees. Keyboard mode keeps the classic key-tile crosses (WASD, IJKL) with a key letter plus a small function caption per tile, and a 2x2 travel keycap grid (R/Y over F/H). Gamepad mode replaces the crosses with drawn widgets (`_PadWidget`): the D-pad is a plus silhouette with pressed-arm accent fill and per-direction layer captions (up fold, down tiltrotator, left boom swing, right reserved); each analog stick is an octagonal gate with four direction petals and a nub that tilts with live `Input.get_axis` values, surrounded by function captions. Travel keycaps are shared (pad mode shows LT/RT over LB/RB, wheeled RT/LT drive + LB/RB steer). While a D-pad modifier is held the borrowed right-stick captions relabel to the layer's functions. Per-mode `_kb_reg`/`_pad_reg` registries feed `_tiles`/`_keys`/`_captions`; pad anchors are zero-size Controls carrying highlight meta, so all twelve base actions plus four pad-layer actions keep highlight and test hooks in both modes. Tests use `get_control_for_test(id)` semantic lookups because layout reparents controls after binding.

Console variants use a near-fullscreen machine console (panel up to 1360x820): the visible plate is a chamfered octagon drawn by a `MenuRoot` backdrop (`_Backdrop._draw`: plate fill, shadow, double-line border, breathing accent corner brackets, viewport corner reticles — `_Backdrop.accent` is set per variant); `StatusPanel` itself uses a transparent `frame_pad` stylebox for content inset. Inside: full-width header (title + lamp chip + `SYS-OPS // REV` micro text + scrolling hazard-stripe divider tinted via `stripe_color`), a left navigation rail (accent Resume CTA, numbered page buttons driving a `tabs_visible = false` TabContainer, "LB/RB 翻页" hint), a content column with per-page title header, and a footer row (Completion status + key hints). Rail buttons stay in the controller focus cycle (`_menu["nav"]`); `tab_changed` syncs their pressed state, page title and focus. The debug menu keeps the compact centered dialog (780x700) with visible tab bar.

CAN supervision runs while paused: heartbeat, shutdown/start deadlines and ICT replies continue. The previous rule suppressing physical telemetry during pause is superseded by the user's 2026-11-16 requirement: all modes continue publishing the frozen physical pose at the normal telemetry cadence, with fresh transport timestamps and zero track speeds. Physics remains paused; producer readiness and demo model readiness still gate transmission. Launcher full/simulation share wire mode `can`; demo uses `demo`; standalone uses the same bridge. The menu refreshes hardware status at 5 Hz.

Focused evidence: producer_session_bridge_test asserts actual scoped UDP telemetry while paused; demo_gateway_supervision_test covers paused demo/can/standalone and absent-model suppression. Source change awaits the next game/Launcher distribution.

## Verification

Confirmed video-settings contract (2026-11-04): page order is Settings,
Controls, Video, Advanced in all themes, including sidebar and controller
navigation. Video exposes performance/low/balanced/high plus independent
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

The transparent slew indicator sits 20 px left of the ISO HUD, bottom-aligned,
and inherits its visibility. The chassis silhouette stays fixed (tracks or four
wheels); the themed upper arrow and shortest arc show relative rotation in
[-180, 180] degrees. `MotionOperatorUI` reads the interpolated `base_link` and
`upper_structure_link` bases, cancelling chassis attitude before projecting the
heading. Missing frames display an unavailable mark. This is presentation-only.

Focused contracts: `operator_ui_test.gd`, `control_input_hud_test.gd`, `camera_workflow_test.gd`, `ict_status_indicator_test.gd`, `gateway_restart_ui_test.gd`. UI bounds cover 1280x720, 1920x1080 and 2560x1080. Smaller phone-sized viewports are outside this desktop product target.

Manual acceptance: restart the main scene, drive immediately, open/close with Esc and controller Start; navigate all pages and reset dialog using only gamepad; reset and drive again; inspect HUD readability over bright and dark terrain. Aesthetic and control-feel acceptance remains human-owned per validation-budget.md.

## Atmosphere
`menu_atmosphere.gdshader` provides low-contrast contours and slow warm/cool gradients; `fx_strength` (0 debug, 1 console variants) blends in vignette, scanline and warm-glow accents. Its `ui_time` is advanced by the visible menu, independently of paused simulation. No background animation runs during driving. Entry/page tweens use pause-processing mode; rapid page changes restore previous page opacity before replacing the tween. HUD surfaces remain static to preserve readable input feedback. Headless UI tests do not prove GPU visual quality.

Driving-time assist overlays follow the same variant split. The T-key/gamepad-Y assist picker (`AssistMenu`; left stick, W/S or D-pad navigate, A/Enter activate, Y/T and B/Esc close; while it is open `input_axes_suspended()` parks attachment and local-axis reads so menu presses cannot jog a mounted layer) under console variants gains a hazard-stripe top edge, accent tick + `ASSIST` micro label, nav-rail-styled rows (selection = accent left bar via `set_pressed_no_signal`), muted hint and a deferred scale-pop on open (`_pop_assist_menu`); under debug it stays the plain centered dialog with `▶` marker rows. `SlopeSideView` under console variants redraws its frame as a rounded instrument plate (`set_theme_variant` → `_rounded_poly` slab with double rim, header band with accent title/tick, faint metre grid); its semantic guidance colors (terrain, target, cut fill, tooth) are theme-invariant, and the `d` distance dimension stays strictly horizontal (constant pixel height with vertical end ticks) regardless of the smoothed-relax knee height. `_style_assist_menu` rebuilds rows on theme switch since rows carry variant-specific stylebox overrides.

Console-variant motion/chrome (all menu-scoped, none during driving): `hazard_stripes.gdshader` draws a seamless scrolling safety-stripe divider under the menu header (FRAGCOORD-space, edge-faded, `stripe_color` per variant); `menu_sheen.gdshader` sweeps a slow highlight band across the panel (`tint` uniform per variant); the header PC001 lamp breathes via `modulate.a` in `_process`; the menu title/subtitle/section headings use letter-spaced `FontVariation` with accent tick marks; the menu button reads `≡ Esc / 菜单`. Menu open runs a power-on boot sequence (`_boot_menu_industrial`): root alpha flicker (0→1→0.45→1), an accent energy scanline sweeping down the plate (`_Backdrop.scan`), and staggered cascade-ins — rail items grow from the left edge, content from the right (`scale`+`modulate` tweens, pause-processed). Menu close snaps the panel content off instantly while the plate/backdrop fades out over ~0.12 s (`_close_tween` → `_hide_menu_root_if_collapsed`). Page switches under console variants fade+stretch-in the new page (`scale.x` from 0.9, left pivot). Under console variants the driving HUD gains a hazard-stripe top edge, accent title, divider, inset corner-bracket overlay (`Control._draw`, mouse-transparent), forward-skewed key plates, pressed-key accent fill and a scale-pop tween on activation; its geometry and action mapping are unchanged.

Latest UI refinement: the persistent machine/operation/bucket DrivingHUD is removed. Those readouts live in Advanced. The lower-right control HUD remains persistent during driving; the HardwareDock stays during driving only under the debug theme (console variants remove it entirely).

## Performance recording (2026-09-10)

`PerformanceCapture` is an opt-in root observer. Advanced tools and F12 start/stop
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
Human review: toggle Advanced performance panel and inspect labels/graphs over
actual gameplay at those resolutions; subjective readability remains unverified.

## Elevation guidance HUD

Observed: Settings adds an opt-in 高程引导 switch persisted in operator_ui.cfg. `elevation_guidance_hud.gd` polls gateway status asynchronously at 5 Hz, renders signed relative tooth height in metres, and requests 高度校准 with the current gateway/model instance ID. Calculation and reference height remain in gateway. Offline/stale/invalid readings clear the number; calibration is disabled. Menu and DTM/fence dashboards hide this driving HUD. Theme rebuild preserves the setting. No CAN recording is required. See `docs/elevation-guidance.md` and `tests/elevation_guidance_ui_test.gd`.

Elevation HUD presentation uses a large signed metre readout, explicit calibration/data status, and a vertical ±1 m indicator against a dashed zero datum. Heights beyond that scale clamp only the marker and carry an overflow label; the numeric value remains exact to three decimals. Invalid/stale data clears both number and marker. Values rounding to zero display +0.000 consistently. Calibration remains gateway-owned. Visual acceptance remains pending human review.

## 齿尖离地标尺（2026-11-16，源码已实施）

已确认PRD：`.neo-trellis/prds/active/2026-11-16-tooth-ground-clearance/prd.md`。设置页新增独立开关 `tooth_clearance`，默认关闭，跨启动/主题重建保存。场景投影的竖直标尺、地表圈、随行标签不截获输入；暂停继续显示。实际切削刃/SDF测量不依赖高程引导或Gateway。详见 [实现及验证](../../../docs/tooth-ground-clearance.md)。

纠正：`get_soil_contract()`在无附件合约时会回退原生斗，测量不能照搬此行为。新的只读 `get_measurable_cutting_edge()` 在无有效切削刃的附件上返回空值；实际附件上下文与恢复原生斗的回归已覆盖。PRD仍active，视觉/动态人工验收待完成；未打包。

## 2026-11-16 HUD initial pop metadata fix (pending distribution)
Diagnostic launcher-20261116-155701-37d829.zip repeatedly reported missing `pop` metadata. Console input-tile animation queried the prior Tween before one existed. `control_input_hud.gd` now checks has_meta before reading, preserving the existing animation and replacement behavior. This is independent of electronic-fence activation refusal.

2026-11-16 distribution update: r26 now includes the pending fence v2.1 / activation-feedback / HUD pop fixes above. 151 hashes, source/export parity and packaged telemetry/stop smoke passed. Rendered appearance and human acceptance remain pending.

## E-fence work instrument (2026-11-17, source only)

Semicolon opens E-fence settings/HUD; `ui.fence_hud_mode` persists mode without enabling protection. See [Electronic fence](electronic-fence.md#settings-and-work-hud-2026-11-17-source-implemented) and its confirmed UI PRD. When both DTM and fence are visible, fence docks left and DTM reserves that extent; the debug hardware dock hides and the menu button moves to top-left. The input HUD and performance visualization yield while work instruments are visible; performance sampling/preference remains intact. Numeric fence editing owns the named router suspension and P/semicolon shortcuts until blur; chassis native assist shortcuts respect LineEdit focus. Three-theme/three-resolution layout and focused input tests pass; rendered clarity and control feel remain pending human review.
