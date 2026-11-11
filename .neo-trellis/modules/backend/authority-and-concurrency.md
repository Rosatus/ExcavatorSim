# Authority and Concurrency

## Fixed-rate runtime

`RuntimeController` runs simulation work on a dedicated fixed-rate thread and publishes a latest-value snapshot through `LatestStateSlot`. Network and render cadence must not become the simulation clock. Commands enter the bounded queue through `submit_command`; duplicate command IDs use the session cache for idempotency.

## Terrain ownership

`TerrainController` is the only owner of active terrain history. Live edits are newest-wins inputs; expensive terrain work runs on its edit thread and bounded executor. `TerrainTimeline` and `TerrainEditEvent` preserve deterministic replay. Stable substrate and loose depth are authoritative layers; the derived surface is what protocol snapshots expose.

Retained snapshot correction (2026-11-11): a revision below the newest revision
is not necessarily reconstructible after pruning. `TerrainTimeline` rejects a
revision without a retained checkpoint using `TerrainRevisionUnavailableError`;
`TerrainController.snapshot_for()` translates that specific availability failure
to `terrain_snapshot_unavailable` (HTTP 404), leaving corruption errors distinct.
An unchecked checkpoint `next()` previously leaked `StopIteration`, which cannot
be copied into an asyncio Future and left the HTTP thread bridge waiting forever.
`test_terrain_snapshot_retention.py` exercises real recording retention and edit
worker pruning, bounded HTTP 404 responses, then exact retained snapshot bytes and
digests. Existing deterministic terrain reconstruction checks remain applicable.

## Lifecycle

Every worker and executor must have an explicit `close()` path. `RuntimeController.stop()` stops the simulation thread, replay worker, exchange, terrain controller, and pending command futures. Do not add daemon threads that silently outlive the authority.

Replay request cancellation correction (2026-11-11): `asyncio.wrap_future` can
cancel the public replay Future before application. `ReplayWorker` atomically
claims each queued command/import or latest seek before mutation. Cancellation
before claim skips the work; after claim the worker owns completion even if its
async caller stops waiting. Admission, claim and shutdown detach use the same
lock, so an import racing stop cannot be stranded behind a stopped worker.
Shutdown fails unclaimed work with `server_shutting_down`, while already-running
work completes; Future callbacks run outside the admission lock. Superseding a
seek and failing pending work also claim before completion instead of racing a
separate `done()` check against cancellation. Evidence: focused
`test_replay_lifecycle.py` covers real worker threads, cancellation through
asyncio, barrier-controlled admission/stop races and subsequent valid requests.

Runtime lifecycle commands follow the same Future ownership rule. Cancellation
of an asyncio command waiter before claim skips the queued reset/start/pause;
once the tick claims a command, its mutation and published result complete even
if the caller stops waiting. Claim shares the existing submission/shutdown lock,
while completion callbacks remain outside it. The session cache retains the same
terminal Future for duplicate command IDs. Shutdown rejection also claims before
completion to avoid a done-check/cancel race. `test_runtime_cancellation.py` covers
legacy and motion-only workers, unchanged epoch on cancelled reset, exactly-once
running reset, following commands, duplicate IDs and shutdown callback reentry.

## Cross-layer rule

Godot may consume snapshots, patches, and pose state and may maintain local colliders or visual particles. It must not write physics transforms, terrain heights, bucket volume, or replay cursors back to Python in the first release.

Reference files:

- `backend/src/babylon_sim/runtime.py`
- `backend/src/babylon_sim/terrain_controller.py`
- `backend/src/babylon_sim/terrain_excavation.py`
- `.neo-trellis/history/tasks/08-06-excavator-sim-bootstrap/docs/godot-integration.md`

## Reviewed model session identity

When more than one reviewed excavator is selectable, `RuntimeSessionManager`
is the lifecycle boundary. A model switch must construct a fresh
`RuntimeController` from one immutable descriptor and must not mutate the
active controller in place. The descriptor's `model_id`, `model_version`,
URDF, visual manifest, replay model, recording exchange, and RRD metadata are
one identity.

The WebSocket hello may request a model ID. The manager must reject an unknown
or unavailable ID, and must return `model_switch_busy` while an established
peer still owns the current session. Replay model construction must pass the
selected descriptor's explicit `model_version`; loading the same URDF without
that argument silently restores the SY205 compatibility identity.

Good: resolve every endpoint and replay worker through the selected descriptor
and create new queues/epochs on a successful switch. Bad: relabel a fixed
SY205 visual manifest as another model, or hot-reload a URDF underneath an
existing peer.

Observed failure handling: construct the replacement before stopping the current
runtime. A URDF/calibration construction failure returns `model_contract_mismatch`
without changing the active identity, epoch or running state, and does not reserve
the rejected session. Stopping first leaves the advertised current model unusable
after a recoverable selection error. Evidence:
`test_failed_model_construction_preserves_running_session` covers gateway-only,
motion-only and legacy, including reconnect/command execution on the unchanged
runtime and a later successful switch that closes it.
