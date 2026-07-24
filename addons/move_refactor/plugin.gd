@tool
extends EditorPlugin

const MoveRefactorContextMenu = preload("res://addons/move_refactor/move_refactor_context_menu.gd")
const MoveRefactorDialog = preload("res://addons/move_refactor/move_refactor_dialog.gd")
const MoveRefactorResultsPanel = preload("res://addons/move_refactor/move_refactor_results.gd")

var _context_menu_plugin: MoveRefactorContextMenu
var _dialog: MoveRefactorDialog
var _results_panel: MoveRefactorResultsPanel


func _enter_tree() -> void:
	_dialog = MoveRefactorDialog.new()
	_dialog.refactor_requested.connect(_on_refactor_requested)
	get_editor_interface().get_base_control().add_child(_dialog)

	_results_panel = MoveRefactorResultsPanel.new()
	add_control_to_bottom_panel(_results_panel, "Move + Refactor")

	_context_menu_plugin = MoveRefactorContextMenu.new()
	_context_menu_plugin.move_requested.connect(_on_move_requested)
	add_context_menu_plugin(EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM, _context_menu_plugin)


func _exit_tree() -> void:
	if _context_menu_plugin:
		remove_context_menu_plugin(_context_menu_plugin)
		_context_menu_plugin = null
	if _dialog:
		_dialog.queue_free()
		_dialog = null
	if _results_panel:
		remove_control_from_bottom_panel(_results_panel)
		_results_panel.queue_free()
		_results_panel = null


func _on_move_requested(paths: PackedStringArray) -> void:
	_dialog.open_for_paths(paths)


func _on_refactor_requested(moves: Array) -> void:
	make_bottom_panel_item_visible(_results_panel)
	_results_panel.show_progress("Scanning project...", 0.0)

	var summary: Dictionary = await RefactorEngine.perform_moves_async(
		moves,
		func(done: int, total: int):
			var percent := 100.0 if total <= 0 else (float(done) / float(total)) * 100.0
			_results_panel.show_progress("Scanning project... %d / %d (%d%%)" % [done, total, int(percent)], percent)
	)

	for fail in summary["failed"]:
		push_error("Move + Refactor: failed to move %s -> %s (%s)" % [fail["from"], fail["to"], fail["error"]])

	_results_panel.show_results(summary["moved"], summary["updated_files"], summary["failed"])

	get_editor_interface().get_resource_filesystem().scan()
	
