"""Real loopback producer turnover; no CAN hardware or packaged binaries required."""

from __future__ import annotations

import json
import os
import secrets
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from control_protocol import (  # noqa: E402
    CMD_ICT_START,
    CMD_RECORD_START,
    CMD_RECORD_STOP,
    CMD_SHUTDOWN,
    build_control,
    parse_ict_result,
    parse_session_done,
)
from gateway import make_synthetic_packet  # noqa: E402
from test_gateway_process import free_port, recv_exact, request_json  # noqa: E402


def envelope(token: bytes, payload: bytes = b"", kind: int = 1) -> bytes:
    # Independent wire construction verifies the documented layout end to end.
    return struct.pack("<4sBBH16s", b"CTS1", 1, kind, 0, token) + payload


def packet(tick: int, *, model: str = "sy135", height: float = 0) -> bytes:
    raw = bytearray(make_synthetic_packet(tick, qml_compatible=True))
    raw[4] = 2
    struct.pack_into("<H", raw, 6, 1 if model == "sy135" else 2)
    for index in range(5):
        struct.pack_into("<f", raw, 16 + index * 28 + 20, height)
    return bytes(raw)


def receive_cog_speed(peer: socket.socket) -> float:
    # Supplier can4.standard_rt: SOG is big-endian bits 39..24, scale 0.01.
    for _batch in range(20):
        count = struct.unpack("<H", recv_exact(peer, 2))[0]
        if not 1 <= count <= 100:
            raise AssertionError(f"invalid PC001 batch size {count}")
        raw = recv_exact(peer, count * 20)
        for offset in range(0, len(raw), 20):
            can_id = struct.unpack_from("<I", raw, offset)[0] & 0x1FFFFFFF
            if can_id == 0x09F80230:
                return int.from_bytes(raw[offset + 12 : offset + 14], "big") * 0.01
    raise AssertionError("no COG frame delivered")


