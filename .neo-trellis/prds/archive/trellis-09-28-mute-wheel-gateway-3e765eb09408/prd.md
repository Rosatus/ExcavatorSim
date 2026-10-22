# Default mute, SY155W idle stability and gateway slew crash

User asks default audio mute; fix SY155W shaking/creeping after construction spawn; fix intermittent gateway.exe exit on slew after handshake. Main agent implements, gateway_crash_review read-only investigates encoding boundary. Preserve existing map/soil/HUD changes.

Progress: default MachineFeedback mute and UI checkbox synchronization implemented. Flat-ground sy155w_wheeled_test baseline passes. Need reproduce construction idle; inspect wheel contact/support and solve without pose freezes. Gateway reviewer found strict ROTATE DBC maximum below 360 can reject tiny negative wrapped slew, unhandled by telemetry loop; awaiting reproduction.

Next: actual construction idle measurement, gateway boundary fix with regression, focused validation. Source edits only; no commit requested.

2026-09-28 checkpoint: gateway root cause confirmed: tiny negative slew wraps beyond strict ROTATE DBC maximum (359.9945068359375). Fixed gateway.py circular count quantization, finite-angle rejection and owner-loop GatewayRuntimeError catch. Gateway tests 37 (1 platform skip), DBC 15, QML 17 pass; real managed process TCP handshake + zero-crossing + invalid NaN then good sample pass. Existing standalone process test fails preview before custom authority (unrelated baseline); do not claim whole file green. New exe output/mute-wheel-gateway/can_gateway/gateway.exe built+frozen smoke passed; rebuilding after finite guard now (exec session 93944). Active user exe/gateway under godot/dist/windows not replaced.

Default mute implemented MachineFeedback + UI initial checkbox. machine_feedback_test passes, operator_ui_test mute assertions pass but existing soil timing assertion fails. Logs TEMP/mute-{ui,feedback}.{out,err}.

SY155W NOT YET REPRODUCED: real construction packed map, source headless/rendered, actual exported main-pack via editor, direct spawn + sy135 switch all stable normal mode. 15sec idle including 0.02rad/s pitch perturb yields ~0.33mm one-off displacement then stable, angular speed ~1.8e-5. Actual inputs show JOYPADS [] and zero command. Original default race unperturbed stable. Current race + model switch + perturb test PID21172 logs TEMP/wheel-race; e2e PID19416 logs TEMP/gateway-e2e. Async user question pending whether race mode enabled; actual process path already confirmed godot/dist/windows/ExcavatorSim.exe (2026-09-28 15:30). Temporary test sy155w_construction_idle_test.gd currently verbose; finalize as bounded diagnostic or retain output outside project. No wheel physics changed without evidence. wheel_idle_review found no proven instability; suspects input residual (not observed here). Additional debug DLL copied to godot/dist/windows for editor main-pack test; ignored file, safe to retain. Stopped only own diagnostic PIDs18588/19784 (failed harness).

Next: inspect race perturb result, finish gateway finite-guard build/smoke/E2E/lint, preserve concrete repro/limits; pending user response needed if all wheel scenarios stable. Do not claim SY155W fixed.

Final checkpoint this turn: race perturb + model switch stable too. Final bounded construction idle diagnostic PASS drift=0.0 after settling, max speed 0.00001805m/s, max angular 0.00001807rad/s; retained diagnostic prints actual input (no forced neutral). No physical fix claimed. User race/conditions question remains unanswered.
Final gateway.exe rebuilt after finite guard, frozen Web smoke PASS and exact managed-process handshake / negative epsilon / NaN / valid sample test against this frozen executable PASS (TEMP/gateway-frozen-slew.log). Updated dist/can_gateway/gateway.exe for subsequent packaging and regenerated manifest; independent deliverable output/mute-wheel-gateway/can_gateway/. Live godot/dist/windows/can_gateway/gateway.exe remains old and running. Final source gateway 37 tests (1 skip), DBC15, QML17, managed process, Godot can_gateway_e2e_test, Ruff and diff check PASS. E2E exit PASS with existing teardown out-of-tree engine errors. Audio behavior test PASS, UI test only unrelated soil timing failure noted above. Default mute changes require client re-export. No commit, no live client/gateway termination. Task remains incomplete for user-reported wheel symptom.

Follow-up user: audit menu settings that bounce on model/map switches and preserve explicit choices. Implemented OperatorUI config save/load for mute (fresh config true), camera mode (including hotkeys), quality + pre-test profile, level assist (including picker via change-only observer), unlimited bucket, cutting diagnostics. MainMap honors explicit valid bucket policy before per-map default. Theme rebuild re-syncs mute control. Quality apply restores saved FPS cap. Existing race/relaxed/simple/theme/video/performance persistence unchanged. Model transitions retain same-node prefs. Camera placement/joint poses/world targets remain operational resets. Attachment combinations not changed: SY155W still forces xtr13+gb12 on activation; other models try remount; map reload uses machine default. Read-only settings_audit confirmed lifecycle.
menu_preferences_test.gd PASS for fresh config muted, unmute, model sy135->155w, theme rebuild, map reconstruction, explicit ground policy override; test restores original user config. Final rerun adds 120 FPS retention assertion, logs TEMP/menu-prefs.{out,err}. No export this follow-up. Original wheel symptom remains pending reproduction.
Final preference rerun including 120 FPS retention PASS; diff check PASS. No new runtime errors in test, existing engine interpolation deprecation warning only. Attachment preference changes remain outside implemented common-preference set and explicitly disclosed in audit.

2026-09-28 repository housekeeping: user authorized grouped commits of current workspace changes. Implementation and existing validation records are retained; pending human review or unreproduced symptoms remain pending. Build outputs/caches stay under existing ignore rules.

## Status: completed (2026-10-21)

Marked completed and archived per explicit user directive on 2026-10-21
("对实施中的16个PRD直接标记为完成并归档" — batch directive covering all
in_progress PRDs). Prior checkpoints recorded implementation delivered and
agent-automated acceptance evidence; user-visible/manual review items were
superseded by this directive. Prior recorded limitations remain preserved in
this document as historical limits, not outstanding acceptance.
