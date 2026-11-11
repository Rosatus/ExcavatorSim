# Continuous project review

User objective (2026-11-11): keep reviewing and optimizing the whole ExcavatorSim
repository, committing each completed improvement. The user subsequently cleared
the continuous goal and requested completion of the current round followed by
wrap-up. This round is closed; these bounded passes do not establish whole-project
completion. External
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
| `1115ccf` | Registered producer turnover resets Gateway state without admitting old traffic | 19 protocol and 4 process tests; focused Godot/legacy tests; real managed/direct interop and early-exit probe |
| `e2e3dd1` | Wheeled reverse cannot complete after braking outside its 6 cm arrival window | Six deterministic production-driver cases, including valid reverse and unchanged forward/tracked behavior |
| `8c8f2da` | Transfer support compares each point against its own baseline and captures precise tracking offsets | New corridor baseline and existing surface-job contract tests; independent initial and follow-up review |
| `29670e7` | FPS/quality saves retain the requested window mode and failed-save pending pair | Expanded video-settings regression and independent review |
| `c5b75ae` | Malformed RRD epoch metadata returns invalid_rrd instead of escaping as a server error | Nine actual-file invalid cases, four existing RRD checks and HTTP recovery/non-replacement |
| `ca4cb98` | Replay cancellation and shutdown arbitrate ownership before mutation or completion | Eleven focused threaded/barrier regressions plus four existing replay checks; independent review |
| `aca8fb1` | Cancelled queued lifecycle commands cannot mutate state or terminate the simulation thread | Five new legacy/motion-only cases plus nine existing runtime checks; independent review |
| `568c3b9` | Recovered held primary/travel fields require individual neutral before motion or takeover | 64-case recovery regression and existing router test, both exit 0; independent root review |
| `eec0c62` | Cancelled/closing recording operations retain cleanup ownership and foreign commits preserve owner tokens | 18 focused tests including real HTTP model replacement; independent root review |
| Terrain retention batch (this commit) | Pruned terrain revisions return unavailable instead of hanging the asyncio HTTP bridge | 23 focused tests including real pruning/HTTP recovery and exact retained bytes; independent root review |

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
- Voxel transaction review covered reset/generation guards, asynchronous prepared
  revisions, material/deposit reservations, off-zone deposits and caller teardown.
  No new high-confidence P1/P2 defect was established in that bounded read;
  intentional sparse coverage, overflow discard and delayed collision remain
  documented behavior. Report: `voxel-transaction-review/voxel-transaction-review.md`.

## Producer restart isolation (implemented, 2026-11-11)

Process-level reproduction: same-model telemetry at tick 100000, then silence
beyond 2.5 seconds, then a new game's ticks 100/200. Both QML mappers retain old
history and the scheduler retains deadlines, so output does not resume. Recent
receive activity nevertheless makes `godot_connected` true. Evidence in
`output/review-20261111/can-stream-repro/result.json` and the adjacent stderr log;
the reproduction used CSV output, no hardware.

Historical cause: CTN v1-v3 and CTNC v1 have no producer identity. A simple timeout or decreasing-tick
reset cannot distinguish restart, pause and delayed packets. ICT reply caching
also reuses request sequences across game processes. A complete fix must define
an explicit compatible producer boundary, preserve strict within-session ordering,
and retire both mapper histories, scheduler, old output queues, ICT cache and
elevation datum together. The original proposal in
`output/review-20261111/telemetry-restart-design.md` is superseded by the implemented
[producer session protocol](../../docs/can-producer-session.md), which preserves
legacy inner packet layouts and adds capability negotiation and endpoint-bound
tokens. Legacy transport retains the old limitation and requires a joint restart.

The implemented reset retires recording/output queues, both mapper histories,
frame scheduler, ICT cache and elevation datum before READY. Scoped freshness
means successful projection/encoding; legacy receive-activity semantics remain.
Raw mutations stay disabled after first registration, even after release. Pause
keeps ownership; a replaced producer's delayed traffic cannot affect its successor.

