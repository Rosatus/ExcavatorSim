"""Producer identity, bounded negotiation and unchanged inner packet contracts."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

TOOLS_DIR = Path(__file__).resolve().parents[1]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from producer_session import (  # noqa: E402
    CHALLENGE_SECONDS,
    KIND_DATA,
    KIND_KEEPALIVE,
    KIND_RELEASE,
    LEASE_SECONDS,
    MAX_PENDING_CHALLENGES,
    ProducerSessions,
    decode_envelope,
    encode_envelope,
    encode_registration,
    parse_registration,
)

A = ("127.0.0.1", 30001)
B = ("127.0.0.1", 30002)
TOKEN = bytes.fromhex("0123456789abcdef" * 2)


def hello(producer: int = 1, nonce: int = 11) -> dict[str, object]:
    return {
        "type": "gateway_producer",
        "version": 1,
        "action": "hello",
        "producer": f"{producer:032x}",
        "nonce": f"{nonce:032x}",
    }


def confirmation(challenge: dict[str, object]) -> dict[str, object]:
    return {**challenge, "action": "confirm"}


class ProducerCodecTest(unittest.TestCase):
    def test_envelope_has_fixed_golden_header_and_preserves_inner_bytes(self) -> None:
        inner = bytes.fromhex("434e54430101000002000000")
        golden = b"CTS1\x01\x01\x00\x00" + TOKEN + inner
        self.assertEqual(encode_envelope(TOKEN, inner), golden)
        self.assertEqual(decode_envelope(golden), (KIND_DATA, TOKEN, inner))
        for kind in (KIND_KEEPALIVE, KIND_RELEASE):
            packet = encode_envelope(TOKEN, kind=kind)
            self.assertEqual(len(packet), 24)
            self.assertEqual(decode_envelope(packet), (kind, TOKEN, b""))

    def test_malformed_envelope_is_not_accepted(self) -> None:
        good = encode_envelope(TOKEN, b"inner")
        bad = [
            good[:23],
            b"WRNG" + good[4:],
            good[:4] + b"\x02" + good[5:],
            good[:5] + b"\x04" + good[6:],
            good[:6] + b"\x01" + good[7:],
            good[:8] + bytes(16) + good[24:],
            good[:24],
            encode_envelope(TOKEN, kind=KIND_KEEPALIVE) + b"inner",
            encode_envelope(TOKEN, kind=KIND_RELEASE) + b"inner",
        ]
        for packet in bad:
            with self.subTest(packet=packet):
                self.assertIsNone(decode_envelope(packet))
        for token, payload, kind in (
            (bytes(16), b"x", KIND_DATA),
            (bytes(15), b"x", KIND_DATA),
            (TOKEN, b"", KIND_DATA),
            (TOKEN, b"x", KIND_KEEPALIVE),
            (TOKEN, b"", 4),
            (TOKEN, b"x", True),
        ):
            with self.subTest(kind=kind), self.assertRaises(ValueError):
                encode_envelope(token, payload, kind)

    def test_registration_roundtrips_each_action(self) -> None:
        for action, extra in (
            ("hello", {}),
            ("confirm", {"challenge": "2" * 32}),
            ("challenge", {"challenge": "2" * 32}),
            ("ready", {"token": TOKEN.hex()}),
            ("busy", {}),
        ):
            message = {**hello(), "action": action, **extra}
            with self.subTest(action=action):
                self.assertEqual(parse_registration(encode_registration(message)), message)

    def test_registration_rejects_invalid_shape_types_encoding_and_size(self) -> None:
        malformed = [
            [],
            None,
            {},
            {**hello(), "action": []},
            {**hello(), "action": "unknown"},
            {**hello(), "version": True},
            {**hello(), "version": 1.0},
            {**hello(), "producer": "F" * 32},
            {**hello(), "nonce": "abc"},
            {**hello(), "nonce": ["1" * 32]},
            {**hello(), "unknown": 1},
            {**hello(), "action": "confirm"},
            {**hello(), "action": "ready", "token": "0" * 32},
        ]
        for message in malformed:
            with self.subTest(message=message):
                self.assertIsNone(parse_registration(json.dumps(message).encode()))
        duplicate = encode_registration(hello()).replace(b'"version":1', b'"version":1,"version":1')
        for packet in (b"\xff", b"{", duplicate, b" " * 1025, b"[" * 1024):
            with self.subTest(packet=packet[:20]):
                self.assertIsNone(parse_registration(packet))
        with self.assertRaises(ValueError):
            encode_registration({**hello(), "action": "confirm"})


class ProducerSessionsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.sessions = ProducerSessions()
        self.activate = Mock()

    def register(self, message=None, address=A, now=0.0):
        return self.sessions.register(message or hello(), address, now, self.activate)

    def establish(self, message=None, address=A, now=0.0):
        challenge = self.register(message, address, now)
        self.assertEqual(challenge["action"], "challenge")
        ready = self.register(confirmation(challenge), address, now)
        self.assertEqual(ready["action"], "ready")
        return bytes.fromhex(ready["token"]), challenge

    def test_only_proven_confirmation_installs_after_reset(self) -> None:
        self.assertTrue(self.sessions.legacy_allowed)
        challenge = self.register()
        self.assertIsNone(self.sessions.token)
        self.assertTrue(self.sessions.legacy_allowed)
        self.activate.assert_not_called()

        def reset():
            self.assertIsNone(self.sessions.token)
            self.assertIsNone(self.sessions.address)
            self.assertTrue(self.sessions.legacy_allowed)

        self.activate.side_effect = reset
        ready = self.register(confirmation(challenge))
        self.assertEqual(ready["action"], "ready")
        self.assertEqual(self.sessions.token.hex(), ready["token"])
        self.assertEqual(self.sessions.address, A)
        self.assertFalse(self.sessions.legacy_allowed)
        self.activate.assert_called_once_with()

    def test_duplicate_hello_and_confirmation_do_not_reset(self) -> None:
        challenge = self.register(now=0)
        self.assertEqual(self.register(now=1), challenge)
        ready = self.register(confirmation(challenge), now=1)
        self.assertEqual(self.register(confirmation(challenge), now=1.1), ready)
        self.assertEqual(self.register(now=1.2), ready)
        renegotiation = self.register(hello(nonce=12), now=1.3)
        self.assertEqual(renegotiation["token"], ready["token"])
        self.assertEqual(renegotiation["nonce"], hello(nonce=12)["nonce"])
        self.activate.assert_called_once_with()

    def test_registration_replies_cannot_extend_live_lease(self) -> None:
        self.establish()
        self.register(now=LEASE_SECONDS - 0.01)
        challenge = self.register(hello(2), B, LEASE_SECONDS)
        self.assertEqual(challenge["action"], "challenge")

    def test_live_lease_rejects_another_producer_on_same_or_other_endpoint(self) -> None:
        self.establish()
        for address in (A, B):
            self.assertEqual(self.register(hello(2), address, 1)["action"], "busy")
        self.assertEqual(self.register(hello(1), B, 1)["action"], "busy")
        self.activate.assert_called_once_with()

    def test_confirmation_requires_matching_source_identity_nonce_and_challenge(self) -> None:
        challenge = self.register()
        confirm = confirmation(challenge)
        for message, address in (
            (confirm, B),
            ({**confirm, "producer": "2" * 32}, A),
            ({**confirm, "nonce": "2" * 32}, A),
            ({**confirm, "challenge": "f" * 32}, A),
        ):
            self.assertIsNone(self.register(message, address))
        self.activate.assert_not_called()

    def test_challenge_expiry_and_retry_do_not_extend_old_challenge(self) -> None:
        challenge = self.register()
        self.assertEqual(self.register(now=CHALLENGE_SECONDS - 0.01), challenge)
        self.assertIsNone(self.register(confirmation(challenge), now=CHALLENGE_SECONDS))
        next_challenge = self.register(now=CHALLENGE_SECONDS)
        self.assertNotEqual(next_challenge["challenge"], challenge["challenge"])
        self.assertIsNone(self.register(confirmation(challenge), now=CHALLENGE_SECONDS))

    def test_keepalive_while_paused_blocks_takeover_and_late_confirmation(self) -> None:
        token, _ = self.establish()
        next_challenge = self.register(hello(2), B, LEASE_SECONDS)
        self.assertEqual(next_challenge["action"], "challenge")
        self.assertEqual(
            self.sessions.receive(encode_envelope(token, kind=KIND_KEEPALIVE), A, 2.6),
            (KIND_KEEPALIVE, b""),
        )
        self.assertEqual(self.register(confirmation(next_challenge), B, 2.7)["action"], "busy")
        self.assertEqual(self.sessions.token, token)

    def test_replacement_retires_old_tokens_and_all_pending_challenges(self) -> None:
        old_token, old_challenge = self.establish()
        contender = self.register(hello(3), ("127.0.0.1", 30003), 3)
        new_token, _ = self.establish(hello(2), B, 3)
        self.assertNotEqual(old_token, new_token)
        self.assertIsNone(self.sessions.receive(encode_envelope(old_token, b"old"), A, 4))
        self.assertIsNone(self.register(confirmation(old_challenge), A, 6))
        self.assertIsNone(self.register(confirmation(contender), ("127.0.0.1", 30003), 6))
        self.assertEqual(
            self.sessions.receive(encode_envelope(new_token, b"new"), B, 6), (1, b"new")
        )
        self.assertEqual(self.activate.call_count, 2)

    def test_wrong_token_endpoint_and_malformed_packets_do_not_renew_lease(self) -> None:
        token, _ = self.establish()
        for packet, address in (
            (encode_envelope(TOKEN, b"wrong"), A),
            (encode_envelope(token, b"wrong"), B),
            (b"legacy raw packet", A),
            (encode_envelope(token, kind=KIND_RELEASE) + b"extra", A),
        ):
            self.assertIsNone(self.sessions.receive(packet, address, 2.4))
        self.assertEqual(self.register(hello(2), B, 2.5)["action"], "challenge")

    def test_lease_expiry_alone_does_not_retire_resuming_owner(self) -> None:
        token, _ = self.establish()
        self.assertEqual(
            self.sessions.receive(encode_envelope(token, b"resume"), A, 100), (1, b"resume")
        )
        self.assertEqual(self.register(hello(2), B, 100.1)["action"], "busy")
        self.assertEqual(self.sessions.token, token)
        self.activate.assert_called_once_with()

    def test_release_is_validated_before_owner_cleanup_and_never_reenables_legacy(self) -> None:
        token, _ = self.establish()
        self.assertEqual(
            self.sessions.receive(encode_envelope(token, kind=KIND_RELEASE), A, 1),
            (KIND_RELEASE, b""),
        )
        self.assertEqual(
            decode_envelope(self.sessions.wrap(b"last-reply")), (1, token, b"last-reply")
        )
        self.sessions.retire()
        self.assertIsNone(self.sessions.token)
        self.assertIsNone(self.sessions.address)
        self.assertFalse(self.sessions.legacy_allowed)
        self.assertIsNone(self.sessions.receive(encode_envelope(token, b"late"), A, 1.1))
        with self.assertRaises(ValueError):
            self.sessions.wrap(b"no owner")
        self.establish(hello(2), B, 1.2)

    def test_reset_failure_never_publishes_token_or_ready(self) -> None:
        old_token, _ = self.establish()
        challenge = self.register(hello(2), B, 3)
        self.activate.side_effect = RuntimeError("reset failed")
        with self.assertRaisesRegex(RuntimeError, "reset failed"):
            self.register(confirmation(challenge), B, 3)
        self.assertEqual(self.sessions.token, old_token)
        self.assertEqual(self.sessions.address, A)
        self.assertFalse(self.sessions.legacy_allowed)
        self.activate.side_effect = None
        self.assertEqual(self.register(confirmation(challenge), B, 3.1)["action"], "ready")

    def test_pending_challenges_are_bounded_and_reclaimed(self) -> None:
        for producer in range(MAX_PENDING_CHALLENGES):
            self.assertEqual(self.register(hello(producer), now=0)["action"], "challenge")
        self.assertEqual(self.register(hello(100), now=0)["action"], "busy")
        self.assertEqual(self.register(hello(100), now=CHALLENGE_SECONDS)["action"], "challenge")

    def test_server_restart_issues_fresh_token_for_same_game(self) -> None:
        old_token, _ = self.establish()
        self.sessions = ProducerSessions()
        fresh_token, _ = self.establish()
        self.assertNotEqual(old_token, fresh_token)
        self.assertIsNone(self.sessions.receive(encode_envelope(old_token, b"late"), A, 1))

    def test_server_only_messages_and_nonfinite_clock_do_not_mutate_owner(self) -> None:
        challenge = self.register()
        self.assertIsNone(self.register(challenge))
        self.assertIsNone(self.register({**hello(), "action": "busy"}))
        self.assertIsNone(self.register(confirmation(challenge), now=float("nan")))
        self.assertIsNone(self.sessions.token)
        token, _ = self.establish()
        self.assertIsNone(self.sessions.receive(encode_envelope(token, b"x"), A, float("inf")))


if __name__ == "__main__":
    unittest.main()
