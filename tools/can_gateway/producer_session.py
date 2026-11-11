"""Versioned producer identity around unchanged telemetry/control packet bytes.

The owner loop supplies the reset transaction. This module never resets output
state itself and never publishes a replacement token before that transaction
succeeds. Tokens correlate local process lifetimes, not remote authentication.
"""

from __future__ import annotations

import json
import math
import re
import secrets
import struct
from collections.abc import Callable
from dataclasses import dataclass

CAPABILITY_FLAG = 0x08
KIND_DATA = 1
KIND_KEEPALIVE = 2
KIND_RELEASE = 3
VERSION = 1
LEASE_SECONDS = 2.5
CHALLENGE_SECONDS = 3.0
MAX_PENDING_CHALLENGES = 16
MAX_REGISTRATION_BYTES = 1024
_HEADER = struct.Struct("<4sBBH16s")
_MAGIC = b"CTS1"
_ID = re.compile(r"[0-9a-f]{32}\Z")
_BASE_FIELDS = frozenset(("type", "version", "action", "producer", "nonce"))
_EXTRA_FIELDS = {
    "hello": frozenset(),
    "challenge": frozenset(("challenge",)),
    "confirm": frozenset(("challenge",)),
    "ready": frozenset(("token",)),
    "busy": frozenset(),
}
Address = tuple[str, int]
Registration = dict[str, object]


def _valid_token(token: object) -> bool:
    return isinstance(token, bytes) and len(token) == 16 and any(token)


def encode_envelope(token: bytes, payload: bytes = b"", kind: int = KIND_DATA) -> bytes:
    if not _valid_token(token):
        raise ValueError("producer token must contain 16 bytes and not be all zero")
    if type(kind) is not int or kind not in (KIND_DATA, KIND_KEEPALIVE, KIND_RELEASE):
        raise ValueError("unknown producer envelope kind")
    if not isinstance(payload, bytes) or (kind == KIND_DATA) != bool(payload):
        raise ValueError("only data envelopes contain a nonempty payload")
    return _HEADER.pack(_MAGIC, VERSION, kind, 0, token) + payload


def decode_envelope(data: bytes) -> tuple[int, bytes, bytes] | None:
    if len(data) < _HEADER.size:
        return None
    magic, version, kind, reserved, token = _HEADER.unpack_from(data)
    payload = data[_HEADER.size :]
    if (
        magic != _MAGIC
        or version != VERSION
        or reserved != 0
        or kind not in (KIND_DATA, KIND_KEEPALIVE, KIND_RELEASE)
        or not _valid_token(token)
        or (kind == KIND_DATA) != bool(payload)
    ):
        return None
    return kind, token, payload


def _validated_registration(value: object) -> Registration | None:
    if not isinstance(value, dict):
        return None
    action = value.get("action")
    if not isinstance(action, str) or action not in _EXTRA_FIELDS:
        return None
    if (
        value.keys() != _BASE_FIELDS | _EXTRA_FIELDS[action]
        or value.get("type") != "gateway_producer"
        or type(value.get("version")) is not int
        or value["version"] != VERSION
    ):
        return None
    for name in ("producer", "nonce", *_EXTRA_FIELDS[action]):
        field = value.get(name)
        if not isinstance(field, str) or _ID.fullmatch(field) is None:
            return None
    if action == "ready" and value["token"] == "0" * 32:
        return None
    return dict(value)


def _unique_object(pairs: list[tuple[str, object]]) -> Registration:
    value: Registration = {}
    for key, item in pairs:
        if key in value:
            raise ValueError("duplicate registration field")
        value[key] = item
    return value


def parse_registration(data: bytes) -> Registration | None:
    if len(data) > MAX_REGISTRATION_BYTES:
        return None
    try:
        value = json.loads(data.decode("utf-8"), object_pairs_hook=_unique_object)
    except (UnicodeDecodeError, ValueError, RecursionError):
        return None
    return _validated_registration(value)