Agent automated evidence: 19 protocol tests; real loopback process tests for low
tick restart, velocity/datum/recording isolation, PC001 reconnect, pause/release
and Gateway restart; focused Godot bridge test plus four legacy compatibility
tests. Actual Godot/Python process interop additionally passed managed and direct
exit, pause beyond lease, real Gateway restart and resumed projection. See
`producer-interop-handoff.md` under the evidence directory. Compatibility checks
passed 44 tests/130 subtests with one optional external-reader skip; the one legacy
freshness regression discovered in that run was fixed and its targeted check passed.

Independent review found and reproduced two additional boundaries before commit:
a failed recording-completion notification retained a closed writer, and exiting
before negotiation leaked the exact owned child. Both are fixed. A one-shot UDP
failure process regression and the expanded bridge test pass; a real early-exit
probe now confirms the captured child PID is gone. Existing subjective/hardware
acceptance remains pending; no release binary was built by this pass.

## Automatic-work review (2026-11-11)

Independent deterministic reproduction established that a wheeled reverse route
could enter its 6 cm arrival window, coast 25 cm and still complete 20 cm beyond
the target. Braking now retains the reverse position tolerance; once stopped
outside it, guidance reports `position_tolerance` without counting the waypoint
or trying an unsupported corrective manoeuvre. `waypoint_arrival_test.gd` passes
six cases including valid reverse, large overshoot, ordinary forward-wheel and
tracked acceptance/rejection. Exit 0, stderr empty; no subjective driving claim.

The same review reproduced an incorrect shared height baseline in transfer
corridor checks: unchanged cross slope was rejected, while a 20 cm high-side drop
was accepted. Baselines now belong to each quarter-metre world coordinate and
cover all advance/retreat legs. A second independent review caught a 2 cm lateral
drift crossing a grid boundary and requesting missing initial edge cells. Capture
now covers a bounded +/-6 cm centre band per axis (current maximum precise arrival
window), with no runtime baseline creation or relaxed support check. The new
baseline regression and existing surface-job contract pass on the final candidate,
including displaced/diagonal support, endpoint error, local damage and missing data.
Review evidence and focused reports are under `automatic-work-review/`,
`reverse-fix/`, `corridor-final-review/` and `corridor-tolerance-fix/`.

## Video preference review (2026-11-11)

Changing FPS after a refused/deferred fullscreen request overwrote the requested
mode with DisplayServer's observed windowed mode. The UI now retains a validated
requested window/FPS pair in memory, uses it when quality reapplies settings,
and retries the complete pending pair on every video save. The expanded
`video_settings_test.gd` passes refused-mode/FPS/reload, failed-save recovery,
quality retry and unrelated-config preservation. Independent static review found
no introduced high-confidence blocker. The only stderr is the existing Terrain3D
interpolation deprecation; no display-manager visual acceptance is claimed.

## Backend recording review (2026-11-11)

Actual malformed RRD files established that unchecked epoch metadata escaped as
TypeError/JSONDecodeError instead of the typed import error. The importer now
validates the serialized identity list before reconstructing IDs. Nine real-file
invalid cases, the four existing RRD checks and a real HTTP scenario pass: each
invalid upload returns 400/invalid_rrd, retained sample data stays unchanged, and
a subsequent valid upload succeeds. Ruff and focused strict mypy pass. Independent
review found no introduced high-confidence blocker. Initial HTTP test setup
incorrectly assumed no live append; its corrected prefix comparison passed without
rerunning unchanged file cases. Evidence: `rrd-metadata-after.log`,
`rrd-http-after.log`, `rrd-final-review.md`.

