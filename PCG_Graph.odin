// The PCG node graph panel. It reuses CalcUI NodeGraph and the terrain graph
// panel shell, registers the PCG node catalog and saves under
// assets/graphs/pcg/. Nothing runs at runtime; generators evaluate on the
// level extension's PCG system.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"

@(private)
LEVEL_PCG_GRAPH_UI :: struct {
	gui:       ^CGUI.GUI,
	panel:     u64,
	graph:     CGUI.Widget_ID,
	inspector: CGUI.Widget_ID,
	status:    CGUI.Widget_ID,
	built:     bool,
	fitted:    bool,
	path:      string, // owned absolute path of the edited graph
	history:   [dynamic]string, // owned paths for subgraph open/back navigation
	slayer_node: CGUI.Graph_Node_ID,
	splat_node: CGUI.Graph_Node_ID,
	splat_picker: u64,
	splat_ports_hash: u64,
	subgraph_ports_hash: u64,
	params_status: CGUI.Widget_ID,
	params_picker: u64,
	params_config_picker: u64,
	params_edit_row: CGUI.Widget_ID,
	params_edit_row2: CGUI.Widget_ID,
	params_name_box: CGUI.Widget_ID,
	params_default_box: CGUI.Widget_ID,
	params_min_box: CGUI.Widget_ID,
	params_max_box: CGUI.Widget_ID,
	params_desc_box: CGUI.Widget_ID,
	params_save: CGUI.Widget_ID,
	params_delete: CGUI.Widget_ID,
	params_cancel: CGUI.Widget_ID,
	params_editing: bool,
	params_original_name: string, // owned
	params_expose_node: CGUI.Graph_Node_ID,
	params_expose_key: string, // owned
	docs_status: CGUI.Widget_ID,
	docs_text: string, // owned cache of the last documentation readout
	validation: LEVEL_PCG_VALIDATION_REPORT,
	validation_index: int,
	validation_visible: bool,
	validation_row: CGUI.Widget_ID,
	validation_label: CGUI.Widget_ID,
	validation_prev: CGUI.Widget_ID,
	validation_next: CGUI.Widget_ID,
	validation_select: CGUI.Widget_ID,
	validation_close: CGUI.Widget_ID,
	info_row1: CGUI.Widget_ID,
	info_row2: CGUI.Widget_ID,
	info_name_box: CGUI.Widget_ID,
	info_version_box: CGUI.Widget_ID,
	info_desc_box: CGUI.Widget_ID,
	info_save: CGUI.Widget_ID,
	info_cancel: CGUI.Widget_ID,
	info_editing: bool,
}

@(private)
LEVEL_PCG_GRAPH := LEVEL_PCG_GRAPH_UI{}

@(private)
LEVEL_PCG_GRAPH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("PCG graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}
LEVEL_DIALOG_PCG_SLAYER :: "level/pcg_slayer"

@(private)
LEVEL_PCG_SLAYER_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Splat layer assets"), pattern = cstring("slayer")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_pcg_graph_free :: proc() {
	level_string_own(&LEVEL_PCG_GRAPH.path, "", EXT.allocator)
	for entry in LEVEL_PCG_GRAPH.history do delete(entry, EXT.allocator)
	if LEVEL_PCG_GRAPH.history != nil do delete(LEVEL_PCG_GRAPH.history)
	level_pcg_graph_info_ui_free()
	level_pcg_graph_parameters_free()
	LEVEL_PCG_GRAPH = {}
}

@(private)
level_pcg_graph_push_history :: proc(path: string) {
	if len(path) == 0 do return
	if LEVEL_PCG_GRAPH.history == nil {
		LEVEL_PCG_GRAPH.history = make([dynamic]string, 0, 4, EXT.allocator)
	}
	append(&LEVEL_PCG_GRAPH.history, strings.clone(path, EXT.allocator))
}

@(private)
level_pcg_graph_pop_history :: proc() -> string {
	if len(LEVEL_PCG_GRAPH.history) == 0 do return ""
	last := len(LEVEL_PCG_GRAPH.history) - 1
	path := LEVEL_PCG_GRAPH.history[last]
	resize(&LEVEL_PCG_GRAPH.history, last)
	return path
}