class Producer:
    def __init__(self, port: int) -> None:
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.settimeout(0.1)
        self.address = ("127.0.0.1", port)
        self.producer = secrets.token_hex(16)
        self.nonce = secrets.token_hex(16)
        self.token = b""
        self.sequence = 0
        self.confirm: dict = {}

    def close(self) -> None:
        self.sock.close()

    def json_request(self, action: str, **fields) -> dict:
        message = dict(
            type="gateway_producer",
            version=1,
            action=action,
            producer=self.producer,
            nonce=self.nonce,
            **fields,
        )
        self.sock.sendto(json.dumps(message).encode(), self.address)
        return message

    def registration_reply(self, timeout: float = 1.0) -> dict:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                data, address = self.sock.recvfrom(4096)
            except TimeoutError:
                continue
            if address != self.address or not data.startswith(b"{"):
                continue
            reply = json.loads(data)
            if reply.get("producer") == self.producer and reply.get("nonce") == self.nonce:
                return reply
        raise AssertionError("Gateway registration reply timed out")

    def register(self, timeout: float = 4.0) -> bytes:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.json_request("hello")
            reply = self.registration_reply()
            if reply["action"] == "busy":
                time.sleep(0.1)
                continue
            if reply["action"] == "challenge":
                self.confirm = self.json_request("confirm", challenge=reply["challenge"])
                reply = self.registration_reply()
            if reply["action"] == "ready":
                self.token = bytes.fromhex(reply["token"])
                self.sequence = 0
                return self.token
        raise AssertionError("Gateway never admitted producer")

    def send(self, data: bytes) -> None:
        self.sock.sendto(envelope(self.token, data), self.address)

    def control(self, command: int) -> None:
        self.sequence += 1
        self.send(build_control(command, self.sequence))

    def keepalive(self) -> None:
        self.sock.sendto(envelope(self.token, kind=2), self.address)

    def release(self) -> None:
        self.sock.sendto(envelope(self.token, kind=3), self.address)

    def receive_inner(self, parser, timeout: float = 2.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                raw, address = self.sock.recvfrom(4096)
            except TimeoutError:
                continue
            if address != self.address or len(raw) < 24:
                continue
            magic, version, kind, reserved, token = struct.unpack_from("<4sBBH16s", raw)
            if (magic, version, kind, reserved, token) != (b"CTS1", 1, 1, 0, self.token):
                continue
            value = parser(raw[24:])
            if value is not None:
                return value
        raise AssertionError("matching scoped Gateway reply timed out")


class GatewayProcess:
    def __init__(self, sink: str = "csv", *, fail_completion_reply: bool = False) -> None:
        self.directory = tempfile.TemporaryDirectory(prefix="producer-process-")
        self.root = Path(self.directory.name)
        self.udp_port, self.ack_port = free_port(udp=True), free_port(udp=True)
        self.web_port, self.tcp_port = free_port(), free_port()
        self.session = secrets.token_hex(16)
        self.sink = sink
        self.fail_completion_reply = fail_completion_reply
        self.base = f"http://127.0.0.1:{self.web_port}"
        self.process: subprocess.Popen | None = None
        self.log = None

    def start(self) -> None:
        environment = dict(
            os.environ,
            EXCAVATOR_LAUNCHER_SESSION=self.session,
            LOCALAPPDATA=str(self.root / "local"),
            XDG_CONFIG_HOME=str(self.root / "config"),
            XDG_STATE_HOME=str(self.root / "state"),
        )
        self.log = (self.root / "gateway.log").open("a", encoding="utf-8")
        entrypoint = (
            [str(Path(__file__).resolve()), "--completion-reply-fault"]
            if self.fail_completion_reply else [str(TOOLS_DIR / "gateway.py")]
        )
        self.process = subprocess.Popen(
            [
                sys.executable,
                "-u",
                *entrypoint,
                "--mode",
                "godot-managed",
                "--sink",
                self.sink,
                "--host",
                "127.0.0.1",
                "--port",
                str(self.udp_port),
                "--ack-port",
                str(self.ack_port),
                "--web-port",
                str(self.web_port),
                "--tcp-host",
                "127.0.0.1",
                "--tcp-port",
                str(self.tcp_port),
                "--out",
                str(self.root / "recordings"),
            ],
            env=environment,
            cwd=TOOLS_DIR.parents[1],
            stdout=self.log,
            stderr=self.log,
        )
        self.wait_status(lambda _status: True, timeout=8)

    def status(self) -> dict:
        return request_json(self.base + "/api/v1/status")["status"]

    def wait_status(self, predicate, timeout: float = 2.0) -> dict:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                status = self.status()
                if predicate(status):
                    return status
            except OSError:
                pass
            if self.process is not None and self.process.poll() is not None:
                break
            time.sleep(0.02)
        raise AssertionError("Gateway state did not arrive:\n" + self.log_text())

    def log_text(self) -> str:
        return (self.root / "gateway.log").read_text(encoding="utf-8", errors="replace")[-5000:]

    def stop(self) -> None:
        if self.process is not None and self.process.poll() is None:
            request_json(self.base + "/api/v1/launcher/shutdown", "POST", {"session": self.session})
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.terminate()
                self.process.wait(timeout=3)
                raise AssertionError(
                    "Gateway failed to exit normally:\n" + self.log_text()
                ) from None
        if self.log is not None:
            self.log.close()
            self.log = None
        if self.process is not None and self.process.returncode != 0:
            raise AssertionError(f"Gateway exited {self.process.returncode}:\n{self.log_text()}")

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, exc_type, _value, _traceback):
        try:
            self.stop()
            if exc_type is not None:
                print(self.log_text())
        finally:
            self.directory.cleanup()


