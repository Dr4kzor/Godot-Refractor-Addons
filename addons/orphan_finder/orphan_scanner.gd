@tool
class_name OrphanScanner
extends RefCounted

## Scans the project for files that are never referenced -- by full res://
## path, UID, class_name (for scripts), or bare filename -- anywhere else
## in the project.
##
## This is a REPORTING tool only: it never moves or deletes anything.
## Treat its output as a starting point for manual review, not a verdict --
## it has no way to see references that are built dynamically at runtime,
## e.g. load("res://%s.tscn" % some_variable). A file it calls an "orphan"
## might still be loaded that way; always check before deleting.

## Files whose CONTENTS get searched for references. Matches the same list
## used by the Move + Refactor addon for consistency, plus the binary
## scene/resource formats (.scn/.res) that addon doesn't need to touch.
## Binary format isn't clean UTF-8, but embedded path/uid strings inside it
## are still plain ASCII bytes, so a substring search still finds them even
## though the surrounding bytes may not decode cleanly.
#const TEXT_EXTENSIONS := [
	#"tscn", "tres", "scn", "res", "gd", "gdshader", "gdshaderinc", "cfg", "import", "json", "cs", "gdextension", "godot"
#]
const TEXT_EXTENSIONS := [
	"tscn", "tres", "scn", "res", "gd", "gdshader", "gdshaderinc", "cfg", "json", "cs", "gdextension", "godot"
]
## Files considered as potential orphans. Edit this to match what your
## project treats as "real" assets -- e.g. add "blend", or remove "json" if
## you use .json files for something never meant to be referenced by path.
const CANDIDATE_EXTENSIONS := [
	"gd", "cs", "tscn", "tres", "scn", "res", "gdshader", "gdshaderinc",
	"png", "jpg", "jpeg", "webp", "bmp", "svg", "tga", "exr", "hdr",
	"wav", "ogg", "mp3",
	"ttf", "otf", "woff", "woff2",
	"glb", "gltf", "obj", "fbx", "dae",
	"json", "translation", "pot",
]

const SKIP_DIRS := [".godot", ".git", ".import", "refactor_log", "orphan_scan_log"]

## Where scan reports are written. Edit this to relocate them.
const LOG_DIR := "res://orphan_scan_log"

## Yield to the editor's main loop after this many text files processed, so
## the UI can repaint the progress bar during a scan.
const YIELD_EVERY_N := 20

## Characters that mean a path match is actually part of a LONGER/different
## path, e.g. the ".bak" in "res://Item.tres.bak" -- includes "." and "-"
## since filenames commonly contain them.
const PATH_CONTINUATION_CHARS := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"

## Characters that mean an identifier match is actually part of a longer
## identifier, e.g. the "Manager" in "ItemManager". Deliberately does NOT
## include "." since GDScript identifiers can't contain one -- "Item.new()"
## must still count as a genuine use of the identifier "Item".
const WORD_CONTINUATION_CHARS := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"


