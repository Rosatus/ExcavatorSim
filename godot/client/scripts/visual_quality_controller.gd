class_name VisualQualityController
extends Node

const PROFILES := {
	"test": {"particles": 0, "camera_far": 80.0, "shadows": false, "site_cues": 0, "site_shadows": false, "audio_loops": 1, "audio_voices": 2},
	"performance": {"particles": 500, "camera_far": 80.0, "shadows": false, "site_cues": 14, "site_shadows": false, "audio_loops": 1, "audio_voices": 2},
	"low": {"particles": 500, "camera_far": 80.0, "shadows": false, "site_cues": 14, "site_shadows": false, "audio_loops": 1, "audio_voices": 2},
	"balanced": {"particles": 1800, "camera_far": 140.0, "shadows": true, "site_cues": 28, "site_shadows": true, "audio_loops": 3, "audio_voices": 4},
	"high": {"particles": 4200, "camera_far": 220.0, "shadows": true, "site_cues": 45, "site_shadows": true, "audio_loops": 3, "audio_voices": 6},
}
const RENDER_SCALES := [1.0, 0.85, 0.75, 0.67, 0.5]

@export var profile := "balanced"
@export var target_fps := 60
## Large optional maps must retain their skyline across quality changes.
var minimum_camera_far_m := 0.0
var render_scale := 1.0
var upscaler := "bilinear"

var last_error := ""
var _applied := false


func _ready() -> void:
	if not apply_profile(profile):
		apply_profile("balanced")


func apply_profile(profile_name: String) -> bool:
	if not PROFILES.has(profile_name):
		last_error = "unknown_quality_profile"
		return false
	var settings: Dictionary = PROFILES[profile_name]
	var test_ground := profile_name == "test"
	var environment := get_node_or_null("../VisualEnvironment") as VisualEnvironment
	if is_inside_tree() and environment == null:
		_applied = false
		last_error = "visual_environment_unavailable"
		return false
	var bounded_profile := "low" if profile_name in ["test", "performance"] else profile_name
	if environment != null and not environment.apply_profile(bounded_profile):
		_applied = false
		last_error = "visual_environment_profile_failed"
		return false
	profile = profile_name
	var camera := get_node_or_null("../Camera3D") as CameraRig
	if camera != null:
		camera.far = maxf(float(settings["camera_far"]), minimum_camera_far_m)
		camera.set_quality_distance_for_test(float(settings["camera_far"]) * 0.1)
	var effects := get_node_or_null("../SoilEffects") as SoilEffects
	if effects != null:
		effects.set_emission_enabled(not test_ground)
		effects.set_budget(int(settings["particles"]))
	var site_dressing := get_node_or_null("../TerrainRoot/ConstructionSiteDressing")
	var dressing_profile := "low" if profile_name == "performance" else profile_name
	if site_dressing != null and site_dressing.has_method("set_quality_profile") and not bool(site_dressing.call("set_quality_profile", dressing_profile)):
		_applied = false
		last_error = "site_dressing_profile_failed"
		return false
	var feedback := get_node_or_null("../MachineFeedback")
	if feedback != null and feedback.has_method("set_quality_profile") and not bool(feedback.call("set_quality_profile", bounded_profile)):
		_applied = false
		last_error = "feedback_profile_failed"
		return false
	# TerrainWorld coordinates fallback synchronization and the native visibility
	# commit. Driving its two renderers independently can expose a stale or empty
	# surface between Test Grid transitions.
	var terrain_world := get_node_or_null("../TerrainRoot/TerrainWorld")
	if terrain_world != null and terrain_world.has_method("set_test_mode") and not bool(terrain_world.call("set_test_mode", test_ground)):
		_applied = false
		last_error = "terrain_presentation_profile_failed"
		return false
	Engine.max_fps = target_fps
	set_render_scale(default_render_scale(profile_name))
	_applied = true
	last_error = ""
	return true


static func default_render_scale(profile_name: String) -> float:
	return 0.75 if profile_name == "performance" else 1.0


## Only the 3D viewport buffer is scaled; canvas/UI and window size stay native.
## Spatial FSR is available on RenderingDevice backends. Compatibility and
## headless use the explicit bilinear fallback rather than claiming FSR ran.
func set_render_scale(value: float) -> bool:
	if not is_finite(value) or not RENDER_SCALES.has(value):
		last_error = "unsupported_render_scale"
		return false
	render_scale = value
	upscaler = "bilinear"
	if is_inside_tree():
		var viewport := get_viewport()
		var spatial_fsr := value < 1.0 and DisplayServer.get_name() != "headless" \
			and RenderingServer.get_current_rendering_method() in ["forward_plus", "mobile"]
		viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if spatial_fsr else Viewport.SCALING_3D_MODE_BILINEAR
		viewport.scaling_3d_scale = value
		upscaler = "fsr" if viewport.scaling_3d_mode == Viewport.SCALING_3D_MODE_FSR else "bilinear"
	last_error = ""
	return true


func get_quality_snapshot() -> Dictionary:
	var settings: Dictionary = PROFILES.get(profile, {})
	return {
		"profile": profile,
		"effects_profile": "low" if profile in ["performance", "test"] else profile,
		"render_scale": render_scale,
		"upscaler": upscaler,
		"target_fps": target_fps,
		"particles": int(settings.get("particles", 0)),
		"camera_far": maxf(float(settings.get("camera_far", 0.0)), minimum_camera_far_m),
		"shadows": bool(settings.get("shadows", false)),
		"site_cues": int(settings.get("site_cues", 0)),
		"site_shadows": bool(settings.get("site_shadows", false)),
		"audio_loops": int(settings.get("audio_loops", 0)),
		"audio_voices": int(settings.get("audio_voices", 0)),
		"test_ground": profile == "test",
		"applied": _applied,
		"last_error": last_error,
	}
