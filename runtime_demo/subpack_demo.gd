extends Control

const SUBPACK_RUNTIME_SCRIPT := preload("res://addons/godot_subpack_runtime/subpack_runtime.gd")
const DEMO_REMOTE_MANIFEST_URL := "https://oss.godots.app/godot-exporter/subpack/runtime-demo/latest/subpack_manifest.json"
const KNOWN_RESOURCES := [
	{
		"pack": "pack1",
		"path": "res://pack1/town.mp3",
		"kind": "audio",
		"label": "pack1 / town.mp3",
	},
	{
		"pack": "pack2",
		"path": "res://pack2/Snipaste_2026-01-07_18-38-10.png",
		"kind": "texture",
		"label": "pack2 / PNG",
	},
	{
		"pack": "pack2",
		"path": "res://pack2/微信小游戏-橙色.svg",
		"kind": "texture",
		"label": "pack2 / SVG",
	},
]

var _runtime
var _status_list: VBoxContainer
var _resource_preview: HBoxContainer
var _summary_label: Label
var _audio_player: AudioStreamPlayer
var _running := false
var _status_min_width := 520.0


func _ready() -> void:
	_build_ui()
	run_demo()


func run_demo() -> void:
	_run_demo_async(_get_remote_manifest_url())


func run_remote_demo() -> void:
	_run_demo_async(_get_remote_manifest_url(DEMO_REMOTE_MANIFEST_URL))


func _run_demo_async(remote_manifest_url: String = "") -> void:
	if _running:
		return
	_running = true
	_clear_results()

	_runtime = SUBPACK_RUNTIME_SCRIPT.new()
	if not remote_manifest_url.is_empty():
		_append_status("正在从远程清单加载: %s" % remote_manifest_url, true)
		if not await _runtime.load_remote_manifest(remote_manifest_url):
			_append_runtime_events()
			_append_status("远程分包清单读取失败: %s" % remote_manifest_url, false)
			_summary_label.text = "Remote Manifest: 读取失败"
			_running = false
			return
	elif not _runtime.load_manifest():
		_append_runtime_events()
		_append_status("未找到分包清单。请先导出到 dist/subpacks，或在发行包旁放置 subpacks/subpack_manifest.json。", false)
		_summary_label.text = "Manifest: 读取失败"
		_running = false
		return

	var manifest_path: String = _runtime.get_loaded_manifest_path()
	var pack_names: PackedStringArray = _runtime.get_pack_names()
	_summary_label.text = "%s: %s\nDeclared packs: %s" % ["Remote Manifest" if not remote_manifest_url.is_empty() else "Manifest", remote_manifest_url if not remote_manifest_url.is_empty() else manifest_path, ", ".join(pack_names)]
	_append_runtime_events()
	_append_status("清单加载完成: %s" % manifest_path, true)

	for pack_name in pack_names:
		var ok: bool = await _runtime.ensure_subpack_with_dependencies(pack_name)
		_append_runtime_events()
		_append_status("分包 %s 加载结果: %s" % [pack_name, "OK" if ok else "FAILED"], ok)

	if remote_manifest_url.is_empty():
		_report_existing_pack_files_not_in_manifest(manifest_path, pack_names)
	_use_known_resources(pack_names)
	_running = false


