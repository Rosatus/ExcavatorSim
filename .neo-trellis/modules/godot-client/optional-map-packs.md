# Optional map packs

Confirmed distribution requirement (2026-11-05): Launcher releases include
construction.pck and urban.pck at runtime/game/maps beside runtime/game/ExcavatorSim.exe.
Launcher assembly checks both map packs and includes their hashes in the release
manifest. This preserves MapCatalog's executable-relative maps lookup; embedded
game PCK export alone does not distribute the optional maps.

Training perimeter update (2026-11-04): `VoxelWorkZoneBoundary` now creates
four flat yellow ground lines (no collision, posts or walls), replacing the
former five raised wall-like meshes and entrance gap. Training grade is flat
through the voxel zone and its 6 m surroundings, with a 4 m smooth transition
to distant terrain. This uses training TerrainState/presentation data only;
independent map layouts and starter-pit generators retain their own grades.
Training exterior collision is owned by TerrainWorld and follows the active
native/fallback surface; optional maps hide the training world before `_ready`
so they do not inherit this support. See client-boundary.md for the ownership
and native-region coverage correction.

Training dressing uses shared procedural meshes/materials: connected striped
barriers, pennant stakes, reflective cones, hollow concrete pipes, triangular
warning signs and faceted aggregate mounds. The six pipes use two rows at
2.8 m spacing and 1 m between columns, aligned along Z, outside the voxel
footprint. They remain visual-only and obey existing quality category/shadow
budgets. `dressing_geometry_test.gd` checks bores, winding, parts, placement
separation and profile behavior; appearance is human-reviewed.

Construction source assets live in the independent `godot/worldbuilding/construction` project, never inside the client asset tree. Scoped LFS rules cover its binary source files. Runtime data uses `res://maps/construction/`; the optional pack must not override host settings, addons or global script classes.

`MapCatalog` mounts `<executable-directory>/maps/construction.pck` with replacement disabled (editor: `godot/dist/maps`). Main-scene `main_map.gd` configures the chosen map before child initialization. Switching reloads the scene with a retained model ID and clears SceneTree menu pause; missing packs leave training usable. UI confirmation follows the same ownership policy as destructive model/reset actions.

A map may pin the product sun hour by setting `sun_time_hours` on its scene root node (urban sets `12.0` for noon); absent metas keep `VisualEnvironment.FIXED_DAYTIME_HOURS` (10:30). `main_map.gd` pushes it via `set_daytime_hours` before `VisualEnvironment._ready`, so the pinned hour also survives later quality-profile re-applies; the map's own `WorldEnvironment` stays preview-only and is still stripped at load.

Loaded optional maps set `VisualQualityController.minimum_camera_far_m` to
1500 m, matching the workbench preview cameras. All quality changes retain
this floor; camera orbit zoom limits still use the original profile distances.
Training retains its profile far planes. Construction small/mid props use
400/600 m visibility ranges in their source prefabs and authoring tool.
Validate packed maps and profile transitions with `map_view_distance_test.gd`.

Urban's spawn is on the filled voxel strip at (37.351578, 1.1, 29.245409),
heading 90 degrees toward world -X. Spawn markers store ground height, not
the settled chassis origin. The former startup-only wait for the initial
collision ticket is superseded (2026-11-03): model switching created a new body
before resetting soil and bypassed that wait. Static-map chassis now configure
synchronously but remain frozen until the current voxel generation's initial
ticket and actual collision coverage within a fixed 6 m spawn margin are ready.
The grid is clipped to the voxel zone plus its support apron, samples at most
1 m apart, and requires hits on the current terrain rather than props or retired
terrain. Spawns outside the zone still wait when their margin overlaps it.
Entirely disjoint static ground bypasses the voxel wait.

`spawn_support_pending` is separate from lifecycle enabled/paused: it freezes
gravity and suspends actuator processing. Initial activation, model changes,
resets and generation changes all re-arm it; a newer request cannot reuse an
old generation's receipt. Reset regenerates soil before resetting the chassis;
model changes re-arm after soil regeneration in the same synchronous request.
The machine may be visible while waiting, but cannot fall. Failed support stays
frozen and exposes a contract error. `voxel_spawn_gate_test.gd` delays readiness
deliberately, rejects receipts without collision, checks tracked/wheeled model
switches and pending replacements, and verifies stable support after release
using municipal-strip geometry without the optional art pack.

Urban's strip is 63.2 by 5.55 m, centred at (55.4, 1.1, 30.225):
X 23.8..87, Z 27.45..33. It extends 47.4 m toward the spawn's rear (+X).
The ground shader cutout and four collision-frame shapes match these bounds.
`trim_spline_tiles.gd` clips sidewalk surface triangles against all four
rectangle edges, retaining the road material surface. Clearing removes whole
hedge/planter instances (including collisions) and corresponding foliage;
building modules and all 378 foundations remain. The existing roadwork-barrier
row stays at Z 19.2705, with 40 added panels extending its endpoint by 47.4 m.

Construction enables finite voxel excavation only when `WorkArea/ExcavationArea` opts in with status `voxel`; urban uses the same marker for its municipal-trench strip. Configure an independent `VoxelZoneLayout` before the work zone initializes; the cutter and authority consume that same layout for sampling, clipping, native edit coordinates, deposit and collision queries. Never mutate the training static defaults. Hide training meshes and remove its walls/foundation on construction. Imported ground owns collisions outside the pit; the map ground creates control-map holes only when the host explicitly sets `excavation_enabled`, so standalone workbench previews and older hosts retain solid ground. Map grounds need not be Terrain3D: urban's `Ground` is a plain `StaticBody3D` slab that disables its full-slab shape and enables four frame shapes around the hole, and it exposes a duck-typed `collision` RID accessor for the shared client code. `JoltChassisTrackRuntime` accepts readiness-gated voxel hits before checking the explicit static-map root and never falls back to the training heightfield on construction. Missing/older maps without an opted-in area remain driving-only. Static-map capacity is 32768 Jolt bodies because the source uses more than 22000.

