"""Owner state and real UDP -> calibration -> HTTP relative elevation contract."""
from __future__ import annotations

import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from gateway_runtime import ElevationGuidanceState, GatewayRuntimeError
from test_gateway_process import free_port, request_json
from test_qml_compat import make_sample
from control_protocol import CMD_SHUTDOWN, build_control
from conventions import PACKET_MAGIC


class ElevationStateTest(unittest.TestCase):
    def test_fresh_zero_rezero_stale_and_invalid(self):
        state = ElevationGuidanceState("sy135")
        with self.assertRaisesRegex(GatewayRuntimeError, "等待"):
            state.calibrate(state.instance_id, 1.0)
        state.update(12.5, 2.0)
        self.assertFalse(state.snapshot(2.0)["calibrated"])
        state.calibrate(state.instance_id, 2.1)
        state.update(13.25, 2.2)
        self.assertAlmostEqual(state.snapshot(2.2)["relative_elevation_m"], 0.75)
        state.calibrate(state.instance_id, 2.3)
        self.assertEqual(state.snapshot(2.3)["relative_elevation_m"], 0)
        self.assertIsNone(state.snapshot(3.3)["relative_elevation_m"])
        with self.assertRaises(GatewayRuntimeError):
            state.calibrate(state.instance_id, 3.3)
        state.invalidate("bad geometry")
        self.assertFalse(state.snapshot(2.5)["valid"])
        self.assertEqual(state.snapshot(2.5)["error"], "bad geometry")

    def test_restart_or_model_change_has_new_identity_and_no_reference(self):
        old = ElevationGuidanceState("sy135")
        old.update(1.0, 1.0)
        old.calibrate(old.instance_id, 1.0)
        for model in ("sy135", "sy80u"):
            new = ElevationGuidanceState(model)
            new.update(2.0, 1.0)
            self.assertFalse(new.snapshot(1.0)["calibrated"])
            with self.assertRaisesRegex(GatewayRuntimeError, "变化"):
                new.calibrate(old.instance_id, 1.0)


def telemetry(tick, height):
    sample = make_sample(tick_ms=tick)
    raw = struct.pack("<IBBHQ", PACKET_MAGIC, 1, 0, 0, tick)
    for name in ("chassis", "upper", "boom", "arm", "bucket"):
        pose = sample.bodies[name]
        x, y, z = pose.origin_m
        raw += struct.pack("<4f3f", *pose.quat_xyzw, x, y + height, z)
    return raw + struct.pack("<5f", 0, 0, 0, 0, 0)


class ElevationProcessTest(unittest.TestCase):
    def test_guidance_without_can_recording_and_stale_rejection(self):
        udp_port, ack_port, web_port = free_port(udp=True), free_port(udp=True), free_port()
        tools = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as directory:
            env = dict(os.environ)
            env["LOCALAPPDATA"] = str(Path(directory) / "local")
            env["XDG_STATE_HOME"] = str(Path(directory) / "state")
            with (Path(directory) / "process.log").open("w", encoding="utf-8") as log:
                proc = subprocess.Popen([
                    sys.executable, str(tools / "gateway.py"), "--mode", "godot-managed",
                    "--sink", "csv", "--host", "127.0.0.1", "--port", str(udp_port),
                    "--ack-port", str(ack_port), "--web-port", str(web_port),
                    "--out", str(Path(directory) / "output"),
                ], env=env, stdout=log, stderr=log)
                base = f"http://127.0.0.1:{web_port}"
                sender = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                try:
                    deadline = time.monotonic() + 8
                    while True:
                        try:
                            status = request_json(base + "/api/v1/status")["status"]
                            break
                        except OSError:
                            if time.monotonic() >= deadline or proc.poll() is not None:
                                self.fail("gateway did not start")
                            time.sleep(0.03)
                    self.assertFalse(status["recording"])
                    def send_until(height, predicate, packet=telemetry):
                        deadline = time.monotonic() + 3
                        tick = 1000
                        while time.monotonic() < deadline:
                            tick += 20
                            sender.sendto(packet(tick, height), ("127.0.0.1", udp_port))
                            time.sleep(0.03)
                            reading = request_json(base + "/api/v1/status")["status"]["elevation_guidance"]
                            if predicate(reading):
                                return reading
                        self.fail("elevation did not update")
                    first = send_until(0, lambda x: x["valid"])
                    result = request_json(base + "/api/v1/elevation/calibrate", "POST", {"instance_id": first["instance_id"]})
                    self.assertEqual(result["result"]["status"]["elevation_guidance"]["relative_elevation_m"], 0)
                    second = send_until(1.25, lambda x: x["relative_elevation_m"] is not None and x["relative_elevation_m"] > 1)
                    self.assertAlmostEqual(second["relative_elevation_m"], 1.25, places=5)
                    time.sleep(1.1)
                    stale = request_json(base + "/api/v1/status")["status"]["elevation_guidance"]
                    self.assertFalse(stale["valid"])
                    self.assertIsNone(stale["relative_elevation_m"])
                    def mounted(tick, height):
                        packet = bytearray(telemetry(tick, height))
                        struct.pack_into("<BBH", packet, 4, 2, 0x81, 1)
                        struct.pack_into("<f", packet, len(packet) - 8, height + 0.5)
                        return packet

                    mounted_state = send_until(1.25, lambda x: x["valid"] and x["tool_code"] == 1, mounted)
                    self.assertNotEqual(mounted_state["instance_id"], first["instance_id"])
                    self.assertFalse(mounted_state["calibrated"])
                    request_json(base + "/api/v1/elevation/calibrate", "POST", {"instance_id": mounted_state["instance_id"]})
                    raised = send_until(2.0, lambda x: x.get("scene_relative_m") == 0.75, mounted)
                    self.assertAlmostEqual(raised["relative_elevation_m"], 0.75, places=5)
                    self.assertEqual(raised["scene_reference_y"], 1.75)

                    def guidance_only(tick, height):
                        packet = mounted(tick, height)
                        packet[:4] = b"ELV1"
                        struct.pack_into("<H", packet, 6, 4)
                        return packet

                    sy205_state = send_until(0, lambda x: x["model_id"] == "sy205", guidance_only)
                    self.assertTrue(sy205_state["valid"])
                    self.assertFalse(sy205_state["calibrated"])
                    restored = send_until(0, lambda x: x["model_id"] == "sy135")
                    self.assertFalse(restored["calibrated"])
                finally:
                    sender.sendto(build_control(CMD_SHUTDOWN), ("127.0.0.1", udp_port))
                    sender.close()
                    try:
                        proc.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
                self.assertEqual(proc.returncode, 0)
