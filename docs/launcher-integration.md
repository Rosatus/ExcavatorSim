> 2026-11-06：运行链已迁移到统一 can_adapter；原 relay 进程、包装层和控制端口退役。Gateway 的 PC001 Server、会话身份、HTTP 退出和 Godot UDP 接口保持不变。旧 relay 描述保留为历史；当前契约见 C:/code/launcher/tools/can_adapter/docs/OUTPUT.md。

# Launcher session integration

2026-11-10 demo extension: EXCAVATOR_LAUNCHER_MODE=demo plus EXCAVATOR_DEMO_MODEL selects and locks the initial product model. Model selection UI is disabled for that session. Telemetry waits for the matching model. game_status includes demo_interface_version=1; demo readiness requires the requested model. Standalone/simulation/CAN behavior stays unchanged. Required by C:/code/launcher/.neo-trellis/prds/active/2026-11-10-single-device-demo/prd.md. Exported release templates cannot run an external --script bootstrap; distribute the updated game executable.

Confirmed PRD: `.neo-trellis/prds/active/2026-11-05-can-controller-launcher/prd.md`.

Launcher owns Gateway startup, endpoint configuration, restart and shutdown. Opening
the game directly runs the simulator with its Gateway sockets closed. A nonempty
`EXCAVATOR_LAUNCHER_SESSION` enables session communication. The in-game restart
button forwards a request to Launcher when Gateway communication is enabled.

Environment (all ports configurable, IPv4 loopback):

| Variable | Default / meaning |
|---|---|
| EXCAVATOR_LAUNCHER_SESSION | Launcher-generated unique session identity |
| EXCAVATOR_LAUNCHER_MODE | `can`; `simulation` suppresses all Gateway I/O |
| EXCAVATOR_LAUNCHER_STATUS_PORT | 29782, Launcher receives game status |
| EXCAVATOR_LAUNCHER_CONTROL_PORT | 29783, game receives commands |
| EXCAVATOR_GATEWAY_PORT | 29764, telemetry/control destination |
| EXCAVATOR_GATEWAY_ACK_PORT | 29765, fixed heartbeat bind; no fallback in managed mode |
| EXCAVATOR_GATEWAY_WEB_PORT | 29777 |
| EXCAVATOR_CAN_INPUT_PORT | 29780 (CanInputRouter) |
| EXCAVATOR_CAN_INPUT_ENABLE | `1` enables receiver during headless integration |

The game sends JSON UDP status at 5Hz:
`{version:1,type:"game_status",session,pid,sequence,ready,paused,exiting,error,can,gateway,product,last_command_sequence,request}`.
`can` is the router snapshot; `gateway` includes online/ict_connected/error.
Readiness requires an initialized MotionPresentation whose active model matches
ProductSession, a running/paused lifecycle without product errors, and a bound
control port. A default product model ID alone is not readiness. The supervisor
must still check each component's independent
status. `request` is empty or `{kind:"gateway_restart",id:N}` and repeats until
acknowledged. Game status is not proof of physical CAN delivery.

Commands: `{version:1,type:"launcher_command",session,sequence,command}`.
Sequence must be an integer increasing within the session. Supported commands:
`pause` opens the existing menu (which owns user Resume); `shutdown` pauses then
quits; `ack_request` includes `request_id` to clear the matching request;
`gateway_reconnected` resets ICT activation after a Gateway restart. Resend a
command until status.last_command_sequence acknowledges it, retaining the same
sequence; duplicates never reapply. Only loopback packets with matching session
are accepted. This is local process correlation, not a remote security protocol.

CAN mode requests ICT activation after heartbeat arrival. After Gateway restart
send `gateway_reconnected`, including fast restarts within heartbeat timeout.
Pause state does not stop supervision or control responses.

Gateway `GET /api/v1/status` adds `status.launcher_session` and `status.pid`.
Only correlate a service whose session matches the known spawned child. Graceful
Gateway stop uses `POST /api/v1/launcher/shutdown` with JSON `{session,request_id?}`.
The receiving HTTP boundary and Gateway owner loop both validate the nonempty
session, eliminating a check-then-send race against a replaced port owner. It
returns `{request_id,result:{stopping:true}}` and exits through normal cleanup.
Game exit releases its registered producer token. Launcher stops its Gateway through
the session-scoped HTTP endpoint.

Validation: `launcher_session_test.gd` checks external spawn/shutdown guards,
heartbeat visibility, ICT reset, simulation suppression, command identity,
sequence/duplicate handling, request acknowledgment and pause.
`test_gateway_web.py` checks status identity and session-scoped shutdown; a real
Gateway subprocess with random loopback ports passed HTTP status/shutdown and
normal exit verification without accessing CAN hardware. Physical operation remains
separate PRD acceptance.