func _build_ui() -> void:
	anchors_preset = PRESET_FULL_RECT

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	add_child(margin)

	var layout := VBoxContainer.new()
	layout.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	layout.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_theme_constant_override("separation", 12)
	margin.add_child(layout)

	var title := Label.new()
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.text = "Godot分包插件 运行时加载 Demo"
	title.add_theme_font_size_override("font_size", 22)
	layout.add_child(title)

	_summary_label = Label.new()
	_summary_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_summary_label.custom_minimum_size.x = _status_min_width
	_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(_summary_label)

	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 8)
	layout.add_child(actions)

	var reload_button := Button.new()
	reload_button.text = "重新加载分包"
	reload_button.pressed.connect(run_demo)
	actions.add_child(reload_button)

	var replay_button := Button.new()
	replay_button.text = "播放 pack1 音频"
	replay_button.pressed.connect(_play_audio)
	actions.add_child(replay_button)

	var remote_button := Button.new()
	remote_button.text = "加载远程分包"
	remote_button.pressed.connect(run_remote_demo)
	actions.add_child(remote_button)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_child(scroll)

	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.custom_minimum_size.x = _status_min_width
	content.add_theme_constant_override("separation", 12)
	scroll.add_child(content)

	_status_list = VBoxContainer.new()
	_status_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_list.custom_minimum_size.x = _status_min_width
	_status_list.add_theme_constant_override("separation", 6)
	content.add_child(_status_list)

	_resource_preview = HBoxContainer.new()
	_resource_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_resource_preview.add_theme_constant_override("separation", 12)
	content.add_child(_resource_preview)

	_audio_player = AudioStreamPlayer.new()
	add_child(_audio_player)


func _report_existing_pack_files_not_in_manifest(manifest_path: String, declared_packs: PackedStringArray) -> void:
	var manifest_dir := manifest_path.get_base_dir()
	var dir := DirAccess.open(manifest_dir)
	if dir == null:
		return

	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		var extension := file_name.get_extension().to_lower()
		if not dir.current_is_dir() and extension in ["pck", "bin"]:
			var pack_name := file_name.get_basename()
			if not declared_packs.has(pack_name):
				_append_status(
					"%s 存在于 %s，但当前清单未声明它；重新导出包含该分包的配置后才能加载。" % [file_name, manifest_dir],
					false
				)
		file_name = dir.get_next()


func _use_known_resources(declared_packs: PackedStringArray) -> void:
	for resource_info in KNOWN_RESOURCES:
		var pack_name := String(resource_info["pack"])
		var path := String(resource_info["path"])
		var label := String(resource_info["label"])
		var kind := String(resource_info["kind"])

		if not declared_packs.has(pack_name):
			_append_status("%s 跳过：%s 不在当前清单中。" % [label, pack_name], false)
			continue

		if not ResourceLoader.exists(path):
			_append_status("%s 未找到: %s" % [label, path], false)
			continue

		var resource := load(path)
		if kind == "audio":
			_use_audio_resource(label, resource)
		elif kind == "texture":
			_use_texture_resource(label, resource)


func _use_audio_resource(label: String, resource: Resource) -> void:
	if resource is AudioStream:
		_audio_player.stream = resource
		_audio_player.play()
		_append_status("%s 已加载并播放。" % label, true)
	else:
		_append_status("%s 类型错误，期望 AudioStream。" % label, false)


func _use_texture_resource(label: String, resource: Resource) -> void:
	if not resource is Texture2D:
		_append_status("%s 类型错误，期望 Texture2D。" % label, false)
		return

	var card := VBoxContainer.new()
	card.custom_minimum_size = Vector2(220, 180)

	var preview := TextureRect.new()
	preview.texture = resource
	preview.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	preview.custom_minimum_size = Vector2(220, 140)
	card.add_child(preview)

	var caption := Label.new()
	caption.text = label
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	card.add_child(caption)

	_resource_preview.add_child(card)
	_append_status("%s 已加载并显示。" % label, true)


func _play_audio() -> void:
	if _audio_player.stream:
		_audio_player.play()


func _append_runtime_events() -> void:
	if _runtime == null or not _runtime.has_method("drain_runtime_events"):
		return

	for event in _runtime.drain_runtime_events():
		if typeof(event) != TYPE_DICTIONARY:
			continue
		var item: Dictionary = event
		_append_status(_format_runtime_event(item), _is_runtime_event_ok(item))


