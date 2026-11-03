"""Independent homogeneous-matrix oracle for GuideSystem tooth elevation."""
from __future__ import annotations

import math
import sys
import unittest
from dataclasses import replace
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from calibration import CalibrationError
from conventions import ORIGIN_ALT_M, BodyPose, TelemetrySample
from elevation_guidance import bucket_tooth_enu, tooth_elevation_m
from qml_compat import QmlPoseProjection, QmlCanMapper
from qml_profile import load_qml_profile


def multiply(a, b):
    return [[sum(x * y for x, y in zip(row, col)) for col in zip(*b)] for row in a]


def rotation_x(angle):
    c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))
    return [[1, 0, 0, 0], [0, c, -s, 0], [0, s, c, 0], [0, 0, 0, 1]]


def axis2(pitch, roll, heading):
    # Literal GuideSystem Sol_axis2 factors, independent of projection helpers.
    p, r, h = map(math.radians, (pitch, roll, heading))
    rx = [[1, 0, 0], [0, math.cos(p), -math.sin(p)], [0, math.sin(p), math.cos(p)]]
    ry = [[math.cos(r), 0, math.sin(r)], [0, 1, 0], [-math.sin(r), 0, math.cos(r)]]
    rz = [[-math.sin(h), math.cos(h), 0], [-math.cos(h), -math.sin(h), 0], [0, 0, 1]]
    return multiply(multiply(rz, ry), rx)


def pose(joints=(35, 90, 130), body=(0, 0, 0), swing=0):
    return QmlPoseProjection(
        imu_rpy_deg={}, body_pose_deg=body, qml_joint_deg=joints,
        exca=axis2(*body), main_antenna_enu_m=(12, -4, 9),
        vice_antenna_enu_m=(12, -5, 9), velocity_enu_mps=(0, 0, 0, 0),
        wire_heading_deg=0, satellite_status=4, boom_swing_deg=swing,
    )


def reference(projection, profile):
    c = profile.calibration
    boom, arm, bucket = projection.qml_joint_deg
    oc = rotation_x(boom)
    cf = rotation_x(arm - 180)
    cf[1][3] = c.m_lCF
    fq = rotation_x(bucket - 180)
    fq[1][3] = c.m_lFQ
    tip = multiply(multiply(multiply(oc, cf), fq), [[0], [c.m_lQV], [0], [1]])
    base = multiply(axis2(*projection.body_pose_deg), [[c.GO_Tx+c.OC_Tx], [c.GO_Ty+c.OC_Ty], [c.GO_Tz+c.OC_Tz]])
    pitch, roll, heading = projection.body_pose_deg
    if profile.model_id == "sy80u":
        heading -= projection.boom_swing_deg
    arm_world = multiply(axis2(pitch, roll, heading), tip[:3])
    return tuple(projection.main_antenna_enu_m[i] + base[i][0] + arm_world[i][0] for i in range(3))


