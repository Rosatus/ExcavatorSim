# Godot Client Guidelines

The Godot client has an implemented M1–M7 Forward+ vertical slice under
`godot/client/`. It includes the documented motion transport, SY205 visual
presentation, Godot-first deterministic-enough world state, excavation loop,
local tracked-chassis locomotion, hybrid Jolt/kinematic excavation coupling, and
release-candidate checks. The client consumes Python motion authority only in
explicit compatibility/shadow profiles. Default `jolt_authoritative` selects one dynamic Jolt
chassis writer, bounded kinematic work equipment, query-only bucket proxies,
idempotent local soil transactions, and local hybrid truth.

## Guideline

### Windows rendering backend (2026-11-04)

The explicit Windows Vulkan setting observed on 2026-11-04 is superseded by
the workspace project-settings change recorded on 2026-11-05: `project.godot`
no longer specifies `rendering_device/driver.windows`, leaving selection to
the engine. The earlier machine-specific workaround remains relevant; no new
rendered comparison was run as part of committing that existing change. A distributed
build on Intel Graphics initialized D3D12 Forward+ and loaded terrain resources,
but the user reported missing ground; launching the same package with Vulkan
restored it. This establishes a workaround for that machine, not a root-cause
attribution to Terrain3D, VoxelTerrain, or the driver. Missing ground alone is
not evidence of a missing native DLL. Terrain3D's release DLL remains required
alongside the executable even when the PCK is embedded.

### Model maintenance priority (2026-09-10)

SY135 is the primary maintained product model. Future features, performance work,
fixes and representative validation should target SY135 by default. SY205 does
not require dedicated maintenance or a parallel validation matrix unless the
user explicitly requests it. Preserve its existing behavior when editing shared
code; this policy does not authorize removing SY205 or deliberately breaking it.


- [Model Joint Semantics](model-joint-semantics.md) — SY135 reference, SY205 asset-axis adaptation, shared limits and physical-direction regression.
- [CAN controller](can-controller.md) — loopback input, source arbitration, auxiliary mapping and controller settings; physical acceptance pending.
- [External CAN tools](../external-can-tools.md) — Launcher/Adapter/Replay locations, repository boundaries and distribution entry points.

- [Tooth ground clearance](../../../docs/tooth-ground-clearance.md) — optional actual cutting-edge-to-ground world ruler, live SDF/static-ground sampling and invalid-tool handling.

- [Elevation guidance](../../../docs/elevation-guidance.md) — gateway-calculated relative tooth height, settings toggle and calibration HUD.

- [Game Menu and Driving HUD](game-menu-hud.md) — automatic entry, modal input/pause ownership, controller navigation and hardware supervision.
- [Electronic Fence](electronic-fence.md) — chassis-plane angular limits, three world-fixed planes, actual work-equipment/attachment outlines, pre-acceptance guards, settings/HUD modes and DTM layout coordination.
- [Maps and Optional Packs](optional-map-packs.md) — built-in earthwork grading map, isolated map sources, pack loading, static-map driving and scene reload lifecycle.
- [Runtime trench and ramp editor](runtime-earthforms.md) — in-session voxel placement, survey controls, excavation baselines, undo and paused terrain updates.
- [Automatic Driving](../../../docs/automatic-driving.md) — local waypoint command arbitration, tracked/wheeled training-square acceptance, pause/takeover and straight-drive diagnostics.
- [LandXML and DTM Guidance](../../../docs/landxml-dtm.md) — metric TIN import, current voxel surface measurement, four-view construction dashboard, cut/fill estimates and training designs.

- [Client Boundary](client-boundary.md) — ownership, transport, derived terrain, and local physics rules.
- [Launcher integration](../../../docs/launcher-integration.md) — external process ownership, session-scoped status/control and direct-launch compatibility.
- [Godot MCP Development Tool](godot-mcp.md) — connection checks, safe editor automation, and cross-layer boundaries.
- [Godot Motion Transport](motion-transport.md) — WebSocket handshake, JSON normalization, generation guards, input safety, and visual parity.
- [Validation Budget](validation-budget.md) — risk-based Agent checks, human-owned visual/runtime review, escalation triggers, and rerun limits.
- [Soil Release Visuals](soil-release-visuals.md) — stable deposit ledger, decorative release events, retired modes, and shared soil resources.

Before changing or extending client code, read `docs/godot-integration.md` and
the current protocol schemas. Do not copy React/Babylon scene code into the
Godot project.

2026-11-19: Formal SY135 uses the NEO mesh and imported pivot placement with the original SY135 physics and authority fixture. Legacy sy135neo product selection resolves to sy135. The original skin lives in assets/visual/archive. The standard bucket supports direct pins and the rigid coupler on all four product models. See [elevation guidance](../../../docs/elevation-guidance.md) for pin dimensions and measurement ownership.
