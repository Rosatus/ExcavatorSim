# CAN gateway calibration

Observed implementation: `tools/can_gateway/calibration.py` parses GuideSystem calibration; `qml_profile.py` selects editable per-model config at startup. See `tools/can_gateway/README.md` for migration rules.

- Canonical extra sensor field is `imu_component.pitch_arm2`; legacy `pitch_boom2` is accepted, conflicting values rejected. Internal telemetry still calls this link `boom2`.
- Optional machine declaration must match SY135=1, SY80U=2, SY155W=3. Legacy files without it remain supported.
- `m_lFQ2` is nonnegative metadata; projection derives angles from telemetry, not this length. Shipped SY155W zero is an explicitly unknown-length placeholder, not measured geometry.
- Swing offset and sensor calibration flags are parsed. Nonzero SY80U swing is rejected pending a verified receiver compensation formula; do not invent an additive correction.
- GO is antenna to slew center; OC is slew center to boom pivot. Historical assets/calibration is not the current schema authority.

Evidence: tests/test_qml_compat.py, tests/test_sy155w.py, tests/test_sy80u.py under tools/can_gateway; complete unittest discovery passes with cantools and platformdirs installed.

## Elevation guidance

Observed: `elevation_guidance.py` mirrors GuideSystem calibrated tooth-center FK for SY135/SY80U. `gateway_runtime.ElevationGuidanceState` stores a session datum and expires readings after one second. Managed HTTP calibration is allowed with an instance identity. See `docs/elevation-guidance.md`.

Correction: the earlier schema alias acceptance does not establish physical chain equivalence. SY155W simulation is boom→boom2→arm, while GuideSystem geometry is boom→arm→arm2; elevation rejects this model until a verified mapping and measured lengths exist. Legacy CAN encoding remains unchanged.

Correction (2026-10-29): passing calibrated-FK matrix tests and the +1.25 m translation test does not establish parity with the simulator tooth. SY135 calibration lengths differ from the current visual/physics geometry; datum subtraction cannot remove angle-dependent error. A resource-FK comparison through the actual QmlCanMapper/elevation code yields a −5.791 mm relative-height discrepancy for boom +10° from neutral (level chassis, native bucket). This is not a live-game sample or a global error bound. See `docs/elevation-guidance.md` for the comparison and attachment/polling limitations.
