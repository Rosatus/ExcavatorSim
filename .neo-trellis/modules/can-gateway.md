# CAN gateway calibration

Cross-repository navigation: [external CAN tools](external-can-tools.md) covers
Launcher ownership, adapter input, downstream replay and distribution. Gateway
remains owned here; the raw PC001 output client now lives in the independent can_adapter repository (2026-11-06; supersedes can_replay).

Launcher integration (2026-11-05): GET `/api/v1/status` includes
`launcher_session` (EXCAVATOR_LAUNCHER_SESSION) and actual `pid` for correlating
a service with a known launched session. A reachable port alone does not confer
ownership. POST `/api/v1/launcher/shutdown` validates the nonempty launcher session
in both HTTP boundary and owner loop before normal cleanup. Launcher uses this
receiver-scoped endpoint; legacy port-addressed CTNC remains for direct game
management. See `docs/launcher-integration.md`.

Confirmed requirement (2026-11-04): reverse simulation-driven `0x18FFF000`
ROTATE output uniformly: `(-degrees(swing_rad)) % 360`, clockwise/right
positive. This supersedes the previous direct Godot +Y angle mapping.
`MachineState.slew_degrees` owns the conversion; wire codecs and console
custom ROTATE values remain literal DBC values. IMU/GNSS headings are unchanged;
SY135/NEO and SY155W still omit this frame under standard_rt. Evidence:
`test_slew_wire_increases_clockwise` in test_gateway.py and test_sy80u.py
asserts independent golden payloads for both directions and zero.

Observed implementation: `tools/can_gateway/calibration.py` parses GuideSystem calibration; `qml_profile.py` selects editable per-model config at startup. See `tools/can_gateway/README.md` for migration rules.

- Canonical extra sensor field is `imu_component.pitch_arm2`; legacy `pitch_boom2` is accepted, conflicting values rejected. Internal telemetry still calls this link `boom2`.
- Optional machine declaration must match SY135=1, SY80U=2, SY155W=3. Legacy files without it remain supported.
- `m_lFQ2` is nonnegative metadata; projection derives angles from telemetry, not this length. The former shipped SY155W zero placeholder is superseded by the user-supplied `155wcalibration.toml` (2026-10-29), with `m_lFQ2 = 2.5294`. This supplied value does not establish a verified two-boom geometry mapping for elevation guidance.
- Swing offset and sensor calibration flags are parsed. Nonzero SY80U swing is rejected pending a verified receiver compensation formula; do not invent an additive correction.
- GO is antenna to slew center; OC is slew center to boom pivot. Historical assets/calibration is not the current schema authority.

Evidence: tests/test_qml_compat.py, tests/test_sy155w.py, tests/test_sy80u.py under tools/can_gateway; complete unittest discovery passes with cantools and platformdirs installed.

Confirmed requirement: when assembling CAN frames, negate the final body IMU pitch for 135RT (`sy135`) and SY155W only, after calibration/projection and before wire encoding. Keep roll/yaw, component IMUs, SY80U, and internal pose/elevation projection unchanged. Implemented in `gateway._prepare_frames`; wire tests cover positive/negative tilt and the legacy SY135 path. Older receiver chain oracles must undo this body-only wire sign before reconstructing the internal pose.

## standard_rt DBC migration

Confirmed requirement (2026-10-29): SY135/135RT and SY155W use the supplied
`resources/dbc/standard_rt/{can1,can3,can4}.standard_rt.dbc` byte-for-byte.
The adjacent README records supplier scope and missing sensor messages.
Observed: `STANDARD_RT_DBC_HASHES` binds the three assets; console and protocol
resolve the same directory. SY80U and legacy non-product codecs retain their assets.
The former generated SY155W catalog was superseded for active loading. Its
historical-only retention is superseded by the 2026-11-04 cleanup: the unused
`sy155w/`, `sy135c_rt_reference/` DBCs and their generator are removed, with
history retained in Git. Active catalogs are `standard_rt/`, `sy80u/`, and
`legacy/` (SY205/fallback; historical sy135c filenames). The shared
`dbc_engine.model_dbc_subdir` selects protocol and console directories;
packaging preserves these subdirectories. Imported DBC bytes/hashes are unchanged.

Main four IMUs put Pitch at bit0, Roll at bit16; boom2 reverses those positions.
Do not assume identical raw slot order. Physical/calibration projection is unchanged,
including the requested final body pitch negation. GNSS bitfields follow the supplied
DBC; its 64-byte virtual position buffer still emits eight DLC8 fragments (51 bytes).
CAN1→ch0, CAN3→ch3, CAN4→ch2. Travel 0x256 is DBC-encoded. Neither model emits
old Ruifen/A000..A900 or slew frames because standard_rt defines no slew message.
Rate/acceleration, cylinder and pressure measurements are not fabricated.
CAN1/CAN3 contain duplicate cylinder IDs; the catalog preserves both definitions,
while the existing console exposes one canonical row per ID and custom scheduling
rejects simultaneous duplicate-ID writers. They are not simulation-driven frames.

## SY135 calibration source

