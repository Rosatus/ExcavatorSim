# Continuous project review

User objective (2026-11-11): keep reviewing and optimizing the whole ExcavatorSim
repository, committing each completed improvement. The objective remains active;
the bounded passes below do not establish whole-project completion. External
Launcher/Adapter repositories are outside this checkout's ownership.

## Completed and committed improvements

| Commit | Corrected behavior | Focused evidence |
|---|---|---|
| `7556d72f` | Failed model construction preserves the active backend runtime | Three runtime profiles; model registry/WebSocket tests, 9 passed |
| `bdc448fb` | PC001 handshake accepts TCP fragmentation under one bounded deadline | Handshake/sink tests, 19 passed; actual loopback frame bytes |
| `719e4c53` | Native menu stick direction is consumed once per event | `menu_navigation_test.gd`, failing before/passing after, real viewport events |
| `77baaafa` | Demo readiness gates samples without stopping Gateway supervision | `demo_gateway_supervision_test.gd`, loopback replies and expiry |
| `99fea3a3` | Malformed message types/oversized timestamps return typed protocol errors | Protocol/WebSocket tests, 30 passed; same-session subsequent ping |
| `1fbd0120` | CSV segment collisions cannot truncate completed recordings | 3 new regressions, including concurrent writers and actual gateway process; 59 existing passes, 1 optional external-reader skip |
| `fff1c44` | Full-release Gateway builds stay in staging until installation | 3 temporary-tree PowerShell orchestration tests: export failure, rollback, success |
| `6f7ee10` | Trailing handshake whitespace no longer hides idle PC001 disconnects | 21 sink tests passed, including idle EOF/reconnection and exact replacement-peer frame bytes |

Each entry also updates its owning module knowledge. Independent review of the
first six commits found no introduced high-confidence regression. The release
tests stub native build boundaries; no new binary/export or hardware acceptance
is claimed. Existing user changes to the Launcher distribution records remain
outside these commits.

## Reviewed scopes and limits

- Backend model lifecycle and selected WebSocket decoding/error paths; this is
  not a complete audit of all backend terrain/recording/replay code.
- CAN PC001 transport, recording segment ownership and producer timestamp
  lifetime. Real local sockets and isolated CSV-only processes were used.
- Godot menu input, demo supervision and map lifecycle. The map pass established
  no new high-confidence defect; existing map/earthwork subjective acceptance
  remains pending. No interactive driving or physical controller acceptance.
- Full release staging/rollback and related toolchain entry points. Source,
  fixture orchestration and prior focused evidence do not establish successful
  native packaging.
- DTM parser/model entry points received a bounded static read; no new defect
  was established. Geometry, automatic work, rendering/performance and the rest
  of the repository remain eligible for continued review.

## Open verified issue: surviving Gateway after game restart

Process-level reproduction: same-model telemetry at tick 100000, then silence
beyond 2.5 seconds, then a new game's ticks 100/200. Both QML mappers retain old
history and the scheduler retains deadlines, so output does not resume. Recent
receive activity nevertheless makes `godot_connected` true. Evidence in
`output/review-20261111/can-stream-repro/result.json` and the adjacent stderr log;
the reproduction used CSV output, no hardware.

CTN v1-v3 and CTNC v1 have no producer identity. A simple timeout or decreasing-tick
reset cannot distinguish restart, pause and delayed packets. ICT reply caching
also reuses request sequences across game processes. A complete fix must define
an explicit compatible producer boundary, preserve strict within-session ordering,
and retire both mapper histories, scheduler, old output queues, ICT cache and
elevation datum together. A proposed registration/epoch design and nine scenarios
are in `output/review-20261111/telemetry-restart-design.md`; that design is a
proposal, not an accepted wire contract. Restarting Gateway with the game is the
current complete reset, subject to existing Launcher ownership rules.

Next review should resolve this cross-layer lifecycle boundary without silently
reinterpreting existing wire versions, then continue the remaining project scopes.
Freshness diagnostics must distinguish received packets from accepted projection.

## Evidence location

Reports and focused before/after logs are under `output/review-20261111/`.
Known baseline lint/format differences outside changed lines were recorded in
the individual handoffs, not silently repaired or counted as passing. The Godot
AI MCP was not available in the tool inventory during this review; no successful
MCP connection is claimed.