## Returns:
## {
##   "orphans": [{ "path", "size" }, ...],           -- no reference found at all
##   "weak_matches": [{ "path", "matched_in" }, ...], -- only a bare-name match found
##   "total_candidates": int,
##   "total_text_files": int,
## }
## progress, if valid, is called as progress.call(phase: String, done: int, total: int).
## total is -1 during "collecting" since the count isn't known ahead of time.
## phase is one of: "collecting", "caching", "identifying", "scanning".
static func scan_async(progress: Callable = Callable()) -> Dictionary:
	var main_loop := Engine.get_main_loop()

	# Defensive: make sure Godot's own cached view of the filesystem is
	# current before we start. Our own reads below go straight to the OS via
	# DirAccess/FileAccess and don't depend on this cache, but it's cheap and
	# rules out any doubt.
	if Engine.is_editor_hint():
		EditorInterface.get_resource_filesystem().scan()

	if progress.is_valid():
		progress.call("collecting", 0, -1)
	var all_files: Array = []
	await _collect_all_files_async("res://", all_files, progress, main_loop)

	var candidates: Array = []
	var text_paths: Array = []
	for f in all_files:
		var ext: String = f.get_extension().to_lower()
		if ext in CANDIDATE_EXTENSIONS:
			candidates.append(f)
		if ext in TEXT_EXTENSIONS:
			text_paths.append(f)

	if progress.is_valid():
		progress.call("caching", 0, text_paths.size())

	# Cache every text file's content once, up front.
	var text_cache := {}
	for i in text_paths.size():
		var p: String = text_paths[i]
		var content := _read_file_raw(p)
		if content != "":
			text_cache[p] = content
		if progress.is_valid():
			progress.call("caching", i + 1, text_paths.size())
		if main_loop is SceneTree and (i % YIELD_EVERY_N == 0):
			await (main_loop as SceneTree).process_frame

	if progress.is_valid():
		progress.call("identifying", 0, candidates.size())

	# Build each candidate's identifiers (uid / class_name / basename).
	var unresolved := {}  # path -> { uid, class_name, basename }
	for i in candidates.size():
		var c: String = candidates[i]
		unresolved[c] = _build_identifiers(c, text_cache)
		if progress.is_valid():
			progress.call("identifying", i + 1, candidates.size())
		if main_loop is SceneTree and (i % YIELD_EVERY_N == 0):
			await (main_loop as SceneTree).process_frame

	# Seed paths that generic text search can't see, e.g. an addon's
	# plugin.cfg referencing plugin.gd by a RELATIVE filename rather than
	# a full res:// path.
	var seeded := _seed_addon_plugin_scripts(text_cache)
	var used_evidence := {}  # path -> { matched_by, matched_in }
	for seeded_path in seeded.keys():
		if unresolved.has(seeded_path):
			used_evidence[seeded_path] = {"matched_by": "seeded", "matched_in": "addon plugin.cfg registration"}
			unresolved.erase(seeded_path)

	# Sieve: for each text file, check it against every still-unresolved
	# candidate. As soon as a candidate is matched it's removed, so later
	# text files in the loop have progressively less work to do.
	var total_text := text_paths.size()
	for i in total_text:
		if unresolved.is_empty():
			break
		var text_path: String = text_paths[i]
		var content: String = text_cache.get(text_path, "")
		var still_checking: Array = unresolved.keys()
		for cand_path in still_checking:
			if cand_path == text_path:
				continue  # a file never counts as "using" itself
			if not unresolved.has(cand_path):
				continue
			var ids: Dictionary = unresolved[cand_path]
			var matched_by := ""
			if _boundary_contains_right(content, cand_path, PATH_CONTINUATION_CHARS):
				matched_by = "path"
			elif ids["uid"] != "" and _boundary_contains_right(content, ids["uid"], PATH_CONTINUATION_CHARS):
				matched_by = "uid"
			elif ids["class_name"] != "" and _word_contains(content, ids["class_name"]):
				matched_by = "class_name"
			elif _word_contains(content, ids["basename"]):
				matched_by = "name"
			if matched_by != "":
				used_evidence[cand_path] = {"matched_by": matched_by, "matched_in": text_path}
				unresolved.erase(cand_path)
		if progress.is_valid():
			progress.call("scanning", i + 1, total_text)
		if main_loop is SceneTree and (i % YIELD_EVERY_N == 0):
			await (main_loop as SceneTree).process_frame

	if progress.is_valid():
		progress.call("scanning", total_text, total_text)

	var orphans: Array = []
	for p in unresolved.keys():
		orphans.append({"path": p, "size": _file_size(p)})
	orphans.sort_custom(func(a, b): return a["path"] < b["path"])

	var weak_matches: Array = []
	for p in used_evidence.keys():
		var ev: Dictionary = used_evidence[p]
		if ev["matched_by"] == "name":
			weak_matches.append({"path": p, "matched_in": ev["matched_in"]})
	weak_matches.sort_custom(func(a, b): return a["path"] < b["path"])

	_write_log(orphans, weak_matches, candidates.size(), text_paths.size())

	return {
		"orphans": orphans,
		"weak_matches": weak_matches,
		"total_candidates": candidates.size(),
		"total_text_files": text_paths.size(),
	}


