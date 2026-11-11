# CAN producer session protocol v1

The Godot telemetry autoload has one random producer identity per game process.
Map reloads and pause keep that identity. A surviving Gateway can admit a new
game process without reusing old ticks, velocity, output queues or elevation
datum. This protocol correlates local process lifetimes; it is not remote
authentication and does not change CAN/DBC semantics.

## Compatibility and ownership

Existing CTN1 v1/v2/v3 telemetry and CTNC/CTNK/CTNR/CTND v1 packets retain their
exact inner layouts. CTNK flag `0x08` advertises session support. Old clients can
use raw traffic until a producer registers. After registration, raw telemetry
and controls cannot mutate the Gateway, including after producer release.

New clients wait for capability discovery. A heartbeat from an old Gateway
selects legacy transport and reports a diagnostic: process restart isolation is
unavailable and the Gateway must restart with the game. A client never dual-sends
raw and wrapped traffic. Once capability has been observed, later old heartbeats
cannot downgrade that client. Launcher ownership remains unchanged: an externally
managed game releases its producer session but does not shut down Gateway.

## Registration

Registration datagrams are UTF-8 JSON, at most 1024 bytes, containing exactly
`type="gateway_producer"`, `version=1`, `action`, `producer`, `nonce`, and the
action-specific field below. Identities, nonces, challenges and tokens are
lowercase 32-character hexadecimal strings representing 16 random bytes.

| Direction | Action | Additional field |
|---|---|---|
| Client to Gateway | `hello` | None |
| Gateway to client | `challenge` | `challenge` |
| Client to Gateway | `confirm` | `challenge` |
| Gateway to client | `ready` | `token` |
| Gateway to client | `busy` | None |

Replies echo producer/nonce and go to the requesting UDP endpoint. Challenges
expire after 3 seconds; the pending cache holds at most 16. A confirmation must
match endpoint, identity, nonce and challenge. The Gateway grants a token only
after completing the reset transaction. Admission clears other pending
challenges. Duplicate registration cannot reset an existing owner.

A live owner blocks replacement for 2.5 seconds since its last identity-bearing
traffic. Keepalives every 0.5 seconds continue while paused/loading. Lease expiry
permits registration; it does not itself reset the current owner. Explicit
release permits immediate replacement. A new negotiation uses a fresh nonce,
so stale READY packets cannot restore a prior Gateway token.

## Session envelope

All multibyte integers are little endian. Header size is 24 bytes:

```text
<4s B B H 16s>
magic="CTS1", version=1, kind, reserved=0, token
```

`kind=1` carries one unchanged, nonempty inner packet. `kind=2` is keepalive and
`kind=3` is release; both have no payload. The token must be nonzero. Both token
and source endpoint must match the active owner before any inner mutation.
Heartbeats, ICT results and recording-completion replies are wrapped to the
registered endpoint. Raw capability heartbeats remain discovery only and cannot
refresh an established client's liveness. Clients ignore raw ICT/recording
replies after detecting session support.

The registered stream enforces increasing telemetry ticks before model switching,
so a delayed old-model sample cannot switch catalogs. Controls have an increasing
sequence; duplicate ICT_START can resend its matching cached result without
reapplying activation. Old tokens never acknowledge new requests. The original
UDP peer carries scoped shutdown/release; a new throwaway peer is not its owner.
When a direct-mode game exits before negotiation finishes, it terminates only
the exact child PID tree it started. Managed or unknown port owners are unaffected.

## Reset transaction and status

Before publishing a new token, Gateway stops timed/custom schedules, resets
managed overrides, purges/closes native pending output, retires the complete
PC001 connection/send thread, and starts a fresh listener where applicable.
It clears ICT state/result cache, recreates projection/elevation mappers using
the selected calibration, resets simulation deadlines, and creates a new
elevation instance without the previous datum. The old recording is detached,
closed and reported to its old owner; a failed completion notification is logged
without aborting reset or retaining a closed writer. A new producer must start a
new segment explicitly.

The first new pose has zero derived velocity. Registered `godot_connected`
freshness advances only after successful projection/encoding, independently of
whether a physical sink exists. Legacy status preserves its former syntactically
valid receive-activity meaning; neither status proves physical CAN delivery.
Malformed/out-of-order samples and stale identity/control traffic never cause an
automatic baseline reset. Failed reset cannot publish READY.

## Verification

Protocol tests cover fixed wire bytes, malformed packets, challenge/lease
boundaries, endpoint binding, duplicate registration, callback failure and old
token isolation. Process tests use real isolated loopback Gateway/PC001/CSV
traffic: old high ticks to new low ticks, new velocity/datum/recording boundaries,
pause keepalive, release, stale controls/old-model packets, and Gateway restart.
Godot headless tests use the actual bridge with a fake loopback Gateway to check
registration, wrappers, paused/loading keepalive, ICT and restart state.
Actual Godot/Python process interop also verifies paused ownership, Gateway
restart with the same producer and a new token, resumed projection, managed
release and direct process-exit shutdown. A process fault-injection regression
checks recovery after an old recording-completion reply fails.
These do not establish hardware or exported-package acceptance.

Test entry points: `tools/can_gateway/tests/test_producer_session.py`,
`test_producer_process.py`, and
`godot/client/tests/producer_session_bridge_test.gd`.