Root-scene reloads retire scene nodes while autoloads survive. CAN must rebind presentation/chassis to the current scene and must not sample detached frames. Model/reset on the driving map must not resurrect training colliders. Product Sky3D stays the single runtime environment; the pack sky is for the independent workbench.

Map menu names are 土方工地 (construction) and 市政施工 (urban). OperatorUI
must not reapply an already-selected OS window mode during scene reload:
maximized windows count as windowed, and their size/position must survive.
Urban wind phase uses MODEL_MATRIX for local vertices, never INV_VIEW_MATRIX;
the pack builder checks flag, foliage and tarp graphs before publishing, and
the client pack test verifies the actual packed shader code. Rebuild both
runtime pack copies and restart the client after wind resource changes.

The optional `WorkArea/SpawnPoint` marker in the map supplies a world-space ground position and absolute chassis yaw. Main-map initialization resolves it after the map enters the tree, before the chassis initializes. Static-map spawning adds descriptor hull clearance/support sag above that ground elevation; it does not add the training rig's yaw a second time. Maps without the marker retain the origin default. Switching, resetting and changing models reuse the marker. `WorkArea/ExcavationArea` warning lines are map-optional dressing: construction keeps four non-colliding ground lines with no posts/walls; the urban strip carries none. The 18×28 m terrain has a 1.5 m protected perimeter to cover the coarse Terrain3D hole-grid seam. The starter soil profile is a `VoxelPitGenerator` surface parameterized by `WorkArea/ExcavationArea` meta `starter_pit_depth_m` (absent or 0 keeps a level surface at the area marker elevation, as on training) and `starter_pit_axis_x` (true rotates the profile so the pit occupies the local -X half instead of -Z). Construction sets 1.5 m: the approach half (local -Z, the spawn side) is a foundation pit reached by a gentle constant-grade full-width ramp; side walls and the midline dig face are cut-steep; the far half stays at grade as the remaining dig area. Urban sets 0 m: the entire strip starts filled to grade, including the former western trench. Cut processing clips to the finite voxel volume; a bucket sweep crossing the strip boundary must not be rejected as a whole. Unloading outside the receiving region drains through the accounted export sink without creating a pile. Below-grade soil is tinted as subsoil relative to the original grade datum, not the generated profile. Reset regenerates the same starter profile, retires previous voxel readiness and clears soil accounting. Status reads after scene detachment return an unavailable identity transform instead of querying a retired Node3D's global transform.

Focused checks: `map_switch_test.gd` with `-- --without-map-packs`, followed by `construction_pack_test.gd` after building the real pack. Source dependency audit includes binary resources; text-only path replacement misses materials inside `.res` meshes. Build uses the same pinned engine/import format as the host. Human review owns visual appearance and driving feel.

Texture budgets must cover GLB-extracted images as well as copied source textures. The build normalizes sidecars before/after import using `tools/prepare_construction_textures.py`; new textures default to 1024, decals are capped at 1024, and other explicit limits are retained. Preserve source pixels. Several individually valid 8K decal textures can overflow the shared renderer atlas; headless loading does not exercise this failure. For this regression, the real-pack rendered check must report positive draw calls and no rendering errors; first-frame timing is not a cold-start or editor-debugger guarantee.


Automatic map excavation must pass the operator/Jolt query path: BucketProxySweeper validates the explicit map root and its static (0,0) collision identity, while ExcavationWorld compares tick/epoch/revision to the current chassis snapshot. Never compare a map query to the disabled training TerrainCollider/TerrainState. Test via actual equipment commands after reset, not only direct soil-authority calls.

Terrain3D control holes erase adjacent triangles and VoxelTerrain bounds round to mesh blocks. Visual soil/native-ground seams therefore clip fragments against the same semantic XZ rectangle; collision control holes remain separate native data. The finite soil generator includes a hidden immutable 1 m collision apron outside the editable domain to bridge native heightmap-hole expansion. The four warning lines retain the semantic perimeter. Validate rays immediately inside/outside all four edges plus real rendered shader uniforms and screenshots; control-map point tests alone miss this seam regression.


Track support accepts the immutable 1 m apron outside the semantic soil rectangle
only when the hit point's own canonical collision block is ready. Initial surface
readiness registers the apron blocks as well as the interior. This does not
expand `owns_world_xz`, editable soil bounds or excavation authorization.

`WorkArea/ExcavationArea` meta `editable_inset_m` overrides the default 1.5 m
protected perimeter per map; the urban strip sets 0.3 m so the whole bucket
sweep fits inside its 5.55 m width. The urban strip grade is the sidewalk slab
top (~1.10 m): `ExcavationArea.position.y = 1.1`, with the initial soil level
across the whole strip. Building plinth visuals (`BuildingPlinths` MultiMesh, 378 ground-
floor skirt instances) are mirrored by a generated `BuildingPlinthsCollision`
StaticBody3D with one `CollisionShape3D` per instance sharing 38 BoxShapes;
the collider's transform carries the plinth rotation and the box carries the
basis-column extents, so regenerating must decode `MultiMesh.buffer` rows as
(row0|ox, row1|oy, row2|oz) and compare world AABBs. Plinths legitimately
overlap the strip's north edge (digging stops at foundations); keep them out
of the trench's dug half. Voxel-profile probes must ignore hits that are not
`zone.terrain` — authored props (pylons, plinths) occlude rays inside the strip.
