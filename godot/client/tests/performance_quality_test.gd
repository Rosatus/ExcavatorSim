extends SceneTree

class EnvironmentStub extends VisualEnvironment:
	func _ready() -> void:
		pass

	func apply_profile(value: String) -> bool:
		profile = value
		return value in ["low", "balanced", "high"]

class ProfileConsumer extends Node:
	var profile := ""

	func set_quality_profile(value: String) -> bool:
		profile = value
		return value in ["low", "balanced", "high", "test"]

class TerrainConsumer extends Node:
	var test_mode := false

	func set_test_mode(value: bool) -> bool:
		test_mode = value
		return true

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func check(value: bool, message: String) -> void:
	if not value:
		failures.append(message)


func _run() -> void:
	# Exercise backend policy without pretending a headless viewport ran FSR.
	for scale in VisualQualityController.RENDER_SCALES:
		for mode in VisualQualityController.RECONSTRUCTION_MODES:
			var forward := VisualQualityController.resolve_reconstruction(mode, scale, "forward_plus", false)
			var expected := "fsr2" if mode == "fsr2" or (mode == "auto" and scale < 1.0) else ("fsr" if mode == "fsr1" and scale < 1.0 else "bilinear")
			check(forward["upscaler"] == expected and forward["fallback_reason"] == "", "Forward+ policy %s/%s" % [mode, scale])
			var mobile := VisualQualityController.resolve_reconstruction(mode, scale, "mobile", false)
			check(mobile["upscaler"] == ("fsr" if scale < 1.0 else "bilinear"), "Mobile fallback %s/%s" % [mode, scale])
			var compatibility := VisualQualityController.resolve_reconstruction(mode, scale, "gl_compatibility", false)
			check(compatibility["upscaler"] == "bilinear", "Compatibility fallback %s/%s" % [mode, scale])
			var headless := VisualQualityController.resolve_reconstruction(mode, scale, "forward_plus", true)
			check(headless["upscaler"] == "bilinear", "Headless fallback %s/%s" % [mode, scale])
	check(VisualQualityController.resolve_reconstruction("fsr2", 1.0, "mobile", false)["fallback_reason"] == "fsr2_requires_forward_plus", "native temporal request explains fallback")
	var host := Node.new()
	var environment := EnvironmentStub.new()
	environment.name = "VisualEnvironment"
	host.add_child(environment)
	var dressing := ProfileConsumer.new()
	dressing.name = "ConstructionSiteDressing"
	var terrain_root := Node.new()
	terrain_root.name = "TerrainRoot"
	host.add_child(terrain_root)
	terrain_root.add_child(dressing)
	var terrain := TerrainConsumer.new()
	terrain.name = "TerrainWorld"
	terrain_root.add_child(terrain)
	var feedback := ProfileConsumer.new()
	feedback.name = "MachineFeedback"
	host.add_child(feedback)
	var quality := VisualQualityController.new()
	quality.name = "VisualQualityController"
	quality.minimum_camera_far_m = 1500.0
	host.add_child(quality)
	root.add_child(host)
	var viewport_size := root.size
	var canvas_transform := root.canvas_transform
	var physics_rate := Engine.physics_ticks_per_second
	check(quality.apply_profile("performance"), "performance preset accepted by every consumer")
	check(environment.profile == "low" and dressing.profile == "low" and feedback.profile == "low", "performance uses ordinary low effects and feedback")
	check(not terrain.test_mode, "performance keeps normal terrain presentation")
	check(is_equal_approx(root.scaling_3d_scale, 0.75), "performance sets viewport to 75 percent")
	check(float(quality.get_quality_snapshot()["camera_far"]) == 1500.0, "large map far floor is retained")
	for scale in VisualQualityController.RENDER_SCALES:
		check(quality.set_render_scale(scale), "supported scale accepted: %s" % scale)
		check(is_equal_approx(root.scaling_3d_scale, scale), "viewport scale applied: %s" % scale)
		check(quality.profile == "performance", "independent scale retains effects preset")
	check(root.size == viewport_size and root.canvas_transform == canvas_transform, "3D scaling retains window and canvas geometry")
	check(Engine.physics_ticks_per_second == physics_rate, "scaling retains simulation frequency")
	check(not quality.set_render_scale(0.6) and not quality.set_render_scale(NAN), "invalid scales rejected")
	check(is_equal_approx(quality.render_scale, 0.5), "invalid scales preserve last valid scale")
	check(quality.apply_profile("high") and quality.render_scale == 1.0, "ordinary preset resets scale to native")
	check(quality.apply_profile("test") and terrain.test_mode and dressing.profile == "test", "test mode remains a separate terrain presentation")
	check(quality.apply_profile("performance") and not terrain.test_mode, "normal preset exits test terrain")
	check(quality.set_reconstruction_mode("fsr2"), "explicit FSR2 accepted")
	check(not quality.set_reconstruction_mode("invalid") and quality.reconstruction_mode == "fsr2", "invalid mode preserves request")
	check(quality.apply_profile("performance") and quality.reconstruction_mode == "fsr2", "preset preserves temporal preference")
	if DisplayServer.get_name() == "headless":
		check(quality.upscaler == "bilinear", "headless capture does not claim GPU FSR")
	var capture := PerformanceCapture.new()
	capture.name = "PerformanceCapture"
	host.add_child(capture)
	check(capture.start_capture("user://performance-quality-test"), "capture can start without a simulation world")
	check(capture._metadata.get("visual_quality", {}).get("render_scale", 0.0) == 0.75, "initial metadata records render scale")
	check(capture._contexts[0].get("visual_quality", {}).get("profile", "") == "performance", "context records effective preset")
	quality.set_render_scale(0.67)
	capture._sample_context(Time.get_ticks_usec())
	check(capture._contexts[-1]["visual_quality"]["render_scale"] == 0.67, "context tracks subsequent scale changes")
	check(capture._contexts[-1]["visual_quality"].has("upscaler"), "context identifies actual upscaler")
	check(capture._metadata["visual_quality"]["reconstruction_mode"] == "fsr2", "metadata includes requested reconstruction")
	check(capture._contexts[-1]["visual_quality"]["reconstruction_mode"] == "fsr2", "context includes requested reconstruction")
	check(capture._contexts[-1]["visual_quality"]["fallback_reason"] == quality.fallback_reason, "context includes fallback reason")
	check(capture.stop_capture(), "capture serializes quality metadata")
	DirAccess.remove_absolute(capture.last_path)
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://performance-quality-test"))
	host.queue_free()
	await process_frame
	if failures.is_empty():
		print("performance_quality_test: PASS")
	else:
		for message in failures:
			push_error(message)
	quit(0 if failures.is_empty() else 1)