def encode_registration(message: Registration) -> bytes:
    value = _validated_registration(message)
    if value is None:
        raise ValueError("invalid producer registration")
    data = json.dumps(value, separators=(",", ":"), ensure_ascii=True).encode("utf-8")
    if len(data) > MAX_REGISTRATION_BYTES:
        raise ValueError("producer registration exceeds byte limit")
    return data


@dataclass(frozen=True)
class _PendingChallenge:
    challenge: str
    deadline: float


class ProducerSessions:
    """One owner with a bounded challenge cache and a replacement-only lease."""

    def __init__(self) -> None:
        self.token: bytes | None = None
        self.address: Address | None = None
        self.legacy_allowed = True
        self._producer: str | None = None
        self._last_seen = float("-inf")
        self._confirmation: tuple[str, str] | None = None
        self._pending: dict[tuple[Address, str, str], _PendingChallenge] = {}

    @staticmethod
    def _reply(message: Registration, action: str, **extra: str) -> Registration:
        return {
            "type": "gateway_producer",
            "version": VERSION,
            "action": action,
            "producer": message["producer"],
            "nonce": message["nonce"],
            **extra,
        }

    def register(
        self,
        message: Registration,
        address: Address,
        now_s: float,
        activate: Callable[[], None],
    ) -> Registration | None:
        validated = _validated_registration(message)
        if validated is None or validated["action"] not in ("hello", "confirm"):
            return None
        if not math.isfinite(now_s):
            return None
        producer, nonce = str(validated["producer"]), str(validated["nonce"])
        self._pending = {
            key: pending for key, pending in self._pending.items() if now_s < pending.deadline
        }
        same_owner = self.token is not None and (self.address, self._producer) == (
            address,
            producer,
        )
        if same_owner:
            # Registration retries do not renew the lease. Identity-bearing
            # keepalives/data provide liveness; delayed hellos cannot do so.
            if validated["action"] == "hello" or self._confirmation == (
                nonce,
                validated["challenge"],
            ):
                assert self.token is not None
                return self._reply(validated, "ready", token=self.token.hex())
            return None
        if self.token is not None and now_s - self._last_seen < LEASE_SECONDS:
            return self._reply(validated, "busy")

        key = (address, producer, nonce)
        pending = self._pending.get(key)
        if validated["action"] == "hello":
            if pending is None:
                if len(self._pending) >= MAX_PENDING_CHALLENGES:
                    return self._reply(validated, "busy")
                pending = _PendingChallenge(secrets.token_hex(16), now_s + CHALLENGE_SECONDS)
                self._pending[key] = pending
            return self._reply(validated, "challenge", challenge=pending.challenge)
        if pending is None or validated["challenge"] != pending.challenge:
            return None

        token = secrets.token_bytes(16)
        while not any(token):
            token = secrets.token_bytes(16)
        # Do not catch/reset on failure: the owner loop must report its failed
        # transaction. Existing identity remains available for cleanup/retry.
        activate()
        self.token, self.address, self._producer = token, address, producer
        self._last_seen = now_s
        self._confirmation = (nonce, pending.challenge)
        self.legacy_allowed = False
        self._pending.clear()
        return self._reply(validated, "ready", token=token.hex())

    def receive(self, data: bytes, address: Address, now_s: float) -> tuple[int, bytes] | None:
        parsed = decode_envelope(data)
        if parsed is None or not math.isfinite(now_s):
            return None
        kind, token, payload = parsed
        if token != self.token or address != self.address:
            return None
        self._last_seen = now_s
        # Lease expiry permits replacement, but cannot invalidate a paused owner
        # that resumes before another registration. Release cleanup is owned by
        # the caller and may still need the current token to acknowledge output.
        return kind, payload

    def wrap(self, payload: bytes) -> bytes:
        if self.token is None:
            raise ValueError("no active producer")
        return encode_envelope(self.token, payload)

    def retire(self) -> None:
        self.token = None
        self.address = None
        self._producer = None
        self._last_seen = float("-inf")
        self._confirmation = None
        self._pending.clear()
