class_name SubpackRuntime
extends RefCounted

signal _wechat_subpackage_loaded(pack_name: String, success: bool, pack_path: String)
signal _wechat_download_completed(request_id: int, success: bool, target_path: String, message: String)
signal _pack_task_completed(pack_name: String, task_id: int, success: bool)
signal _manifest_task_completed(task_key: String, task_id: int, success: bool)

const DEFAULT_MANIFEST_PATH := "res://subpacks/subpack_manifest.json"
const EDITOR_DEMO_MANIFEST_PATH := "res://dist/subpacks/subpack_manifest.json"
const EXTERNAL_FLAT_MANIFEST_RELATIVE_PATH := "subpack_manifest.json"
const EXTERNAL_SUBPACK_MANIFEST_RELATIVE_PATH := "subpacks/subpack_manifest.json"
const MINIGAME_EMBEDDED_MANIFEST_PATH := "minigame://embedded/subpack_manifest.json"
const MINIGAME_MANIFEST_BRIDGE_VERSION := 1
const CACHE_ROOT := "user://godot_subpack_cache"
const CACHE_PACK_ROOT := "user://godot_subpack_cache/packs"
const CACHE_INDEX_PATH := "user://godot_subpack_cache/cache_index.json"
const CACHE_INDEX_BACKUP_PATH := "user://godot_subpack_cache/cache_index.previous.json"
const CACHE_INDEX_FORMAT := "godot_subpack_cache_index"
const CACHE_INDEX_VERSION := 2
const MOUNT_SHADOW_ROOT := "/tmp/godot_subpack_mounts"
const MANIFEST_PUBLIC_KEY_PATH := "res://addons/godot_subpack_runtime/subpack_manifest_public.pem"
const MANIFEST_ENVELOPE_VERSION := 1
const MANIFEST_SIGNATURE_ALGORITHM := "RSA-SHA256"
const MANIFEST_VERSION_LEGACY := "1"
const MANIFEST_VERSION_CURRENT := "2"
const DEFAULT_CACHE_BUDGET_MB := 45
const DELIVERY_LOCAL := "local"
const DELIVERY_REMOTE := "remote"
const DELIVERY_AUTO := "auto"
const DEFAULT_WECHAT_SUBPACKAGE_TIMEOUT_SECONDS := 60.0
const DEFAULT_MANIFEST_HTTP_TIMEOUT_SECONDS := 30.0
const DEFAULT_PACK_HTTP_TIMEOUT_SECONDS := 180.0
const DEFAULT_NATIVE_HTTP_CONNECT_TIMEOUT_SECONDS := 8.0
const DEFAULT_NATIVE_HTTP_DNS_TIMEOUT_SECONDS := 8.0
const DEFAULT_MANIFEST_MAX_BYTES := 4 * 1024 * 1024
const NATIVE_HTTP_READ_CHUNK_BYTES := 64 * 1024

var _manifest: Dictionary = {}
var _packs_by_name: Dictionary = {}
var _loaded_subpacks := PackedStringArray()
var _loaded_subpack_paths: Dictionary = {}
var _loaded_subpack_origin_paths: Dictionary = {}
var _loaded_subpack_sources: Dictionary = {}
var _runtime_events: Array[Dictionary] = []
var _loaded_manifest_path := ""
var _loaded_manifest_url := ""
var _manifest_generation_id := ""
var _manifest_payload_sha256 := ""
var _manifest_source_kind := ""
var _mounted_generation_id := ""
var _mounted_manifest_payload_sha256 := ""
var _cache_budget_mb := DEFAULT_CACHE_BUDGET_MB
var _manifest_http_timeout_seconds := DEFAULT_MANIFEST_HTTP_TIMEOUT_SECONDS
var _pack_http_timeout_seconds := DEFAULT_PACK_HTTP_TIMEOUT_SECONDS
var _manifest_task: Dictionary = {}
var _manifest_task_sequence := 0
var _pack_tasks: Dictionary = {}
var _pack_task_sequence := 0
var _download_sequence := 0
var _mount_shadow_sequence := 0
var _wechat_callbacks: Dictionary = {}
var _wechat_load_results: Dictionary = {}
var _wechat_load_sequence := 0
var _wechat_download_callbacks: Dictionary = {}
var _wechat_download_results: Dictionary = {}
var _wechat_download_sequence := 0


func load_manifest(manifest_path: String = "") -> bool:
	if not _manifest_task.is_empty():
		_record_event("manifest_load_busy", "", manifest_path, "", "local")
		push_warning("SubpackRuntime cannot load a local manifest while a remote manifest request is active.")
		return false
	if _is_default_manifest_request(manifest_path) and _is_wechat_minigame_runtime():
		return _load_embedded_minigame_manifest()

	var resolved_manifest_path := _resolve_manifest_path(manifest_path)

	if not FileAccess.file_exists(resolved_manifest_path):
		push_warning("SubpackRuntime could not open manifest: %s" % resolved_manifest_path)
		return false

	var candidate := _parse_manifest_candidate(
		FileAccess.get_file_as_string(resolved_manifest_path),
		false,
		"local",
		""
	)
	if candidate.is_empty():
		return false
	return _activate_manifest_candidate(candidate, resolved_manifest_path, "", "local")


func load_remote_manifest(manifest_url: String, cache_path: String = "") -> bool:
	var resolved_url := manifest_url.strip_edges()
	if resolved_url.is_empty() or resolved_url != manifest_url or not _is_https_url(resolved_url):
		push_warning("SubpackRuntime.load_remote_manifest() requires an HTTPS manifest URL.")
		return false

	var resolved_cache_path := cache_path.strip_edges()
	if not cache_path.is_empty() and resolved_cache_path != cache_path:
		push_warning("SubpackRuntime remote manifest cache path must be canonical.")
		return false
	if resolved_cache_path.is_empty():
		resolved_cache_path = CACHE_ROOT.path_join("remote_manifest.json")
	if not _is_safe_user_cache_file(resolved_cache_path):
		push_warning("SubpackRuntime remote manifest cache path must be a file under user://godot_subpack_cache.")
		return false

	var task_key := resolved_url + "\n" + resolved_cache_path
	if not _manifest_task.is_empty():
		var active_key := String(_manifest_task.get("key", ""))
		var active_id := int(_manifest_task.get("id", 0))
		if active_key != task_key:
			_record_event("manifest_load_busy", "", resolved_cache_path, resolved_url, "remote")
			push_warning("SubpackRuntime already has a different manifest request in progress.")
			return false
		while true:
			var completed: Array = await _manifest_task_completed
			if completed.size() >= 3 and String(completed[0]) == task_key and int(completed[1]) == active_id:
				return bool(completed[2])

	_manifest_task_sequence += 1
	var task_id := _manifest_task_sequence
	_manifest_task = {"key": task_key, "id": task_id}
	var success := await _run_load_remote_manifest(resolved_url, resolved_cache_path)
	_manifest_task.clear()
	emit_signal("_manifest_task_completed", task_key, task_id, success)
	return success


func _run_load_remote_manifest(resolved_url: String, resolved_cache_path: String) -> bool:

	if not _ensure_user_directory(resolved_cache_path.get_base_dir()):
		return false

	var temp_path := _unique_download_temp_path(resolved_cache_path)
	_record_event("manifest_download_start", "", temp_path, resolved_url)
	if not await _download_to_file(
		resolved_url,
		temp_path,
		_manifest_http_timeout_seconds,
		0,
		DEFAULT_MANIFEST_MAX_BYTES
	):
		return _try_cached_remote_manifest(resolved_cache_path, resolved_url)
	_record_event("manifest_download_complete", "", temp_path, resolved_url, "", {"size_bytes": _file_size(temp_path)})

	var candidate := _parse_manifest_candidate(
		FileAccess.get_file_as_string(temp_path),
		true,
		"remote",
		resolved_url
	)
	if candidate.is_empty():
		_remove_download_target(temp_path)
		return false
	if not _can_activate_manifest_generation(
		String(candidate.get("generation_id", "")),
		String(candidate.get("payload_sha256", ""))
	):
		_remove_download_target(temp_path)
		return false
	if not _promote_verified_manifest(temp_path, resolved_cache_path):
		_remove_download_target(temp_path)
		push_warning("SubpackRuntime failed to publish the verified remote manifest cache.")
		return false
	return _activate_manifest_candidate(candidate, resolved_cache_path, resolved_url, "remote")


func _try_cached_remote_manifest(cache_path: String, manifest_url: String) -> bool:
	for candidate_path in [cache_path, cache_path + ".previous"]:
		if not FileAccess.file_exists(candidate_path):
			continue
		var candidate := _parse_manifest_candidate(
			FileAccess.get_file_as_string(candidate_path),
			true,
			"remote_cache",
			manifest_url
		)
		if candidate.is_empty():
			continue
		if _activate_manifest_candidate(candidate, candidate_path, manifest_url, "remote_cache"):
			_record_event("manifest_cache_fallback", "", candidate_path, manifest_url, "remote_cache")
			return true
	return false


func _parse_manifest_candidate(text: String, require_signature: bool, source_kind: String, manifest_url: String) -> Dictionary:
	var root_value: Variant = _parse_json_value(text)
	if typeof(root_value) != TYPE_DICTIONARY:
		push_warning("SubpackRuntime expects a JSON object at the manifest root.")
		return {}

	var root: Dictionary = root_value
	var payload_text := text
	var signed := false
	var key_id := ""
	if root.has("payload") or root.has("signature") or root.has("envelope_version"):
		var verified := _verify_manifest_envelope(root)
		if verified.is_empty():
			return {}
		payload_text = String(verified.get("payload_text", ""))
		key_id = String(verified.get("key_id", ""))
		root = verified.get("manifest", {})
		signed = true
	elif require_signature:
		_record_event("manifest_signature_missing", "", "", manifest_url, source_kind)
		push_warning("SubpackRuntime rejected an unsigned remote manifest.")
		return {}

	var version_value: Variant = root.get("version", null)
	if typeof(version_value) != TYPE_STRING:
		push_warning("SubpackRuntime manifest version must be a string.")
		return {}
	var manifest_version := String(version_value)
	if manifest_version not in [MANIFEST_VERSION_LEGACY, MANIFEST_VERSION_CURRENT]:
		push_warning("SubpackRuntime does not support manifest version: %s" % manifest_version)
		return {}

	var declared_generation_id := String(root.get("generation_id", "")).strip_edges()
	var computed_generation_id := _compute_manifest_generation_id(root)
	if not declared_generation_id.is_empty() and declared_generation_id != computed_generation_id:
		push_warning("SubpackRuntime manifest generation_id does not match its resolved payload.")
		return {}
	if source_kind.begins_with("remote") or source_kind == "minigame_embedded":
		if declared_generation_id.is_empty() or computed_generation_id.is_empty() or not bool(root.get("complete", false)):
			push_warning("SubpackRuntime resolved manifests require complete=true and generation_id.")
			return {}

	var generation_id := declared_generation_id
	if generation_id.is_empty():
		generation_id = payload_text.sha256_text()
	var payload_sha256 := payload_text.sha256_text()

	var packs := _index_manifest_packs(root, manifest_url, signed, manifest_version)
	var packs_value: Variant = root.get("packs", [])
	if typeof(packs_value) != TYPE_ARRAY:
		return {}
	if packs.is_empty() and not (packs_value as Array).is_empty():
		return {}
	if not signed and _manifest_contains_remote_delivery(root, manifest_version):
		_record_event("manifest_signature_missing", "", "", manifest_url, source_kind)
		push_warning("SubpackRuntime remote delivery requires a signed manifest.")
		return {}

	return {
		"manifest": root,
		"packs": packs,
		"generation_id": generation_id,
		"payload_sha256": payload_sha256,
		"declared_generation_id": declared_generation_id,
		"signed": signed,
		"key_id": key_id,
		"version": manifest_version,
	}


func _compute_manifest_generation_id(manifest: Dictionary) -> String:
	var generation_payload := manifest.duplicate(true)
	generation_payload.erase("generation_id")
	var canonical_value: Variant = JSON.parse_string(JSON.stringify(generation_payload, "\t", true))
	if not canonical_value is Dictionary:
		return ""
	return JSON.stringify(canonical_value, "\t", true).sha256_text().substr(0, 32)


