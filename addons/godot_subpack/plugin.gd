@tool
extends EditorPlugin

const POSITION_BOTTOM := 1
const NATIVE_CLASS := &"GodotSubpackEditorPlugin"
const LOG_PATH := "user://logs/godot_subpack.log"
const LOG_MAX_BYTES := 2 * 1024 * 1024
const LOG_ARCHIVE_COUNT := 3

var _native_plugin: RefCounted


func _enter_tree() -> void:
	_write_log("INFO", "Godot editor plugin bootstrap entered.")
	if not ClassDB.class_exists(NATIVE_CLASS) or not ClassDB.can_instantiate(NATIVE_CLASS):
		var message := "Native GDExtension class is unavailable. Check that the correct platform binary exists and can be loaded."
		_write_log("ERROR", message)
		return

	_native_plugin = ClassDB.instantiate(NATIVE_CLASS) as RefCounted
	if _native_plugin == null:
		var message := "Native GDExtension class could not be instantiated."
		_write_log("ERROR", message)
		return

	_native_plugin.call("activate", self, POSITION_BOTTOM)


func _exit_tree() -> void:
	if is_instance_valid(_native_plugin):
		_native_plugin.call("deactivate", self)
		_native_plugin = null
	_write_log("INFO", "Godot editor plugin bootstrap exited.")


func _write_log(level: String, message: String) -> void:
	var absolute_log_dir := ProjectSettings.globalize_path("user://logs")
	if DirAccess.make_dir_recursive_absolute(absolute_log_dir) != OK:
		return
	_rotate_log(ProjectSettings.globalize_path(LOG_PATH))

	var file := FileAccess.open(LOG_PATH, FileAccess.READ_WRITE)
	if file == null:
		file = FileAccess.open(LOG_PATH, FileAccess.WRITE)
	if file == null:
		return

	file.seek_end()
	var timestamp := Time.get_datetime_string_from_system(true, false) + "Z"
	file.store_line("%s [%s] [bootstrap] %s" % [timestamp, level, message.replace("\n", "\\n")])
	file.flush()


func _rotate_log(absolute_log_path: String) -> void:
	if not FileAccess.file_exists(absolute_log_path):
		return
	var current := FileAccess.open(absolute_log_path, FileAccess.READ)
	if current == null or current.get_length() < LOG_MAX_BYTES:
		return
	current = null

	for index in range(LOG_ARCHIVE_COUNT, 0, -1):
		var source := absolute_log_path if index == 1 else "%s.%d" % [absolute_log_path, index - 1]
		var target := "%s.%d" % [absolute_log_path, index]
		if FileAccess.file_exists(target):
			DirAccess.remove_absolute(target)
		if FileAccess.file_exists(source):
			DirAccess.rename_absolute(source, target)
