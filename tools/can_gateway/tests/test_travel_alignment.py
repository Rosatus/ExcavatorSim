"""Independent ICT Sol_axis2 oracle: translation and orientation share ENU."""

import math
import struct
import unittest
from dataclasses import replace

from test_sy80u import sample
from test_qml_compat import _CollectingSink
from test_rootpilot import assemble
from conventions import (
    BodyPose, METERS_PER_DEG_LAT, ORIGIN_LAT_DEG, ORIGIN_LON_DEG, ORIGIN_ALT_M,
)
from gateway import FrameScheduler, emit_frames
from qml_compat import QmlCanMapper
from qml_profile import load_qml_profile
from rootpilot import COG_ID, GNSS_ID


def rotate_godot(q, v):
    # Rotate a vector directly, independently of the mapper's matrix helpers.
    x, y, z, w = q
    cross = (y*v[2]-z*v[1], z*v[0]-x*v[2], x*v[1]-y*v[0])
    double_cross = (y*cross[2]-z*cross[1], z*cross[0]-x*cross[2], x*cross[1]-y*cross[0])
    return tuple(v[i] + 2*w*cross[i] + 2*double_cross[i] for i in range(3))


def enu(v):
    return v[0], -v[2], v[1]


def receiver_rotate(pitch, roll, heading, v):
    # GuideSystem shared/lib_kin/src/lib_kin.cpp::Sol_axis2: Rz Ry Rx.
    p, r, h = map(math.radians, (pitch, roll, heading))
    px, py, pz = v[0], math.cos(p)*v[1]-math.sin(p)*v[2], math.sin(p)*v[1]+math.cos(p)*v[2]
    rx, ry, rz = math.cos(r)*px+math.sin(r)*pz, py, -math.sin(r)*px+math.cos(r)*pz
    return -math.sin(h)*rx+math.cos(h)*ry, -math.cos(h)*rx-math.sin(h)*ry, rz


class TravelAlignmentTest(unittest.TestCase):
    def assert_vector(self, actual, expected, tolerance=1e-8):
        for a, e in zip(actual, expected):
            self.assertAlmostEqual(a, e, delta=tolerance)

    def test_receiver_axes_and_antenna_match_world_pose(self):
        for model in ('sy135', 'sy80u', 'sy155w'):
            profile = load_qml_profile(f'builtin:qml-{model}-ground-truth')
            for yaw in (0, 90, 180, 270, 37):
                for pitch, roll in ((0, 0), (12, -8), (-17, 9)):
                    with self.subTest(model=model, yaw=yaw, pitch=pitch, roll=roll):
                        s = sample(model, body=(pitch, roll, yaw))
                        upper = s.bodies['upper']
                        projection = QmlCanMapper(profile).project(s)
                        pose = projection.body_pose_deg
                        # Compare all axes, not just the heading or inverse/forward roundtrip.
                        for local in ((1, 0, 0), (0, 0, -1), (0, 1, 0)):
                            self.assert_vector(receiver_rotate(*pose, enu(local)), enu(rotate_godot(upper.quat_xyzw, local)))
                        go = profile.calibration.go_vehicle_m
                        godot_go = (go[0], go[2], -go[1])
                        offset = enu(rotate_godot(upper.quat_xyzw, godot_go))
                        center = enu(upper.origin_m)
                        self.assert_vector(projection.main_antenna_enu_m, tuple(center[i]-offset[i] for i in range(3)))
                        # Forward and reverse translations must follow the same axis even on slopes.
                        forward = rotate_godot(upper.quat_xyzw, (0, 0, -1))
                        for distance in (-2, 2):
                            bodies = {name: BodyPose(b.quat_xyzw, tuple(b.origin_m[i]+distance*forward[i] for i in range(3))) for name, b in s.bodies.items()}
                            moved = replace(s, tick_ms=s.tick_ms+1000, bodies=bodies)
                            mapper = QmlCanMapper(profile)
                            mapper.project(s)
                            result = mapper.project(moved)
                            self.assert_vector(result.velocity_enu_mps[:3], tuple(distance*v for v in receiver_rotate(*pose, (0, 1, 0))))

    def test_sy135_wire_gnss_displacement_matches_ict_forward(self):
        profile = load_qml_profile('builtin:qml-sy135-ground-truth')
        for yaw in (0, 90, 180, 270, 37):
            for distance in (-2, 2):
                with self.subTest(yaw=yaw, distance=distance):
                    s = sample('sy135', body=(0, 0, yaw))
                    forward = rotate_godot(s.bodies['upper'].quat_xyzw, (0, 0, -1))
                    mapper = QmlCanMapper(profile)
                    scheduler = FrameScheduler(dict.fromkeys(('imu', 'slew', 'travel', 'rtk'), 50))
                    positions = []
                    for step in (0, 1):
                        bodies = {name: BodyPose(b.quat_xyzw, tuple(b.origin_m[i]+step*distance*forward[i] for i in range(3))) for name, b in s.bodies.items()}
                        capture = _CollectingSink()
                        emit_frames([capture], scheduler, replace(s, tick_ms=s.tick_ms+step*1000, bodies=bodies), model='sy135', qml_mapper=mapper)
                        raw = assemble([data for frame_id, data, _ in capture.frames if frame_id == GNSS_ID])
                        lat, lon, alt = struct.unpack_from('>qqq', raw, 7)
                        positions.append(((lon*1e-16-ORIGIN_LON_DEG)*METERS_PER_DEG_LAT*math.cos(math.radians(ORIGIN_LAT_DEG)), (lat*1e-16-ORIGIN_LAT_DEG)*METERS_PER_DEG_LAT, alt*1e-6-ORIGIN_ALT_M))
                        cog = next(data for frame_id, data, _ in capture.frames if frame_id == COG_ID)
                        heading = math.degrees(struct.unpack_from('>H', cog, 2)[0]*0.0001) + profile.calibration.yaw_error_IMU_Car
                    actual = tuple(positions[1][i]-positions[0][i] for i in range(3))
                    self.assert_vector(actual, tuple(distance*v for v in receiver_rotate(0, 0, heading, (0, 1, 0))), 0.0002)


if __name__ == '__main__':
    unittest.main()
