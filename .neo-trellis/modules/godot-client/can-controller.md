# CAN controller and input arbitration

Confirmed requirements: [active PRD](../../prds/active/2026-11-05-can-controller-launcher/prd.md), confirmed 2026-11-05. Physical joystick acceptance is still pending; generated packets/headless passes do not prove physical polarity or control feel.

## Observed implementation

- 2026-11-06 menu extension supersedes the earlier native-only menu restriction below. `can_menu_input.gd`
  derives UI-only edges from validated router status: remote_mode=panel1 toggle, horn=right-handle left confirm,
  physical left stick=menu navigation (positive X left, positive Y down). Button release and stick center gates
  reset on invalidity/disconnect/session/focus; main-menu entry gates confirm and stick. No motion ownership required.
  OperatorUI dispatches paired local GUI key events, not global Input actions; OptionButton dropdown selection
  uses its selected-item API/signal. Paused receive remains active; closing/opening menu resets motion arming.
  `tests/can_menu_input_test.gd` covers gates and real paused menu, checkbox, dropdown, confirmation and resume.
  Physical hardware feel remains pending. The earlier unbuilt-package status is superseded by
  `C:/code/launcher/dist/ExcavatorLauncher-r4`: freshly exported game includes this change;
  packaged headless lifecycle passed (launcher/output/release-smoke-r4.json).

- `CanInputRouter` autoload (`can_input_router.gd`, class `ControllerInputRouter`) binds loopback UDP 29780; `EXCAVATOR_CAN_INPUT_PORT` overrides it. Headless runs disable binding/arbitration unless `EXCAVATOR_CAN_INPUT_ENABLE=1`; focused tests explicitly exercise the runtime boundary.
- `ingest` validates version/type/device, session, integer sequence, booleans, finite normalized axis values, buttons and stale/invalid lists. It rejects duplicate/old sequence and retired sessions for this game process. Freshness uses local receive time with a 200ms limit. No CAN transmit API exists here.
- Receive drain is bounded to 512 packets per update. If queued packets remain, discard the entire batch and all subsequent backlog through its tail, invalidate CAN freshness and arming, and wait for fresh neutral/operation. Applying a partially drained batch with a new local timestamp would incorrectly turn historical motion into fresh control. A focused UDP regression uses a small drain budget to reproduce this independently of OS socket buffer size.
- Native keyboard/gamepad states are polled separately from their InputMap event definitions; CAN actions live in a separate dictionary. `action_strength`/`axis` centralize motion consumer reads; no synthetic `Input.action_press/release` is used. Menus retain native Input behavior.
- `EquipmentCommandMapper`, `AttachmentInputMapper`, tracked/wheeled reads and HUD consume this boundary. Unit/headless legacy tests retain native Input fallback when the router is disabled.
- Default four axes mirror existing ISO semantics. Track pedals are ignored for SY155W; wheel reads contain no CAN actions. Aux default left=tilt, right=rotate; selection switches choose boom_swing/boom_fold. Changed/missing/invalid selectors gate their auxiliary until a valid neutral sample; unsupported model/attachment functions do not fall back silently.
- Primary and tracked-travel axes each lose their own operation eligibility when stale, invalid or missing. A recovered held field stays at zero until that field provides valid neutral; other healthy axes can continue. Receive ingestion records validity loss even when a later accepted packet in the same batch already restores the held value. Source/session/backlog/lifecycle resets also clear these per-axis gates.
- Source auto handoff requires a prior neutral sample and fresh deflection. Inactive held inputs are disarmed rather than queued for later takeover. Active nonzero source retains control. Manual lock preserves selected source while unavailable. Pause/focus/model/attachment changes invalidate arming. Assist-menu navigation freezes auto handoff; closing the assist menu resets arming.
- Every attachment profile activation resets arming, including a tool change that retains the same tiltrotator capability. Profile application is lifecycle-scoped, not per-frame. Assist picker navigation reads native keyboard/gamepad actions independently of movement ownership, so a CAN owner cannot block menu navigation or steer the menu with a work-equipment axis.
- `can_input_settings.gd` is composed into the Controls page by `game_menu_layout.gd`. Source mode, global CAN deadzone, axis reversal and default aux functions persist to `user://can_controller.cfg`. A root status label shows controller/mode/arming/connection; settings show raw axis, stale/invalid and diagnostic switch state.
- Launcher integration reads `get_status_snapshot()` and may `reset_arming()` or `set_suspended(reason, enabled)`. Suspensions are named so unrelated owners cannot clear each other's gates.