static func _build_identifiers(path: String, text_cache: Dictionary) -> Dictionary:
	var content: String = text_cache.get(path, "")
	var uid := _read_uid_file(path)
	if uid == "" and content != "":
		uid = _extract_embedded_uid(content)
	var cls := ""
	var ext := path.get_extension().to_lower()
	if (ext == "gd" or ext == "cs") and content != "":
		cls = _extract_class_name(content)
	var basename := path.get_file().get_basename()
	return {"uid": uid, "class_name": cls, "basename": basename}


## Godot 4.4+ generates a companion "foo.gd.uid" file for most resources.
static func _read_uid_file(resource_path: String) -> String:
	var uid_path := resource_path + ".uid"
	if not FileAccess.file_exists(uid_path):
		return ""
	return _read_file_raw(uid_path).strip_edges()


## .tscn/.tres files also embed their uid directly in the header line, e.g.
## [gd_scene load_steps=2 format=3 uid="uid://abc123"]
static func _extract_embedded_uid(content: String) -> String:
	var marker := "uid=\""
	var idx := content.find(marker)
	if idx == -1:
		return ""
	var start := idx + marker.length()
	var end := content.find("\"", start)
	if end == -1:
		return ""
	return content.substr(start, end - start)


## Extracts the identifier from a "class_name Foo" declaration, if present.
static func _extract_class_name(content: String) -> String:
	var marker := "class_name "
	var idx := content.find(marker)
	if idx == -1:
		return ""
	var start := idx + marker.length()
	var end := start
	while end < content.length():
		var c := content[end]
		if c == "\n" or c == "\r" or c == " " or c == "\t":
			break
		end += 1
	return content.substr(start, end - start).strip_edges()


## An addon's plugin.gd is loaded via plugin.cfg's script="..." field, which
## is a path RELATIVE to the addon folder -- not a full res:// path -- so
## the generic text search below can never see it. Resolve and seed those
## as known-used up front to avoid flagging active addon scripts.
static func _seed_addon_plugin_scripts(text_cache: Dictionary) -> Dictionary:
	var seeded := {}
	for path_key in text_cache.keys():
		var path: String = path_key
		if path.get_file() != "plugin.cfg":
			continue
		var content: String = text_cache[path]
		var marker := "script=\""
		var idx := content.find(marker)
		if idx == -1:
			continue
		var start := idx + marker.length()
		var end := content.find("\"", start)
		if end == -1:
			continue
		var relative_script := content.substr(start, end - start)
		if relative_script == "":
			continue
		var addon_dir: String = path.get_base_dir()
		seeded[addon_dir.path_join(relative_script)] = true
	return seeded


## Right-boundary-safe contains, for full paths and UIDs: needle must not be
## immediately followed by another character from continuation_chars, so
## e.g. "res://Item.tres" doesn't falsely match inside "res://Item.tres.bak".
static func _boundary_contains_right(content: String, needle: String, continuation_chars: String) -> bool:
	if needle == "":
		return false
	var idx := content.find(needle)
	while idx != -1:
		var after := idx + needle.length()
		if after >= content.length() or continuation_chars.find(content[after]) == -1:
			return true
		idx = content.find(needle, idx + 1)
	return false


