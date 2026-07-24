@tool
class_name OrphanFinderPanel
extends VBoxContainer

const OrphanScanner = preload("res://addons/orphan_finder/orphan_scanner.gd")

## Minimum height requested when this panel is first docked.
const PANEL_MIN_HEIGHT := 260

var _scan_button: Button
var _status_label: Label
var _progress_bar: ProgressBar
var _tree: Tree
var _scanning := false


func _init() -> void:
	custom_minimum_size = Vector2(0, PANEL_MIN_HEIGHT)

	var hint := Label.new()
	hint.text = "Reports files with no found reference by path, UID, class_name, or bare filename. REPORT ONLY -- nothing is ever moved or deleted automatically. Can't detect dynamically-built paths, e.g. load(\"res://%s.tscn\" % some_var)."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD
	hint.modulate = Color(1, 1, 1, 0.7)
	add_child(hint)

	var toolbar := HBoxContainer.new()
	add_child(toolbar)

	_scan_button = Button.new()
	_scan_button.text = "Scan Project"
	_scan_button.pressed.connect(start_scan)
	toolbar.add_child(_scan_button)

	_status_label = Label.new()
	_status_label.text = "Never scanned."
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	toolbar.add_child(_status_label)

	_progress_bar = ProgressBar.new()
	_progress_bar.min_value = 0
	_progress_bar.max_value = 100
	_progress_bar.show_percentage = true
	_progress_bar.visible = false
	add_child(_progress_bar)

	_tree = Tree.new()
	_tree.columns = 3
	_tree.column_titles_visible = true
	_tree.set_column_title(0, "File")
	_tree.set_column_title(1, "Size")
	_tree.set_column_title(2, "Status")
	_tree.set_column_expand(0, true)
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, 80)
	_tree.set_column_expand(2, false)
	_tree.set_column_custom_minimum_width(2, 260)
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.hide_root = true
	_tree.item_activated.connect(_on_item_activated)
	add_child(_tree)


func start_scan() -> void:
	if _scanning:
		return
	_scanning = true
	_scan_button.disabled = true
	_progress_bar.visible = true
	_progress_bar.value = 0
	_status_label.text = "Scanning..."
	_tree.clear()

	var result: Dictionary = await OrphanScanner.scan_async(
		func(phase: String, done: int, total: int): _on_progress(phase, done, total)
	)

	_progress_bar.visible = false
	_scan_button.disabled = false
	_scanning = false

	_populate(result)


func _on_progress(phase: String, done: int, total: int) -> void:
	match phase:
		"collecting":
			_progress_bar.value = 0
			_status_label.text = "Collecting files... %d found so far" % done
		"caching":
			_progress_bar.value = 0.0 if total <= 0 else (float(done) / float(total)) * 100.0
			_status_label.text = "Reading file contents... %d / %d" % [done, total]
		"identifying":
			_progress_bar.value = 0.0 if total <= 0 else (float(done) / float(total)) * 100.0
			_status_label.text = "Analyzing candidates (uid/class_name)... %d / %d" % [done, total]
		"scanning":
			_progress_bar.value = 0.0 if total <= 0 else (float(done) / float(total)) * 100.0
			_status_label.text = "Cross-checking references... %d / %d text files" % [done, total]
		_:
			_status_label.text = "Scanning... (%s)" % phase


func _populate(result: Dictionary) -> void:
	_tree.clear()
	var root := _tree.create_item()

	var orphans: Array = result["orphans"]
	var weak_matches: Array = result["weak_matches"]

	_status_label.text = "Scanned %d candidate file(s) against %d text file(s): %d orphan(s), %d weak match(es)." % [
		result["total_candidates"], result["total_text_files"], orphans.size(), weak_matches.size()
	]

	if orphans.is_empty():
		var none_item := _tree.create_item(root)
		none_item.set_text(0, "No orphans found.")
		none_item.set_selectable(0, false)
		none_item.set_selectable(1, false)
		none_item.set_selectable(2, false)
	else:
		var orphans_header := _tree.create_item(root)
		orphans_header.set_text(0, "ORPHANS -- no reference found (%d)" % orphans.size())
		orphans_header.set_selectable(0, false)
		orphans_header.set_selectable(1, false)
		orphans_header.set_selectable(2, false)
		orphans_header.set_custom_color(0, Color(1.0, 0.6, 0.5))

		for o in orphans:
			var item := _tree.create_item(root)
			item.set_text(0, o["path"])
			item.set_text(1, _format_size(o["size"]))
			item.set_text(2, "no path/uid/class_name/name match")
			item.set_metadata(0, o["path"])
			item.set_tooltip_text(0, "Double-click to open / reveal")

	if not weak_matches.is_empty():
		var weak_header := _tree.create_item(root)
		weak_header.set_text(0, "WEAK MATCHES -- only a bare-name match, verify manually (%d)" % weak_matches.size())
		weak_header.set_selectable(0, false)
		weak_header.set_selectable(1, false)
		weak_header.set_selectable(2, false)
		weak_header.set_custom_color(0, Color(1.0, 0.85, 0.3))

		for w in weak_matches:
			var item := _tree.create_item(root)
			item.set_text(0, w["path"])
			item.set_text(2, "name matched in %s" % w["matched_in"])
			item.set_metadata(0, w["path"])
			item.set_tooltip_text(0, "Double-click to open / reveal")


func _on_item_activated() -> void:
	var item := _tree.get_selected()
	if item == null:
		return
	var meta = item.get_metadata(0)
	if typeof(meta) != TYPE_STRING:
		return
	_open_path(meta)


func _open_path(path: String) -> void:
	var ext := path.get_extension().to_lower()

	if ext == "gd" or ext == "cs":
		var script := ResourceLoader.load(path) as Script
		if script:
			EditorInterface.edit_script(script, 0, 0, true)
			return
	elif ext == "tscn":
		EditorInterface.open_scene_from_path(path)
		return

	# Generic fallback for images/audio/models/.tres/etc: reveal in the dock
	# and try to show it in the Inspector too.
	EditorInterface.get_file_system_dock().navigate_to_path(path)
	var res := ResourceLoader.load(path)
	if res:
		EditorInterface.edit_resource(res)


static func _format_size(bytes: int) -> String:
	if bytes < 0:
		return "?"
	if bytes < 1024:
		return "%d B" % bytes
	if bytes < 1024 * 1024:
		return "%.1f KB" % (bytes / 1024.0)
	return "%.1f MB" % (bytes / (1024.0 * 1024.0))