class ElevationGuidanceTest(unittest.TestCase):
    def setUp(self):
        self.profile = load_qml_profile("builtin:qml-sy135-ground-truth")

    def test_matches_reference_matrices_under_tilt_and_swing(self):
        for model in ("sy135", "sy80u"):
            profile = load_qml_profile(f"builtin:qml-{model}-ground-truth")
            for joints in ((35, 90, 130), (-10, 60, 170), (80, 135, 65)):
                for body in ((0, 0, 0), (15, -8, 60), (-17, 11, -150)):
                    for swing in (-45, 0, 60):
                        with self.subTest(model=model, joints=joints, body=body, swing=swing):
                            projected = pose(joints, body, swing)
                            for actual, expected in zip(bucket_tooth_enu(projected, profile), reference(projected, profile)):
                                self.assertAlmostEqual(actual, expected, places=10)

    def test_vertical_straight_chain_and_altitude_datum(self):
        projected = pose((90, 180, 180))
        c = self.profile.calibration
        expected = 9 + c.GO_Tz + c.OC_Tz + c.m_lCF + c.m_lFQ + c.m_lQV + ORIGIN_ALT_M
        self.assertAlmostEqual(tooth_elevation_m(projected, self.profile), expected)

    def test_calibration_lengths_change_result(self):
        projected = pose((90, 180, 180))
        changed = replace(self.profile, calibration=replace(self.profile.calibration, m_lCF=10.0))
        self.assertAlmostEqual(tooth_elevation_m(projected, changed) - tooth_elevation_m(projected, self.profile), 10.0 - self.profile.calibration.m_lCF)

    def test_offsets_are_rotated_under_body_roll(self):
        projected = pose(body=(12, 23, 47))
        changed = replace(self.profile, calibration=replace(self.profile.calibration, OC_Tx=self.profile.calibration.OC_Tx+2))
        expected = -2 * math.sin(math.radians(23))
        self.assertAlmostEqual(tooth_elevation_m(projected, changed) - tooth_elevation_m(projected, self.profile), expected)

    def test_gnss_up_translation_changes_height_by_same_amount(self):
        projected = pose()
        moved = replace(projected, main_antenna_enu_m=(12, -4, 10.25))
        self.assertAlmostEqual(tooth_elevation_m(moved, self.profile) - tooth_elevation_m(projected, self.profile), 1.25)

    def test_gnss_offset_changes_height_when_antenna_position_is_fixed(self):
        projected = pose(body=(12, 23, 47))
        changed = replace(self.profile, calibration=replace(self.profile.calibration, GO_Tz=self.profile.calibration.GO_Tz+2))
        expected = 2 * math.cos(math.radians(23)) * math.cos(math.radians(12))
        self.assertAlmostEqual(tooth_elevation_m(projected, changed) - tooth_elevation_m(projected, self.profile), expected)

    def test_imu_installation_errors_are_not_applied_twice(self):
        def qx(angle):
            half = math.radians(angle) / 2
            return (math.sin(half), 0, 0, math.cos(half))
        sample = TelemetrySample(1000, {
            "chassis": BodyPose(qx(0), (0, 0, 0)),
            "upper": BodyPose(qx(0), (10, 2, -20)),
            "boom": BodyPose(qx(35), (0, 0, 0)),
            "arm": BodyPose(qx(-55), (0, 0, 0)),
            "bucket": BodyPose(qx(-105), (0, 0, 0)),
        }, 0, 0, 0)
        changed = replace(self.profile, calibration=replace(
            self.profile.calibration, pitch_error_IMU_Boom=12.0,
            pitch_error_IMU_Arm=-7.0, pitch_error_IMU_Bkt=9.0,
            roll_error_IMU_Car=3.0, pitch_error_IMU_Car=-5.0,
        ))
        before = QmlCanMapper(self.profile).project(sample)
        after = QmlCanMapper(changed).project(sample)
        self.assertNotEqual(before.imu_rpy_deg, after.imu_rpy_deg)
        self.assertAlmostEqual(tooth_elevation_m(before, self.profile), tooth_elevation_m(after, changed))

    def test_articulated_geometry_is_not_invented(self):
        profile = load_qml_profile("builtin:qml-sy155w-ground-truth")
        profile = replace(profile, calibration=replace(profile.calibration, m_lFQ2=0.0))
        with self.assertRaisesRegex(CalibrationError, "measured positive m_lFQ2"):
            tooth_elevation_m(pose(), profile)
        profile = replace(profile, calibration=replace(profile.calibration, m_lFQ2=1.5))
        with self.assertRaisesRegex(CalibrationError, "verified two-boom geometry"):
            tooth_elevation_m(pose(), profile)

    def test_nonfinite_pose_is_rejected(self):
        with self.assertRaisesRegex(CalibrationError, "finite joint"):
            tooth_elevation_m(pose((float("nan"), 90, 130)), self.profile)
        with self.assertRaisesRegex(CalibrationError, "non-finite"):
            tooth_elevation_m(replace(pose(), main_antenna_enu_m=(0, 0, float("inf"))), self.profile)


if __name__ == "__main__":
    unittest.main()