func _verify_manifest_envelope(envelope: Dictionary) -> Dictionary:
	if int(envelope.get("envelope_version", 0)) != MANIFEST_ENVELOPE_VERSION:
		push_warning("SubpackRuntime does not support this manifest envelope version.")
		return {}
	if String(envelope.get("algorithm", "")) != MANIFEST_SIGNATURE_ALGORITHM:
		push_warning("SubpackRuntime does not support this manifest signature algorithm.")
		return {}

	var payload_base64 := String(envelope.get("payload", "")).strip_edges()
	var signature_base64 := String(envelope.get("signature", "")).strip_edges()
	if payload_base64.is_empty() or signature_base64.is_empty():
		push_warning("SubpackRuntime manifest signature envelope is incomplete.")
		return {}
	if not FileAccess.file_exists(MANIFEST_PUBLIC_KEY_PATH):
		push_warning("SubpackRuntime manifest public key is missing: %s" % MANIFEST_PUBLIC_KEY_PATH)
		return {}

	var payload_bytes := Marshalls.base64_to_raw(payload_base64)
	var signature_bytes := Marshalls.base64_to_raw(signature_base64)
	if payload_bytes.is_empty() or signature_bytes.is_empty():
		push_warning("SubpackRuntime manifest envelope contains invalid Base64 data.")
		return {}
	var payload_text := payload_bytes.get_string_from_utf8()
	if payload_text.to_utf8_buffer() != payload_bytes:
		push_warning("SubpackRuntime manifest payload is not valid UTF-8.")
		return {}

	var public_key_text := _normalize_public_pem(FileAccess.get_file_as_string(MANIFEST_PUBLIC_KEY_PATH))
	if public_key_text.is_empty():
		push_warning("SubpackRuntime manifest public key is invalid.")
		return {}
	var expected_key_id := public_key_text.sha256_text()
	var key_id := String(envelope.get("key_id", "")).strip_edges().to_lower()
	if key_id.is_empty() or key_id != expected_key_id:
		push_warning("SubpackRuntime manifest signing key does not match this project.")
		return {}

	var key := CryptoKey.new()
	if key.load_from_string(public_key_text, true) != OK:
		push_warning("SubpackRuntime could not load the manifest public key.")
		return {}
	var crypto := Crypto.new()
	if not crypto.verify(HashingContext.HASH_SHA256, payload_text.sha256_buffer(), signature_bytes, key):
		_record_event("manifest_signature_failed", "", MANIFEST_PUBLIC_KEY_PATH)
		push_warning("SubpackRuntime manifest signature verification failed.")
		return {}

	var manifest_value: Variant = _parse_json_value(payload_text)
	if typeof(manifest_value) != TYPE_DICTIONARY:
		push_warning("SubpackRuntime signed manifest payload is not a JSON object.")
		return {}
	_record_event("manifest_signature_verified", "", MANIFEST_PUBLIC_KEY_PATH, "", "", {"key_id": key_id})
	return {
		"manifest": manifest_value,
		"payload_text": payload_text,
		"payload_sha256": payload_text.sha256_text(),
		"key_id": key_id,
	}


func _index_manifest_packs(
	manifest: Dictionary,
	manifest_url: String,
	signed: bool,
	manifest_version: String
) -> Dictionary:
	if not manifest.has("packs"):
		push_warning("SubpackRuntime manifest is missing the packs array.")
		return {}
	var packs_value: Variant = manifest.get("packs", [])
	if typeof(packs_value) != TYPE_ARRAY:
		push_warning("SubpackRuntime manifest packs must be an array.")
		return {}

	var indexed: Dictionary = {}
	var seen_names: Dictionary = {}
	var seen_paths: Dictionary = {}
	for entry: Variant in packs_value:
		if typeof(entry) != TYPE_DICTIONARY:
			push_warning("SubpackRuntime manifest contains a non-object pack entry.")
			return {}
		var pack: Dictionary = (entry as Dictionary).duplicate(true)
		var pack_name_value: Variant = pack.get("name", null)
		if typeof(pack_name_value) != TYPE_STRING:
			push_warning("SubpackRuntime manifest pack name must be a string.")
			return {}
		var pack_name := String(pack_name_value)
		var pack_name_key := pack_name.to_lower()
		if not _is_valid_pack_name(pack_name) or seen_names.has(pack_name_key):
			push_warning("SubpackRuntime manifest contains an invalid or case-insensitive duplicate pack name.")
			return {}
		seen_names[pack_name_key] = true

		var explicit_mode_value: Variant = pack.get("delivery_mode", null)
		var explicit_mode := ""
		if explicit_mode_value != null:
			if typeof(explicit_mode_value) != TYPE_STRING:
				push_warning("SubpackRuntime manifest delivery_mode must be a string: %s" % pack_name)
				return {}
			explicit_mode = String(explicit_mode_value)
			if explicit_mode != explicit_mode.strip_edges().to_lower():
				push_warning("SubpackRuntime manifest delivery_mode is not canonical: %s" % pack_name)
				return {}
		if manifest_version == MANIFEST_VERSION_CURRENT and explicit_mode not in [DELIVERY_LOCAL, DELIVERY_REMOTE]:
			push_warning("SubpackRuntime manifest v2 requires an explicit local or remote delivery_mode: %s" % pack_name)
			return {}
		if not explicit_mode.is_empty() and explicit_mode not in [DELIVERY_LOCAL, DELIVERY_REMOTE]:
			push_warning("SubpackRuntime manifest contains an invalid delivery_mode: %s" % pack_name)
			return {}
		var delivery_mode := _delivery_mode_from_pack(pack, manifest_version)
		if delivery_mode not in [DELIVERY_LOCAL, DELIVERY_REMOTE, DELIVERY_AUTO]:
			push_warning("SubpackRuntime could not determine delivery_mode: %s" % pack_name)
			return {}

		var relative_path_value: Variant = pack.get("relative_pack_path", null)
		if typeof(relative_path_value) != TYPE_STRING:
			push_warning("SubpackRuntime manifest relative_pack_path must be a string: %s" % pack_name)
			return {}
		var relative_pack_path := String(relative_path_value)
		var normalized_relative_path := _normalize_safe_relative_path(relative_pack_path)
		if (
			manifest_version == MANIFEST_VERSION_CURRENT
			and (normalized_relative_path.is_empty() or normalized_relative_path != relative_pack_path)
		):
			push_warning("SubpackRuntime manifest v2 contains a non-canonical pack path: %s" % pack_name)
			return {}
		if manifest_version == MANIFEST_VERSION_LEGACY and not _is_safe_pack_reference(relative_pack_path):
			push_warning("SubpackRuntime legacy manifest contains an unsafe pack path: %s" % pack_name)
			return {}
		var path_key := relative_pack_path.to_lower()
		if seen_paths.has(path_key):
			push_warning("SubpackRuntime manifest contains case-insensitive duplicate pack paths: %s" % relative_pack_path)
			return {}
		seen_paths[path_key] = true

		var dependencies_value: Variant = pack.get("dependencies", [])
		if typeof(dependencies_value) not in [TYPE_ARRAY, TYPE_PACKED_STRING_ARRAY]:
			push_warning("SubpackRuntime manifest dependencies must be a string array: %s" % pack_name)
			return {}
		var dependencies := PackedStringArray()
		var seen_dependencies: Dictionary = {}
		for dependency_value: Variant in dependencies_value:
			if typeof(dependency_value) != TYPE_STRING:
				push_warning("SubpackRuntime manifest dependency names must be strings: %s" % pack_name)
				return {}
			var dependency := String(dependency_value)
			var dependency_key := dependency.to_lower()
			if not _is_valid_pack_name(dependency) or seen_dependencies.has(dependency_key):
				push_warning("SubpackRuntime manifest contains an invalid or duplicate dependency: %s -> %s" % [pack_name, dependency])
				return {}
			seen_dependencies[dependency_key] = true
			dependencies.append(dependency)
		pack["dependencies"] = dependencies

		if delivery_mode in [DELIVERY_LOCAL, DELIVERY_AUTO]:
			for remote_key in ["remote_url", "url"]:
				if not String(pack.get(remote_key, "")).strip_edges().is_empty():
					push_warning("SubpackRuntime local delivery contains remote metadata: %s" % pack_name)
					return {}
			# 0.1.x exports copied the local artifact path into remote_path. It is
			# accepted only when byte-for-byte identical, then removed so it cannot
			# influence runtime delivery selection.
			var legacy_remote_path := String(pack.get("remote_path", "")).strip_edges()
			if not legacy_remote_path.is_empty() and legacy_remote_path != relative_pack_path:
				push_warning("SubpackRuntime local delivery contains conflicting remote metadata: %s" % pack_name)
				return {}
			pack.erase("remote_path")
		if delivery_mode == DELIVERY_REMOTE:
			if not signed:
				push_warning("SubpackRuntime remote pack entries require a signed manifest: %s" % pack_name)
				return {}
			if not _has_valid_pack_integrity(pack):
				push_warning("SubpackRuntime remote pack is missing size_bytes or SHA-256: %s" % pack_name)
				return {}
			var remote_url := _resolve_remote_pack_url_from(manifest, pack, manifest_url)
			if not _is_https_url(remote_url):
				push_warning("SubpackRuntime remote pack requires a valid HTTPS URL: %s" % pack_name)
				return {}
			for wechat_key in [
				"wechat_subpackage_name",
				"wechat_subpackage",
				"minigame_subpackage_name",
				"wechat_pack_path",
				"minigame_pack_path",
			]:
				if not String(pack.get(wechat_key, "")).strip_edges().is_empty():
					push_warning("SubpackRuntime remote delivery cannot also declare a WeChat local subpackage: %s" % pack_name)
					return {}
		indexed[pack_name] = pack

	for pack_name_value in indexed.keys():
		var pack_name := String(pack_name_value)
		var pack: Dictionary = indexed[pack_name]
		for dependency in _to_packed_string_array(pack.get("dependencies", PackedStringArray())):
			if dependency == pack_name or not indexed.has(dependency):
				push_warning("SubpackRuntime manifest contains an invalid dependency: %s -> %s" % [pack_name, dependency])
				return {}
	var cycle := _find_dependency_cycle(indexed)
	if not cycle.is_empty():
		push_warning("SubpackRuntime manifest contains a dependency cycle: %s" % cycle)
		return {}
	return indexed


func _manifest_contains_remote_delivery(manifest: Dictionary, manifest_version: String) -> bool:
	var packs_value: Variant = manifest.get("packs", [])
	if typeof(packs_value) != TYPE_ARRAY:
		return false
	for entry: Variant in packs_value:
		if (
			typeof(entry) == TYPE_DICTIONARY
			and _delivery_mode_from_pack(entry, manifest_version) == DELIVERY_REMOTE
		):
			return true
	return false


func _find_dependency_cycle(indexed: Dictionary) -> String:
	var states: Dictionary = {}
	var stack: Array[String] = []
	for pack_name_value in indexed.keys():
		var pack_name := String(pack_name_value)
		if int(states.get(pack_name, 0)) != 0:
			continue
		var cycle := _visit_dependency(pack_name, indexed, states, stack)
		if not cycle.is_empty():
			return cycle
	return ""


func _visit_dependency(
	pack_name: String,
	indexed: Dictionary,
	states: Dictionary,
	stack: Array[String]
) -> String:
	states[pack_name] = 1
	stack.append(pack_name)
	var pack: Dictionary = indexed.get(pack_name, {})
	for dependency in _to_packed_string_array(pack.get("dependencies", PackedStringArray())):
		var state := int(states.get(dependency, 0))
		if state == 1:
			var cycle_names := PackedStringArray()
			var start := stack.find(dependency)
			for i in range(max(start, 0), stack.size()):
				cycle_names.append(stack[i])
			cycle_names.append(dependency)
			return " -> ".join(cycle_names)
		if state == 0:
			var nested_cycle := _visit_dependency(dependency, indexed, states, stack)
			if not nested_cycle.is_empty():
				return nested_cycle
	stack.pop_back()
	states[pack_name] = 2
	return ""


func _can_activate_manifest_generation(generation_id: String, payload_sha256: String) -> bool:
	if generation_id.is_empty() or payload_sha256.length() != 64 or not payload_sha256.is_valid_hex_number(false):
		return false
	if not _pack_tasks.is_empty():
		_record_event("manifest_load_busy", "", _loaded_manifest_path, _loaded_manifest_url, _manifest_source_kind)
		push_warning("SubpackRuntime cannot replace a manifest while pack loading is in progress.")
		return false
	if _mounted_generation_id.is_empty():
		return true
	if generation_id == _mounted_generation_id and payload_sha256 == _mounted_manifest_payload_sha256:
		return true
	_record_event(
		"manifest_restart_required",
		"",
		_loaded_manifest_path,
		_loaded_manifest_url,
		_manifest_source_kind,
		{"current_generation_id": _mounted_generation_id, "requested_generation_id": generation_id}
	)
	push_warning("SubpackRuntime cannot switch manifest generations after a resource pack is mounted. Restart the game.")
	return false


func _activate_manifest_candidate(candidate: Dictionary, manifest_path: String, manifest_url: String, source_kind: String) -> bool:
	var generation_id := String(candidate.get("generation_id", ""))
	var payload_sha256 := String(candidate.get("payload_sha256", ""))
	if not _can_activate_manifest_generation(generation_id, payload_sha256):
		return false
	if not _mounted_generation_id.is_empty():
		_record_event(
			"manifest_reused",
			"",
			_loaded_manifest_path,
			_loaded_manifest_url,
			_manifest_source_kind,
			{"generation_id": generation_id}
		)
		return true
	if not _pack_tasks.is_empty():
		push_warning("SubpackRuntime cannot replace a manifest while pack loading is in progress.")
		return false

	_manifest = Dictionary(candidate.get("manifest", {})).duplicate(true)
	_packs_by_name = Dictionary(candidate.get("packs", {})).duplicate(true)
	_manifest_generation_id = generation_id
	_manifest_payload_sha256 = payload_sha256
	_manifest_source_kind = source_kind
	_loaded_manifest_path = manifest_path
	_loaded_manifest_url = manifest_url
	_apply_manifest_runtime_options()
	_loaded_subpacks.clear()
	_loaded_subpack_paths.clear()
	_loaded_subpack_origin_paths.clear()
	_loaded_subpack_sources.clear()
	_record_event(
		"manifest_loaded",
		"",
		manifest_path,
		manifest_url,
		source_kind,
		{
			"pack_count": _packs_by_name.size(),
			"generation_id": generation_id,
			"signed": bool(candidate.get("signed", false)),
		}
	)
	return true