Observed demo supervision correction (2026-11-11): the selected demo model gates
outgoing physical telemetry only. `CanTelemetryBridge` continues heartbeat/ICT
reply processing and expiry while ProductSession is absent or mismatched during
startup/map replacement, including while paused. An early return before these
services leaves queued replies and expired ICT requests unprocessed. Focused
evidence: `tests/demo_gateway_supervision_test.gd` uses loopback datagrams and
checks suppression until the selected model exists, then resumed sampling.

## Contracts / traps

Producer transport (2026-11-11): `producer_session_client.gd` owns one random
identity per bridge autoload/process. `CanTelemetryBridge` negotiates the
[CTS1 envelope](../../../docs/can-producer-session.md) before telemetry/control,
services keepalive/replies before pause/model-readiness gates, and clears pending
ICT when a new token is installed. Gateway replies must match both source endpoint
and current token. Raw capability heartbeats only discover support; they cannot
keep an established session alive or downgrade it. Old Gateways select explicit
legacy mode with a restart-isolation warning. Managed exit releases the producer;
direct owned exit sends scoped shutdown on the original UDP peer. The previous
throwaway shutdown remains only for legacy mode, since a new source port cannot
act for a scoped producer. Before negotiation, direct exit retires only the exact
child PID tree started by this bridge; managed/detached unknown owners are untouched.
The focused bridge test covers these paths, and real Godot/Python interop covers
process exit in both modes, pause and Gateway restart. This headless evidence does
not imply packaged Windows teardown acceptance.

Do not inject CAN into global Input actions: CAN release must not release a key physically held by another source. Movement consumers must read through the router; menu actions may use the separately gated UI-only CAN path confirmed 2026-11-06. A `connected` snapshot alone is not proof of every signal's validity. Invalid emergency-stop false is only decoder neutral placeholder, never a safety assertion; this PRD does not implement emergency-stop/engine/remote-mode interlocks.

Controller neutral means input zero, not zero machine velocity. Native physics/inertia remain authoritative. Aux selector level is a continuous routing choice, not a reliable event stream. This snapshot protocol cannot promise delivery of every short button press.

Common misjudgment: mapping an unavailable primary axis to zero makes its next
valid nonzero value a fresh operation. Correct behavior: unavailable is not
neutral; preserve an individual recovery gate until valid neutral is observed,
without stopping healthy axes. The original source-level arming alone allowed
stale/invalid/missing-to-held recovery to reclaim control after a keyboard
operation. Evidence: `tests/can_axis_recovery_test.gd` exercises all six primary/
tracked-travel fields, automatic takeover, active healthy axes, manual lock,
same-batch recovery, lifecycle resets and ignored wheeled travel.

## Evidence

`tests/can_input_router_test.gd` covers neutral handoff, held-source rejection, noise, basic signs, simultaneous axes, auxiliary selection/rearming, invalid/stale/duplicate/old/new sessions, timeout/reconnect, pause recovery, wheel isolation, source lock, unrelated Input preservation, real loopback UDP and actual equipment/attachment consumers, settings construction. `pad_layer_input_test.gd`, `control_input_hud_test.gd`, and `operator_ui_test.gd` passed after integration. No physical CAN input was used.

Recovery correction evidence (2026-11-11): `can_axis_recovery_test.gd` passed
64 focused cases; `can_input_router_test.gd` also passed after the change. Both
used the pinned Godot 4.7.2 Voxel build headlessly with isolated APPDATA and empty
stderr. Logs: `output/review-20261111/can-axis-fix/`. This does not establish
physical adapter timing or hardware feel.

Human acceptance: two USB modes, each main axis and both travel pedals neutral/full-range/both directions; applicable model aux selectors and polarity; model/attachment changes; neutral takeover and lock; unplug/reconnect; menu/focus/resume; inspect status/control settings readability. AC-15 stays pending until observed and recorded.

Packaged integration evidence (2026-11-05): custom Windows release export at
`C:/code/launcher/build/game/ExcavatorSim.exe` includes embedded PCK and adjacent
`libterrain.windows.release.x86_64.dll`. `output/launcher/packaged_game_smoke.py`
launches it headless with a unique Launcher session and dedicated loopback ports,
receives ready `sy135neo` status with CAN receiver enabled, sends the scoped
shutdown command, observes exiting and exit 0. No child processes were observed;
the focused `launcher_session_test.gd` also asserts external mode refuses gateway
spawn and destructive control. Results: `output/launcher/packaged-game-smoke.json`.
This is functional packaging evidence, not GPU/terrain visual acceptance. Runtime
reported existing terrain texture UID fallback and deprecated interpolation warnings,
with no script/resource errors.