class ProducerProcessTest(unittest.TestCase):
    def test_failed_completion_notice_cannot_poison_producer_reset(self) -> None:
        with GatewayProcess(fail_completion_reply=True) as gateway:
            a, b = Producer(gateway.udp_port), Producer(gateway.udp_port)
            self.addCleanup(a.close)
            self.addCleanup(b.close)
            a.register()
            a.control(CMD_RECORD_START)
            a.send(packet(100000))
            gateway.wait_status(lambda s: s["recording"] and s["godot_connected"])
            old_path = next((gateway.root / "recordings").glob("*.csv"))
            a.release()
            gateway.wait_status(lambda s: not s["recording"] and not s["godot_connected"])
            saved = old_path.read_bytes()
            self.assertGreater(len(saved.decode("utf-8-sig").splitlines()), 1)
            b.register()
            b.send(packet(100))
            gateway.wait_status(lambda s: s["godot_connected"])
            b.control(CMD_RECORD_START)
            b.send(packet(200))
            gateway.wait_status(lambda s: s["recording"])
            b.control(CMD_RECORD_STOP)
            new_path = Path(b.receive_inner(parse_session_done))
            self.assertNotEqual(old_path, new_path)
            self.assertEqual(old_path.read_bytes(), saved)
            self.assertGreater(len(new_path.read_text(encoding="utf-8-sig").splitlines()), 1)
            self.assertIn("injected completion reply failure", gateway.log_text())
            self.assertNotIn("Traceback", gateway.log_text())

    def test_expired_producer_replacement_resets_output_datum_and_old_traffic(self) -> None:
        with GatewayProcess("tcp") as gateway:
            a, b = Producer(gateway.udp_port), Producer(gateway.udp_port)
            self.addCleanup(a.close)
            self.addCleanup(b.close)
            a.register()
            a.control(CMD_ICT_START)
            self.assertEqual(a.receive_inner(parse_ict_result)[:2], (1, 0))
            old_peer = socket.create_connection(("127.0.0.1", gateway.tcp_port), timeout=2)
            self.addCleanup(old_peer.close)
            self.assertEqual(recv_exact(old_peer, 3), b"who")
            old_peer.sendall(b"PC001")
            gateway.wait_status(lambda s: s["pc001_handshake"])
            a.control(CMD_RECORD_START)
            a.send(packet(100000))
            first = gateway.wait_status(lambda s: s["elevation_guidance"]["valid"])
            old_instance = first["elevation_guidance"]["instance_id"]
            request_json(
                gateway.base + "/api/v1/elevation/calibrate", "POST", {"instance_id": old_instance}
            )
            self.assertTrue(gateway.status()["elevation_guidance"]["calibrated"])
            b.json_request("hello")
            self.assertEqual(b.registration_reply()["action"], "busy")
            b.register()
            self.assertNotEqual(a.token, b.token)
            first_path = Path(a.receive_inner(parse_session_done))
            saved_first = first_path.read_bytes()
            self.assertGreater(len(saved_first.decode("utf-8-sig").splitlines()), 1)
            reset = gateway.status()
            self.assertFalse(reset["recording"])
            self.assertFalse(reset["ict_active"])
            self.assertFalse(reset["elevation_guidance"]["calibrated"])
            self.assertNotEqual(reset["elevation_guidance"]["instance_id"], old_instance)
            # Drain any already delivered old-session bytes, then require EOF.
            old_peer.settimeout(1)
            while old_peer.recv(4096):
                pass
            peer = socket.create_connection(("127.0.0.1", gateway.tcp_port), timeout=2)
            self.addCleanup(peer.close)
            self.assertEqual(recv_exact(peer, 3), b"who")
            peer.sendall(b"PC001")
            gateway.wait_status(lambda s: s["pc001_handshake"])
            peer.settimeout(0.15)
            with self.assertRaises(TimeoutError):
                peer.recv(1)
            peer.settimeout(2)
            b.control(CMD_ICT_START)
            self.assertEqual(b.receive_inner(parse_ict_result)[:2], (1, 0))
            b.control(CMD_RECORD_START)
            b.send(packet(100, height=1.25))
            second = gateway.wait_status(lambda s: s["elevation_guidance"]["valid"])
            new_instance = second["elevation_guidance"]["instance_id"]
            self.assertAlmostEqual(
                second["elevation_guidance"]["elevation_m"]
                - first["elevation_guidance"]["elevation_m"],
                1.25,
                places=5,
            )
            self.assertEqual(
                receive_cog_speed(peer), 0.0, "new producer has no old velocity baseline"
            )
            b.send(packet(200, height=1.5))
            gateway.wait_status(
                lambda s: (
                    s["elevation_guidance"]["valid"]
                    and abs(
                        s["elevation_guidance"]["elevation_m"]
                        - first["elevation_guidance"]["elevation_m"]
                        - 1.5
                    )
                    < 1e-5
                )
            )
            self.assertEqual(
                receive_cog_speed(peer), 2.5, "velocity derives only from B's two samples"
            )
            # Lower ticks from another model must be rejected before model reset.
            b.send(packet(150, model="sy80u"))
            a.send(packet(200000))
            a.control(CMD_RECORD_STOP)
            a.control(CMD_SHUTDOWN)
            a.sock.sendto(json.dumps(a.confirm).encode(), a.address)
            b.sock.sendto(build_control(CMD_RECORD_STOP, 1000), b.address)
            b.sock.sendto(packet(300000, model="sy80u"), b.address)
            b.send(packet(300, height=1.75))
            alive = gateway.wait_status(
                lambda s: (
                    s["elevation_guidance"]["valid"]
                    and abs(
                        s["elevation_guidance"]["elevation_m"]
                        - first["elevation_guidance"]["elevation_m"]
                        - 1.75
                    )
                    < 1e-5
                )
            )
            self.assertEqual(alive["elevation_guidance"]["instance_id"], new_instance)
            self.assertEqual(alive["elevation_guidance"]["model_id"], "sy135")
            self.assertTrue(alive["recording"])
            self.assertTrue(alive["ict_active"])
            b.control(CMD_RECORD_STOP)
            second_path = Path(b.receive_inner(parse_session_done))
            self.assertNotEqual(first_path, second_path)
            self.assertEqual(first_path.read_bytes(), saved_first)
            self.assertGreater(len(second_path.read_text("utf-8-sig").splitlines()), 1)

    def test_paused_keepalives_block_takeover_then_release_allows_new_producer(self) -> None:
        with GatewayProcess() as gateway:
            a, b = Producer(gateway.udp_port), Producer(gateway.udp_port)
            self.addCleanup(a.close)
            self.addCleanup(b.close)
            a.register()
            original = gateway.status()["elevation_guidance"]["instance_id"]
            deadline = time.monotonic() + 2.8
            while time.monotonic() < deadline:
                a.keepalive()
                b.json_request("hello")
                self.assertEqual(b.registration_reply()["action"], "busy")
                time.sleep(0.25)
            self.assertEqual(gateway.status()["elevation_guidance"]["instance_id"], original)
            a.release()
            b.register(timeout=1)
            self.assertNotEqual(a.token, b.token)
            b.send(packet(1))
            self.assertTrue(gateway.wait_status(lambda s: s["godot_connected"])["godot_connected"])

    def test_gateway_restart_requires_new_token_and_rejects_previous_epoch(self) -> None:
        with GatewayProcess() as gateway:
            producer = Producer(gateway.udp_port)
            self.addCleanup(producer.close)
            old_token = producer.register()
            producer.send(packet(100000))
            old = gateway.wait_status(lambda s: s["godot_connected"])
            gateway.stop()
            gateway.start()
            producer.nonce = secrets.token_hex(16)
            self.assertNotEqual(producer.register(), old_token)
            producer.sock.sendto(
                envelope(old_token, build_control(CMD_SHUTDOWN, 99)), producer.address
            )
            producer.sock.sendto(
                envelope(old_token, packet(999999, model="sy80u")), producer.address
            )
            producer.send(packet(100))
            new = gateway.wait_status(lambda s: s["elevation_guidance"]["valid"])
            self.assertNotEqual(
                new["elevation_guidance"]["instance_id"], old["elevation_guidance"]["instance_id"]
            )
            self.assertEqual(new["elevation_guidance"]["model_id"], "sy135")
            self.assertIsNone(gateway.process.poll())


if __name__ == "__main__":
    if "--completion-reply-fault" in sys.argv:
        from gateway import main

        class FaultSocket(socket.socket):
            failed_once = False

            def sendto(self, data, *args):
                if (not type(self).failed_once and data.startswith(b"CTS1")
                        and data[24:28] == struct.pack("<I", 0x43544E44)):
                    type(self).failed_once = True
                    raise OSError("injected completion reply failure")
                return super().sendto(data, *args)

        socket.socket = FaultSocket
        sys.argv.remove("--completion-reply-fault")
        raise SystemExit(main())
    unittest.main()