@(private)
level_pcg_graph_set_status :: proc(text: string) {
	if LEVEL_PCG_GRAPH.status.index != 0 do level_set_text(level_graph_pack(LEVEL_PCG_GRAPH.status), text)
}

@(private)
level_pcg_graph_asset_path :: proc(file: string) -> string {
	return CoreEditor.editor_graph_asset_path("pcg", file, EXT.allocator)
}

@(private)
level_pcg_graph_resolve_path :: proc() {
	path := level_pcg_graph_asset_path(LEVEL_PCG_GRAPH_FILE)
	level_string_own(&LEVEL_PCG_GRAPH.path, path, EXT.allocator)
	if len(path) > 0 do delete(path, EXT.allocator)
}

@(private)
level_pcg_graph_build :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets

	level_pcg_graph_free()
	gui := level_graph_gui()
	if gui == nil {
		level_log("pcg graph: the editor UI is unavailable\n", reveal = true)
		return
	}
	LEVEL_PCG_GRAPH.gui = gui
	LEVEL_PCG_GRAPH.panel = panel

	root, toolbar := level_graph_make_shell(gui, panel, "level.pcg.root", "level.pcg.toolbar")
	new_button := level_graph_toolbar_button(gui, toolbar, "New", level_pcg_graph_new_pressed)
	level_graph_tooltip(new_button, "Start a new PCG graph.")
	open_button := level_graph_toolbar_button(gui, toolbar, "Open...", level_pcg_graph_open_pressed)
	level_graph_tooltip(open_button, "Open a .bgraph from assets/graphs/pcg/.")
	back_button := level_graph_toolbar_button(gui, toolbar, "Back", level_pcg_graph_back_pressed)
	level_graph_tooltip(back_button, "Return to the previously opened graph or subgraph.")
	inline_button := level_graph_toolbar_button(gui, toolbar, "Inline Subgraph", level_pcg_graph_inline_pressed)
	level_graph_tooltip(inline_button, "Replace the selected PCG Subgraph node with its internal nodes and wires.")
	save_button := level_graph_toolbar_button(gui, toolbar, "Save", level_pcg_graph_save_pressed)
	level_graph_tooltip(save_button, "Save the graph to its .bgraph file.")
	validate_button := level_graph_toolbar_button(gui, toolbar, "Validate", level_pcg_graph_validate_pressed)
	level_graph_tooltip(validate_button, "Validate the graph and browse the reported issues.")
	info_button := level_graph_toolbar_button(gui, toolbar, "Graph Info...", level_pcg_graph_info_edit_pressed)
	level_graph_tooltip(info_button, "Edit the graph display name, description and version.")
	splat_button := level_graph_toolbar_button(gui, toolbar, "Splat Mask...", level_pcg_graph_splat_mask_pressed)
	level_graph_tooltip(splat_button, "Edit the selected Splat Filter node's layer mask.")
	if w := level_widgets(); w != nil && w.make_popup_menu != nil {
		name := "level.pcg.splat.mask"
		LEVEL_PCG_GRAPH.splat_picker = w.make_popup_menu(
			w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.panel,
			raw_data(name), u32(len(name)), &LEVEL_NOTE_STYLE, true,
			level_pcg_graph_splat_mask_selected, nil,
		)
	}
	LEVEL_PCG_GRAPH.status = level_graph_status_label(
		gui, toolbar, "level.pcg.status", "Editor-time generation only.", 11,
	)
	level_pcg_graph_parameters_build(gui, root)
	level_pcg_graph_info_ui_build(gui, root)
	LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH.inspector = level_graph_make_canvas(
		gui, root, "level.pcg.area", "level.pcg.canvas", "level.pcg.inspector", 260,
	)
	level_pcg_graph_configure(gui)
	LEVEL_PCG_GRAPH.splat_ports_hash = 0
	level_pcg_graph_resolve_path()
	level_pcg_graph_load_saved()
	LEVEL_PCG_GRAPH.built = LEVEL_PCG_GRAPH.graph.index != 0
}