func _format_runtime_event(event: Dictionary) -> String:
	var kind := String(event.get("kind", ""))
	var pack_name := String(event.get("pack", ""))
	var path := String(event.get("path", ""))
	var url := String(event.get("url", ""))
	var source := String(event.get("source", ""))
	var size_text := _format_size(int(event.get("size_bytes", 0)))

	match kind:
		"manifest_download_start":
			return "下载远程清单: %s" % url
		"manifest_download_complete":
			return "远程清单已写入缓存: %s" % path
		"manifest_loaded":
			return "解析清单完成: %s（%d 个分包）" % [path, int(event.get("pack_count", 0))]
		"pack_delivery_selected":
			return "分包 %s 交付方式: %s" % [pack_name, _format_delivery_mode(source)]
		"pack_local_found":
			return "使用本地分包 %s: %s" % [pack_name, path]
		"pack_local_unavailable":
			return "本地分包不可用: %s" % pack_name
		"pack_remote_url_missing":
			return "远程分包缺少可解析的下载地址: %s" % pack_name
		"pack_cache_hit":
			return "命中缓存分包 %s: %s" % [pack_name, path]
		"pack_download_start":
			return "下载远程分包 %s: %s" % [pack_name, url]
		"pack_download_complete":
			return "远程分包 %s 下载完成: %s%s" % [pack_name, path, " / " + size_text if not size_text.is_empty() else ""]
		"pack_sha_verified":
			return "SHA-256 校验通过: %s" % pack_name
		"pack_sha_failed":
			return "SHA-256 校验失败: %s" % pack_name
		"download_failed":
			return "下载失败: %s\n%s" % [url, String(event.get("message", "未知错误"))]
		"pack_cached":
			return "写入分包缓存 %s: %s%s" % [pack_name, path, " / " + size_text if not size_text.is_empty() else ""]
		"pack_mounted":
			return "挂载分包 %s: %s（来源：%s）" % [pack_name, path, _format_pack_source(source)]
		"pack_already_loaded":
			return "分包已挂载 %s: %s" % [pack_name, path]
		"wechat_subpackage_load_failed", "wechat_subpackage_load_timeout", "wechat_subpackage_mount_failed":
			return "微信原生分包加载失败: %s" % pack_name
		_:
			return "%s %s %s" % [kind, pack_name, path]


func _is_runtime_event_ok(event: Dictionary) -> bool:
	var kind := String(event.get("kind", ""))
	return kind not in [
		"pack_sha_failed",
		"download_failed",
		"pack_local_unavailable",
		"pack_remote_url_missing",
		"wechat_subpackage_load_failed",
		"wechat_subpackage_load_timeout",
		"wechat_subpackage_mount_failed",
	]


func _format_delivery_mode(mode: String) -> String:
	match mode:
		"local":
			return "本地/微信原生"
		"remote":
			return "远程 HTTP"
		_:
			return "兼容模式"


func _format_pack_source(source: String) -> String:
	match source:
		"local":
			return "本地"
		"cache":
			return "缓存"
		"remote":
			return "远程下载"
		_:
			return source if not source.is_empty() else "未知"


func _format_size(bytes: int) -> String:
	if bytes <= 0:
		return ""
	if bytes >= 1024 * 1024:
		return "%.2f MB" % (float(bytes) / 1024.0 / 1024.0)
	if bytes >= 1024:
		return "%.1f KB" % (float(bytes) / 1024.0)
	return "%d B" % bytes


func _get_remote_manifest_url(default_url: String = "") -> String:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		if String(args[i]) == "--remote-manifest" and i + 1 < args.size():
			return String(args[i + 1]).strip_edges()
		i += 1

	var setting := "godot_subpack/runtime_demo_remote_manifest"
	if ProjectSettings.has_setting(setting):
		return String(ProjectSettings.get_setting(setting, "")).strip_edges()
	return default_url.strip_edges()


func _clear_results() -> void:
	if _audio_player and _audio_player.playing:
		_audio_player.stop()

	if _status_list:
		for child in _status_list.get_children():
			child.queue_free()

	if _resource_preview:
		for child in _resource_preview.get_children():
			child.queue_free()


func _append_status(text: String, ok: bool) -> void:
	print(text)
	var label := Label.new()
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.custom_minimum_size.x = _status_min_width
	label.text = ("✓ " if ok else "× ") + text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.modulate = Color(0.35, 0.80, 0.48) if ok else Color(0.95, 0.35, 0.30)
	_status_list.add_child(label)
