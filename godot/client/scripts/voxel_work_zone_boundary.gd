class_name VoxelWorkZoneBoundary
extends Node3D

const WorkZoneConfig = preload("res://scripts/voxel_work_zone_config.gd")
const LINE_HEIGHT_M := 0.02
const LINE_WIDTH_M := 0.15


func _ready() -> void:
	build_boundary()


func build_boundary() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var center := WorkZoneConfig.ORIGIN_WORLD
	var size := WorkZoneConfig.SIZE_WORLD_M
	# Paint-like perimeter cues only: machines may cross every edge freely.
	var line_y := WorkZoneConfig.INITIAL_SURFACE_Y + LINE_HEIGHT_M
	_add_segment("WestBoundaryLine", Vector3(WorkZoneConfig.MIN_WORLD.x, line_y, center.z), Vector3(LINE_WIDTH_M, LINE_HEIGHT_M, size.z))
	_add_segment("EastBoundaryLine", Vector3(WorkZoneConfig.MAX_WORLD.x, line_y, center.z), Vector3(LINE_WIDTH_M, LINE_HEIGHT_M, size.z))
	_add_segment("NorthBoundaryLine", Vector3(center.x, line_y, WorkZoneConfig.MAX_WORLD.z), Vector3(size.x, LINE_HEIGHT_M, LINE_WIDTH_M))
	_add_segment("SouthBoundaryLine", Vector3(center.x, line_y, WorkZoneConfig.MIN_WORLD.z), Vector3(size.x, LINE_HEIGHT_M, LINE_WIDTH_M))


func _add_segment(node_name: String, world_position: Vector3, size: Vector3) -> void:
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = node_name
	mesh_instance.position = world_position
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var box := BoxMesh.new()
	box.size = size
	mesh_instance.mesh = box
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("d89b36")
	material.roughness = 0.85
	box.material = material
	add_child(mesh_instance)