The same bounded review reproduced replay request-cancellation and shutdown
admission defects. Queued commands/imports and the latest seek now atomically
claim their Future before mutation; a cancelled waiter cannot kill the replay
thread. Admission/claim/shutdown detach share one lock, so stopped imports cannot
remain queued forever. Already-running work finishes, pending work receives
`server_shutting_down`, and completion callbacks run outside the lock. Eleven new
barrier-controlled/threaded regressions plus four existing replay checks passed;
the final cancellation-notification refinement reran only the 11 affected tests.
Ruff/format and focused strict mypy pass. Evidence: `replay-fix-handoff.md`,
`replay-fix-final.log`, `replay-fix-review.md`. These services belong to the optional
legacy backend profile, not the product-default gateway-only path.

Runtime lifecycle commands had the same cancellation defect: cancelling an
asyncio reset waiter before execution still changed the epoch, then completion
raised `InvalidStateError` and terminated the simulation thread. Commands now
claim their Future under the submission/shutdown lock before mutation. Cancelled
queued work is skipped; claimed work finishes and cached duplicate IDs retain
their original outcome. Completion callbacks remain outside the lock. Five new
cases and nine existing runtime checks passed, with Ruff and focused strict mypy.
Independent review found no high-confidence introduced defect. Evidence is in
`runtime-cancellation/`; the existing bounded shutdown join is unchanged.

## CAN individual-axis recovery (2026-11-11)

Stale, invalid or missing primary/tracked-travel input previously became zero
without losing source arming. Its later held recovery could reclaim control
after a keyboard operation. Each affected field now waits for valid neutral;
healthy axes remain independent. Ingest retains validity losses across one
drained batch, and lifecycle/source resets clear all individual gates. The new
64-case test and existing router regression passed with empty stderr, isolated
APPDATA and the pinned Godot build. Independent root review found no introduced
high-confidence defect. Evidence: `can-axis-fix-handoff.md` and
`can-axis-fix/root-review.md`; physical controller acceptance remains pending.

## Recording exchange lifecycle (2026-11-11)

Cancelled blocking RRD operations now discard abandoned results through their
original exchange. Closing defers storage cleanup until uploads, validators and
export readers finish; admission stops immediately. Import tokens check session
ownership before consumption. In-flight validation rejects session/recording
replacement, and transient generation markers retire with their last owner.
Concrete runtime capture keeps cleanup tied to the original model across awaits.
Eighteen focused tests passed, including actual HTTP handler cancellation,
Windows open files and model replacement during streaming. Ruff and focused
strict mypy passed; independent root review found no introduced blocker. Evidence:
`exchange-fix-handoff.md`, `exchange-fix-tests.log`, `exchange-patch-review.md`.
Ordinary simulation reset preserves recording epoch; the replacement regression
uses real imported recording installation. Eventual cleanup requires the blocking
worker to finish; no hard thread cancellation was introduced.

## Terrain retention and round closure (2026-11-11)

The final bounded terrain review reproduced a pruned checkpoint lookup leaking
`StopIteration`, which asyncio cannot transfer into the HTTP Future. The narrow
`TerrainRevisionUnavailableError` now becomes `terrain_snapshot_unavailable`
(404), while corruption diagnostics remain distinct. Twenty-three focused tests
passed, including real pruning, bounded HTTP failure and retained bytes/digests.
Ruff, formatting and focused strict mypy passed; independent root review found no
introduced blocker. Evidence: `terrain-async-review/fix-handoff.md` and
`terrain-async-review/root-review.md`.

All fixes opened in this round are finished and locally committed. No further
review is scheduled or delegated. The pre-existing Launcher r7 documentation
changes in map.md and external-can-tools.md remain outside these commits. No
push, native release, physical CAN or subjective visual acceptance was performed.

## Evidence location

Reports and focused before/after logs are under `output/review-20261111/`.
Known baseline lint/format differences outside changed lines were recorded in
the individual handoffs, not silently repaired or counted as passing. The Godot
AI MCP was not available in the tool inventory during this review; no successful
MCP connection is claimed.
