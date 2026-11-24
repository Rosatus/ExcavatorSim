"""RootPilot inverted body mount is applied at assembly, including legacy SY135."""

import struct
import unittest

from test_sy80u import Capture, sample
from conventions import MachineState
from encoders.ruifen_imu import RUFINEN_IDS, reported_rpy
from gateway import FrameScheduler, emit_frames
from qml_compat import QmlCanMapper
from qml_profile import load_qml_profile
from rootpilot import IMU_IDS


class BodyPitchWireTest(unittest.TestCase):
    def test_body_sign_and_other_axes_across_models(self):
        for model, calibrated in (("sy135", True), ("sy135", False),
                                  ("sy155w", True), ("sy80u", True)):
            for tilt in (-12, 0, 12):
                with self.subTest(model=model, calibrated=calibrated, tilt=tilt):
                    telemetry = sample(model=model, body=(tilt, 7, 30))
                    mapper = QmlCanMapper(load_qml_profile(
                        f"builtin:qml-{model}-ground-truth"
                    )) if calibrated else None
                    projection = QmlCanMapper(mapper.profile).project(telemetry) if mapper else None
                    state = MachineState(telemetry, model=model)
                    capture = Capture()
                    emit_frames([capture], FrameScheduler(dict.fromkeys(
                        ("imu", "slew", "travel", "rtk"), 50
                    )), telemetry, model=model, qml_mapper=mapper)
                    ids = ({k:v for k,v in IMU_IDS.items() if model == "sy155w" or k != "boom2"} if model != "sy80u" else RUFINEN_IDS)
                    for link, frame_id in ids.items():
                        payload = capture.frames[frame_id][0]
                        if link == "boom2":
                            r, p, y = struct.unpack("<hhH", payload[:6])
                            actual = (r / 100, -p / 100, y / 100)
                        else:
                            p, r, y = struct.unpack("<hhh" if model == "sy80u" else "<hhH", payload[:6])
                            actual = (r / 100, -p / 100, y / 100)
                        r, p, y = (projection.imu_rpy_deg[link] if projection
                                   else state.link_rpy(link))
                        expected = (-r, 180 + p, y) if link == "body" and model != "sy80u" else (r, p, y)
                        for got, want in zip(actual, expected):
                            error = (got - want + 180) % 360 - 180
                            self.assertAlmostEqual(error, 0, delta=0.011)
