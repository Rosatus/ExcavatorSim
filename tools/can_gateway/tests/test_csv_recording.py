"""Recording segments must not overwrite completed or concurrently created files."""

from __future__ import annotations

import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parents[1]
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

from control_protocol import (  # noqa: E402
    CMD_RECORD_START,
    CMD_RECORD_STOP,
    CMD_SHUTDOWN,
    build_control,
    parse_heartbeat,
    parse_session_done,
)
from csv_writer import CanapeCsvWriter  # noqa: E402
from gateway import make_synthetic_packet  # noqa: E402


class CsvRecordingTest(unittest.TestCase):
    def test_reopening_same_path_preserves_completed_segment(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            requested = Path(tmp, "can_telemetry_same_second.csv")
            first = CanapeCsvWriter(requested)
            first.append(0x256, b"\x11" * 8)
            first.close()
            saved = requested.read_bytes()
            second = CanapeCsvWriter(requested)
            try:
                second.append(0x256, b"\x22" * 8)
                self.assertNotEqual(first.path, second.path)
                self.assertEqual(requested.read_bytes(), saved)
                self.assertEqual(second.row_count, 1)
            finally:
                second.close()
            self.assertIn("x| 22 22 22 22 22 22 22 22", second.path.read_text("utf-8-sig"))

    def test_simultaneous_creators_receive_separate_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            requested = Path(tmp, "can_telemetry_same_second.csv")
            saved = b"completed recording from a previous process"
            requested.write_bytes(saved)
            barrier = threading.Barrier(8)

            def create_segment(index: int) -> tuple[Path, int]:
                barrier.wait(timeout=3)
                writer = CanapeCsvWriter(requested)
                try:
                    writer.append(0x256, bytes([index]) * 8)
                    return writer.path, index
                finally:
                    writer.close()

            with ThreadPoolExecutor(max_workers=8) as executor:
                results = list(executor.map(create_segment, range(8)))
            self.assertEqual(len({path for path, _index in results}), 8)
            self.assertEqual(requested.read_bytes(), saved)
            for path, index in results:
                rows = path.read_text("utf-8-sig").splitlines()
                self.assertEqual(len(rows), 2)
                self.assertTrue(rows[1].endswith("x| " + (bytes([index]) * 8).hex(" ").upper()))

    def test_gateway_same_clock_stop_start_reports_distinct_saved_segments(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp, "csv")
            output.mkdir()
            prior = output / "can_telemetry_FROZEN_SECOND.csv"
            prior.write_bytes(b"completed recording from a previous process")
            with (
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as ack,
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender,
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as port_probe,
                socket.socket() as web_probe,
            ):
                ack.bind(("127.0.0.1", 0))
                ack.settimeout(0.5)
                port_probe.bind(("127.0.0.1", 0))
                udp_port = port_probe.getsockname()[1]
                port_probe.close()
                web_probe.bind(("127.0.0.1", 0))
                web_port = web_probe.getsockname()[1]
                web_probe.close()
                environment = dict(os.environ)
                environment["LOCALAPPDATA"] = str(Path(tmp, "local"))
                environment["XDG_CONFIG_HOME"] = str(Path(tmp, "config"))
                environment["XDG_STATE_HOME"] = str(Path(tmp, "state"))
                wrapper = (
                    "import sys; sys.path.insert(0, sys.argv.pop(1)); import gateway; "
                    "original=gateway.time.strftime; "
                    "gateway.time.strftime=lambda fmt,*args: 'FROZEN_SECOND' "
                    "if fmt == '%Y%m%d_%H%M%S' else original(fmt,*args); "
                    "raise SystemExit(gateway.main())"
                )
                process = subprocess.Popen(
                    [
                        sys.executable,
                        "-c",
                        wrapper,
                        str(TOOLS_DIR),
                        "--mode",
                        "godot-managed",
                        "--sink",
                        "csv",
                        "--host",
                        "127.0.0.1",
                        "--port",
                        str(udp_port),
                        "--ack-port",
                        str(ack.getsockname()[1]),
                        "--web-port",
                        str(web_port),
                        "--out",
                        str(output),
                    ],
                    cwd=TOOLS_DIR.parents[1],
                    env=environment,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )

                def receive_until(parser):
                    deadline = time.monotonic() + 8
                    while time.monotonic() < deadline:
                        try:
                            parsed = parser(ack.recv(4096))
                            if parsed is not None:
                                return parsed
                        except TimeoutError:
                            self.assertIsNone(process.poll(), "gateway exited before response")
                    self.fail("gateway response timed out")

                saved: dict[Path, bytes] = {prior: prior.read_bytes()}
                try:
                    receive_until(parse_heartbeat)
                    for segment in range(2):
                        sender.sendto(build_control(CMD_RECORD_START), ("127.0.0.1", udp_port))
                        sender.sendto(
                            make_synthetic_packet(1000 + segment * 1000, qml_compatible=True),
                            ("127.0.0.1", udp_port),
                        )
                        sender.sendto(build_control(CMD_RECORD_STOP), ("127.0.0.1", udp_port))
                        path = Path(receive_until(parse_session_done))
                        self.assertNotIn(path, saved)
                        for saved_path, content in saved.items():
                            self.assertEqual(saved_path.read_bytes(), content)
                        content = path.read_bytes()
                        self.assertGreater(len(content.decode("utf-8-sig").splitlines()), 1)
                        saved[path] = content
                    self.assertEqual(len(list(output.glob("*.csv"))), 3)
                finally:
                    sender.sendto(build_control(CMD_SHUTDOWN), ("127.0.0.1", udp_port))
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.terminate()
                        process.wait(timeout=3)
                    self.assertEqual(process.returncode, 0)


if __name__ == "__main__":
    unittest.main()
