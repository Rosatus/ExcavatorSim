# Terrain3D provenance

- Upstream: https://github.com/TokisanGames/Terrain3D
- Local package version: 1.0.2 (`plugin.cfg`)
- License: MIT (`LICENSE.txt`)
- Integration role: derived Godot terrain rendering and optional collision
- Logical authority: `TerrainState` / `BucketSoilState`, not Terrain3D

The package was supplied locally by the project user. The current temporary
visual baseline intentionally reuses the official demo's four ground textures,
RockA/B/C meshes, grass particle scene, and extracted material configuration.
Unrelated demo gameplay, UI, navigation, and height data are not packaged.
ExcavatorSim still owns the height/control maps and logical terrain; demo terrain
heights are not imported into `TerrainState`.

The four copied textures in `assets/terrain/textures/` have independent resource
UIDs. Preserve the demo originals' UIDs and references; copying their `.import`
UIDs into the product copies produces duplicate-UID editor warnings.

With the custom Godot 4.7.2 build, the supplied Terrain3D 1.0.2 native DLL calls
the deprecated RenderingServer `instance_reset_physics_interpolation()` during
initialization. The call originates inside the binary when Terrain3D enters the
tree, not in `terrain3d_adapter.gd`. Resolving this compatibility warning requires
a compatible native plugin update/rebuild; do not suppress engine warnings globally.

Godot may create temporary hot-reload DLL copies named `~*.TMP` in `bin/`.
Those files are editor runtime artifacts and are excluded from source control.
