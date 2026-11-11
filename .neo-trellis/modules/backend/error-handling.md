# Backend Error Handling

## Typed domain errors

Use typed `ValueError` subclasses for input and protocol failures and include a stable machine-readable code. Examples are `ProtocolError`, `TerrainCommandError`, `TerrainHistoryError`, `RuntimeCommandError`, `PortCleanupError`, and `VisualAssetError`.

The transport catches these errors at the boundary and serializes an `error` message with the code, message, request ID when available, and recoverability. Do not leak Python tracebacks or filesystem paths to clients.

## Validation location

Validate untrusted JSON once in `protocol.py` before constructing dataclasses. Validate terrain specs before staging previews. Validate GLB bytes, schema, bounds, allowlisted filenames, and SHA-256 digests in `visual_assets.py` before serving or exposing assets.

Observed boundary correction: validate that the message discriminator is a string
before hash-set membership; JSON arrays/objects are unhashable. JSON Schema's
`number` also does not guarantee Python float representability: `client_sent_ms`
uses checked finite conversion for input snapshots, feedback and ping. Invalid
types and oversized integer timestamps must raise `ProtocolError`, not escape as
`TypeError`/`OverflowError`. Focused protocol/WebSocket regressions verify a
recoverable error followed by a successful ping on the same session; ordinary
timestamps and full unsigned-64-bit input sequences remain accepted.

RRD metadata correction: `simulation_epochs` is serialized JSON, not a trusted
`list[str]` despite a type cast. Decode failures (including excessive nesting),
non-array/empty values, non-string/empty items and duplicate identities must raise
`RrdProfileError` before rebuilding event IDs. `RecordingExchange` translates it
to `invalid_rrd` and HTTP returns 400 without replacing the live timeline. Real
RRD-file and HTTP regressions in `test_rrd_metadata.py` verify malformed shapes,
unchanged retained sample data and a later valid upload in the same exchange.

Recording exchange lifecycle correction: cancelling an asyncio waiter does not
stop its RRD worker. The HTTP operation wrapper retains result ownership until
delivery or discards an abandoned export/import token through the original
exchange. Recording handlers capture a concrete runtime before awaits so model
replacement cannot redirect cleanup or terrain synchronization to a new runtime.
Closing an exchange rejects admission immediately and defers temporary directory
deletion until active upload handles, validation and export readers finish; never
wait on the event loop for a response's finally block. Windows rejects deletion
of an open response file and previously interrupted the remaining runtime cleanup.
Session cancellation invalidates upload/validation generations before token
publication; generation markers exist only while upload/validation is active.
Import confirmation checks ownership before consuming a token, so a foreign
session's rejection leaves the owner's staged file and token usable.
`test_exchange_lifecycle.py` uses real RRD files, barrier-controlled cancellation,
Windows open handles and an HTTP stream spanning an actual model switch to verify
eventual cleanup, unchanged live recording on rejection and subsequent requests.

## Failure semantics

- Invalid input is rejected without mutating authority state.
- Stale epoch/revision or replay selections return a recoverable error and leave the selected state unchanged.
- Worker shutdown cancels pending work and fails pending command futures with a stable shutdown code.
- Physics failure in a future Godot client is a diagnostic/degraded mode; it must not stop or mutate the Python authority.

Reference tests: `backend/tests/backend/test_protocol.py`, `test_terrain_controller.py`, `test_runtime.py`, `test_production.py`, and `test_visual_assets.py`.