@(private)
level_pcg_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_PCG_GRAPH.graph
	if graph.index == 0 do return
	model := CGUI.node_graph_model(gui, graph)
	if model == nil do return
	level_pcg_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_PCG_GRAPH_KIND, level_pcg_type_compatible, false,
		CGUI.Graph_Callbacks {
			node_double_click   = level_pcg_graph_node_double_click,
			wire_connect_failed = level_pcg_graph_wire_connect_failed,
		},
	)
	_ = CGUI.Graph_Register_Inspector_Action(model, CGUI.Graph_Inspector_Action {
		name        = "pcg_node_stats",
		label       = "Node Stats",
		description = "Shows evaluation output count and time for the selected node from the active bounds preview",
		applies     = level_pcg_graph_node_stats_applies,
		invoke      = level_pcg_graph_node_stats_invoke,
	})
	_ = CGUI.Graph_Register_Inspector_Action(model, CGUI.Graph_Inspector_Action {
		name        = "pcg_inline_subgraph",
		label       = "Inline Subgraph",
		description = "Replaces the selected PCG Subgraph node with its internal nodes and wires",
		applies     = level_pcg_graph_inline_applies,
		invoke      = level_pcg_graph_inline_invoke,
	})
}

@(private)
level_pcg_graph_node_stats_applies :: proc(
	user_data: rawptr,
	summary: CGUI.Graph_Selection_Summary,
) -> bool {
	_ = user_data
	return summary.kind == .Node
}

@(private)
level_pcg_graph_node_stats_invoke :: proc(
	user_data: rawptr,
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	summary: CGUI.Graph_Selection_Summary,
) {
	context = runtime.default_context()
	_ = user_data
	_ = summary
	model := CGUI.node_graph_model(g, graph)
	node := CGUI.Graph_Selected_Node(model)
	if node == nil do return
	preview_index := level_pcg_preview_find(LEVEL.selected_generator_id)
	if preview_index < 0 {
		level_pcg_graph_set_status("Node stats: evaluate the selected bounds first.")
		return
	}
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	if stat, found := level_pcg_preview_node_stat_find(preview.node_stats[:], node.id.index); found {
		if len(stat.attribute_text) > 0 {
			level_pcg_graph_set_status(fmt.tprintf(
				"Node %s: %d output(s), %.2f ms | %s",
				node.title, stat.output_count, stat.elapsed_ms, stat.attribute_text,
			))
		} else {
			level_pcg_graph_set_status(fmt.tprintf(
				"Node %s: %d output(s), %.2f ms", node.title, stat.output_count, stat.elapsed_ms,
			))
		}
	} else {
		level_pcg_graph_set_status(fmt.tprintf("Node %s: no stats in the last evaluation.", node.title))
	}
}

@(private)
level_pcg_graph_validate_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if LEVEL_PCG_GRAPH.gui == nil || LEVEL_PCG_GRAPH.graph.index == 0 do return
	model := CGUI.node_graph_model(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	report := level_pcg_graph_validate(model, EXT.allocator)
	level_pcg_graph_set_status(level_pcg_graph_validation_summary(&report))
	for issue in report.issues {
		kind := issue.severity == .Error ? "error" : "warning"
		level_log(
			fmt.tprintf("pcg validate [%s] node #%v: %s\n", kind, u64(issue.node_index), issue.message),
			reveal = issue.severity == .Error,
		)
	}
	level_pcg_graph_validation_ui_apply(&report)
}

@(private)
level_pcg_graph_inline_applies :: proc(
	user_data: rawptr,
	summary: CGUI.Graph_Selection_Summary,
) -> bool {
	_ = user_data
	return summary.kind == .Node && level_pcg_node_is_subgraph_like(summary.node_type)
}