func has_subpack(name: String) -> bool:
	return _packs_by_name.has(name)


func is_subpack_loaded(name: String) -> bool:
	return _loaded_subpacks.has(name)


func load_subpack(name: String, resolved_pack_path: String = "", source: String = "local") -> bool:
	if name.is_empty():
		push_warning("SubpackRuntime.load_subpack() requires a non-empty pack name.")
		return false
	if not has_subpack(name):
		push_warning("SubpackRuntime has no manifest entry for subpack: %s" % name)
		return false
	if is_subpack_loaded(name):
		_record_event(
			"pack_already_loaded",
			name,
			String(_loaded_subpack_paths.get(name, "")),
			"",
			String(_loaded_subpack_sources.get(name, ""))
		)
		return true

	var source_kind := source.strip_edges().to_lower()
	if source_kind.is_empty():
		source_kind = "local"
	if source_kind not in ["local", "wechat_subpackage", "cache", "remote"]:
		_reject_pack_delivery_source(name, resolved_pack_path, source_kind, "unknown_source")
		return false

	var delivery_mode := get_pack_delivery_mode(name)
	if delivery_mode == DELIVERY_REMOTE:
		if source_kind not in ["cache", "remote"]:
			_reject_pack_delivery_source(name, resolved_pack_path, source_kind, "remote_requires_verified_cache")
			return false
	elif source_kind in ["cache", "remote"]:
		_reject_pack_delivery_source(name, resolved_pack_path, source_kind, "local_cannot_use_remote_source")
		return false

	var pack_path := _resolve_pack_path(name, resolved_pack_path, "")
	if pack_path.is_empty():
		push_warning("SubpackRuntime could not resolve a pack path for: %s" % name)
		return false
	if delivery_mode == DELIVERY_REMOTE and not _runtime_paths_equal(pack_path, _resolve_cache_pack_path(name)):
		_reject_pack_delivery_source(name, pack_path, source_kind, "remote_path_is_not_verified_cache")
		return false

	var require_integrity := delivery_mode == DELIVERY_REMOTE
	if not _verify_pack_file(name, pack_path, require_integrity):
		return false
	var mount_path := _prepare_mount_path(name, pack_path, source_kind)
	if mount_path.is_empty():
		_record_event("pack_mount_source_failed", name, pack_path, "", source_kind)
		return false
	if not ProjectSettings.load_resource_pack(mount_path, true, 0):
		var header_hex := _file_header_hex(mount_path, 16)
		_record_event(
			"pack_mount_failed",
			name,
			mount_path,
			"",
			source_kind,
			{"size_bytes": _file_size(mount_path), "header_hex": header_hex, "origin_path": pack_path}
		)
		push_warning(
			"SubpackRuntime failed to load subpack pack file: %s (size=%d, header=%s)"
			% [mount_path, _file_size(mount_path), header_hex]
		)
		return false

	_loaded_subpacks.append(name)
	_loaded_subpack_paths[name] = mount_path
	_loaded_subpack_origin_paths[name] = pack_path
	_loaded_subpack_sources[name] = source_kind
	if _mounted_generation_id.is_empty():
		_mounted_generation_id = _manifest_generation_id
		_mounted_manifest_payload_sha256 = _manifest_payload_sha256
	_record_event(
		"pack_mounted",
		name,
		mount_path,
		"",
		String(_loaded_subpack_sources[name]),
		{"generation_id": _mounted_generation_id, "origin_path": pack_path}
	)
	return true


func _reject_pack_delivery_source(pack_name: String, path: String, source_kind: String, reason: String) -> void:
	var delivery_mode := get_pack_delivery_mode(pack_name)
	_record_event(
		"pack_delivery_source_rejected",
		pack_name,
		path,
		"",
		source_kind,
		{"delivery_mode": delivery_mode, "reason": reason}
	)
	push_warning(
		"SubpackRuntime rejected source '%s' for %s delivery pack: %s"
		% [source_kind, delivery_mode, pack_name]
	)


func load_subpack_with_dependencies(name: String, base_path: String = "") -> bool:
	if not has_subpack(name):
		push_warning("SubpackRuntime has no manifest entry for subpack: %s" % name)
		return false
	if get_pack_delivery_mode(name) == DELIVERY_REMOTE or _can_use_wechat_subpackage_loader(name):
		push_warning(
			"SubpackRuntime.load_subpack_with_dependencies() only supports packs already present in the local filesystem. "
			+ "Use 'await ensure_subpack_with_dependencies(\"%s\")' for remote or WeChat Mini Game subpackages." % name
		)
		return false

	var stack := PackedStringArray()
	return _load_subpack_recursive(name, base_path, stack)


func ensure_subpack(name: String, base_path: String = "") -> bool:
	return await ensure_subpack_with_dependencies(name, base_path)


func ensure_subpack_with_dependencies(name: String, base_path: String = "") -> bool:
	if not has_subpack(name):
		push_warning("SubpackRuntime has no manifest entry for subpack: %s" % name)
		return false

	var stack := PackedStringArray()
	return await _ensure_subpack_recursive(name, base_path, stack)


func get_loaded_subpacks() -> PackedStringArray:
	return _loaded_subpacks.duplicate()


func clear_loaded_subpacks() -> void:
	if not _loaded_subpacks.is_empty():
		_record_event(
			"mounted_packs_cannot_be_cleared",
			"",
			_loaded_manifest_path,
			_loaded_manifest_url,
			_manifest_source_kind,
			{"generation_id": _mounted_generation_id, "pack_count": _loaded_subpacks.size()}
		)
		push_warning("SubpackRuntime cannot unload mounted resource packs. Restart the game to clear them.")
		return
	_loaded_subpacks.clear()
	_loaded_subpack_paths.clear()
	_loaded_subpack_origin_paths.clear()
	_loaded_subpack_sources.clear()
	_mounted_generation_id = ""
	_mounted_manifest_payload_sha256 = ""


func get_loaded_subpack_path(name: String) -> String:
	return String(_loaded_subpack_paths.get(name, ""))


func get_loaded_subpack_origin_path(name: String) -> String:
	return String(_loaded_subpack_origin_paths.get(name, ""))


func get_loaded_subpack_source(name: String) -> String:
	return String(_loaded_subpack_sources.get(name, ""))


func get_runtime_events() -> Array:
	return _runtime_events.duplicate(true)


func clear_runtime_events() -> void:
	_runtime_events.clear()


func drain_runtime_events() -> Array:
	var events := _runtime_events.duplicate(true)
	_runtime_events.clear()
	return events


func get_manifest() -> Dictionary:
	return _manifest.duplicate(true)


func get_loaded_manifest_path() -> String:
	return _loaded_manifest_path


func get_manifest_generation_id() -> String:
	return _manifest_generation_id


func get_default_manifest_candidates() -> PackedStringArray:
	var candidates := PackedStringArray()

	if OS.has_feature("editor"):
		candidates = _append_unique_string(candidates, EDITOR_DEMO_MANIFEST_PATH)

	var executable_dir := OS.get_executable_path().get_base_dir()
	if not executable_dir.is_empty():
		candidates = _append_unique_string(candidates, executable_dir.path_join(EXTERNAL_FLAT_MANIFEST_RELATIVE_PATH))
		candidates = _append_unique_string(candidates, executable_dir.path_join(EXTERNAL_SUBPACK_MANIFEST_RELATIVE_PATH))

	candidates = _append_unique_string(candidates, DEFAULT_MANIFEST_PATH)

	if not OS.has_feature("editor"):
		candidates = _append_unique_string(candidates, EDITOR_DEMO_MANIFEST_PATH)

	return candidates


func get_pack_names() -> PackedStringArray:
	var names := PackedStringArray()
	for pack_name in _packs_by_name.keys():
		names.append(String(pack_name))
	return names


func get_pack(pack_name: String) -> Dictionary:
	if not _packs_by_name.has(pack_name):
		return {}
	var pack: Dictionary = _packs_by_name[pack_name]
	return pack.duplicate(true)


func get_pack_dependencies(pack_name: String) -> PackedStringArray:
	if not _packs_by_name.has(pack_name):
		return PackedStringArray()
	var pack: Dictionary = _packs_by_name[pack_name]
	return _to_packed_string_array(pack.get("dependencies", PackedStringArray()))


func get_pack_relative_path(pack_name: String) -> String:
	if not _packs_by_name.has(pack_name):
		return ""
	var pack: Dictionary = _packs_by_name[pack_name]
	return String(pack.get("relative_pack_path", ""))


func get_pack_delivery_mode(pack_name: String) -> String:
	if not _packs_by_name.has(pack_name):
		return DELIVERY_AUTO
	return _delivery_mode_from_pack(_packs_by_name[pack_name], String(_manifest.get("version", "")))


func _delivery_mode_from_pack(pack: Dictionary, manifest_version: String = "") -> String:
	var explicit_mode := String(pack.get("delivery_mode", "")).strip_edges().to_lower()
	if explicit_mode == DELIVERY_LOCAL or explicit_mode == DELIVERY_REMOTE:
		return explicit_mode

	if manifest_version == MANIFEST_VERSION_LEGACY:
		# Version 1 predates explicit delivery. An absolute URL is the only
		# unambiguous remote declaration; every other entry remains local-only.
		for key in ["remote_url", "url", "remote_path"]:
			if _is_http_url(String(pack.get(key, "")).strip_edges()):
				return DELIVERY_REMOTE
		return DELIVERY_AUTO
	return ""


func _load_subpack_recursive(pack_name: String, base_path: String, stack: PackedStringArray) -> bool:
	if is_subpack_loaded(pack_name):
		return true
	if stack.has(pack_name):
		push_warning("SubpackRuntime detected a dependency cycle while loading: %s" % pack_name)
		return false

	stack.append(pack_name)

	for dependency in get_pack_dependencies(pack_name):
		if not _load_subpack_recursive(dependency, base_path, stack):
			stack.remove_at(stack.size() - 1)
			return false

	stack.remove_at(stack.size() - 1)
	var pack_path := _resolve_pack_path(pack_name, "", base_path)
	if pack_path.is_empty():
		push_warning("SubpackRuntime could not resolve a dependent pack path for: %s" % pack_name)
		return false

	return load_subpack(pack_name, pack_path, "local")


func _ensure_subpack_recursive(pack_name: String, base_path: String, stack: PackedStringArray) -> bool:
	if is_subpack_loaded(pack_name):
		return true
	if stack.has(pack_name):
		push_warning("SubpackRuntime detected a dependency cycle while loading: %s" % pack_name)
		return false

	stack.append(pack_name)

	for dependency in get_pack_dependencies(pack_name):
		if not await _ensure_subpack_recursive(dependency, base_path, stack):
			stack.remove_at(stack.size() - 1)
			return false

	stack.remove_at(stack.size() - 1)
	return await _ensure_single_subpack(pack_name, base_path)


func _ensure_single_subpack(pack_name: String, base_path: String) -> bool:
	if is_subpack_loaded(pack_name):
		return true
	if _pack_tasks.has(pack_name):
		var active_task: Dictionary = _pack_tasks[pack_name]
		var active_task_id := int(active_task.get("id", 0))
		while true:
			var completed: Array = await _pack_task_completed
			if completed.size() >= 3 and String(completed[0]) == pack_name and int(completed[1]) == active_task_id:
				return bool(completed[2])

	_pack_task_sequence += 1
	var task_id := _pack_task_sequence
	_pack_tasks[pack_name] = {"id": task_id}
	var success := await _run_ensure_single_subpack(pack_name, base_path)
	_pack_tasks.erase(pack_name)
	emit_signal("_pack_task_completed", pack_name, task_id, success)
	return success


func _run_ensure_single_subpack(pack_name: String, base_path: String) -> bool:
	var delivery_mode := get_pack_delivery_mode(pack_name)
	_record_event("pack_delivery_selected", pack_name, "", "", delivery_mode)

	if delivery_mode == DELIVERY_REMOTE:
		if _try_cached_pack(pack_name):
			return true
		return await _download_and_mount_remote_pack(pack_name)

	if _try_local_pack(pack_name, base_path):
		return true
	if await _try_wechat_subpackage_pack(pack_name):
		return true

	if delivery_mode == DELIVERY_LOCAL:
		_record_event("pack_local_unavailable", pack_name, "", "", DELIVERY_LOCAL)
		push_warning("SubpackRuntime local delivery is unavailable for: %s" % pack_name)
		return false

	# Unsigned legacy manifests are local-only. Remote fallback made delivery
	# depend on ambient files and platform state, which is not deterministic.
	_record_event("pack_local_unavailable", pack_name, "", "", DELIVERY_AUTO)
	push_warning("SubpackRuntime legacy local delivery is unavailable for: %s" % pack_name)
	return false


func _try_local_pack(pack_name: String, base_path: String) -> bool:
	var local_pack_path := _resolve_pack_path(pack_name, "", base_path)
	if not local_pack_path.is_empty() and not _is_http_url(local_pack_path) and FileAccess.file_exists(local_pack_path):
		_record_event("pack_local_found", pack_name, local_pack_path, "", "local")
		return load_subpack(pack_name, local_pack_path, "local")
	return false


