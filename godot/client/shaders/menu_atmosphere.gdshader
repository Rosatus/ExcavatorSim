shader_type canvas_item;
render_mode unshaded;

uniform sampler2D paused_scene : hint_screen_texture, repeat_disable, filter_linear_mipmap;
uniform vec4 navy : source_color = vec4(0.035, 0.067, 0.11, 1.0);
uniform vec4 slate : source_color = vec4(0.10, 0.16, 0.22, 1.0);

void fragment() {
	vec3 scene = textureLod(paused_scene, SCREEN_UV, 5.0).rgb;
	float light = clamp(0.85 - UV.x * 0.55 - UV.y * 0.45, 0.0, 1.0);
	vec3 surface = mix(navy.rgb, slate.rgb, light);
	COLOR = vec4(mix(surface, scene, 0.055), 1.0);
}
