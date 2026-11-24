"""Calibrated bucket-tooth center position, matching GuideSystem lib_kin.

Reference: shared/lib_kin/src/lib_kin.cpp, Sol_BucketTip and Sol_BucketENU.
Inputs are the gateway's already calibrated QML projection. In particular,
installation offsets must not be applied a second time. No mesh tooth position
or scene-link origin is used as a substitute for calibrated geometry.
"""
from __future__ import annotations

import math

from calibration import CalibrationError, Matrix3, Vector3
from conventions import ORIGIN_ALT_M, TelemetrySample, _quat_to_matrix_rows
from qml_compat import QmlPoseProjection
from qml_profile import QmlCompatibilityProfile


def bucket_tooth_enu(
    projection: QmlPoseProjection, profile: QmlCompatibilityProfile, rigid: bool = False
) -> Vector3:
    """Return center-tooth ENU metres in the gateway's local GNSS frame.

    The absolute height datum is added only by ``tooth_elevation_m``. SY80U
    uses GuideSystem's heading+swing construction, including its order of
    rotations under body tilt, rather than a scene-geometry approximation.
    """
    params = profile.calibration
    if profile.model_id == "sy155w":
        if params.m_lFQ2 <= 0.0:
            raise CalibrationError("SY155W elevation requires a measured positive m_lFQ2")
        raise CalibrationError(
            "SY155W elevation requires a verified two-boom geometry mapping; "
            "GuideSystem uses a boom/arm/arm2 chain"
        )
    if profile.model_id not in ("sy135", "sy80u"):
        raise CalibrationError(f"elevation guidance does not support {profile.model_id}")
    boom, arm, bucket = projection.qml_joint_deg
    lengths = (params.m_lCF, params.m_lFQ, params.m_lQV)
    if not all(math.isfinite(v) and v > 0.0 for v in lengths):
        raise CalibrationError("elevation guidance requires positive finite link lengths")
    angles = (boom, boom + arm - 180.0, boom + arm + bucket - 360.0)
    if not all(math.isfinite(v) for v in angles):
        raise CalibrationError("elevation guidance requires finite joint angles")
    # Expanded r_OC * r_CF * r_FQ * [0, QV, 0, 1]. Keeping the
    # fulcrum translation separate is necessary for the side-swing branch.
    fulcrum = (
        0.0,
        sum(length * math.cos(math.radians(angle)) for length, angle in zip(lengths, angles)),
        sum(length * math.sin(math.radians(angle)) for length, angle in zip(lengths, angles)),
    )
    if rigid:
        angle = math.radians(angles[-1] + 18.4)
        fulcrum = (0.0, fulcrum[1] + 0.2 * math.cos(angle), fulcrum[2] + 0.2 * math.sin(angle))
    base = tuple(a + b for a, b in zip(params.go_vehicle_m, params.oc_vehicle_m))
    world_base = _mat_vec(projection.exca, base)
    world_arm = _mat_vec(projection.exca, fulcrum)
    if profile.model_id == "sy80u":
        if params.swing_error_IMU_Car != 0.0:
            raise CalibrationError("nonzero swing receiver compensation is not supported")
        # Parser swingPhi = -DBC SWING. Sol_axis2 heading has opposite
        # sign to mathematical world-Z rotation: Exca2 = Rz(-swingPhi)*Exca.
        raw_swing = projection.boom_swing_deg
        if not math.isfinite(raw_swing):
            raise CalibrationError("elevation guidance requires finite swing angle")
        c, s = math.cos(math.radians(raw_swing)), math.sin(math.radians(raw_swing))
        x, y, z = world_arm
        world_arm = (c * x - s * y, s * x + c * y, z)
    result = tuple(
        antenna + base_component + arm_component
        for antenna, base_component, arm_component in zip(
            projection.main_antenna_enu_m, world_base, world_arm
        )
    )
    if not all(math.isfinite(v) for v in result):
        raise CalibrationError("elevation guidance produced non-finite tooth position")
    return result


def tooth_elevation_m(
    projection: QmlPoseProjection, profile: QmlCompatibilityProfile, rigid: bool = False
) -> float:
    """Return tooth-center altitude on the same datum as main_geodetic()."""
    return ORIGIN_ALT_M + bucket_tooth_enu(projection, profile, rigid)[2]


def physical_tool_elevation(sample: TelemetrySample) -> float:
    """Terminal rigid-link FK from the actual chain's bucket pin frame."""
    # SY155W ends at the stick and takes the shared 135 bucket on the coupler.
    local = (0.005, 1.156, -0.99) if sample.model_id == "sy205" else (0.0, 0.0, -1.212636)
    if sample.tool_code == 1:
        angle = math.atan2(local[1], -local[2]) + math.radians(18.4)
        local = (local[0], local[1] + 0.2 * math.sin(angle), local[2] - 0.2 * math.cos(angle))
    pose = sample.bodies["bucket"]
    vertical = _quat_to_matrix_rows(pose.quat_xyzw)[1]
    return ORIGIN_ALT_M + pose.origin_m[1] + sum(a * b for a, b in zip(vertical, local))


def _mat_vec(matrix: Matrix3, vector: Vector3) -> Vector3:
    return tuple(sum(row[i] * vector[i] for i in range(3)) for row in matrix)