func _try_wechat_subpackage_pack(pack_name: String) -> bool:
	var wechat_pack_path := await _ensure_wechat_subpackage_pack(pack_name)
	if wechat_pack_path.is_empty():
		return false
	if load_subpack(pack_name, wechat_pack_path, "wechat_subpackage"):
		return true
	_record_event(
		"wechat_subpackage_mount_failed",
		pack_name,
		wechat_pack_path,
		"",
		"wechat_subpackage"
	)
	return false


func _try_cached_pack(pack_name: String) -> bool:
	var cached_pack_path := _resolve_cache_pack_path(pack_name)
	if FileAccess.file_exists(cached_pack_path) and _verify_pack_file(pack_name, cached_pack_path, true):
		_record_event("pack_cache_hit", pack_name, cached_pack_path, "", "cache")
		_touch_cache_entry(pack_name, cached_pack_path)
		return load_subpack(pack_name, cached_pack_path, "cache")
	return false


func _download_and_mount_remote_pack(pack_name: String) -> bool:
	var remote_url := _resolve_remote_pack_url(pack_name)
	if remote_url.is_empty():
		_record_event("pack_remote_url_missing", pack_name, "", "", DELIVERY_REMOTE)
		push_warning("SubpackRuntime has no remote pack URL for: %s" % pack_name)
		return false

	var cached_pack_path := _resolve_cache_pack_path(pack_name)
	if not _ensure_user_directory(cached_pack_path.get_base_dir()):
		return false

	var temp_path := _unique_download_temp_path(cached_pack_path)

	_record_event("pack_download_start", pack_name, temp_path, remote_url, "remote")
	var pack: Dictionary = _packs_by_name.get(pack_name, {})
	var expected_size := int(pack.get("size_bytes", 0))
	if not await _download_to_file(
		remote_url,
		temp_path,
		_pack_http_timeout_seconds,
		expected_size,
		expected_size
	):
		return false
	_record_event("pack_download_complete", pack_name, temp_path, remote_url, "remote", {"size_bytes": _file_size(temp_path)})
	if not _verify_pack_file(pack_name, temp_path, true):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp_path))
		return false

	if not _promote_download_to_cache(temp_path, cached_pack_path):
		push_warning("SubpackRuntime failed to move downloaded pack into cache: %s" % cached_pack_path)
		return false
	if not _verify_pack_file(pack_name, cached_pack_path, true):
		_remove_download_target(cached_pack_path)
		return false

	_record_event("pack_cached", pack_name, cached_pack_path, remote_url, "remote", {"size_bytes": _file_size(cached_pack_path)})
	_touch_cache_entry(pack_name, cached_pack_path)
	_evict_lru_cache(cached_pack_path)
	return load_subpack(pack_name, cached_pack_path, "remote")


func _ensure_wechat_subpackage_pack(pack_name: String) -> String:
	if not _can_use_wechat_subpackage_loader(pack_name):
		return ""

	var js_pack_path := _get_wechat_pack_path(pack_name)
	if js_pack_path.is_empty():
		_record_event("wechat_subpackage_metadata_missing", pack_name, "", "", "wechat_subpackage", {"field": "wechat_pack_path"})
		return ""

	var godot_pack_path := _wechat_pack_path_to_godot_path(js_pack_path)
	if FileAccess.file_exists(godot_pack_path):
		_record_event("wechat_subpackage_pack_found", pack_name, godot_pack_path, "", "wechat_subpackage")
		return godot_pack_path

	var package_name := _get_wechat_subpackage_name(pack_name)
	if package_name.is_empty():
		_record_event("wechat_subpackage_metadata_missing", pack_name, godot_pack_path, "", "wechat_subpackage", {"field": "wechat_subpackage_name"})
		return ""

	var sdk = _get_wechat_sdk()
	if sdk == null:
		return ""

	var tree := _get_scene_tree()
	if tree == null:
		return ""

	_wechat_load_sequence += 1
	var request_id := _wechat_load_sequence
	var done_callback = JavaScriptBridge.create_callback(
		Callable(self, "_on_wechat_subpackage_done").bind(request_id, pack_name, godot_pack_path)
	)
	var progress_callback = JavaScriptBridge.create_callback(
		Callable(self, "_on_wechat_subpackage_progress").bind(request_id, pack_name)
	)
	_wechat_callbacks[request_id] = {
		"done": done_callback,
		"progress": progress_callback,
	}

	var timeout_seconds := max(DEFAULT_WECHAT_SUBPACKAGE_TIMEOUT_SECONDS, _pack_http_timeout_seconds)
	var timeout_ms := int(timeout_seconds * 1000.0)
	_record_event(
		"wechat_subpackage_load_start",
		pack_name,
		godot_pack_path,
		js_pack_path,
		"wechat_subpackage",
		{"subpackage": package_name, "timeout_ms": timeout_ms}
	)
	if _can_use_wechat_safe_loader(sdk):
		sdk.load_pack_safe(package_name, js_pack_path, timeout_ms, progress_callback, done_callback)
	else:
		sdk.load_pack(package_name, js_pack_path, progress_callback, done_callback)

	var deadline := Time.get_ticks_msec() + timeout_ms + 5000
	while not _wechat_load_results.has(request_id) and Time.get_ticks_msec() < deadline:
		await tree.process_frame

	var result: Dictionary = _wechat_load_results.get(request_id, {})
	_wechat_load_results.erase(request_id)
	_wechat_callbacks.erase(request_id)
	if result.is_empty():
		_record_event(
			"wechat_subpackage_load_timeout",
			pack_name,
			godot_pack_path,
			js_pack_path,
			"wechat_subpackage",
			{"subpackage": package_name, "timeout_ms": timeout_ms}
		)
		return ""

	if not bool(result.get("success", false)):
		return ""
	var loaded_pack_path := String(result.get("pack_path", godot_pack_path))
	if FileAccess.file_exists(loaded_pack_path):
		return loaded_pack_path
	_record_event(
		"wechat_subpackage_pack_missing",
		pack_name,
		loaded_pack_path,
		"",
		"wechat_subpackage"
	)
	return ""


func _can_use_wechat_subpackage_loader(pack_name: String) -> bool:
	if OS.get_name() != "Web":
		return false
	if not _packs_by_name.has(pack_name):
		return false
	if get_pack_delivery_mode(pack_name) == DELIVERY_REMOTE:
		return false
	if String(_manifest.get("mode", "")).strip_edges().to_lower() != "minigame":
		return false
	var sdk = _get_wechat_sdk()
	return sdk != null


func _get_wechat_sdk():
	if OS.get_name() != "Web":
		return null
	return JavaScriptBridge.get_interface("GODOTSDK")


func _is_default_manifest_request(manifest_path: String) -> bool:
	var requested_path := manifest_path.strip_edges()
	return requested_path.is_empty() or requested_path == DEFAULT_MANIFEST_PATH


func _is_wechat_minigame_runtime() -> bool:
	return OS.get_name() == "Web" and _get_wechat_sdk() != null


func _load_embedded_minigame_manifest() -> bool:
	var sdk = _get_wechat_sdk()
	if sdk == null:
		return false

	var bridge_version: Variant = sdk.godot_subpack_manifest_version
	if (
		typeof(bridge_version) not in [TYPE_INT, TYPE_FLOAT]
		or int(bridge_version) < MINIGAME_MANIFEST_BRIDGE_VERSION
	):
		push_warning("SubpackRuntime mini-game manifest bridge is missing. Re-export with the latest Godot subpack plugin.")
		return false

	var manifest_value: Variant = sdk.godot_subpack_manifest_json
	if typeof(manifest_value) != TYPE_STRING or String(manifest_value).is_empty():
		push_warning("SubpackRuntime mini-game manifest payload is missing. Re-export with the latest Godot subpack plugin.")
		return false

	var candidate := _parse_manifest_candidate(
		String(manifest_value),
		false,
		"minigame_embedded",
		""
	)
	if candidate.is_empty():
		return false
	var manifest: Dictionary = candidate.get("manifest", {})
	if String(manifest.get("version", "")) != MANIFEST_VERSION_CURRENT:
		push_warning("SubpackRuntime mini-game manifest must use version 2.")
		return false
	if String(manifest.get("mode", "")).strip_edges().to_lower() != "minigame":
		push_warning("SubpackRuntime mini-game manifest has the wrong mode.")
		return false
	return _activate_manifest_candidate(
		candidate,
		MINIGAME_EMBEDDED_MANIFEST_PATH,
		"",
		"minigame_embedded"
	)


func _can_use_wechat_safe_loader(sdk) -> bool:
	if sdk == null:
		return false
	var bridge_version: Variant = sdk.godot_subpack_load_version
	return (typeof(bridge_version) == TYPE_INT or typeof(bridge_version) == TYPE_FLOAT) and int(bridge_version) >= 1


func _get_wechat_subpackage_name(pack_name: String) -> String:
	var pack: Dictionary = _packs_by_name.get(pack_name, {})
	for key in ["wechat_subpackage_name", "wechat_subpackage", "minigame_subpackage_name"]:
		var value := String(pack.get(key, "")).strip_edges()
		if not value.is_empty():
			return value
	return pack_name if get_pack_delivery_mode(pack_name) == DELIVERY_AUTO else ""


func _get_wechat_pack_path(pack_name: String) -> String:
	var pack: Dictionary = _packs_by_name.get(pack_name, {})
	for key in ["wechat_pack_path", "minigame_pack_path"]:
		var value := String(pack.get(key, "")).strip_edges().replace("\\", "/")
		if not value.is_empty():
			return _normalize_wechat_file_path(value)
	if get_pack_delivery_mode(pack_name) != DELIVERY_AUTO:
		return ""

	var relative_path := String(pack.get("relative_pack_path", "")).strip_edges().replace("\\", "/")
	if relative_path.is_empty():
		return ""
	var layout := String(_manifest.get("minigame_package_layout", "grouped")).strip_edges().to_lower()
	if layout == "flat":
		return "/%s/%s" % [_sanitize_cache_name(pack_name), relative_path.get_file()]
	return "/subpackages/%s/%s" % [_sanitize_cache_name(pack_name), relative_path.get_file()]


func _normalize_wechat_file_path(path: String) -> String:
	var normalized := path.strip_edges().replace("\\", "/")
	if normalized.begins_with("res://"):
		normalized = normalized.trim_prefix("res://")
	if not normalized.begins_with("/"):
		normalized = "/" + normalized
	return normalized


func _wechat_pack_path_to_godot_path(path: String) -> String:
	var normalized := path.strip_edges().replace("\\", "/")
	if normalized.begins_with("res://") or normalized.begins_with("user://"):
		return normalized
	return "res://" + normalized.trim_prefix("/")


func _on_wechat_subpackage_progress(args: Array, request_id: int, pack_name: String) -> void:
	if not _wechat_callbacks.has(request_id):
		return
	var progress := 0
	if args.size() > 0 and (typeof(args[0]) == TYPE_INT or typeof(args[0]) == TYPE_FLOAT):
		progress = clampi(int(args[0]), 0, 100)
	_wechat_callbacks[request_id]["last_progress"] = progress
	_record_event("wechat_subpackage_progress", pack_name, "", "", "wechat_subpackage", {"progress": progress})


func _on_wechat_subpackage_done(args: Array, request_id: int, pack_name: String, godot_pack_path: String) -> void:
	if not _wechat_callbacks.has(request_id):
		return
	var success := true
	var message := ""
	if args.size() > 0 and args[0] != null:
		message = String(args[0]).strip_edges()
		if not message.is_empty() and message != "100":
			success = false

	_record_event(
		"wechat_subpackage_load_complete" if success else "wechat_subpackage_load_failed",
		pack_name,
		godot_pack_path,
		"",
		"wechat_subpackage",
		{"message": message}
	)
	_wechat_load_results[request_id] = {
		"success": success,
		"pack_path": godot_pack_path,
		"message": message,
	}
	emit_signal("_wechat_subpackage_loaded", pack_name, success, godot_pack_path)


func _resolve_manifest_path(manifest_path: String) -> String:
	var requested_path := manifest_path.strip_edges()
	if requested_path.is_empty() or requested_path == DEFAULT_MANIFEST_PATH:
		for candidate_path in get_default_manifest_candidates():
			if FileAccess.file_exists(candidate_path):
				return candidate_path
		return DEFAULT_MANIFEST_PATH if requested_path.is_empty() else requested_path

	return requested_path


func _resolve_pack_path(pack_name: String, explicit_pack_path: String, base_path: String) -> String:
	if _manifest.is_empty():
		return ""

	var explicit_requested := not explicit_pack_path.strip_edges().is_empty()
	var pack_path := explicit_pack_path.strip_edges()
	if pack_path.is_empty():
		pack_path = get_pack_relative_path(pack_name).strip_edges()
	if pack_path.is_empty():
		return ""
	if _is_http_url(pack_path):
		return ""
	if not explicit_requested and not _is_safe_pack_reference(pack_path):
		return ""
	if explicit_requested and not pack_path.is_absolute_path() and not _is_safe_pack_reference(pack_path):
		return ""

	var resolved_base_path := base_path.strip_edges()
	if resolved_base_path.is_empty() and explicit_pack_path.strip_edges().is_empty() and not _loaded_manifest_path.is_empty():
		var manifest_directory := _loaded_manifest_path.get_base_dir()
		resolved_base_path = manifest_directory.get_base_dir() if String(_manifest.get("pack_path_base", "manifest_dir")) == "export_dir" else manifest_directory

	if not pack_path.contains("://") and not resolved_base_path.is_empty():
		pack_path = resolved_base_path.path_join(pack_path)

	if not OS.has_feature("web") and (pack_path.begins_with("res://") or pack_path.begins_with("user://")):
		pack_path = ProjectSettings.globalize_path(pack_path)

	return pack_path


