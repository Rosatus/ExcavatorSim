shader_type spatial;

// The diagnostic foundation surrounds the real terrain; it must never draw
// a false floor through the editable soil or under the authoritative surface.
uniform vec4 logical_rect;
uniform vec4 voxel_rect;
varying vec2 world_xz;

bool inside_rect(vec2 point, vec4 bounds) {
	return all(greaterThanEqual(point, bounds.xy)) && all(lessThan(point, bounds.zw));
}

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

void fragment() {
	if (inside_rect(world_xz, logical_rect) || inside_rect(world_xz, voxel_rect)) {
		discard;
	}
	ALBEDO = vec3(1.0);
	ROUGHNESS = 1.0;
}