@(private)
level_pcg_graph_inline_selected :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	model: ^CGUI.Node_Graph,
	node_id: CGUI.Graph_Node_ID,
) -> bool {
	context = runtime.default_context()
	if g == nil || model == nil || graph.index == 0 do return false
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil do return false
	if node.type_name == LEVEL_PCG_FOR_LOOP_TYPE {
		level_pcg_graph_set_status("For Loop nodes cannot be inlined; open the subgraph instead.")
		return false
	}
	if !level_pcg_node_is_subgraph_like(node.type_name) {
		level_pcg_graph_set_status("Select a PCG Subgraph node to inline.")
		return false
	}
	CGUI.node_graph_undo_begin(g, graph)
	result := level_pcg_subgraph_inline_node(model, node_id, LEVEL_PCG_GRAPH.path, EXT.allocator)
	defer level_pcg_subgraph_inline_result_free(&result, EXT.allocator)
	if !result.ok {
		CGUI.node_graph_undo_cancel(g, graph)
		level_pcg_graph_set_status(fmt.tprintf("Inline subgraph: %s", result.message))
		return false
	}
	CGUI.node_graph_undo_commit(g, graph, "inline subgraph")
	CGUI.node_graph_set_style(g, graph, CGUI.Graph_Style {
		port_spacing     = 18,
		pin_font_size    = 10,
		lod_compact_zoom = 0.45,
	})
	LEVEL_PCG_GRAPH.subgraph_ports_hash = 0
	_ = CGUI.node_graph_inspector_refresh(g, LEVEL_PCG_GRAPH.inspector)
	level_pcg_graph_set_status(result.message)
	level_log(fmt.tprintf("pcg graph: %s\n", result.message))
	return true
}

@(private)
level_pcg_graph_inline_invoke :: proc(
	user_data: rawptr,
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	summary: CGUI.Graph_Selection_Summary,
) {
	context = runtime.default_context()
	_ = user_data
	_ = summary
	model := CGUI.node_graph_model(g, graph)
	if model == nil do return
	node := CGUI.Graph_Selected_Node(model)
	if node == nil do return
	_ = level_pcg_graph_inline_selected(g, graph, model, node.id)
}

@(private)
level_pcg_graph_inline_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = id
	if g == nil || LEVEL_PCG_GRAPH.graph.index == 0 do return
	model := CGUI.node_graph_model(g, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	node := CGUI.Graph_Selected_Node(model)
	if node == nil {
		level_pcg_graph_set_status("Select a PCG Subgraph node to inline.")
		return
	}
	_ = level_pcg_graph_inline_selected(g, LEVEL_PCG_GRAPH.graph, model, node.id)
}

@(private)
level_pcg_graph_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: CGUI.Graph_Node_ID,
) {
	context = runtime.default_context()
	if model := CGUI.node_graph_model(g, graph); model != nil {
		if target := CGUI.Node_Graph_Node_Of(model, node); target != nil {
			if target.type_name == LEVEL_PCG_SPLAT_FILTER_TYPE {
				LEVEL_PCG_GRAPH.splat_node = node
				level_pcg_graph_splat_mask_picker_open()
				return
			}
			if level_pcg_node_is_subgraph_like(target.type_name) ||
			   target.type_name == LEVEL_PCG_FOR_LOOP_TYPE {
				level_pcg_graph_open_subgraph_node(model, node)
				return
			}
		}
	}
	level_graph_double_click(g, LEVEL_PCG_GRAPH.inspector)
}

@(private)
level_pcg_slayer_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.graph.index == 0 do return
	model := CGUI.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	node := CGUI.Node_Graph_Node_Of(model, LEVEL_PCG_GRAPH.slayer_node)
	if node == nil || node.type_name != "Splat Filter" do return
	node_id := node.id
	file := string(path[:path_len])
	source := level_pcg_project_relative(file)
	defer delete(source, EXT.allocator)
	CGUI.node_graph_set_config_value(
		gui, LEVEL_PCG_GRAPH.graph, node_id, LEVEL_PCG_SPLAT_LAYER_KEY,
		CGUI.Graph_Value(source),
	)
	if layers, loaded := level_slayer_load(file, EXT.allocator); loaded {
		if node = CGUI.Node_Graph_Node_Of(model, node_id); node != nil {
			current, has_current := level_pcg_config_text(model, node, "Layer")
			valid := false
			if has_current {
				_, found := level_slayer_find_layer(&layers, current)
				valid = found
			}
			if !valid {
				for i in 1 ..< int(layers.layer_count) {
					entry := &layers.names[i]
					n := min(int(entry.len), LEVEL_SPLAT_NAME_CAP)
					if n == 0 do continue
					CGUI.node_graph_set_config_value(
						gui, LEVEL_PCG_GRAPH.graph, node_id, "Layer",
						CGUI.Graph_Value(string(entry.buf[:n])),
					)
					break
				}
			}
		}
	}
	_ = CGUI.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	level_pcg_graph_set_status(
		fmt.tprintf("Splat layer asset: %s", filepath.base(source)),
	)
}