func _apply_manifest_runtime_options() -> void:
	var budget_value: Variant = _manifest.get("cache_budget_mb", DEFAULT_CACHE_BUDGET_MB)
	if typeof(budget_value) == TYPE_INT or typeof(budget_value) == TYPE_FLOAT:
		_cache_budget_mb = max(1, int(budget_value))

	var remote_value: Variant = _manifest.get("remote", {})
	if typeof(remote_value) == TYPE_DICTIONARY:
		var remote: Dictionary = remote_value
		var remote_budget: Variant = remote.get("cache_budget_mb", _cache_budget_mb)
		if typeof(remote_budget) == TYPE_INT or typeof(remote_budget) == TYPE_FLOAT:
			_cache_budget_mb = max(1, int(remote_budget))


func _resolve_remote_pack_url(pack_name: String) -> String:
	if not _packs_by_name.has(pack_name):
		return ""
	return _resolve_remote_pack_url_from(_manifest, _packs_by_name[pack_name], _loaded_manifest_url)


func _resolve_remote_pack_url_from(manifest: Dictionary, pack: Dictionary, manifest_url: String) -> String:
	var raw_url := String(pack.get("remote_url", ""))
	if raw_url.is_empty():
		raw_url = String(pack.get("url", ""))
	if raw_url != raw_url.strip_edges():
		return ""
	if _is_https_url(raw_url):
		return raw_url
	if _is_http_url(raw_url):
		return ""

	var remote_path := String(pack.get("remote_path", ""))
	if remote_path.is_empty():
		remote_path = String(pack.get("relative_pack_path", ""))
	var normalized_remote_path := _normalize_remote_relative_path(remote_path)
	if normalized_remote_path.is_empty() or normalized_remote_path != remote_path:
		return ""

	var base_url := ""
	var remote_value: Variant = manifest.get("remote", {})
	if typeof(remote_value) == TYPE_DICTIONARY:
		var remote: Dictionary = remote_value
		base_url = String(remote.get("base_url", ""))
	if base_url.is_empty():
		base_url = String(manifest.get("remote_base_url", ""))
	if base_url.is_empty() and not manifest_url.is_empty():
		base_url = manifest_url.get_base_dir()
	if not _is_https_url(base_url):
		return ""

	return _join_url(base_url, normalized_remote_path)


func _resolve_cache_pack_path(pack_name: String) -> String:
	var pack: Dictionary = _packs_by_name.get(pack_name, {})
	var sha := String(pack.get("sha256", "")).strip_edges().to_lower()
	var name_id := pack_name.sha256_text().substr(0, 16)
	var content_id := sha.substr(0, 16) if sha.length() == 64 else "unverified"
	return CACHE_PACK_ROOT.path_join("pack-%s-%s%s" % [name_id, content_id, _pack_cache_extension()])


func _canonical_runtime_file_path(value: String) -> String:
	var path := value.strip_edges().replace("\\", "/")
	if path.begins_with("res://") or path.begins_with("user://"):
		path = ProjectSettings.globalize_path(path).replace("\\", "/")
	return path.simplify_path()


func _runtime_paths_equal(left: String, right: String) -> bool:
	var normalized_left := _canonical_runtime_file_path(left)
	var normalized_right := _canonical_runtime_file_path(right)
	return not normalized_left.is_empty() and normalized_left == normalized_right


func _pack_cache_extension() -> String:
	var explicit_extension := String(_manifest.get("pack_file_extension", "")).strip_edges().to_lower()
	if explicit_extension in [".bin", "bin"]:
		return ".bin"
	if String(_manifest.get("mode", "")).strip_edges().to_lower() == "minigame":
		return ".bin"
	return ".pck"


func _has_valid_pack_integrity(pack: Dictionary) -> bool:
	var expected_sha := String(pack.get("sha256", "")).strip_edges().to_lower()
	var expected_size := int(pack.get("size_bytes", 0))
	if expected_sha.length() != 64 or expected_size <= 0:
		return false
	return expected_sha.is_valid_hex_number(false)


func _verify_pack_file(pack_name: String, path: String, require_integrity: bool = false) -> bool:
	if not _packs_by_name.has(pack_name):
		return false
	var pack: Dictionary = _packs_by_name[pack_name]
	var expected_sha := String(pack.get("sha256", "")).strip_edges().to_lower()
	var expected_size := int(pack.get("size_bytes", 0))
	if require_integrity and not _has_valid_pack_integrity(pack):
		_record_event("pack_integrity_missing", pack_name, path)
		push_warning("SubpackRuntime requires SHA-256 and size_bytes for %s." % pack_name)
		return false
	if expected_size > 0:
		var actual_size := _file_size(path)
		if actual_size != expected_size:
			_record_event(
				"pack_size_failed",
				pack_name,
				path,
				"",
				"",
				{"expected_size": expected_size, "actual_size": actual_size}
			)
			push_warning("SubpackRuntime file size mismatch for %s." % pack_name)
			return false
		_record_event("pack_size_verified", pack_name, path, "", "", {"size_bytes": expected_size})
	if expected_sha.is_empty():
		return true

	var actual_sha := _sha256_file(path)
	if actual_sha != expected_sha:
		_record_event("pack_sha_failed", pack_name, path, "", "", {"expected_sha256": expected_sha, "actual_sha256": actual_sha})
		push_warning("SubpackRuntime SHA-256 mismatch for %s." % pack_name)
		return false
	_record_event("pack_sha_verified", pack_name, path, "", "", {"sha256": expected_sha})
	return true


func _download_to_file(
	url: String,
	target_path: String,
	timeout_seconds: float,
	expected_size: int = 0,
	max_size: int = 0
) -> bool:
	if not _is_https_url(url):
		_record_event("download_failed", "", target_path, url, "", {"message": "远程下载只允许 HTTPS。"})
		push_warning("SubpackRuntime rejected a non-HTTPS download URL: %s" % url)
		return false
	if not _ensure_user_directory(target_path.get_base_dir()):
		return false
	if not _remove_download_target(target_path):
		_record_event("download_failed", "", target_path, url, "", {"message": "无法清理旧的下载文件。"})
		push_warning("SubpackRuntime could not replace an existing download target: %s" % target_path)
		return false
	if _can_use_wechat_download_bridge():
		var wechat_success := await _download_to_file_wechat(url, target_path, timeout_seconds)
		return wechat_success and _validate_downloaded_file(target_path, expected_size, max_size, url, "wechat_download")
	if not OS.has_feature("web"):
		var native_success := await _download_to_file_native(
			url,
			target_path,
			timeout_seconds,
			expected_size,
			max_size
		)
		return native_success and _validate_downloaded_file(target_path, expected_size, max_size, url, "native_https")

	var parent := _get_http_request_parent()
	if parent == null:
		_record_event("download_failed", "", target_path, url, "", {"message": "没有可用的 SceneTree，无法创建 HTTPRequest。"})
		push_warning("SubpackRuntime could not find a SceneTree for HTTP downloads.")
		return false

	var request := HTTPRequest.new()
	var write_response_body := OS.has_feature("web")
	request.use_threads = not write_response_body
	request.timeout = max(timeout_seconds, 1.0)
	request.accept_gzip = false
	if max_size > 0:
		request.body_size_limit = max_size
	# Web/mini-game file systems cannot reliably receive HTTPRequest.download_file
	# writes. Keep the response body and persist it through FileAccess instead.
	if not write_response_body:
		request.download_file = target_path
	if not await _attach_http_request(parent, request):
		request.free()
		_record_event("download_failed", "", target_path, url, "", {"message": "HTTPRequest 没有进入 SceneTree，无法启动请求。"})
		return false

	var error := request.request(url)
	if error != OK:
		request.queue_free()
		_record_event("download_failed", "", target_path, url, "", {"message": "请求启动失败: %s" % _error_name(error), "error": error})
		push_warning("SubpackRuntime failed to start HTTP request: %s" % url)
		return false

	var completed: Array = await request.request_completed
	request.queue_free()
	if completed.size() < 4:
		_remove_download_target(target_path)
		_record_event("download_failed", "", target_path, url, "", {"message": "HTTP 完成信号格式无效。"})
		push_warning("SubpackRuntime received an invalid HTTP completion signal: %s" % url)
		return false

	var result := int(completed[0])
	var response_code := int(completed[1])
	var response_body := PackedByteArray()
	if completed[3] is PackedByteArray:
		response_body = completed[3]
	if result != HTTPRequest.RESULT_SUCCESS or response_code < 200 or response_code >= 300:
		_remove_download_target(target_path)
		var message := "HTTP 下载失败: %s，状态码 %d" % [_http_request_result_name(result), response_code]
		if response_code == 0:
			message += "；如果当前是 Web/小游戏运行环境，优先检查远端域名 CORS、HTTPS 证书和平台合法域名白名单。"
		_record_event(
			"download_failed",
			"",
			target_path,
			url,
			"",
			{
				"message": message,
				"result": result,
				"response_code": response_code,
			}
		)
		push_warning("SubpackRuntime HTTP download failed (%s, %s): %s" % [result, response_code, url])
		return false

	if write_response_body or not FileAccess.file_exists(target_path):
		if response_body.is_empty():
			_remove_download_target(target_path)
			_record_event("download_failed", "", target_path, url, "", {"message": "HTTP 请求成功，但响应内容为空。"})
			push_warning("SubpackRuntime HTTP request returned an empty body: %s" % url)
			return false
		if not _write_download_body(target_path, response_body):
			_remove_download_target(target_path)
			_record_event("download_failed", "", target_path, url, "", {"message": "HTTP 请求成功，但响应内容无法写入文件。"})
			push_warning("SubpackRuntime could not persist the HTTP response: %s" % target_path)
			return false

	var written_size := _file_size(target_path)
	if written_size > 0:
		if write_response_body and written_size != response_body.size():
			_remove_download_target(target_path)
			_record_event(
				"download_failed",
				"",
				target_path,
				url,
				"",
				{
					"message": "HTTP 响应写入不完整。",
					"expected_size": response_body.size(),
					"written_size": written_size,
				}
			)
			push_warning("SubpackRuntime wrote an incomplete HTTP response: %s" % target_path)
			return false
		return _validate_downloaded_file(target_path, expected_size, max_size, url, "http_request")

	_record_event("download_failed", "", target_path, url, "", {"message": "HTTP 请求成功，但目标文件没有写入。"})
	push_warning("SubpackRuntime HTTP request succeeded but no file was written: %s" % target_path)
	return false


func _download_to_file_native(
	url: String,
	target_path: String,
	timeout_seconds: float,
	expected_size: int,
	max_size: int
) -> bool:
	var tree := _get_scene_tree()
	if tree == null:
		_record_event("download_failed", "", target_path, url, "native_https", {"message": "没有可用的 SceneTree，无法执行原生 HTTPS 下载。"})
		return false

	var parsed := _parse_https_url(url)
	if parsed.is_empty():
		_record_event("download_failed", "", target_path, url, "native_https", {"message": "HTTPS 地址解析失败。"})
		return false

	var deadline := Time.get_ticks_msec() + int(max(timeout_seconds, 1.0) * 1000.0)
	var host := String(parsed.get("host", ""))
	var address_types: Array[int] = []
	if host.is_valid_ip_address():
		address_types.append(IP.TYPE_IPV6 if host.contains(":") else IP.TYPE_IPV4)
	else:
		# Prefer IPv4 for dual-stack hosts. Godot's stock HTTP client can remain
		# stuck in TLS on an unreachable IPv6 candidate and never try IPv4.
		address_types.assign([IP.TYPE_IPV4, IP.TYPE_IPV6])

	var last_message := "没有可用的网络地址。"
	for address_type in address_types:
		var addresses := PackedStringArray([host]) if host.is_valid_ip_address() else await _resolve_host_addresses(
			host,
			address_type,
			min(deadline, Time.get_ticks_msec() + int(DEFAULT_NATIVE_HTTP_DNS_TIMEOUT_SECONDS * 1000.0)),
			tree
		)
		for address in addresses:
			if Time.get_ticks_msec() >= deadline:
				last_message = "HTTPS 下载超时。"
				break
			_remove_download_target(target_path)
			_record_event(
				"download_transport_attempt",
				"",
				target_path,
				url,
				"native_https",
				{
					"address": address,
					"address_family": "ipv6" if address.contains(":") else "ipv4",
				}
			)
			var attempt: Dictionary = await _download_from_native_address(
				parsed,
				address,
				target_path,
				deadline,
				expected_size,
				max_size,
				tree
			)
			if bool(attempt.get("success", false)):
				_record_event(
					"download_transport_selected",
					"",
					target_path,
					url,
					"native_https",
					{
						"address": address,
						"address_family": "ipv6" if address.contains(":") else "ipv4",
					}
				)
				return true
			last_message = String(attempt.get("message", "原生 HTTPS 下载失败。"))
			_record_event(
				"download_transport_attempt_failed",
				"",
				target_path,
				url,
				"native_https",
				{
					"address": address,
					"address_family": "ipv6" if address.contains(":") else "ipv4",
					"message": last_message,
				}
			)
			if not bool(attempt.get("retryable", true)):
				_remove_download_target(target_path)
				_record_event("download_failed", "", target_path, url, "native_https", {"message": last_message})
				push_warning("SubpackRuntime native HTTPS download failed: %s" % url)
				return false

	_remove_download_target(target_path)
	_record_event("download_failed", "", target_path, url, "native_https", {"message": last_message})
	push_warning("SubpackRuntime native HTTPS download failed: %s" % url)
	return false