## Full word match, for class_name/bare-name: needle must not be glued to
## another word character on EITHER side, so e.g. "Item" doesn't match
## inside "InventoryItem" or "ItemManager", but DOES match "Item.new()".
static func _word_contains(content: String, word: String) -> bool:
	if word == "":
		return false
	var idx := content.find(word)
	while idx != -1:
		var before_ok := idx == 0 or WORD_CONTINUATION_CHARS.find(content[idx - 1]) == -1
		var after := idx + word.length()
		var after_ok := after >= content.length() or WORD_CONTINUATION_CHARS.find(content[after]) == -1
		if before_ok and after_ok:
			return true
		idx = content.find(word, idx + 1)
	return false


## Reads a file as raw bytes and decodes it 1 byte -> 1 character, with zero
## multi-byte interpretation. This is deliberately NOT get_as_text(): that's
## a UTF-8 decoder, and most of a binary .scn/.res file's bytes are NOT
## valid UTF-8 (raw floats/ints/lengths), so a UTF-8 decoder can silently
## corrupt or drop bytes right at the boundary where binary data meets an
## embedded ASCII path/uid string.
##
## IMPORTANT: get_string_from_ascii() itself stops at the first null byte,
## treating the buffer as a C-style null-terminated string. Binary Godot
## files are full of null bytes (any small integer stored in binary has
## several), so left alone this would truncate the cached content to just
## the first few bytes of the file header. Null bytes are replaced with a
## harmless non-zero placeholder (0x01) first so decoding runs to the end
## of the actual buffer; every other byte, including any embedded ASCII
## text, is left completely untouched.
static func _read_file_raw(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var length := f.get_length()
	var bytes := f.get_buffer(length)
	f.close()
	for i in bytes.size():
		if bytes[i] == 0:
			bytes[i] = 1
	return bytes.get_string_from_ascii()


static func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var size := f.get_length()
	f.close()
	return size


static func _collect_all_files_async(dir_path: String, results: Array, progress: Callable, main_loop) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		push_warning("Orphan Finder: could not open directory %s" % dir_path)
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry == "." or entry == "..":
			entry = dir.get_next()
			continue
		if dir.current_is_dir():
			if not entry in SKIP_DIRS:
				await _collect_all_files_async(dir_path.path_join(entry), results, progress, main_loop)
		else:
			results.append(dir_path.path_join(entry))
			if progress.is_valid() and results.size() % 25 == 0:
				progress.call("collecting", results.size(), -1)
			if main_loop is SceneTree and (results.size() % YIELD_EVERY_N == 0):
				await (main_loop as SceneTree).process_frame
		entry = dir.get_next()
	dir.list_dir_end()


static func _log_filename() -> String:
	# Colons in the default datetime string aren't valid in filenames on
	# every OS, so they're replaced before this is used as a path.
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	return "%s/scan_%s.txt" % [LOG_DIR, stamp]


static func _write_log(orphans: Array, weak_matches: Array, total_candidates: int, total_text_files: int) -> void:
	if not DirAccess.dir_exists_absolute(LOG_DIR):
		DirAccess.make_dir_recursive_absolute(LOG_DIR)

	var lines: PackedStringArray = []
	lines.append("================================================================")
	lines.append("Orphan scan: %s" % Time.get_datetime_string_from_system())
	lines.append("Candidates checked: %d   Text files scanned: %d" % [total_candidates, total_text_files])
	lines.append("----------------------------------------------------------------")
	lines.append("ORPHANS -- no path / uid / class_name / name reference found (%d):" % orphans.size())
	for o in orphans:
		lines.append("  %s  (%d bytes)" % [o["path"], o["size"]])
	lines.append("")
	lines.append("WEAK MATCHES -- only a bare-name match found, verify manually (%d):" % weak_matches.size())
	for w in weak_matches:
		lines.append("  %s   (matched in %s)" % [w["path"], w["matched_in"]])
	lines.append("================================================================")
	lines.append("")

	var path := _log_filename()
	var wf := FileAccess.open(path, FileAccess.WRITE)
	if wf == null:
		push_error("Orphan Finder: could not write log %s" % path)
		return
	wf.store_string("\n".join(lines) + "\n")
	wf.close()