@(private)
level_pcg_graph_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: CGUI.Graph_Node_ID,
	from_port: CGUI.Graph_Port_ID,
	to_node: CGUI.Graph_Node_ID,
	to_port: CGUI.Graph_Port_ID,
) {
	_ = g
	_ = graph
	_ = from_node
	_ = from_port
	_ = to_node
	_ = to_port
	level_pcg_graph_set_status("That connection is not allowed.")
}

@(private)
level_pcg_graph_connect :: proc(
	gui: ^CGUI.GUI,
	from, to: CGUI.Graph_Node_ID,
	from_name, to_name: string,
) {
	graph := LEVEL_PCG_GRAPH.graph
	model := CGUI.node_graph_model(gui, graph)
	if model == nil do return
	from_port := level_graph_port_id(model, from, from_name, .Output)
	to_port := level_graph_port_id(model, to, to_name, .Input)
	if from_port.index != 0 && to_port.index != 0 {
		_ = CGUI.node_graph_connect(gui, graph, from, from_port, to, to_port)
	}
}

@(private)
level_pcg_graph_populate_default :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_PCG_GRAPH.graph
	if graph.index == 0 do return
	grid := CGUI.node_graph_add_typed_node(gui, graph, "Terrain Grid", CGUI.Vec2{40, 120})
	out := CGUI.node_graph_add_typed_node(gui, graph, LEVEL_PCG_OUTPUT_TYPE, CGUI.Vec2{340, 120})
	level_pcg_graph_connect(gui, grid, out, "Points", "Points")
	LEVEL_PCG_GRAPH.fitted = false
}

@(private)
level_pcg_graph_load_saved :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if level_graph_live_nodes(gui, LEVEL_PCG_GRAPH.graph) == 0 {
		level_pcg_graph_populate_default(gui)
	}
	if len(LEVEL_PCG_GRAPH.path) == 0 || !os.exists(LEVEL_PCG_GRAPH.path) do return
	if loaded, read_ok := level_graph_load_path(gui, LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH.path); read_ok {
		if loaded {
			level_pcg_graph_set_status("Loaded the saved PCG graph.")
		} else {
			level_pcg_graph_set_status("The saved PCG graph could not be loaded.")
		}
	}
}

@(private)
level_pcg_graph_save :: proc() -> bool {
	return level_graph_write(
		LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH.path,
		"PCG graph", level_pcg_graph_set_status,
	)
}

@(private)
level_pcg_same_path :: proc(a, b: string) -> bool {
	if len(a) == 0 || len(b) == 0 do return false
	ca, a_err := filepath.clean(a, context.temp_allocator)
	cb, b_err := filepath.clean(b, context.temp_allocator)
	if a_err != nil do ca = a
	if b_err != nil do cb = b
	return strings.equal_fold(ca, cb)
}

// level_pcg_graph_sync_for_evaluation flushes the live graph panel when it edits
// the same file a generator is about to evaluate.
@(private)
level_pcg_graph_sync_for_evaluation :: proc(resolved_path: string) -> bool {
	if !LEVEL_PCG_GRAPH.built || LEVEL_PCG_GRAPH.graph.index == 0 do return false
	if !level_pcg_same_path(LEVEL_PCG_GRAPH.path, resolved_path) do return false
	return level_pcg_graph_save()
}

@(private)
level_pcg_graph_new_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if LEVEL_PCG_GRAPH.graph.index == 0 do return
	for entry in LEVEL_PCG_GRAPH.history do delete(entry, EXT.allocator)
	clear(&LEVEL_PCG_GRAPH.history)
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_PCG_GRAPH_KIND)
	if !CGUI.node_graph_load(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, header) do return
	CGUI.node_graph_set_kind(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH_KIND)
	level_pcg_graph_populate_default(LEVEL_PCG_GRAPH.gui)
	level_pcg_graph_parameters_reset_editor()
	level_pcg_graph_info_ui_graph_changed()
	level_pcg_graph_set_status("New PCG graph.")
}

@(private)
level_pcg_graph_open_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_dialog_request(
		LEVEL_DIALOG_PCG_GRAPH, LEVEL_PCG_GRAPH_FILTERS[:],
		level_dialog_location("assets/graphs/pcg"), "pcg graph: ",
	)
}

