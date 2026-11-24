"""Supplier standard_rt layouts and actual SY135 CTN1 pose integration."""

import hashlib
import json
import math
import os
import struct
import unittest
from dataclasses import replace
from pathlib import Path

import cantools
from test_sy80u import Capture, sample
from calibration import sensor2ang_from_reported
from conventions import parse_packet
from gateway import FrameScheduler, emit_frames, protocol_codec
from qml_compat import QmlCanMapper, quat_inverse, quat_multiply
from qml_profile import load_qml_profile
from rootpilot import IMU_IDS, encode_imu
from test_qml_compat import _qml_render_local_joints, qx
from test_travel_alignment import enu, receiver_rotate, rotate_godot


ROOT = Path(__file__).resolve().parents[1] / "resources/dbc/standard_rt"


class StandardRtTest(unittest.TestCase):
    def test_inverted_body_mount_recovers_godot_axes(self):
        # Independent receiver chain: DBC -> RootPilot VAL -> Sensor2Ang ->
        # Sol_axis2. No projection/inverse helper supplies expected angles.
        for model in ("sy135", "sy155w"):
            original = load_qml_profile(f"builtin:qml-{model}-ground-truth")
            zero = replace(original.calibration, roll_error_IMU_Car=0,
                           pitch_error_IMU_Car=0, yaw_error_IMU_Car=0)
            for calibration in (original.calibration, zero):
                profile = replace(original, calibration=calibration)
                for tilt in ((0, 0, 0), (0.01, 0, 0), (-0.01, 0, 0),
                             (29.8175, 0, 0), (-29.8175, 0, 0), (12, -8, 37), (-17, 9, 270), (0, 0, 180)):
                    with self.subTest(model=model, tilt=tilt, zero=calibration == zero):
                        telemetry = sample(model, body=tilt)
                        capture = Capture()
                        emit_frames([capture], FrameScheduler(dict.fromkeys(
                            ("imu", "slew", "travel", "rtk"), 50)), telemetry,
                            model=model, qml_mapper=QmlCanMapper(profile))
                        payload = capture.frames[IMU_IDS["body"]][0]
                        raw_pitch, raw_roll = struct.unpack_from("<hh", payload)
                        pitch = -((raw_pitch / 100 + 360) % 360 - 180) + calibration.roll_error_IMU_Car
                        roll = -raw_roll / 100 - calibration.pitch_error_IMU_Car
                        heading = math.degrees(struct.unpack_from(">H", capture.frames[0x09F80230][0], 2)[0] * 0.0001) + calibration.yaw_error_IMU_Car
                        for local in ((1, 0, 0), (0, 0, -1), (0, 1, 0)):
                            actual = receiver_rotate(pitch, roll, heading, enu(local))
                            expected = enu(rotate_godot(telemetry.bodies["upper"].quat_xyzw, local))
                            for a, e in zip(actual, expected):
                                self.assertAlmostEqual(a, e, delta=0.0003)
                        if calibration == zero and tilt == (0, 0, 0):
                            # -180.00 degrees is valid, not an absent-sensor sentinel.
                            self.assertEqual(payload[:4], bytes.fromhex("b0b90000"))

    def test_supplier_assets_are_byte_exact(self):
        expected = {
            "can1.standard_rt.dbc": "b6e53eea981cec02d2d63996950f0dd5a5e5bcfcbc08b31bc8c321ffbe9677d3",
            "can3.standard_rt.dbc": "b8849ee97eb0bc59f83000f83566cb5a789eaa00bd4e2bd5512b06ccdc92de06",
            "can4.standard_rt.dbc": "95e6c63311fb876452d1719f4612adefba8e4ed2a795e8086c1d96fe39105ead",
        }
        # Hashes are filled from the supplied files, not reconstructed DBC text.
        for name, digest in expected.items():
            self.assertEqual(hashlib.sha256((ROOT / name).read_bytes()).hexdigest(), digest)

    def test_imu_bytes_use_each_supplied_signal_layout(self):
        reference = cantools.database.load_file(ROOT / "can3.standard_rt.dbc")
        for model in ("sy135", "sy155w"):
            codec = protocol_codec(model)
            for link, frame_id in IMU_IDS.items():
                with self.subTest(model=model, link=link):
                    expected = reference.get_message_by_frame_id(frame_id).encode({
                        "Roll_Angle": -12.34, "Pitch_Angle": -56.78,
                        "Yaw_Angle": 270, "Reserved_1": 0, "Reserved_2": 0,
                    })
                    self.assertEqual(encode_imu(codec, frame_id, (-12.34, 56.78, -90)), expected)
                    raw = struct.unpack("<hhHBB", expected)
                    self.assertEqual(raw[:2], (-1234, -5678) if link == "boom2" else (-5678, -1234))

    def test_models_emit_only_installed_sensor_frames(self):
        for model in ("sy135", "sy155w"):
            capture = Capture()
            emit_frames([capture], FrameScheduler(dict.fromkeys(("imu", "slew", "travel", "rtk"), 50)),
                        sample(model), model=model,
                        qml_mapper=QmlCanMapper(load_qml_profile(f"builtin:qml-{model}-ground-truth")))
            expected = {0x256, 0x09F80230, 0x09F80530, *list(IMU_IDS.values())[:4]}
            if model == "sy155w":
                expected.add(IMU_IDS["boom2"])
            self.assertEqual(set(capture.frames), expected)
            self.assertEqual(capture.frames[0x256][1], "ch0")

    @unittest.skipUnless(os.environ.get("CAN_POSE_CAPTURE_135"), "requires real Godot capture")
    def test_real_sy135_pose_capture(self):
        profile = load_qml_profile("builtin:qml-sy135-ground-truth")
        entries = json.loads(Path(os.environ["CAN_POSE_CAPTURE_135"]).read_text())
        self.assertGreaterEqual(len(entries), 4)
        for entry in entries:
            telemetry = parse_packet(bytes.fromhex(entry["packet_hex"]))
            self.assertEqual(telemetry.model_id, "sy135")
            capture = Capture()
            emit_frames([capture], FrameScheduler(dict.fromkeys(("imu", "slew", "travel", "rtk"), 50)),
                        telemetry, model="sy135", qml_mapper=QmlCanMapper(profile))
            raw_pitch, raw_roll = struct.unpack_from('<hh', capture.frames[IMU_IDS['body']][0])
            # Current parser preserves DBC values; VAL compensates inverted mount.
            body_pitch = -((raw_pitch / 100 + 360) % 360 - 180) + profile.calibration.roll_error_IMU_Car
            body_roll = -raw_roll / 100 - profile.calibration.pitch_error_IMU_Car
            body_heading = math.degrees(struct.unpack_from('>H', capture.frames[0x09F80230][0], 2)[0] * 0.0001) + profile.calibration.yaw_error_IMU_Car
            for local in ((1, 0, 0), (0, 0, -1), (0, 1, 0)):
                actual_axis = receiver_rotate(body_pitch, body_roll, body_heading, enu(local))
                expected_axis = enu(rotate_godot(telemetry.bodies['upper'].quat_xyzw, local))
                for actual, expected in zip(actual_axis, expected_axis):
                    self.assertAlmostEqual(actual, expected, delta=0.0003, msg=entry['label'])
            pitches = {link: -struct.unpack_from("<h", capture.frames[frame_id][0])[0] / 100
                       for link, frame_id in IMU_IDS.items() if link != "boom2"}
            joints = _qml_render_local_joints(sensor2ang_from_reported(
                body_pitch,
                pitches["boom"], pitches["arm"], pitches["bucket"], profile.calibration))
            for (parent, child), angle in zip((("upper", "boom"), ("boom", "arm"), ("arm", "bucket")), joints):
                actual = quat_multiply(quat_inverse(telemetry.bodies[parent].quat_xyzw),
                                       telemetry.bodies[child].quat_xyzw)
                dot = abs(sum(a * b for a, b in zip(actual, qx(angle))))
                self.assertLess(math.degrees(2 * math.acos(min(1, dot))), 0.04, entry["label"])
