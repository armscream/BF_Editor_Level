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
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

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
	slayer_node: NG.Graph_Node_ID,
}

@(private)
LEVEL_PCG_GRAPH := LEVEL_PCG_GRAPH_UI{}

@(private)
LEVEL_PCG_GRAPH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("PCG graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}
LEVEL_DIALOG_PCG_SLAYER :: u64(0x4C45_5645_4C10)

@(private)
LEVEL_PCG_SLAYER_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Splat layer assets"), pattern = cstring("slayer")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_pcg_graph_free :: proc() {
	level_string_own(&LEVEL_PCG_GRAPH.path, "", EXT.allocator)
	LEVEL_PCG_GRAPH = {}
}

@(private)
level_pcg_graph_set_status :: proc(text: string) {
	if LEVEL_PCG_GRAPH.status.index != 0 do level_set_text(level_graph_pack(LEVEL_PCG_GRAPH.status), text)
}

@(private)
level_pcg_graph_asset_path :: proc(file: string) -> string {
	root, ok := level_project_root(EXT.allocator)
	if !ok do return ""
	defer delete(root, EXT.allocator)
	dir, dir_err := filepath.join({root, "assets", "graphs", "pcg"}, EXT.allocator)
	if dir_err != nil do return ""
	defer delete(dir, EXT.allocator)
	path, path_err := filepath.join({dir, file}, EXT.allocator)
	if path_err != nil do return ""
	return path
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
	level_graph_toolbar_button(gui, toolbar, "New", level_pcg_graph_new_pressed)
	level_graph_toolbar_button(gui, toolbar, "Open...", level_pcg_graph_open_pressed)
	level_graph_toolbar_button(gui, toolbar, "Save", level_pcg_graph_save_pressed)
	LEVEL_PCG_GRAPH.status = level_graph_status_label(
		gui, toolbar, "level.pcg.status", "Editor-time generation only.", 11,
	)
	LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH.inspector = level_graph_make_canvas(
		gui, root, "level.pcg.area", "level.pcg.canvas", "level.pcg.inspector", 260,
	)
	level_pcg_graph_configure(gui)
	level_pcg_graph_resolve_path()
	level_pcg_graph_load_saved()
	LEVEL_PCG_GRAPH.built = LEVEL_PCG_GRAPH.graph.index != 0
}

@(private)
level_pcg_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_PCG_GRAPH.graph
	if graph.index == 0 do return
	model := NG.node_graph_model(gui, graph)
	if model == nil do return
	level_pcg_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_PCG_GRAPH_KIND, level_pcg_type_compatible, false,
		NG.Graph_Callbacks {
			node_double_click   = level_pcg_graph_node_double_click,
			wire_connect_failed = level_pcg_graph_wire_connect_failed,
		},
	)
}

@(private)
level_pcg_graph_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: NG.Graph_Node_ID,
) {
	context = runtime.default_context()
	if model := NG.node_graph_model(g, graph); model != nil {
		if target := NG.Node_Graph_Node_Of(model, node); target != nil &&
		   target.type_name == "Splat Filter" {
			LEVEL_PCG_GRAPH.slayer_node = node
			location := level_dialog_location("assets")
			if value, found := NG.Graph_Get_Config_Value(
				model, node, LEVEL_PCG_SPLAT_LAYER_KEY,
			); found {
				if source, ok := value.(string); ok && len(source) > 0 && filepath.is_abs(source) {
					dir := filepath.dir(source)
					if len(dir) > 0 && os.is_directory(dir) {
						location = strings.clone_to_cstring(dir, context.temp_allocator)
					}
				}
			}
			level_dialog_request(
				LEVEL_DIALOG_PCG_SLAYER, LEVEL_PCG_SLAYER_FILTERS[:], location,
				"splat layer asset: ",
			)
			return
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
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	node := NG.Node_Graph_Node_Of(model, LEVEL_PCG_GRAPH.slayer_node)
	if node == nil || node.type_name != "Splat Filter" do return
	node_id := node.id
	file := string(path[:path_len])
	source := level_pcg_project_relative(file)
	defer delete(source, EXT.allocator)
	NG.node_graph_set_config_value(
		gui, LEVEL_PCG_GRAPH.graph, node_id, LEVEL_PCG_SPLAT_LAYER_KEY,
		NG.Graph_Value(source),
	)
	if layers, loaded := level_slayer_load(file, EXT.allocator); loaded {
		if node = NG.Node_Graph_Node_Of(model, node_id); node != nil {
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
					NG.node_graph_set_config_value(
						gui, LEVEL_PCG_GRAPH.graph, node_id, "Layer",
						NG.Graph_Value(string(entry.buf[:n])),
					)
					break
				}
			}
		}
	}
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	level_pcg_graph_set_status(
		fmt.tprintf("Splat layer asset: %s", filepath.base(source)),
	)
}

@(private)
level_pcg_graph_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: NG.Graph_Node_ID,
	from_port: NG.Graph_Port_ID,
	to_node: NG.Graph_Node_ID,
	to_port: NG.Graph_Port_ID,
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
	from, to: NG.Graph_Node_ID,
	from_name, to_name: string,
) {
	graph := LEVEL_PCG_GRAPH.graph
	model := NG.node_graph_model(gui, graph)
	if model == nil do return
	from_port := level_graph_port_id(model, from, from_name, .Output)
	to_port := level_graph_port_id(model, to, to_name, .Input)
	if from_port.index != 0 && to_port.index != 0 {
		_ = NG.node_graph_connect(gui, graph, from, from_port, to, to_port)
	}
}

@(private)
level_pcg_graph_populate_default :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_PCG_GRAPH.graph
	if graph.index == 0 do return
	grid := NG.node_graph_add_typed_node(gui, graph, "Terrain Grid", CGUI.Vec2{40, 120})
	out := NG.node_graph_add_typed_node(gui, graph, LEVEL_PCG_OUTPUT_TYPE, CGUI.Vec2{340, 120})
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
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_PCG_GRAPH_KIND)
	if !NG.node_graph_load(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, header) do return
	NG.node_graph_set_kind(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, LEVEL_PCG_GRAPH_KIND)
	level_pcg_graph_populate_default(LEVEL_PCG_GRAPH.gui)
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
level_pcg_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	file := string(path[:path_len])
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("pcg graph: could not read %s\n", file), reveal = true)
		return
	}
	defer delete(data, EXT.allocator)
	if !NG.node_graph_load(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph, string(data)) {
		level_log(fmt.tprintf("pcg graph: %s is not a PCG graph\n", file), reveal = true)
		return
	}
	level_graph_clear_baked_colours(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.graph)
	level_string_own(&LEVEL_PCG_GRAPH.path, file, EXT.allocator)
	LEVEL_PCG_GRAPH.fitted = false
	level_pcg_graph_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	level_log(fmt.tprintf("pcg graph: loaded %s\n", file), reveal = true)
}

@(private)
level_pcg_graph_step :: proc() {
	if !LEVEL_PCG_GRAPH.built do return
	_ = level_graph_panel_step(
		LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.panel, LEVEL_PCG_GRAPH.inspector,
		LEVEL_PCG_GRAPH.graph, &LEVEL_PCG_GRAPH.fitted,
	)
}