func _resolve_host_addresses(host: String, address_type: int, deadline: int, tree: SceneTree) -> PackedStringArray:
	var result := PackedStringArray()
	var resolver_id := IP.resolve_hostname_queue_item(host, address_type)
	if resolver_id == IP.RESOLVER_INVALID_ID:
		return result

	while Time.get_ticks_msec() < deadline:
		var status := IP.get_resolve_item_status(resolver_id)
		if status == IP.RESOLVER_STATUS_DONE:
			for address_value in IP.get_resolve_item_addresses(resolver_id):
				var address := String(address_value)
				if not address.is_empty() and not result.has(address):
					result.append(address)
			IP.erase_resolve_item(resolver_id)
			return result
		if status == IP.RESOLVER_STATUS_ERROR or status == IP.RESOLVER_STATUS_NONE:
			IP.erase_resolve_item(resolver_id)
			return result
		await tree.process_frame

	IP.erase_resolve_item(resolver_id)
	return result


func _download_from_native_address(
	parsed: Dictionary,
	address: String,
	target_path: String,
	deadline: int,
	expected_size: int,
	max_size: int,
	tree: SceneTree
) -> Dictionary:
	var host := String(parsed.get("host", ""))
	var port := int(parsed.get("port", 443))
	var client := HTTPClient.new()
	client.set_read_chunk_size(NATIVE_HTTP_READ_CHUNK_BYTES)
	var tls_options := TLSOptions.client(null, host)
	var connect_error := client.connect_to_host(address, port, tls_options)
	if connect_error != OK:
		client.close()
		return _native_http_result(false, true, "连接启动失败: %s" % _error_name(connect_error))

	var connect_deadline := min(
		deadline,
		Time.get_ticks_msec() + int(DEFAULT_NATIVE_HTTP_CONNECT_TIMEOUT_SECONDS * 1000.0)
	)
	while Time.get_ticks_msec() < connect_deadline:
		var poll_error := client.poll()
		var status := client.get_status()
		if status == HTTPClient.STATUS_CONNECTED:
			break
		if status in [
			HTTPClient.STATUS_CANT_RESOLVE,
			HTTPClient.STATUS_CANT_CONNECT,
			HTTPClient.STATUS_CONNECTION_ERROR,
			HTTPClient.STATUS_TLS_HANDSHAKE_ERROR,
			HTTPClient.STATUS_DISCONNECTED,
		]:
			client.close()
			return _native_http_result(
				false,
				true,
				"连接失败: %s / %s" % [_http_client_status_name(status), _error_name(poll_error)]
			)
		await tree.process_frame

	if client.get_status() != HTTPClient.STATUS_CONNECTED:
		client.close()
		return _native_http_result(false, true, "连接或 TLS 握手超时。")

	var headers := PackedStringArray([
		"Host: %s" % String(parsed.get("authority", host)),
		"Accept: application/octet-stream",
		"Accept-Encoding: identity",
	])
	var request_error := client.request(
		HTTPClient.METHOD_GET,
		String(parsed.get("request_target", "/")),
		headers
	)
	if request_error != OK:
		client.close()
		return _native_http_result(false, true, "请求发送失败: %s" % _error_name(request_error))

	var output: FileAccess = null
	var response_seen := false
	var response_length := -1
	var written_size := 0
	while Time.get_ticks_msec() < deadline:
		var poll_error := client.poll()
		var status := client.get_status()
		if not response_seen and client.has_response():
			var response_code := client.get_response_code()
			if response_code < 200 or response_code >= 300:
				client.close()
				return _native_http_result(false, false, "HTTP 状态码 %d。" % response_code)
			response_length = int(client.get_response_body_length())
			if expected_size > 0 and response_length >= 0 and response_length != expected_size:
				client.close()
				return _native_http_result(
					false,
					false,
					"服务器声明的文件大小不匹配: 预期 %d，实际 %d。" % [expected_size, response_length]
				)
			if max_size > 0 and response_length > max_size:
				client.close()
				return _native_http_result(false, false, "HTTP 响应超过允许大小。")
			output = FileAccess.open(target_path, FileAccess.WRITE)
			if output == null:
				client.close()
				return _native_http_result(false, false, "无法打开下载目标: %s" % target_path)
			response_seen = true

		if status == HTTPClient.STATUS_BODY:
			var chunk := client.read_response_body_chunk()
			if not chunk.is_empty():
				output.store_buffer(chunk)
				written_size += chunk.size()
				if output.get_error() != OK:
					output.close()
					client.close()
					return _native_http_result(false, false, "写入下载文件失败。")
				if (max_size > 0 and written_size > max_size) or (expected_size > 0 and written_size > expected_size):
					output.close()
					client.close()
					return _native_http_result(false, false, "下载内容超过声明大小。")
		elif response_seen and status == HTTPClient.STATUS_CONNECTED:
			return _finish_native_http_download(client, output, target_path, written_size, response_length, expected_size, max_size)
		elif response_seen and status in [HTTPClient.STATUS_DISCONNECTED, HTTPClient.STATUS_CONNECTION_ERROR]:
			if response_length < 0 or _native_http_body_is_complete(written_size, response_length, expected_size):
				return _finish_native_http_download(client, output, target_path, written_size, response_length, expected_size, max_size)
			output.close()
			client.close()
			return _native_http_result(false, true, "连接提前关闭，文件未完整下载。")
		elif status in [
			HTTPClient.STATUS_CANT_RESOLVE,
			HTTPClient.STATUS_CANT_CONNECT,
			HTTPClient.STATUS_CONNECTION_ERROR,
			HTTPClient.STATUS_TLS_HANDSHAKE_ERROR,
		]:
			if output != null:
				output.close()
			client.close()
			return _native_http_result(
				false,
				true,
				"下载连接失败: %s / %s" % [_http_client_status_name(status), _error_name(poll_error)]
			)
		await tree.process_frame

	if output != null:
		output.close()
	client.close()
	return _native_http_result(false, true, "HTTPS 下载超时。")


func _native_http_body_is_complete(written_size: int, response_length: int, expected_size: int) -> bool:
	if expected_size > 0:
		return written_size == expected_size
	return response_length >= 0 and written_size == response_length


func _finish_native_http_download(
	client: HTTPClient,
	output: FileAccess,
	target_path: String,
	written_size: int,
	response_length: int,
	expected_size: int,
	max_size: int
) -> Dictionary:
	if output == null:
		client.close()
		return _native_http_result(false, false, "HTTP 请求成功，但响应内容为空。")
	output.flush()
	var file_error := output.get_error()
	output.close()
	client.close()
	if file_error != OK:
		return _native_http_result(false, false, "刷新下载文件失败: %s" % _error_name(file_error))
	if response_length >= 0 and written_size != response_length:
		return _native_http_result(
			false,
			true,
			"HTTP 响应写入不完整: 预期 %d，实际 %d。" % [response_length, written_size]
		)
	if expected_size > 0 and written_size != expected_size:
		return _native_http_result(
			false,
			true,
			"下载文件大小不匹配: 预期 %d，实际 %d。" % [expected_size, written_size]
		)
	if max_size > 0 and written_size > max_size:
		return _native_http_result(false, false, "下载文件超过允许大小。")
	if written_size <= 0 or _file_size(target_path) != written_size:
		return _native_http_result(false, false, "HTTP 请求成功，但目标文件没有完整写入。")
	return _native_http_result(true, false, "")


func _native_http_result(success: bool, retryable: bool, message: String) -> Dictionary:
	return {
		"success": success,
		"retryable": retryable,
		"message": message,
	}


func _validate_downloaded_file(
	target_path: String,
	expected_size: int,
	max_size: int,
	url: String,
	source: String
) -> bool:
	var written_size := _file_size(target_path)
	var message := ""
	if not FileAccess.file_exists(target_path) or written_size <= 0:
		message = "下载完成，但目标文件不存在或为空。"
	elif expected_size > 0 and written_size != expected_size:
		message = "下载文件大小不匹配: 预期 %d，实际 %d。" % [expected_size, written_size]
	elif max_size > 0 and written_size > max_size:
		message = "下载文件超过允许大小。"
	if message.is_empty():
		return true

	_remove_download_target(target_path)
	_record_event(
		"download_failed",
		"",
		target_path,
		url,
		source,
		{
			"message": message,
			"expected_size": expected_size,
			"written_size": written_size,
			"max_size": max_size,
		}
	)
	push_warning("SubpackRuntime rejected an incomplete or oversized download: %s" % url)
	return false


func _http_client_status_name(status: int) -> String:
	match status:
		HTTPClient.STATUS_DISCONNECTED:
			return "未连接"
		HTTPClient.STATUS_RESOLVING:
			return "正在解析域名"
		HTTPClient.STATUS_CANT_RESOLVE:
			return "无法解析域名"
		HTTPClient.STATUS_CONNECTING:
			return "正在连接"
		HTTPClient.STATUS_CANT_CONNECT:
			return "无法连接服务器"
		HTTPClient.STATUS_CONNECTED:
			return "已连接"
		HTTPClient.STATUS_REQUESTING:
			return "请求中"
		HTTPClient.STATUS_BODY:
			return "接收响应中"
		HTTPClient.STATUS_CONNECTION_ERROR:
			return "连接中断"
		HTTPClient.STATUS_TLS_HANDSHAKE_ERROR:
			return "TLS/HTTPS 握手失败"
		_:
			return "未知状态 %d" % status


func _can_use_wechat_download_bridge() -> bool:
	var sdk = _get_wechat_sdk()
	if sdk == null:
		return false
	var bridge_version: Variant = sdk.godot_subpack_download_version
	return (typeof(bridge_version) == TYPE_INT or typeof(bridge_version) == TYPE_FLOAT) and int(bridge_version) >= 1


func _download_to_file_wechat(url: String, target_path: String, timeout_seconds: float) -> bool:
	var sdk = _get_wechat_sdk()
	if sdk == null:
		return false
	var tree := _get_scene_tree()
	if tree == null:
		return false

	_wechat_download_sequence += 1
	var request_id := _wechat_download_sequence
	var progress_callback = JavaScriptBridge.create_callback(
		Callable(self, "_on_wechat_download_progress").bind(request_id)
	)
	var done_callback = JavaScriptBridge.create_callback(
		Callable(self, "_on_wechat_download_done").bind(request_id, target_path)
	)
	_wechat_download_callbacks[request_id] = {
		"done": done_callback,
		"progress": progress_callback,
	}

	var absolute_target_path := ProjectSettings.globalize_path(target_path)
	var timeout_ms := int(max(timeout_seconds, 1.0) * 1000.0)
	sdk.download_pack(url, absolute_target_path, timeout_ms, progress_callback, done_callback)

	var deadline := Time.get_ticks_msec() + timeout_ms + 5000
	while not _wechat_download_results.has(request_id) and Time.get_ticks_msec() < deadline:
		await tree.process_frame

	var result: Dictionary = _wechat_download_results.get(request_id, {})
	_wechat_download_results.erase(request_id)
	_wechat_download_callbacks.erase(request_id)
	if result.is_empty():
		_remove_download_target(target_path)
		_record_event(
			"download_failed",
			"",
			target_path,
			url,
			"wechat_download",
			{"message": "微信小游戏下载超时。", "timeout_ms": timeout_ms}
		)
		return false

	var success := bool(result.get("success", false))
	var message := String(result.get("message", "")).strip_edges()
	if not success:
		_remove_download_target(target_path)
		_record_event(
			"download_failed",
			"",
			target_path,
			url,
			"wechat_download",
			{"message": "微信小游戏下载失败: %s" % message}
		)
		return false

	var written_size := _file_size(target_path)
	if not FileAccess.file_exists(target_path) or written_size <= 0:
		_remove_download_target(target_path)
		_record_event(
			"download_failed",
			"",
			target_path,
			url,
			"wechat_download",
			{"message": "微信小游戏下载完成，但文件没有写入 Godot 用户目录。"}
		)
		return false
	return true


func _on_wechat_download_progress(args: Array, request_id: int) -> void:
	if not _wechat_download_callbacks.has(request_id):
		return
	var progress := 0
	if args.size() > 0 and (typeof(args[0]) == TYPE_INT or typeof(args[0]) == TYPE_FLOAT):
		progress = clampi(int(args[0]), 0, 100)
	_wechat_download_callbacks[request_id]["last_progress"] = progress


func _on_wechat_download_done(args: Array, request_id: int, target_path: String) -> void:
	if not _wechat_download_callbacks.has(request_id):
		return
	var message := ""
	if args.size() > 0 and args[0] != null:
		message = String(args[0]).strip_edges()
	_wechat_download_results[request_id] = {
		"success": message.is_empty(),
		"target_path": target_path,
		"message": message,
	}
	emit_signal("_wechat_download_completed", request_id, message.is_empty(), target_path, message)


func _write_download_body(target_path: String, body: PackedByteArray) -> bool:
	var file := FileAccess.open(target_path, FileAccess.WRITE)
	if file == null:
		return false

	file.store_buffer(body)
	file.flush()
	var written_size := file.get_position()
	file = null
	return written_size == body.size() and FileAccess.file_exists(target_path) and _file_size(target_path) == body.size()