@(private)
level_pcg_graph_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if level_pcg_graph_save() {
		level_log("pcg graph: saved\n")
		_ = level_pcg_refresh_graph_changes(true)
	}
}

@(private)
level_pcg_graph_load_file :: proc(file: string) -> bool {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.graph.index == 0 do return false
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("pcg graph: could not read %s\n", file), reveal = true)
		return false
	}
	defer delete(data, EXT.allocator)
	if !CGUI.node_graph_load(gui, LEVEL_PCG_GRAPH.graph, string(data)) {
		level_log(fmt.tprintf("pcg graph: %s is not a PCG graph\n", file), reveal = true)
		return false
	}
	level_graph_clear_baked_colours(gui, LEVEL_PCG_GRAPH.graph)
	level_string_own(&LEVEL_PCG_GRAPH.path, file, EXT.allocator)
	LEVEL_PCG_GRAPH.fitted = false
	LEVEL_PCG_GRAPH.subgraph_ports_hash = 0
	level_pcg_graph_parameters_reset_editor()
	level_pcg_graph_info_ui_graph_changed()
	summary := level_pcg_subgraph_interface_from_text(string(data))
	if len(summary) > 0 {
		level_pcg_graph_set_status(fmt.tprintf("Loaded %s (%s).", filepath.base(file), summary))
	} else {
		level_pcg_graph_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	}
	level_log(fmt.tprintf("pcg graph: loaded %s\n", file), reveal = true)
	return true
}

@(private)
level_pcg_graph_open_file :: proc(file: string, push_history := true) -> bool {
	if len(file) == 0 do return false
	if push_history && len(LEVEL_PCG_GRAPH.path) > 0 &&
	   !level_pcg_same_path(LEVEL_PCG_GRAPH.path, file) {
		level_pcg_graph_push_history(LEVEL_PCG_GRAPH.path)
	}
	if level_pcg_graph_load_file(file) do return true
	if push_history && len(LEVEL_PCG_GRAPH.history) > 0 {
		path := level_pcg_graph_pop_history()
		if len(path) > 0 do delete(path, EXT.allocator)
	}
	return false
}

@(private)
level_pcg_graph_open_subgraph_node :: proc(model: ^CGUI.Node_Graph, node_id: CGUI.Graph_Node_ID) {
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	ref, have_ref := level_pcg_subgraph_config_ref(model, node)
	if !have_ref {
		level_pcg_graph_set_status("Set a Graph asset on this subgraph node first.")
		return
	}
	path := level_pcg_graph_resolve_ref(LEVEL_PCG_GRAPH.path, ref, EXT.allocator)
	if len(path) == 0 {
		level_pcg_graph_set_status(fmt.tprintf("Subgraph '%s' is missing.", ref))
		return
	}
	defer delete(path, EXT.allocator)
	if level_pcg_same_path(LEVEL_PCG_GRAPH.path, path) {
		level_pcg_graph_set_status("That subgraph is already open.")
		return
	}
	if level_pcg_graph_open_file(path) {
		level_pcg_graph_set_status(fmt.tprintf("Opened subgraph %s.", filepath.base(path)))
	}
}

@(private)
level_pcg_graph_back_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if len(LEVEL_PCG_GRAPH.history) == 0 {
		level_pcg_graph_set_status("No previous graph.")
		return
	}
	prev := level_pcg_graph_pop_history()
	if len(prev) == 0 do return
	if !level_pcg_graph_load_file(prev) {
		level_pcg_graph_push_history(prev)
		level_pcg_graph_set_status("Could not open the previous graph.")
	}
	delete(prev, EXT.allocator)
}

@(private)
level_pcg_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	file := string(path[:path_len])
	_ = level_pcg_graph_open_file(file)
}

