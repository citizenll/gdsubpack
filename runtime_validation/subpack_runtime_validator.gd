extends Node

const SUBPACK_RUNTIME_SCRIPT := "res://addons/godot_subpack_runtime/subpack_runtime.gd"
const DEFAULT_MANIFEST_PATH := "res://subpacks/subpack_manifest.json"


func _ready() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	var result := _run_validation(args)
	print(JSON.stringify(result))
	get_tree().quit(0 if bool(result.get("ok", false)) else 1)


func _parse_args(raw_args: PackedStringArray) -> Dictionary:
	var result := {
		"main_pack": "",
		"manifest": DEFAULT_MANIFEST_PATH,
		"load_packs": PackedStringArray(),
		"expect_main_resources": PackedStringArray(),
		"expect_main_scenes": PackedStringArray(),
		"expect_subpack_resources": PackedStringArray(),
		"expect_subpack_scenes": PackedStringArray(),
	}

	var i := 0
	while i < raw_args.size():
		var arg := String(raw_args[i])
		if arg == "--main-pack" and i + 1 < raw_args.size():
			result["main_pack"] = String(raw_args[i + 1])
			i += 2
			continue
		if arg == "--manifest" and i + 1 < raw_args.size():
			result["manifest"] = String(raw_args[i + 1])
			i += 2
			continue
		if arg == "--load-pack" and i + 1 < raw_args.size():
			var values: PackedStringArray = result["load_packs"]
			values.append(String(raw_args[i + 1]))
			result["load_packs"] = values
			i += 2
			continue
		if arg == "--expect-main-resource" and i + 1 < raw_args.size():
			var values: PackedStringArray = result["expect_main_resources"]
			values.append(String(raw_args[i + 1]))
			result["expect_main_resources"] = values
			i += 2
			continue
		if arg == "--expect-main-scene" and i + 1 < raw_args.size():
			var values: PackedStringArray = result["expect_main_scenes"]
			values.append(String(raw_args[i + 1]))
			result["expect_main_scenes"] = values
			i += 2
			continue
		if arg == "--expect-subpack-resource" and i + 1 < raw_args.size():
			var values: PackedStringArray = result["expect_subpack_resources"]
			values.append(String(raw_args[i + 1]))
			result["expect_subpack_resources"] = values
			i += 2
			continue
		if arg == "--expect-subpack-scene" and i + 1 < raw_args.size():
			var values: PackedStringArray = result["expect_subpack_scenes"]
			values.append(String(raw_args[i + 1]))
			result["expect_subpack_scenes"] = values
			i += 2
			continue
		i += 1

	return result


func _run_validation(args: Dictionary) -> Dictionary:
	var errors: Array[String] = []
	var loaded_packs: Array[String] = []
	var checked_main_resources: Array[String] = []
	var checked_main_scenes: Array[String] = []
	var checked_subpack_resources: Array[String] = []
	var checked_subpack_scenes: Array[String] = []

	var main_pack := String(args.get("main_pack", ""))
	if not main_pack.is_empty():
		if not ProjectSettings.load_resource_pack(main_pack, true, 0):
			errors.append("Failed to load main pack: %s" % main_pack)

	var manager: Object = _create_manager()
	if manager == null:
		errors.append("SubpackRuntime script is unavailable.")
		return {
			"ok": false,
			"errors": errors,
			"loaded_packs": loaded_packs,
			"checked_main_resources": checked_main_resources,
			"checked_main_scenes": checked_main_scenes,
			"checked_subpack_resources": checked_subpack_resources,
			"checked_subpack_scenes": checked_subpack_scenes,
		}

	var manifest_path := String(args.get("manifest", ""))
	if manifest_path.is_empty():
		manifest_path = DEFAULT_MANIFEST_PATH

	if not bool(manager.call("load_manifest", manifest_path)):
		errors.append("Failed to load manifest: %s" % manifest_path)
		return {
			"ok": false,
			"errors": errors,
			"loaded_packs": loaded_packs,
			"checked_main_resources": checked_main_resources,
			"checked_main_scenes": checked_main_scenes,
			"checked_subpack_resources": checked_subpack_resources,
			"checked_subpack_scenes": checked_subpack_scenes,
		}

	for path in PackedStringArray(args.get("expect_main_resources", PackedStringArray())):
		checked_main_resources.append(path)
		if not ResourceLoader.exists(path):
			errors.append("Main pack is missing expected resource: %s" % path)
			continue
		var resource := ResourceLoader.load(path)
		if resource == null:
			errors.append("Failed to load main pack resource: %s" % path)

	for path in PackedStringArray(args.get("expect_main_scenes", PackedStringArray())):
		checked_main_scenes.append(path)
		var scene := _load_scene_resource(path)
		if scene == null:
			errors.append("Failed to load main pack scene: %s" % path)

	for path in PackedStringArray(args.get("expect_subpack_resources", PackedStringArray())):
		checked_subpack_resources.append(path)
		if ResourceLoader.exists(path):
			errors.append("Subpack resource leaked into main pack before mount: %s" % path)

	for path in PackedStringArray(args.get("expect_subpack_scenes", PackedStringArray())):
		checked_subpack_scenes.append(path)
		if _scene_resource_exists(path):
			errors.append("Subpack scene leaked into main pack before mount: %s" % path)

	for pack_name in PackedStringArray(args.get("load_packs", PackedStringArray())):
		if not bool(manager.call("load_subpack_with_dependencies", pack_name)):
			errors.append("Failed to load subpack with dependencies: %s" % pack_name)
			continue
		loaded_packs.append(pack_name)

	for path in PackedStringArray(args.get("expect_subpack_resources", PackedStringArray())):
		if not ResourceLoader.exists(path):
			errors.append("Missing expected resource: %s" % path)
			continue
		var resource := ResourceLoader.load(path)
		if resource == null:
			errors.append("Failed to load expected resource: %s" % path)

	for path in PackedStringArray(args.get("expect_subpack_scenes", PackedStringArray())):
		var scene_resource: Resource = _load_scene_resource(path)
		if scene_resource == null:
			errors.append("Failed to load expected scene: %s" % path)
			continue
		if scene_resource is PackedScene:
			var packed_scene: PackedScene = scene_resource
			var instance: Node = packed_scene.instantiate()
			if instance == null:
				errors.append("Failed to instantiate expected scene: %s" % path)
			else:
				instance.free()

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"loaded_packs": loaded_packs,
		"checked_main_resources": checked_main_resources,
		"checked_main_scenes": checked_main_scenes,
		"checked_subpack_resources": checked_subpack_resources,
		"checked_subpack_scenes": checked_subpack_scenes,
	}


func _create_manager() -> Object:
	var script := load(SUBPACK_RUNTIME_SCRIPT)
	if script == null:
		return null
	return script.new()


func _scene_resource_exists(path: String) -> bool:
	return ResourceLoader.exists(path) or ResourceLoader.exists(path + ".remap")


func _load_scene_resource(path: String) -> Resource:
	var resource: Resource = load(path)
	if resource != null:
		return resource
	return load(path + ".remap")