Confirmed update (2026-11-03): `config/calibration_sy135.toml` matches all fields
in `C:/code/ict-distribution/releases/20261103-r3-newui-fixed/ictapp/database/calibration.toml`.
Retain gateway-only machine=1 and zero-valued second-arm/swing fields. CF/FQ/QV
are now 4.6543/2.5294/1.1927 m; IMU errors and GO/OC offsets are also replaced.
The older numeric elevation comparison below is historical and is not a result
for these new parameters. Reload the gateway to read the updated file.

## Elevation guidance

Observed: `elevation_guidance.py` mirrors GuideSystem calibrated tooth-center FK for SY135/SY80U. `gateway_runtime.ElevationGuidanceState` stores a session datum and expires readings after one second. Managed HTTP calibration is allowed with an instance identity. See `docs/elevation-guidance.md`.

Correction: the earlier schema alias acceptance does not establish physical chain equivalence. SY155W simulation is boom→boom2→arm, while GuideSystem geometry is boom→arm→arm2; elevation rejects this model until a verified mapping and measured lengths exist. Legacy CAN encoding remains unchanged.

Historical comparison (2026-10-29; numeric result superseded by the 2026-11-03 calibration update): passing calibrated-FK matrix tests and the +1.25 m translation test does not establish parity with the simulator tooth. SY135 calibration lengths differ from the current visual/physics geometry; datum subtraction cannot remove angle-dependent error. A resource-FK comparison through the actual QmlCanMapper/elevation code yields a −5.791 mm relative-height discrepancy for boom +10° from neutral (level chassis, native bucket). This is not a live-game sample or a global error bound. See `docs/elevation-guidance.md` for the comparison and attachment/polling limitations.

## PC001 handshake stream parsing

Observed correction: a TCP `recv()` is not a complete message. The former
single-read handshake rejected valid `PC001` responses split across reads.
`TcpPc001Sink._handshake` now accumulates valid prefixes with the existing
whitespace compatibility, a 32-byte cap, and one 10-second monotonic deadline
covering greeting and response. Invalid prefixes, EOF and timeout remain failures;
partial input must never set the handshake-connected state or restart the deadline.
Evidence: `TcpPc001HandshakeTest` and the loopback fragmented-read/frame-delivery
regression in `tools/can_gateway/tests/test_pc001_sink.py`. These establish stream
handling and unchanged frame bytes, not physical CAN/receiver acceptance.

Idle disconnect correction: accepted handshake whitespace can arrive in a later
TCP read. `_probe_alive` consumes at most 32 bytes per idle poll, permits only
whitespace after the token and disconnects on EOF or unexpected non-whitespace
input (PC001 has no subsequent client commands). Repeated `MSG_PEEK` on an unread
CR/LF hid EOF indefinitely and prevented replacement clients from connecting.
Real loopback regressions split the whitespace-wrapped handshake into single-byte
reads, half-close the idle peer, then require offline state and successful frame
delivery to a replacement peer; unexpected post-handshake data is also covered.

## Recording segment file ownership

Observed correction: wall-clock names have one-second resolution, so stopping and
restarting recording in the same second can request an existing file. The former
CSV write mode truncated that completed segment. `CanapeCsvWriter` now exclusively
creates the requested path, retrying with `_1`, `_2`, etc. on collisions; callers
report `writer.path`, including the STOP acknowledgment and smoke output. File
creation, not an existence check or process-local counter, arbitrates concurrent
writers and names retained from previous runs or a clock rollback. CSV columns and
per-segment sequence numbering are unchanged. Evidence: `test_csv_recording.py`
covers retained bytes, simultaneous creators, and real loopback gateway START /
STOP under a fixed filename timestamp with an existing prior-process segment.

## Producer lifetime isolation

Historical limitation, superseded for negotiated producer sessions (2026-11-11): retaining Gateway
while restarting a same-model game leaves the mappers' process-relative tick
history and scheduler deadlines from the old game. New lower ticks are rejected
although receive activity reports connected. Raw CTN/CTNC still have this limitation;
legacy clients must restart Gateway with the game. Never infer producer identity
from decreasing ticks or silence alone.

Observed implementation: [producer session v1](../../docs/can-producer-session.md)
adds a negotiated CTS1 envelope around unchanged legacy payloads. The Gateway
advertises capability with heartbeat flag 0x08; a challenge/confirmation binds one
random token to one UDP endpoint. After registration, raw mutations remain disabled
even after release. The 2.5-second lease permits replacement; expiry alone does
not revoke an owner that resumes before replacement. Pause/loading keepalives retain
ownership, and replaced tokens never affect the new owner.

Before READY, turnover retires output queues and the entire TCP peer/send thread,
timed/custom schedules, ICT result cache, recording segment, both mapper histories,
frame deadlines and elevation datum/instance. Scoped replies go to the registered
source peer. A failed old-owner completion notification is logged but cannot
retain a closed CSV writer or interrupt reset; a process fault-injection regression
covers this boundary. Scoped telemetry ordering is checked before model changes; accepted
freshness requires successful projection/encoding even without an output sink.
Legacy freshness retains its receive-activity meaning. See the protocol document
and focused protocol/process/Godot tests for byte and lifecycle evidence; no
physical CAN or exported-package acceptance is implied.