@(private)
level_pcg_graph_step :: proc() {
	if !LEVEL_PCG_GRAPH.built do return
	level_pcg_graph_parameters_step()
	level_pcg_graph_info_ui_step()
	hash := level_pcg_splat_ports_hash()
	if hash != LEVEL_PCG_GRAPH.splat_ports_hash {
		LEVEL_PCG_GRAPH.splat_ports_hash = hash
		if model := CGUI.node_graph_model(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph); model != nil {
			level_pcg_splat_sync_route_ports(LEVEL_PCG_GRAPH.gui, model)
		}
	}
	if model := CGUI.node_graph_model(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph); model != nil {
		hash := level_pcg_subgraph_node_refs_hash(model)
		if hash != LEVEL_PCG_GRAPH.subgraph_ports_hash {
			LEVEL_PCG_GRAPH.subgraph_ports_hash = hash
			if !level_pcg_subgraph_sync_panel(model, LEVEL_PCG_GRAPH.path) {
				level_pcg_graph_set_status("Some subgraph assets could not be resolved.")
			}
		}
	}
	_ = level_graph_panel_step(
		LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.panel, LEVEL_PCG_GRAPH.inspector,
		LEVEL_PCG_GRAPH.graph, &LEVEL_PCG_GRAPH.fitted,
	)
}

@(private)
level_pcg_graph_splat_filter_node :: proc() -> CGUI.Graph_Node_ID {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return CGUI.INVALID_GRAPH_NODE_ID
	model := CGUI.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return CGUI.INVALID_GRAPH_NODE_ID
	if node := CGUI.Node_Graph_Node_Of(model, LEVEL_PCG_GRAPH.splat_node); node != nil &&
	   node.alive && node.type_name == LEVEL_PCG_SPLAT_FILTER_TYPE {
		return node.id
	}
	for &node in model.nodes {
		if node.alive && node.selected && node.type_name == LEVEL_PCG_SPLAT_FILTER_TYPE {
			return node.id
		}
	}
	return CGUI.INVALID_GRAPH_NODE_ID
}

@(private)
level_pcg_splat_layers_has :: proc(list, name: string) -> bool {
	start := 0
	for i := 0; i <= len(list); i += 1 {
		if i != len(list) && list[i] != ',' && list[i] != ';' do continue
		part := strings.trim_space(list[start:i])
		start = i + 1
		if len(part) > 0 && strings.equal_fold(part, name) do return true
	}
	return false
}

@(private)
level_pcg_splat_layers_toggle :: proc(list, name: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	found := false
	start := 0
	for i := 0; i <= len(list); i += 1 {
		if i != len(list) && list[i] != ',' && list[i] != ';' do continue
		part := strings.trim_space(list[start:i])
		start = i + 1
		if len(part) == 0 do continue
		if strings.equal_fold(part, name) {
			found = true
			continue
		}
		if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, part)
	}
	if !found {
		if strings.builder_len(b) > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, name)
	}
	return strings.to_string(b)
}

@(private)
level_pcg_graph_splat_mask_picker_open :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.splat_picker == 0 do return
	node_id := level_pcg_graph_splat_filter_node()
	if node_id.index == 0 {
		level_pcg_graph_set_status("Select a Splat Filter node to edit its layer mask.")
		return
	}
	LEVEL_PCG_GRAPH.splat_node = node_id
	model := CGUI.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil do return
	mode, _ := level_pcg_config_text(model, node, LEVEL_PCG_SPLAT_MODE_KEY)
	if len(mode) == 0 do mode = LEVEL_PCG_SPLAT_MODE_SELECTED
	layers, _ := level_pcg_config_text(model, node, LEVEL_PCG_SPLAT_LAYERS_KEY)
	items := make([dynamic]CoreUI.UI_Menu_Item, 0, 16, context.allocator)
	defer delete(items)
	texts := make([dynamic]string, 0, 16, context.allocator)
	defer {
		for text in texts do delete(text, context.allocator)
		delete(texts)
	}
	add_item :: proc(
		items: ^[dynamic]CoreUI.UI_Menu_Item,
		texts: ^[dynamic]string,
		text: string,
		checked: bool,
	) {
		owned := strings.clone(text, context.allocator)
		append(texts, owned)
		flags: u32 = checked ? CoreUI.UI_MENU_ITEM_CHECKED : 0
		append(items, CoreUI.UI_Menu_Item{
			text = raw_data(owned), text_len = u32(len(owned)), flags = flags,
		})
	}
	add_item(&items, &texts, LEVEL_PCG_SPLAT_MODE_ANY,
		strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_ANY))
	add_item(&items, &texts, LEVEL_PCG_SPLAT_MODE_SELECTED,
		strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_SELECTED))
	add_item(&items, &texts, LEVEL_PCG_SPLAT_MODE_EXCLUDE,
		strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_EXCLUDE))
	append(&items, CoreUI.UI_Menu_Item{flags = CoreUI.UI_MENU_ITEM_SEPARATOR})
	splat := &LEVEL_DOC_VALUE.terrain.splat
	for layer in u32(1) ..< splat.layer_count {
		name := level_splat_layer_pin_name(splat, layer)
		add_item(&items, &texts, name, level_pcg_splat_layers_has(layers, name))
	}
	w := level_widgets()
	if w == nil || w.popup_menu_set_items == nil || w.popup_menu_open == nil do return
	w.popup_menu_set_items(w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.splat_picker, raw_data(items[:]), u32(len(items)))
	w.popup_menu_open(w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.splat_picker)
}