func _promote_download_to_cache(temp_path: String, cached_pack_path: String) -> bool:
	if FileAccess.file_exists(cached_pack_path) and not _remove_download_target(cached_pack_path):
		return false

	# WXMEMFS renames the in-memory node before resolving its backing wx path.
	# Copying on Web keeps the persistent file and the mounted node in sync.
	if OS.has_feature("web"):
		if not _copy_file_contents(temp_path, cached_pack_path):
			_remove_download_target(cached_pack_path)
			return false
		_remove_download_target(temp_path)
		return true

	return DirAccess.rename_absolute(
		ProjectSettings.globalize_path(temp_path),
		ProjectSettings.globalize_path(cached_pack_path)
	) == OK


func _promote_verified_manifest(temp_path: String, target_path: String) -> bool:
	var backup_path := target_path + ".previous"
	if not _is_safe_user_cache_file(target_path) or not _is_safe_user_cache_file(backup_path):
		return false
	if FileAccess.file_exists(target_path):
		var backup_temp := _unique_download_temp_path(backup_path)
		if not _copy_file_contents(target_path, backup_temp) or not _replace_file_without_backup(backup_temp, backup_path):
			_remove_download_target(backup_temp)
			return false
	if _replace_file_without_backup(temp_path, target_path):
		return true
	if FileAccess.file_exists(backup_path):
		var restore_temp := _unique_download_temp_path(target_path)
		if _copy_file_contents(backup_path, restore_temp):
			_replace_file_without_backup(restore_temp, target_path)
	return false


func _copy_file_contents(source_path: String, target_path: String) -> bool:
	var source := FileAccess.open(source_path, FileAccess.READ)
	if source == null:
		return false
	var expected_size := source.get_length()
	var target := FileAccess.open(target_path, FileAccess.WRITE)
	if target == null:
		return false

	const COPY_CHUNK_SIZE := 1024 * 1024
	while source.get_position() < expected_size:
		var remaining := expected_size - source.get_position()
		var chunk := source.get_buffer(min(COPY_CHUNK_SIZE, remaining))
		if chunk.is_empty() and remaining > 0:
			return false
		target.store_buffer(chunk)

	target.flush()
	var written_size := target.get_position()
	target = null
	source = null
	return written_size == expected_size and FileAccess.file_exists(target_path) and _file_size(target_path) == expected_size


func _prepare_mount_path(pack_name: String, verified_pack_path: String, source: String) -> String:
	if not OS.has_feature("web"):
		return verified_pack_path
	var source_kind := source.strip_edges().to_lower()
	if source_kind not in ["cache", "remote"] and not verified_pack_path.begins_with("user://"):
		return verified_pack_path
	return _prepare_mount_shadow(pack_name, verified_pack_path)


func _prepare_mount_shadow(pack_name: String, verified_pack_path: String, shadow_root: String = MOUNT_SHADOW_ROOT) -> String:
	if not _packs_by_name.has(pack_name):
		return ""
	var pack: Dictionary = _packs_by_name[pack_name]
	var expected_sha := String(pack.get("sha256", "")).strip_edges().to_lower()
	var expected_size := int(pack.get("size_bytes", 0))
	if expected_sha.length() != 64 or not expected_sha.is_valid_hex_number(false) or expected_size <= 0:
		_record_event("pack_mount_shadow_integrity_missing", pack_name, verified_pack_path, "", "mount_shadow")
		push_warning("SubpackRuntime requires verified integrity metadata before preparing a Web mount shadow: %s" % pack_name)
		return ""

	var resolved_root := shadow_root.strip_edges().trim_suffix("/")
	if resolved_root.is_empty() or (resolved_root != MOUNT_SHADOW_ROOT and not resolved_root.begins_with("user://")):
		push_warning("SubpackRuntime rejected an invalid mount shadow root: %s" % shadow_root)
		return ""
	var absolute_root := ProjectSettings.globalize_path(resolved_root)
	if DirAccess.make_dir_recursive_absolute(absolute_root) != OK:
		_record_event("pack_mount_shadow_failed", pack_name, resolved_root, "", "mount_shadow", {"message": "无法创建挂载影子目录。"})
		return ""

	var shadow_path := resolved_root.path_join(expected_sha + ".pck")
	if FileAccess.file_exists(shadow_path):
		if _file_size(shadow_path) == expected_size and _sha256_file(shadow_path) == expected_sha:
			_record_event("pack_mount_shadow_reused", pack_name, shadow_path, "", "mount_shadow", {"origin_path": verified_pack_path})
			return shadow_path
		if DirAccess.remove_absolute(ProjectSettings.globalize_path(shadow_path)) != OK:
			_record_event("pack_mount_shadow_failed", pack_name, shadow_path, "", "mount_shadow", {"message": "无法清理损坏的挂载影子。"})
			return ""

	_mount_shadow_sequence += 1
	var temp_path := "%s.tmp-%d-%d" % [shadow_path, Time.get_ticks_usec(), _mount_shadow_sequence]
	if FileAccess.file_exists(temp_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp_path))
	if not _copy_file_contents(verified_pack_path, temp_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp_path))
		_record_event("pack_mount_shadow_failed", pack_name, temp_path, "", "mount_shadow", {"message": "复制挂载影子失败。"})
		return ""
	if _file_size(temp_path) != expected_size or _sha256_file(temp_path) != expected_sha:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp_path))
		_record_event("pack_mount_shadow_failed", pack_name, temp_path, "", "mount_shadow", {"message": "挂载影子完整性校验失败。"})
		return ""
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(temp_path), ProjectSettings.globalize_path(shadow_path)) != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp_path))
		_record_event("pack_mount_shadow_failed", pack_name, shadow_path, "", "mount_shadow", {"message": "提交挂载影子失败。"})
		return ""
	if _file_size(shadow_path) != expected_size or _sha256_file(shadow_path) != expected_sha:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(shadow_path))
		_record_event("pack_mount_shadow_failed", pack_name, shadow_path, "", "mount_shadow", {"message": "最终挂载影子完整性校验失败。"})
		return ""

	_record_event(
		"pack_mount_shadow_ready",
		pack_name,
		shadow_path,
		"",
		"mount_shadow",
		{"origin_path": verified_pack_path, "size_bytes": expected_size, "sha256": expected_sha}
	)
	return shadow_path


func _remove_download_target(target_path: String) -> bool:
	if not FileAccess.file_exists(target_path):
		return true
	return DirAccess.remove_absolute(ProjectSettings.globalize_path(target_path)) == OK


func _unique_download_temp_path(target_path: String) -> String:
	_download_sequence += 1
	return "%s.download-%d-%d" % [target_path, Time.get_ticks_usec(), _download_sequence]


func _attach_http_request(parent: Node, request: HTTPRequest) -> bool:
	if parent == null or not parent.is_inside_tree():
		return false

	parent.add_child.call_deferred(request)
	var tree := parent.get_tree()
	for _i in range(8):
		await tree.process_frame
		if is_instance_valid(request) and request.is_inside_tree():
			return true
	return false


func _get_http_request_parent() -> Node:
	var tree := _get_scene_tree()
	if tree != null:
		return tree.root
	return null


func _get_scene_tree() -> SceneTree:
	var main_loop := Engine.get_main_loop()
	if main_loop is SceneTree:
		return main_loop as SceneTree
	return null


func _ensure_user_directory(path: String) -> bool:
	var absolute_path := ProjectSettings.globalize_path(path)
	var error := DirAccess.make_dir_recursive_absolute(absolute_path)
	if error != OK:
		push_warning("SubpackRuntime failed to create directory: %s" % path)
		return false
	return true


func _sha256_file(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""

	var context := HashingContext.new()
	if context.start(HashingContext.HASH_SHA256) != OK:
		return ""

	const CHUNK_SIZE := 65536
	while file.get_position() < file.get_length():
		var remaining := file.get_length() - file.get_position()
		context.update(file.get_buffer(min(CHUNK_SIZE, remaining)))

	return context.finish().hex_encode()


func _touch_cache_entry(pack_name: String, cached_pack_path: String) -> void:
	if not _is_exact_cache_pack_path(cached_pack_path) or not _verify_pack_file(pack_name, cached_pack_path, true):
		return
	var index := _load_cache_index()
	var packs: Dictionary = index.get("packs", {})
	var pack: Dictionary = _packs_by_name.get(pack_name, {})
	var cache_key := _manifest_generation_id + ":" + pack_name
	packs[cache_key] = {
		"pack_name": pack_name,
		"generation_id": _manifest_generation_id,
		"path": cached_pack_path,
		"sha256": String(pack.get("sha256", "")).strip_edges().to_lower(),
		"size_bytes": _file_size(cached_pack_path),
		"last_access": int(Time.get_unix_time_from_system()),
	}
	index["packs"] = packs
	_save_cache_index(index)


func _evict_lru_cache(exempt_path: String) -> void:
	var budget_bytes := int(_cache_budget_mb) * 1024 * 1024
	if budget_bytes <= 0:
		return

	var index := _load_cache_index()
	var packs: Dictionary = index.get("packs", {})
	var entries: Array = []
	var total_size := 0

	for pack_name in packs.keys():
		var entry: Dictionary = packs[pack_name]
		var path := String(entry.get("path", ""))
		var size_bytes := int(entry.get("size_bytes", 0))
		total_size += size_bytes
		entries.append({
			"key": String(pack_name),
			"name": String(entry.get("pack_name", pack_name)),
			"path": path,
			"size_bytes": size_bytes,
			"last_access": int(entry.get("last_access", 0)),
		})

	if total_size <= budget_bytes:
		return

	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("last_access", 0)) < int(b.get("last_access", 0))
	)

	for entry in entries:
		if total_size <= budget_bytes:
			break
		var pack_name := String(entry.get("name", ""))
		var cache_key := String(entry.get("key", pack_name))
		var path := String(entry.get("path", ""))
		if path == exempt_path or _loaded_subpacks.has(pack_name):
			continue
		if FileAccess.file_exists(path):
			if DirAccess.remove_absolute(ProjectSettings.globalize_path(path)) != OK:
				continue
		total_size -= int(entry.get("size_bytes", 0))
		packs.erase(cache_key)

	index["packs"] = packs
	_save_cache_index(index)


func _load_cache_index() -> Dictionary:
	var primary := _read_cache_index(CACHE_INDEX_PATH)
	if not primary.is_empty():
		return primary

	var backup := _read_cache_index(CACHE_INDEX_BACKUP_PATH)
	if not backup.is_empty():
		if _restore_cache_index_from_backup():
			_record_event("cache_index_recovered", "", CACHE_INDEX_PATH, "", "cache")
		else:
			_record_event("cache_index_recovery_failed", "", CACHE_INDEX_PATH, "", "cache")
		return backup

	if FileAccess.file_exists(CACHE_INDEX_PATH) or FileAccess.file_exists(CACHE_INDEX_BACKUP_PATH):
		_record_event("cache_index_discarded", "", CACHE_INDEX_PATH, "", "cache")
		push_warning("SubpackRuntime cache index is invalid; the cache will be rebuilt from verified downloads.")
	return _new_cache_index()


func _new_cache_index() -> Dictionary:
	return {
		"format": CACHE_INDEX_FORMAT,
		"version": CACHE_INDEX_VERSION,
		"packs": {},
	}


