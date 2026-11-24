# Project map

## Knowledge scopes

Start with the module entry for the code you are working on, then read its
applicable contracts. [routes.json](routes.json) is the machine authority for
the code scopes below. Verify implementation facts against current code.

| Knowledge | Code paths | Scope |
|---|---|---|
| [Backend](modules/backend/index.md) | backend/, protocol/, assets/ | Backend implementation; shared protocol and asset constraints also apply outside backend ownership |
| [Godot client](modules/godot-client/index.md) | godot/client/, docs/godot-integration.md, docs/tooth-ground-clearance.md | Client implementation and integration contracts |
| [CAN gateway](modules/can-gateway.md) | tools/can_gateway/, docs/can-producer-session.md | CAN projection, producer lifecycle and per-model calibration migration |
| [External CAN tools](modules/external-can-tools.md) | docs/launcher-integration.md | Launcher/Adapter repository navigation and local integration boundary |
| [Release tooling](modules/release-tooling.md) | tools/build_release_dist.ps1, tools/build_gateway_dist.ps1, tools/build_manifest.py, tools/godot_voxel_toolchain.*, tools/package_linux_release.sh, related tools/tests/, docs/release-candidate.md | Pinned toolchain, isolated builds, staged installation and release manifests |

External repositories are outside this project's ownership: `C:/code/launcher`,
its independent `tools/can_adapter`. The retired `tools/can_replay` directory remains only because physical deletion was blocked; it is not a runtime dependency. Start with the external
tools entry above, then the Launcher knowledge map. Local routes do not claim those
repositories or the workspace junctions as ExcavatorSim source.

Paths outside these routes are not yet mapped; inspect their relevant entry
points and extend the map and routes together when their scope is established.

## Requirements and historical evidence

- [Active PRDs](prds/active/): load only the PRD identified by the current task.
- [Archived PRDs](prds/archive/): completed or retired requirement records.
- [Workspace history](history/workspace/) and [task evidence](history/tasks/):
  consult when historical context is needed; they do not authorize task resumption.
- [Historical thinking guides](history/guides/index.md): optional reference,
  not current project contracts and not a code scope to route automatically.

Current contracts remain binding. Historical task plans do not automatically
become contracts. Import provenance is retained under migration/ and is only
needed for migration audits or cleanup, using .neo-trellis/skills/migrate.md.

Current distribution: `C:/code/launcher/dist/ExcavatorLauncher-r26`; next r27. Full rebuild includes fence v2.1 upper-heading front plane, 0.5m grid with 2/3px ribbons, activation feedback and HUD pop fix. ICT r17 and both map packs retained. 151 hashes, source/export parity and packaged telemetry/stop smoke passed; rendered/hardware acceptance remains separate.