@(private)
level_pcg_graph_splat_clear_legacy_keys :: proc(
	gui: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node_id: CGUI.Graph_Node_ID,
) {
	model := CGUI.node_graph_model(gui, graph)
	if model == nil do return
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil do return
	removed := false
	for i := len(node.config) - 1; i >= 0; i -= 1 {
		key := node.config[i].key
		if key != "Layer" && key != LEVEL_PCG_SPLAT_LAYER_KEY do continue
		CGUI.Graph_Config_Entry_Free(&node.config[i])
		ordered_remove(&node.config, i)
		removed = true
	}
	if removed do CGUI.Graph_Geometry_Invalidate(model)
}

@(private)
level_pcg_graph_splat_mask_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_pcg_graph_splat_mask_picker_open()
}

@(private)
level_pcg_graph_splat_mask_selected :: proc "c" (user: rawptr, widget: u64, index: i32) {
	context = runtime.default_context()
	_ = user
	_ = widget
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	model := CGUI.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	node := CGUI.Node_Graph_Node_Of(model, LEVEL_PCG_GRAPH.splat_node)
	if node == nil || !node.alive || node.type_name != LEVEL_PCG_SPLAT_FILTER_TYPE do return
	node_id := node.id
	if index < 0 || index == 3 do return
	if index <= 2 {
		mode := LEVEL_PCG_SPLAT_MODE_ANY
		switch index {
		case 0: mode = LEVEL_PCG_SPLAT_MODE_ANY
		case 1: mode = LEVEL_PCG_SPLAT_MODE_SELECTED
		case 2: mode = LEVEL_PCG_SPLAT_MODE_EXCLUDE
		}
		CGUI.node_graph_set_config_value(
			gui, LEVEL_PCG_GRAPH.graph, node_id, LEVEL_PCG_SPLAT_MODE_KEY, CGUI.Graph_Value(mode),
		)
		level_pcg_graph_splat_clear_legacy_keys(gui, LEVEL_PCG_GRAPH.graph, node_id)
		level_pcg_graph_set_status(fmt.tprintf("Splat mask mode: %s", mode))
		_ = CGUI.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
		return
	}
	splat := &LEVEL_DOC_VALUE.terrain.splat
	layer := u32(index - 3) // index 4 is material layer 1
	if layer == 0 || layer >= splat.layer_count do return
	name := level_splat_layer_pin_name(splat, layer)
	layers, _ := level_pcg_config_text(model, node, LEVEL_PCG_SPLAT_LAYERS_KEY)
	if len(layers) == 0 do layers = ""
	next := level_pcg_splat_layers_toggle(layers, name)
	CGUI.node_graph_set_config_value(
		gui, LEVEL_PCG_GRAPH.graph, node_id, LEVEL_PCG_SPLAT_LAYERS_KEY,
		CGUI.Graph_Value(next),
	)
	level_pcg_graph_splat_clear_legacy_keys(gui, LEVEL_PCG_GRAPH.graph, node_id)
	mode, _ := level_pcg_config_text(model, node, LEVEL_PCG_SPLAT_MODE_KEY)
	if len(mode) == 0 || strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_ANY) {
		CGUI.node_graph_set_config_value(
			gui, LEVEL_PCG_GRAPH.graph, node_id, LEVEL_PCG_SPLAT_MODE_KEY,
			CGUI.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
		)
	}
	level_pcg_graph_set_status(fmt.tprintf("Splat mask layers: %s", next))
	_ = CGUI.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
}
