shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled;

// Triangle ribbons, expanded in clip space: UV.x is side, UV.y full pixels.
// NORMAL carries the segment tangent, not a lighting normal.
void vertex() {
	vec4 view_point = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	vec4 clip = PROJECTION_MATRIX * view_point;
	vec4 tangent = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(NORMAL, 0.0);
	vec2 projected = tangent.xy * clip.w - clip.xy * tangent.w;
	vec2 screen_direction = projected * VIEWPORT_SIZE;
	float magnitude = length(screen_direction);
	vec2 perpendicular = magnitude > 0.00001 ? vec2(-screen_direction.y, screen_direction.x) / magnitude : vec2(1.0, 0.0);
	clip.xy += perpendicular * UV.x * UV.y / VIEWPORT_SIZE * clip.w;
	POSITION = clip;
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ALPHA = COLOR.a;
}