func _read_cache_index(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = _parse_json_value(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var source: Dictionary = parsed
	if String(source.get("format", "")) != CACHE_INDEX_FORMAT or int(source.get("version", 0)) != CACHE_INDEX_VERSION:
		return {}
	var packs_value: Variant = source.get("packs", {})
	if typeof(packs_value) != TYPE_DICTIONARY:
		return {}

	var valid_packs: Dictionary = {}
	var source_packs: Dictionary = packs_value
	for cache_key_value in source_packs.keys():
		var cache_key := String(cache_key_value)
		var entry_value: Variant = source_packs[cache_key_value]
		if typeof(entry_value) != TYPE_DICTIONARY:
			_record_event("cache_entry_discarded", "", path, "", "cache", {"cache_key": cache_key})
			continue
		var entry := _validate_cache_entry(cache_key, entry_value)
		if entry.is_empty():
			_record_event("cache_entry_discarded", "", String((entry_value as Dictionary).get("path", "")), "", "cache", {"cache_key": cache_key})
			continue
		valid_packs[cache_key] = entry
	return {
		"format": CACHE_INDEX_FORMAT,
		"version": CACHE_INDEX_VERSION,
		"packs": valid_packs,
	}


func _validate_cache_entry(cache_key: String, entry: Dictionary) -> Dictionary:
	var pack_name := String(entry.get("pack_name", "")).strip_edges()
	var generation_id := String(entry.get("generation_id", "")).strip_edges()
	var path := String(entry.get("path", "")).strip_edges().replace("\\", "/")
	var sha256 := String(entry.get("sha256", "")).strip_edges().to_lower()
	var size_bytes := int(entry.get("size_bytes", 0))
	var last_access := int(entry.get("last_access", 0))
	if not _is_valid_pack_name(pack_name) or generation_id.is_empty() or generation_id.length() > 128:
		return {}
	if cache_key != generation_id + ":" + pack_name:
		return {}
	if sha256.length() != 64 or not sha256.is_valid_hex_number(false) or size_bytes <= 0 or last_access < 0:
		return {}
	if not _is_exact_cache_pack_path(path) or not FileAccess.file_exists(path):
		return {}
	if _file_size(path) != size_bytes or _sha256_file(path) != sha256:
		_remove_download_target(path)
		return {}
	return {
		"pack_name": pack_name,
		"generation_id": generation_id,
		"path": path,
		"sha256": sha256,
		"size_bytes": size_bytes,
		"last_access": last_access,
	}


func _save_cache_index(index: Dictionary) -> void:
	if not _ensure_user_directory(CACHE_ROOT):
		return
	var normalized := _new_cache_index()
	var packs_value: Variant = index.get("packs", {})
	if typeof(packs_value) == TYPE_DICTIONARY:
		normalized["packs"] = packs_value
	var temp_path := _unique_download_temp_path(CACHE_INDEX_PATH)
	var file := FileAccess.open(temp_path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(normalized, "\t"))
	file.flush()
	file = null

	if FileAccess.file_exists(CACHE_INDEX_PATH) and not _read_cache_index(CACHE_INDEX_PATH).is_empty():
		var backup_temp := _unique_download_temp_path(CACHE_INDEX_BACKUP_PATH)
		if not _copy_file_contents(CACHE_INDEX_PATH, backup_temp) or not _replace_file_without_backup(backup_temp, CACHE_INDEX_BACKUP_PATH):
			_remove_download_target(temp_path)
			_remove_download_target(backup_temp)
			push_warning("SubpackRuntime failed to preserve the previous cache index.")
			return

	if not _replace_file_without_backup(temp_path, CACHE_INDEX_PATH):
		_remove_download_target(temp_path)
		_restore_cache_index_from_backup()
		push_warning("SubpackRuntime failed to atomically update the cache index.")


func _replace_file_without_backup(source_path: String, target_path: String) -> bool:
	if FileAccess.file_exists(target_path) and not _remove_download_target(target_path):
		return false
	if OS.has_feature("web"):
		if not _copy_file_contents(source_path, target_path):
			_remove_download_target(target_path)
			return false
		_remove_download_target(source_path)
		return true
	return DirAccess.rename_absolute(
		ProjectSettings.globalize_path(source_path),
		ProjectSettings.globalize_path(target_path)
	) == OK


func _restore_cache_index_from_backup() -> bool:
	if not FileAccess.file_exists(CACHE_INDEX_BACKUP_PATH):
		return false
	var temp_path := _unique_download_temp_path(CACHE_INDEX_PATH)
	if not _copy_file_contents(CACHE_INDEX_BACKUP_PATH, temp_path):
		return false
	if not _replace_file_without_backup(temp_path, CACHE_INDEX_PATH):
		_remove_download_target(temp_path)
		return false
	return true


func _file_size(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return int(file.get_length()) if file != null else 0


func _record_event(kind: String, pack_name: String = "", path: String = "", url: String = "", source: String = "", details: Dictionary = {}) -> void:
	var event := {
		"kind": kind,
		"pack": pack_name,
		"path": path,
		"url": url,
		"source": source,
		"time_msec": Time.get_ticks_msec(),
	}
	for key in details.keys():
		event[key] = details[key]
	_runtime_events.append(event)


func _http_request_result_name(result: int) -> String:
	match result:
		HTTPRequest.RESULT_SUCCESS:
			return "成功"
		HTTPRequest.RESULT_CHUNKED_BODY_SIZE_MISMATCH:
			return "分块响应大小不匹配"
		HTTPRequest.RESULT_CANT_CONNECT:
			return "无法连接服务器"
		HTTPRequest.RESULT_CANT_RESOLVE:
			return "无法解析域名"
		HTTPRequest.RESULT_CONNECTION_ERROR:
			return "连接中断"
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return "TLS/HTTPS 握手失败"
		HTTPRequest.RESULT_NO_RESPONSE:
			return "服务器无响应"
		HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
			return "响应体超过限制"
		HTTPRequest.RESULT_BODY_DECOMPRESS_FAILED:
			return "响应体解压失败"
		HTTPRequest.RESULT_REQUEST_FAILED:
			return "请求失败"
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN:
			return "无法打开下载文件"
		HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			return "下载文件写入失败"
		HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
			return "重定向次数过多"
		HTTPRequest.RESULT_TIMEOUT:
			return "请求超时"
		_:
			return "未知错误 %d" % result


func _error_name(error: int) -> String:
	match error:
		OK:
			return "OK"
		FAILED:
			return "FAILED"
		ERR_UNAVAILABLE:
			return "ERR_UNAVAILABLE"
		ERR_UNCONFIGURED:
			return "ERR_UNCONFIGURED"
		ERR_UNAUTHORIZED:
			return "ERR_UNAUTHORIZED"
		ERR_PARAMETER_RANGE_ERROR:
			return "ERR_PARAMETER_RANGE_ERROR"
		ERR_OUT_OF_MEMORY:
			return "ERR_OUT_OF_MEMORY"
		ERR_FILE_NOT_FOUND:
			return "ERR_FILE_NOT_FOUND"
		ERR_FILE_BAD_DRIVE:
			return "ERR_FILE_BAD_DRIVE"
		ERR_FILE_BAD_PATH:
			return "ERR_FILE_BAD_PATH"
		ERR_FILE_NO_PERMISSION:
			return "ERR_FILE_NO_PERMISSION"
		ERR_FILE_ALREADY_IN_USE:
			return "ERR_FILE_ALREADY_IN_USE"
		ERR_FILE_CANT_OPEN:
			return "ERR_FILE_CANT_OPEN"
		ERR_FILE_CANT_WRITE:
			return "ERR_FILE_CANT_WRITE"
		ERR_INVALID_PARAMETER:
			return "ERR_INVALID_PARAMETER"
		ERR_ALREADY_IN_USE:
			return "ERR_ALREADY_IN_USE"
		ERR_BUSY:
			return "ERR_BUSY"
		ERR_CANT_CONNECT:
			return "ERR_CANT_CONNECT"
		ERR_CANT_RESOLVE:
			return "ERR_CANT_RESOLVE"
		ERR_CONNECTION_ERROR:
			return "ERR_CONNECTION_ERROR"
		ERR_CANT_ACQUIRE_RESOURCE:
			return "ERR_CANT_ACQUIRE_RESOURCE"
		ERR_TIMEOUT:
			return "ERR_TIMEOUT"
		_:
			return "错误码 %d" % error


func _is_http_url(value: String) -> bool:
	var lower := value.to_lower()
	return lower.begins_with("https://") or lower.begins_with("http://")


func _is_https_url(value: String) -> bool:
	return not _parse_https_url(value).is_empty()


func _parse_https_url(value: String) -> Dictionary:
	if value.is_empty() or value != value.strip_edges() or not value.to_lower().begins_with("https://"):
		return {}
	if value.contains("#"):
		return {}
	for i in range(value.length()):
		var code := value.unicode_at(i)
		var character := value.substr(i, 1)
		if code <= 32 or code == 127 or character == "\\":
			return {}

	var remainder := value.substr(8)
	var authority_end := remainder.length()
	var slash := remainder.find("/")
	var query := remainder.find("?")
	if slash >= 0:
		authority_end = slash
	if query >= 0 and query < authority_end:
		authority_end = query
	var authority := remainder.substr(0, authority_end)
	if authority.is_empty() or authority.contains("@"):
		return {}

	var host := ""
	var port := ""
	if authority.begins_with("["):
		var closing := authority.find("]")
		if closing <= 1:
			return {}
		host = authority.substr(1, closing - 1)
		if not host.is_valid_ip_address() or not host.contains(":"):
			return {}
		var suffix := authority.substr(closing + 1)
		if not suffix.is_empty():
			if not suffix.begins_with(":") or suffix.length() == 1:
				return {}
			port = suffix.substr(1)
	else:
		if authority.contains("[") or authority.contains("]"):
			return {}
		var colon := authority.rfind(":")
		if colon >= 0:
			if authority.find(":") != colon or colon == 0 or colon == authority.length() - 1:
				return {}
			host = authority.substr(0, colon)
			port = authority.substr(colon + 1)
		else:
			host = authority
	if host.is_empty() or host == "." or host.begins_with(".") or host.ends_with("."):
		return {}
	if not host.is_valid_ip_address():
		for label in host.split(".", true):
			if label.is_empty() or label.begins_with("-") or label.ends_with("-"):
				return {}
			for i in range(label.length()):
				var code := label.unicode_at(i)
				var ascii_letter := (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
				var ascii_digit := code >= 48 and code <= 57
				if not ascii_letter and not ascii_digit and code != 45:
					return {}
	if not port.is_empty():
		for i in range(port.length()):
			var code := port.unicode_at(i)
			if code < 48 or code > 57:
				return {}
		var port_number := port.to_int()
		if port_number < 1 or port_number > 65535:
			return {}

	var request_target := remainder.substr(authority_end)
	if request_target.is_empty():
		request_target = "/"
	elif request_target.begins_with("?"):
		request_target = "/" + request_target
	elif not request_target.begins_with("/"):
		return {}
	return {
		"authority": authority,
		"host": host,
		"port": 443 if port.is_empty() else port.to_int(),
		"request_target": request_target,
	}


func _join_url(base_url: String, relative_path: String) -> String:
	if _is_http_url(relative_path):
		return relative_path
	if base_url.contains("?"):
		return ""
	return base_url.trim_suffix("/") + "/" + relative_path.trim_prefix("/")


func _normalize_public_pem(value: String) -> String:
	var normalized := value.replace("\r\n", "\n").replace("\r", "\n").strip_edges()
	return "" if normalized.is_empty() else normalized + "\n"


func _normalize_safe_relative_path(value: String) -> String:
	var path := value.strip_edges()
	if path.is_empty() or path != value or path.contains("\\") or path.begins_with("/"):
		return ""
	if path.contains("://") or path.contains(":") or path.contains("?") or path.contains("#") or path.contains("%"):
		return ""
	var parts := path.split("/", true)
	if parts.is_empty():
		return ""
	for part in parts:
		if not _is_safe_portable_path_segment(part):
			return ""
	return "/".join(parts)


func _is_safe_portable_path_segment(value: String) -> bool:
	if value.is_empty() or value in [".", ".."] or value.ends_with(" ") or value.ends_with("."):
		return false
	for i in range(value.length()):
		var code := value.unicode_at(i)
		var character := value.substr(i, 1)
		if code < 32 or code == 127 or character in ["<", ">", ":", "\"", "/", "\\", "|", "?", "*", "#", "%"]:
			return false
	var stem := value.get_basename().to_upper()
	if stem in ["CON", "PRN", "AUX", "NUL"]:
		return false
	if stem.length() == 4 and (stem.begins_with("COM") or stem.begins_with("LPT")):
		var suffix := stem.unicode_at(3)
		if suffix >= 49 and suffix <= 57:
			return false
	return true


func _normalize_remote_relative_path(value: String) -> String:
	return _normalize_safe_relative_path(value)


func _is_safe_pack_reference(value: String) -> bool:
	var path := value.strip_edges()
	if path.is_empty() or path != value or path.contains("\\") or _is_http_url(path):
		return false
	if path.begins_with("res://") or path.begins_with("user://"):
		return not _normalize_safe_relative_path(path.substr(path.find("://") + 3)).is_empty()
	if path.is_absolute_path():
		return false
	return not _normalize_safe_relative_path(path).is_empty()


func _is_safe_user_cache_file(value: String) -> bool:
	var path := value.strip_edges()
	var prefix := CACHE_ROOT + "/"
	if path != value or path.contains("\\") or not path.begins_with(prefix):
		return false
	var relative := path.trim_prefix(prefix)
	return not _normalize_safe_relative_path(relative).is_empty()


func _is_exact_cache_pack_path(value: String) -> bool:
	var path := value.strip_edges()
	if path != value or path.contains("\\") or path.get_base_dir() != CACHE_PACK_ROOT:
		return false
	var file_name := path.get_file()
	return (
		not file_name.is_empty()
		and file_name not in [".", ".."]
		and file_name.get_extension().to_lower() in ["pck", "bin"]
		and not file_name.contains("/")
	)


func _is_valid_pack_name(value: String) -> bool:
	return value == value.strip_edges() and value.length() <= 128 and _is_safe_portable_path_segment(value)


func _file_header_hex(path: String, byte_count: int) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	return file.get_buffer(min(max(byte_count, 0), file.get_length())).hex_encode()


func _parse_json_value(text: String) -> Variant:
	var parser := JSON.new()
	if parser.parse(text) != OK:
		return null
	return parser.data


func _sanitize_cache_name(value: String) -> String:
	var result := value.strip_edges()
	result = result.replace("://", "_")
	result = result.replace("/", "_")
	result = result.replace("\\", "_")
	result = result.replace(":", "_")
	result = result.replace("?", "_")
	result = result.replace("&", "_")
	result = result.replace("=", "_")
	result = result.replace(" ", "_")
	return result


static func _to_packed_string_array(value: Variant) -> PackedStringArray:
	if typeof(value) == TYPE_PACKED_STRING_ARRAY:
		return value

	var result := PackedStringArray()
	if typeof(value) != TYPE_ARRAY:
		return result

	for entry: Variant in value:
		if typeof(entry) == TYPE_STRING:
			result.append(String(entry))
	return result


static func _append_unique_string(values: PackedStringArray, value: String) -> PackedStringArray:
	if value.is_empty() or values.has(value):
		return values
	values.append(value)
	return values
