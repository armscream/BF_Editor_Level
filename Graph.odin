// The procedural terrain node graph. It is a CalcUI NodeGraph built on the
// editor's GUI through the "BF_UI.Service" get_gui hand-off: a dataflow graph with
// a single Terrain Output sink feeding a scalar 0..1 height, which the generator
// samples on every heightfield corner. Nothing runs at runtime; generating the
// terrain is an explicit editor action. The catalog, kind and connection policy
// are registered when the panel is built, so a loaded .bgraph needs only entities.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

// LEVEL_GRAPH_TOOL_KEY is the editor tool key of the floating graph panel.
LEVEL_GRAPH_TOOL_KEY :: "level_terrain_graph"
// LEVEL_DIALOG_GRAPH is the file-dialog completion id for Open.
LEVEL_DIALOG_GRAPH :: u64(0x4C45_5645_4C03)

LEVEL_GRAPH_KIND :: "Terrain"
LEVEL_GRAPH_OUTPUT_TYPE :: "Terrain Output"
LEVEL_GRAPH_FLOAT :: "float"
LEVEL_GRAPH_VEC2 :: "vec2"

LEVEL_GRAPH_FILE_NAME :: "terrain.bgraph"

@(private)
LEVEL_GRAPH_UI :: struct {
	gui:       ^CGUI.GUI,
	panel:     u64,
	graph:     CGUI.Widget_ID,
	inspector: CGUI.Widget_ID,
	status:    CGUI.Widget_ID,
	generate:  CGUI.Widget_ID,
	generate_method: i32,
	built:     bool,
	fitted:    bool,
	// path is the graph file the panel reads on open and writes on save, owned.
	// Empty when the project root could not be resolved.
	path:      string,
}

@(private)
LEVEL_GRAPH := LEVEL_GRAPH_UI{}

@(private)
LEVEL_GRAPH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Terrain graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_graph_unpack :: proc(handle: u64) -> CGUI.Widget_ID {
	return CGUI.Widget_ID{index = u32(handle & 0xFFFF_FFFF), generation = u32(handle >> 32)}
}

@(private)
level_graph_pack :: proc(id: CGUI.Widget_ID) -> u64 {
	return u64(id.index) | (u64(id.generation) << 32)
}

@(private)
level_graph_gui :: proc() -> ^CGUI.GUI {
	ui := EXT.ui
	if ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil do return nil
	return cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
}

@(private)
level_graph_set_status :: proc(text: string) {
	// The facade clones the text, so a temporary tprintf stays valid.
	if LEVEL_GRAPH.status.index != 0 do level_set_text(level_graph_pack(LEVEL_GRAPH.status), text)
}

@(private)
level_graph_make_shell :: proc(
	gui: ^CGUI.GUI,
	panel: u64,
	root_name, toolbar_name: string,
) -> (root, toolbar: CGUI.Widget_ID) {
	root = CGUI.Make_VBox(gui, level_graph_unpack(panel), CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name       = root_name,
			anchors    = {0, 0, 1, 1},
			// The panel is a tab of the viewport host, so content starts below
			// the tab bar above this rect.
			offsets    = {LEVEL_PAD, LEVEL_PAD, -LEVEL_PAD, -LEVEL_PAD},
			separation = 6,
		},
	})
	toolbar = CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = toolbar_name,
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 26},
			separation   = 6,
		},
	})
	return
}

@(private)
level_graph_make_canvas :: proc(
	gui: ^CGUI.GUI,
	root: CGUI.Widget_ID,
	area_name, canvas_name, inspector_name: string,
	inspector_min: f32,
) -> (graph, inspector: CGUI.Widget_ID) {
	area := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = area_name,
			size_flags_h = {.Fill},
			size_flags_v = {.Fill, .Expand},
			separation   = 6,
		},
	})
	graph = NG.Make_Node_Graph(gui, area, NG.Node_Graph_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = canvas_name,
			size_flags_h = {.Fill, .Expand},
			size_flags_v = {.Fill, .Expand},
			use_theme    = true,
		},
		grid_size  = 20,
		grid_major = 4,
	})
	inspector = NG.Make_Node_Graph_Inspector(gui, area, NG.Node_Graph_Inspector_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = inspector_name,
			min_size     = {inspector_min, 0},
			size_flags_h = {.Fill},
			size_flags_v = {.Fill, .Expand},
			use_theme    = true,
		},
		graph       = graph,
		show_header = true,
		show_tabs   = true,
	})
	return
}

@(private)
level_graph_status_label :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	name, text: string,
	size: f32,
) -> CGUI.Widget_ID {
	return CGUI.Make_Label(gui, parent, CGUI.Label_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = name,
			size_flags_h = {.Fill, .Expand},
			size_flags_v = {.Fill},
			style        = CGUI.Style{text = CGUI.Text_Style {
				colour = CGUI.RGBA(0.55, 0.62, 0.72, 1),
				size   = size,
				align  = .Right,
				valign = .Center,
			}},
		},
		text = text,
	})
}

@(private)
level_graph_toolbar_button :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	text: string,
	action: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID),
) -> CGUI.Widget_ID {
	return CGUI.Make_Button(gui, parent, CGUI.Button_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = text,
			min_size     = {0, 22},
			size_flags_h = {.Fill},
			use_theme    = true,
		},
		text       = text,
		on_pressed = action,
	})
}

@(private)
level_graph_free :: proc() {
	level_string_own(&LEVEL_GRAPH.path, "", EXT.allocator)
	LEVEL_GRAPH = {}
}

// level_graph_build fills the floating panel the editor created. It runs once at
// activation; the panel widget survives closing and reopening the tool.
@(private)
level_graph_build :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets

	level_graph_free()
	gui := level_graph_gui()
	if gui == nil {
		level_log("terrain graph: the editor UI is unavailable\n", reveal = true)
		return
	}
	LEVEL_GRAPH.gui = gui
	LEVEL_GRAPH.panel = panel

	root, toolbar := level_graph_make_shell(gui, panel, "level.graph.root", "level.graph.toolbar")
	level_graph_toolbar_button(gui, toolbar, "New", level_graph_new_pressed)
	level_graph_toolbar_button(gui, toolbar, "Open...", level_graph_open_pressed)
	level_graph_toolbar_button(gui, toolbar, "Save", level_graph_save_pressed)
	LEVEL_GRAPH.generate = level_graph_toolbar_button(
		gui, toolbar, "Generate Terrain", level_graph_generate_pressed,
	)
	LEVEL_GRAPH.generate_method = -2
	runtime_button := level_graph_toolbar_button(
		gui, toolbar, "Generate at Runtime", level_graph_shelved_pressed,
	)
	CGUI.Widget_Set_Enabled(gui, runtime_button, false)

	LEVEL_GRAPH.status = level_graph_status_label(
		gui, toolbar, "level.graph.status", "Editor-time generation only.", 11,
	)
	LEVEL_GRAPH.graph, LEVEL_GRAPH.inspector = level_graph_make_canvas(
		gui, root, "level.graph.area", "level.graph.canvas", "level.graph.inspector", 240,
	)

	level_graph_configure(gui)
	level_graph_resolve_path()
	level_graph_load_saved()
	LEVEL_GRAPH.built = LEVEL_GRAPH.graph.index != 0
}

@(private)
lg_input :: proc(name, type: string, default: NG.Graph_Value, colour: CGUI.Colour = {}) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name          = name,
		direction     = .Input,
		port_kind     = .Data,
		type          = type,
		colour        = colour,
		capacity      = 1,
		default_value = default,
		visible       = true,
	}
}

@(private)
lg_output :: proc(name, type: string, colour: CGUI.Colour = {}) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Output,
		port_kind = .Data,
		type      = type,
		colour    = colour,
		capacity  = -1,
		visible   = true,
	}
}

// lg_type matches the CalcUI example's minimal descriptor: no explicit sizes, so
// the graph measures the node from its pins and title.
@(private)
lg_type :: proc(
	name, category, description: string,
	inputs, outputs: []NG.Graph_Port_Desc,
	config: []NG.Graph_Config_Entry = nil,
) -> NG.Graph_Node_Type_Desc {
	return NG.Graph_Node_Type_Desc {
		name        = name,
		short_title = name,
		category    = category,
		description = description,
		// A zero colour lets the node body follow the theme's node_bg instead
		// of baking a grey card into every graph type.
		colour      = {},
		inputs      = inputs,
		outputs     = outputs,
		config      = config,
	}
}

@(private)
level_graph_double_click :: proc(g: ^CGUI.GUI, inspector: CGUI.Widget_ID) {
	context = runtime.default_context()
	if inspector.index != 0 do _ = NG.node_graph_inspector_refresh(g, inspector)
}

@(private)
level_graph_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: NG.Graph_Node_ID,
) {
	level_graph_double_click(g, LEVEL_GRAPH.inspector)
}

@(private)
level_graph_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: NG.Graph_Node_ID,
	from_port: NG.Graph_Port_ID,
	to_node: NG.Graph_Node_ID,
	to_port: NG.Graph_Port_ID,
) {
	context = runtime.default_context()
	level_graph_set_status("That connection is not allowed.")
}

@(private)
level_graph_apply_config :: proc(
	gui: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	kind: string,
	type_compatible: proc(user_data: rawptr, from_type, to_type: string) -> bool,
	allow_cycles: bool,
	callbacks: NG.Graph_Callbacks,
) {
	NG.node_graph_set_connection_policy(gui, graph, NG.Graph_Connection_Policy {
		allow_cycles    = allow_cycles,
		type_compatible = type_compatible,
	})
	NG.node_graph_set_kind(gui, graph, kind)
	NG.node_graph_set_style(gui, graph, NG.Graph_Style {
		port_spacing     = 18,
		pin_font_size    = 10,
		lod_compact_zoom = 0.45,
	})
	NG.node_graph_set_grid(gui, graph, true, 20, 4)
	NG.node_graph_set_callbacks(gui, graph, callbacks)
}

@(private)
level_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_GRAPH.graph
	if graph.index == 0 do return
	model := NG.node_graph_model(gui, graph)
	if model == nil do return

	level_graph_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_GRAPH_KIND, level_graph_type_compatible, false,
		NG.Graph_Callbacks {
			node_double_click   = level_graph_node_double_click,
			wire_connect_failed = level_graph_wire_connect_failed,
		},
	)
}

// level_graph_register_catalog installs the node types and the kind on the
// model. It is GUI-free so the evaluation tests can use it on a stack graph.
@(private)
level_graph_register_catalog :: proc(model: ^NG.Node_Graph) {
	if model == nil do return

	// A vector pin splits into its channels, matching the material graph.
	NG.Graph_Register_Type_Components(model, LEVEL_GRAPH_VEC2, LEVEL_GRAPH_FLOAT, []string{"X", "Y"})

	NG.Graph_Register_Type(model, lg_type("Constant", "Input", "A constant height value",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Value", LEVEL_GRAPH_FLOAT)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(f32(0.5))}},
	))
	NG.Graph_Register_Type(model, lg_type("World XZ", "Input", "The sample position in metres",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Position", LEVEL_GRAPH_VEC2)},
	))
	NG.Graph_Register_Type(model, lg_type("UV", "Input", "The sample position in 0..1",
		nil,
		[]NG.Graph_Port_Desc{lg_output("UV", LEVEL_GRAPH_VEC2)},
	))

	NG.Graph_Register_Type(model, lg_type("Noise", "Terrain", "Value noise at a world position",
		[]NG.Graph_Port_Desc{
			lg_input("Position", LEVEL_GRAPH_VEC2, NG.Graph_Value(CGUI.Vec2{})),
		},
		[]NG.Graph_Port_Desc{lg_output("Value", LEVEL_GRAPH_FLOAT)},
		[]NG.Graph_Config_Entry{
			{key = "scale", value = NG.Graph_Value(f32(4))},
			{key = "seed", value = NG.Graph_Value(i32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type("FBM", "Terrain", "Fractal noise at a world position",
		[]NG.Graph_Port_Desc{
			lg_input("Position", LEVEL_GRAPH_VEC2, NG.Graph_Value(CGUI.Vec2{})),
		},
		[]NG.Graph_Port_Desc{lg_output("Value", LEVEL_GRAPH_FLOAT)},
		[]NG.Graph_Config_Entry{
			{key = "scale", value = NG.Graph_Value(f32(3))},
			{key = "octaves", value = NG.Graph_Value(i32(4))},
			{key = "gain", value = NG.Graph_Value(f32(0.5))},
			{key = "lacunarity", value = NG.Graph_Value(f32(2))},
			{key = "seed", value = NG.Graph_Value(i32(0))},
		},
	))

	NG.Graph_Register_Type(model, lg_type("Add", "Math", "A + B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Multiply", "Math", "A * B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Lerp", "Math", "Blends A and B by T",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("T", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0.5))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Clamp", "Math", "Limits a value to a range",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Min", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Max", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Power", "Math", "Raises a value to an exponent",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Exponent", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(2))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Subtract", "Math", "A - B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Divide", "Math", "A / B; a zero divisor yields 0",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Min", "Math", "The smaller of A and B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Max", "Math", "The larger of A and B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Abs", "Math", "The absolute value",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("One Minus", "Math", "1 - Value",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Smoothstep", "Math", "A smooth blend from Edge 0 to Edge 1",
		[]NG.Graph_Port_Desc{
			lg_input("Edge 0", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Edge 1", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("Value", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0.5))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_GRAPH_FLOAT)},
	))

	NG.Graph_Register_Type(model, lg_type(LEVEL_GRAPH_OUTPUT_TYPE, "Output", "The heightfield the graph generates",
		[]NG.Graph_Port_Desc{
			lg_input("Height", LEVEL_GRAPH_FLOAT, NG.Graph_Value(f32(0))),
		},
		nil,
	))

	NG.Graph_Register_Kind(model, NG.Graph_Kind_Desc {
		name        = LEVEL_GRAPH_KIND,
		description = "Terrain heightfield dataflow",
		execution   = false,
	})
}

// level_graph_type_compatible keeps the dataflow untyped except for the two
// scalar types it knows. A float cannot feed a vec2 and the reverse.
@(private)
level_graph_type_compatible :: proc(user_data: rawptr, from_type, to_type: string) -> bool {
	if from_type == to_type do return true
	if from_type == "" || to_type == "" do return true
	return false
}

// level_graph_asset_path resolves an owned path under assets/graphs/terrain.
@(private)
level_graph_asset_path :: proc(file: string) -> string {
	root, ok := level_project_root(EXT.allocator)
	if !ok do return ""
	defer delete(root, EXT.allocator)
	dir, dir_err := filepath.join({root, "assets", "graphs", "terrain"}, EXT.allocator)
	if dir_err != nil do return ""
	defer delete(dir, EXT.allocator)
	path, path_err := filepath.join({dir, file}, EXT.allocator)
	if path_err != nil do return ""
	return path
}

@(private)
level_graph_resolve_path :: proc() {
	LEVEL_GRAPH.path = level_graph_asset_path(LEVEL_GRAPH_FILE_NAME)
}

@(private)
level_graph_populate_default :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_GRAPH.graph
	if graph.index == 0 do return
	fbm := NG.node_graph_add_typed_node(gui, graph, "FBM", CGUI.Vec2{40, 120})
	out := NG.node_graph_add_typed_node(gui, graph, LEVEL_GRAPH_OUTPUT_TYPE, CGUI.Vec2{320, 120})
	model := NG.node_graph_model(gui, graph)
	from := level_graph_port_id(model, fbm, "Value", .Output)
	to := level_graph_port_id(model, out, "Height", .Input)
	if from.index != 0 && to.index != 0 {
		_ = NG.node_graph_connect(gui, graph, fbm, from, out, to)
	}
	LEVEL_GRAPH.fitted = false
}

@(private)
level_graph_port_id :: proc(
	model: ^NG.Node_Graph,
	node_id: NG.Graph_Node_ID,
	name: string,
	direction: NG.Graph_Port_Direction,
) -> NG.Graph_Port_ID {
	node := NG.Node_Graph_Node_Of(model, node_id)
	if node == nil do return NG.INVALID_GRAPH_PORT_ID
	for &port in node.ports {
		if !port.alive || port.name != name do continue
		if direction == .Input && port.direction != .Input && port.direction != .Both do continue
		if direction == .Output && port.direction != .Output && port.direction != .Both do continue
		return port.id
	}
	return NG.INVALID_GRAPH_PORT_ID
}

@(private)
level_graph_live_nodes :: proc(gui: ^CGUI.GUI, graph: CGUI.Widget_ID) -> int {
	model := NG.node_graph_model(gui, graph)
	if model == nil do return 0
	count := 0
	for &node in model.nodes do if node.alive do count += 1
	return count
}

// level_graph_clear_baked_colours drops the per-type and per-node colours a
// saved graph carried in. The editor has no colour editor: node bodies follow
// the theme's node_bg, so a file saved by an older build that baked a grey card
// must not paint the graph grey again.
@(private)
level_graph_clear_baked_colours :: proc(gui: ^CGUI.GUI, graph: CGUI.Widget_ID) {
	model := NG.node_graph_model(gui, graph)
	if model == nil do return
	for &node_type in model.types do node_type.colour = {}
	for &node in model.nodes do node.colour = {}
}

@(private)
level_graph_load_path :: proc(
	gui: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	path: string,
) -> (loaded: bool, read_ok: bool) {
	data, read_err := os.read_entire_file(path, EXT.allocator)
	if read_err != nil do return false, false
	defer delete(data, EXT.allocator)
	loaded = NG.node_graph_load(gui, graph, string(data))
	if loaded do level_graph_clear_baked_colours(gui, graph)
	return
}

@(private)
level_graph_load_saved :: proc() {
	gui := LEVEL_GRAPH.gui
	if level_graph_live_nodes(gui, LEVEL_GRAPH.graph) == 0 do level_graph_populate_default(gui)
	if len(LEVEL_GRAPH.path) == 0 || !os.exists(LEVEL_GRAPH.path) do return

	if loaded, read_ok := level_graph_load_path(gui, LEVEL_GRAPH.graph, LEVEL_GRAPH.path); read_ok {
		if loaded {
			level_graph_set_status("Loaded the saved terrain graph.")
		} else {
			level_graph_set_status("The saved terrain graph could not be loaded.")
		}
	}
}

// level_graph_write saves a graph to `path`, creating its folder first.
@(private)
level_graph_write :: proc(
	gui: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	path, what: string,
	status: proc(text: string),
) -> bool {
	if graph.index == 0 || len(path) == 0 do return false
	text := NG.node_graph_save(gui, graph)
	if len(text) == 0 do return false
	defer delete(text)

	if dir := filepath.dir(path); len(dir) > 0 {
		if mk_err := os.make_directory_all(dir); mk_err != nil {
			status(fmt.tprintf("Could not create %s.", dir))
			return false
		}
	}
	if write_err := os.write_entire_file(path, transmute([]byte)text); write_err != nil {
		status(fmt.tprintf("Could not write the %s.", what))
		return false
	}
	status(fmt.tprintf("Saved %s.", filepath.base(path)))
	return true
}

@(private)
level_graph_save :: proc() -> bool {
	return level_graph_write(
		LEVEL_GRAPH.gui, LEVEL_GRAPH.graph, LEVEL_GRAPH.path, "graph file", level_graph_set_status,
	)
}

@(private)
level_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	file := string(path[:path_len])
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("terrain graph: could not read %s\n", file), reveal = true)
		return
	}
	defer delete(data, EXT.allocator)
	if !NG.node_graph_load(LEVEL_GRAPH.gui, LEVEL_GRAPH.graph, string(data)) {
		level_log(fmt.tprintf("terrain graph: %s is not a terrain graph\n", file), reveal = true)
		return
	}
	level_graph_clear_baked_colours(LEVEL_GRAPH.gui, LEVEL_GRAPH.graph)
	level_string_own(&LEVEL_GRAPH.path, file, EXT.allocator)
	LEVEL_GRAPH.fitted = false
	level_graph_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	level_log(fmt.tprintf("terrain graph: loaded %s\n", file), reveal = true)
}

@(private)
LEVEL_GRAPH_VALUE :: struct {
	vec2:   CGUI.Vec2,
	scalar: f32,
	is_vec: bool,
}

@(private)
LEVEL_GRAPH_ENV :: struct {
	graph: ^NG.Node_Graph,
	u, v:  f32,
	x, z:  f32,
	calls: int,
}

@(private)
level_graph_scalar_of :: proc(value: NG.Graph_Value) -> (f32, bool) {
	#partial switch x in value {
	case f32:  return x, true
	case i32:  return f32(x), true
	case bool: return x ? 1 : 0, true
	}
	return 0, false
}

@(private)
level_graph_vec2_of :: proc(value: NG.Graph_Value) -> (CGUI.Vec2, bool) {
	#partial switch x in value {
	case CGUI.Vec2: return x, true
	case f32:       return CGUI.Vec2{x, x}, true
	}
	return {}, false
}

@(private)
level_graph_value_of :: proc(value: NG.Graph_Value) -> (out: LEVEL_GRAPH_VALUE, ok: bool) {
	if vec, vec_ok := level_graph_vec2_of(value); vec_ok {
		return LEVEL_GRAPH_VALUE{vec2 = vec, is_vec = true}, true
	}
	if scalar, scalar_ok := level_graph_scalar_of(value); scalar_ok {
		return LEVEL_GRAPH_VALUE{scalar = scalar}, true
	}
	return {}, false
}

@(private)
level_graph_find_output :: proc(graph: ^NG.Node_Graph) -> ^NG.Graph_Node {
	for &node in graph.nodes {
		if node.alive && node.type_name == LEVEL_GRAPH_OUTPUT_TYPE do return &node
	}
	return nil
}

@(private)
level_graph_input :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> (LEVEL_GRAPH_VALUE, bool) {
	for &port in node.ports {
		if !port.alive || port.name != name do continue
		if port.direction != .Input && port.direction != .Both do continue

		for &wire in env.graph.wires {
			if !wire.alive do continue
			if wire.to_node != node.id || wire.to_port != port.id do continue
			source := NG.Node_Graph_Node_Of(env.graph, wire.from_node)
			if source == nil do return {}, false
			return level_graph_eval_node(env, source, depth + 1)
		}
		if port.default_value != nil do return level_graph_value_of(port.default_value)
		return {}, false
	}
	return {}, false
}

@(private)
level_graph_input_scalar :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> f32 {
	if value, ok := level_graph_input(env, node, name, depth); ok {
		if value.is_vec do return value.vec2.x
		return value.scalar
	}
	return 0
}

@(private)
level_graph_input_vec2 :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> CGUI.Vec2 {
	if value, ok := level_graph_input(env, node, name, depth); ok {
		if value.is_vec do return value.vec2
		return CGUI.Vec2{value.scalar, value.scalar}
	}
	return {}
}

@(private)
level_graph_inputs_ab :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> (f32, f32) {
	return level_graph_input_scalar(env, node, "A", depth),
		level_graph_input_scalar(env, node, "B", depth)
}

@(private)
level_graph_config_scalar :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	key: string,
	fallback: f32,
) -> f32 {
	if value, found := NG.Graph_Get_Config_Value(env.graph, node.id, key); found {
		if scalar, ok := level_graph_scalar_of(value); ok do return scalar
	}
	return fallback
}

@(private)
level_graph_config_int :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	key: string,
	fallback: int,
) -> int {
	if value, found := NG.Graph_Get_Config_Value(env.graph, node.id, key); found {
		if scalar, ok := level_graph_scalar_of(value); ok do return int(scalar)
	}
	return fallback
}

@(private)
level_graph_eval_node :: proc(
	env: ^LEVEL_GRAPH_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> (out: LEVEL_GRAPH_VALUE, ok: bool) {
	if node == nil || depth > 64 do return {}, false
	env.calls += 1
	if env.calls > 2_000_000 do return {}, false

	switch node.type_name {
	case "Constant":
		return LEVEL_GRAPH_VALUE{scalar = level_graph_config_scalar(env, node, "value", 0)}, true
	case "World XZ":
		return LEVEL_GRAPH_VALUE{vec2 = CGUI.Vec2{env.x, env.z}, is_vec = true}, true
	case "UV":
		return LEVEL_GRAPH_VALUE{vec2 = CGUI.Vec2{env.u, env.v}, is_vec = true}, true
	case "Noise":
		pos := level_graph_input_vec2(env, node, "Position", depth)
		scale := level_graph_config_scalar(env, node, "scale", 4)
		seed := u32(level_graph_config_int(env, node, "seed", 0))
		return LEVEL_GRAPH_VALUE{scalar = level_graph_value_noise(pos.x * scale, pos.y * scale, seed)}, true
	case "FBM":
		pos := level_graph_input_vec2(env, node, "Position", depth)
		scale := level_graph_config_scalar(env, node, "scale", 3)
		octaves := int(clamp(level_graph_config_int(env, node, "octaves", 4), 1, 10))
		gain := clamp(level_graph_config_scalar(env, node, "gain", 0.5), 0.05, 0.95)
		lacunarity := max(level_graph_config_scalar(env, node, "lacunarity", 2), 1)
		seed := u32(level_graph_config_int(env, node, "seed", 0))
		return LEVEL_GRAPH_VALUE{scalar = level_graph_fbm(pos.x * scale, pos.y * scale, seed, octaves, gain, lacunarity)}, true
	case "Add":
		a, b := level_graph_inputs_ab(env, node, depth)
		return LEVEL_GRAPH_VALUE{scalar = a + b}, true
	case "Multiply":
		a, b := level_graph_inputs_ab(env, node, depth)
		return LEVEL_GRAPH_VALUE{scalar = a * b}, true
	case "Lerp":
		a, b := level_graph_inputs_ab(env, node, depth)
		t := level_graph_input_scalar(env, node, "T", depth)
		return LEVEL_GRAPH_VALUE{scalar = a + (b - a) * t}, true
	case "Clamp":
		value := level_graph_input_scalar(env, node, "Value", depth)
		low := level_graph_input_scalar(env, node, "Min", depth)
		high := level_graph_input_scalar(env, node, "Max", depth)
		if high < low do low, high = high, low
		return LEVEL_GRAPH_VALUE{scalar = clamp(value, low, high)}, true
	case "Power":
		value := level_graph_input_scalar(env, node, "Value", depth)
		exponent := level_graph_input_scalar(env, node, "Exponent", depth)
		base := max(value, 0)
		return LEVEL_GRAPH_VALUE{scalar = f32(math.pow(f64(base), f64(exponent)))}, true
	case "Subtract":
		a, b := level_graph_inputs_ab(env, node, depth)
		return LEVEL_GRAPH_VALUE{scalar = a - b}, true
	case "Divide":
		a, b := level_graph_inputs_ab(env, node, depth)
		if abs(b) <= 1e-8 do return LEVEL_GRAPH_VALUE{scalar = 0}, true
		return LEVEL_GRAPH_VALUE{scalar = a / b}, true
	case "Min":
		a, b := level_graph_inputs_ab(env, node, depth)
		return LEVEL_GRAPH_VALUE{scalar = min(a, b)}, true
	case "Max":
		a, b := level_graph_inputs_ab(env, node, depth)
		return LEVEL_GRAPH_VALUE{scalar = max(a, b)}, true
	case "Abs":
		value := level_graph_input_scalar(env, node, "Value", depth)
		return LEVEL_GRAPH_VALUE{scalar = abs(value)}, true
	case "One Minus":
		value := level_graph_input_scalar(env, node, "Value", depth)
		return LEVEL_GRAPH_VALUE{scalar = 1 - value}, true
	case "Smoothstep":
		e0 := level_graph_input_scalar(env, node, "Edge 0", depth)
		e1 := level_graph_input_scalar(env, node, "Edge 1", depth)
		value := level_graph_input_scalar(env, node, "Value", depth)
		if abs(e1 - e0) <= 1e-8 do return LEVEL_GRAPH_VALUE{scalar = value >= e1 ? 1 : 0}, true
		t := clamp((value - e0) / (e1 - e0), 0, 1)
		return LEVEL_GRAPH_VALUE{scalar = t * t * (3 - 2 * t)}, true
	case LEVEL_GRAPH_OUTPUT_TYPE:
		return LEVEL_GRAPH_VALUE{scalar = level_graph_input_scalar(env, node, "Height", depth)}, true
	}
	return {}, false
}

// level_graph_sample evaluates the output node at one field position. The height
// is clamped to 0..1 so a runaway math chain cannot leave the terrain's range.
@(private)
level_graph_sample :: proc(graph: ^NG.Node_Graph, u, v, x, z: f32) -> (height: f32, ok: bool) {
	output := level_graph_find_output(graph)
	if output == nil do return 0, false
	env := LEVEL_GRAPH_ENV{graph = graph, u = u, v = v, x = x, z = z}
	value, evaluated := level_graph_eval_node(&env, output, 0)
	if !evaluated do return 0, false
	scalar := value.scalar
	if value.is_vec do scalar = value.vec2.x
	return clamp(scalar, 0, 1), true
}

// level_graph_value_noise is a deterministic 2D value noise: one hashed lattice
// sample per corner and a smoothstep blend.
@(private)
level_graph_value_noise :: proc(x, y: f32, seed: u32) -> f32 {
	x0 := i32(math.floor(x))
	y0 := i32(math.floor(y))
	tx := x - f32(x0)
	ty := y - f32(y0)
	sx := tx * tx * (3 - 2 * tx)
	sy := ty * ty * (3 - 2 * ty)

	n00 := level_graph_hash(x0, y0, seed)
	n10 := level_graph_hash(x0 + 1, y0, seed)
	n01 := level_graph_hash(x0, y0 + 1, seed)
	n11 := level_graph_hash(x0 + 1, y0 + 1, seed)
	a := n00 + (n10 - n00) * sx
	b := n01 + (n11 - n01) * sx
	return a + (b - a) * sy
}

@(private)
level_graph_hash :: proc(x, y: i32, seed: u32) -> f32 {
	h := u32(x) * 0x8DA6_B343 + u32(y) * 0xD816_3841 + seed * 0xCB1A_B31F
	h = (h ~ (h >> 15)) * 0x2C1B_3C6D
	h = (h ~ (h >> 12)) * 0x297A_2D39
	h = h ~ (h >> 15)
	return f32(h & 0x00FF_FFFF) / 16_777_215.0
}

@(private)
level_graph_fbm :: proc(
	x, y: f32,
	seed: u32,
	octaves: int,
	gain, lacunarity: f32,
) -> f32 {
	sum: f32 = 0
	amplitude: f32 = 1
	normal: f32 = 0
	frequency: f32 = 1
	for i in 0 ..< octaves {
		sum += amplitude * level_graph_value_noise(x * frequency, y * frequency, seed + u32(i) * 0x9E37_79B9)
		normal += amplitude
		amplitude *= gain
		frequency *= lacunarity
	}
	if !(normal > 0) do return 0
	return sum / normal
}

@(private)
level_graph_generate :: proc() -> bool {
	if level_terrain_generation_active() {
		level_log("terrain: a generation is already running\n", reveal = true)
		return false
	}
	gui := LEVEL_GRAPH.gui
	graph := NG.node_graph_of(gui, LEVEL_GRAPH.graph)
	if graph == nil do return false
	if level_graph_find_output(graph) == nil {
		level_log("terrain graph: add a Terrain Output node first\n", reveal = true)
		level_graph_set_status("No Terrain Output node.")
		return false
	}

	cells, cell_size, height_scale, _, fields_ok := level_terrain_read_fields()
	if !fields_ok do return false
	method, auto_lod, lod_distance, build_ok := level_terrain_read_build()
	if !build_ok do return false

	// Above the materialize cap a flat f32 field (heights + base + deltas) would
	// not fit, so sample the graph straight into the paged .bmap tiled section.
	if cells > TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS {
		state := LEVEL_TILED_SAMPLE{graph = graph}
		return level_terrain_generate_tiled(
			cells, cell_size, height_scale, state, LEVEL_GRAPH.path,
			method, auto_lod, lod_distance, .Linear,
		)
	}

	terrain, started := level_terrain_start(cells, cell_size, height_scale)
	if !started do return false

	sides := int(cells)
	inv_sides := 1 / f32(cells)
	failures := 0
	for z in 0 ..= sides {
		v := f32(z) * inv_sides
		wz := terrain.origin.z + f32(z) * cell_size
		for x in 0 ..= sides {
			u := f32(x) * inv_sides
			wx := terrain.origin.x + f32(x) * cell_size
			value, ok := level_graph_sample(graph, u, v, wx, wz)
			if !ok {
				failures += 1
				value = 0
			}
			level_terrain_set(terrain, u32(x), u32(z), terrain.origin.y + value * height_scale)
		}
	}

	if failures > 0 {
		level_log(
			fmt.tprintf("terrain graph: %d cells used a zero height\n", failures),
			reveal = true,
		)
	}
	level_terrain_set_method(terrain, method, auto_lod, lod_distance)
	level_terrain_finish(terrain, LEVEL_GRAPH.path)
	if level_terrain_load_delta_sidecar(terrain, EXT.allocator) {
		level_log("terrain: loaded deformation beside the graph\n")
	}
	LEVEL_GRAPH.fitted = false
	level_log(
		fmt.tprintf("terrain: generated %d x %d cells from the node graph\n", cells, cells),
		reveal = true,
	)
	level_graph_set_status(fmt.tprintf("Generated %d x %d cells.", cells, cells))
	return true
}

@(private)
level_graph_new_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if level_terrain_generation_active() do return
	if LEVEL_GRAPH.graph.index == 0 do return
	if !NG.node_graph_load(LEVEL_GRAPH.gui, LEVEL_GRAPH.graph, "graph version=1 kind=\"Terrain\"\n") do return
	NG.node_graph_set_kind(LEVEL_GRAPH.gui, LEVEL_GRAPH.graph, LEVEL_GRAPH_KIND)
	level_graph_populate_default(LEVEL_GRAPH.gui)
	level_graph_set_status("New terrain graph.")
}

@(private)
level_graph_open_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if level_terrain_generation_active() do return
	level_dialog_request(
		LEVEL_DIALOG_GRAPH, LEVEL_GRAPH_FILTERS[:],
		level_dialog_location("assets/graphs/terrain"), "terrain graph: ",
	)
}

@(private)
level_graph_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if level_graph_save() do level_log("terrain graph: saved\n")
}

@(private)
level_graph_generate_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = level_graph_generate()
}

@(private)
level_graph_shelved_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	level_graph_set_status("Runtime generation is not implemented yet.")
}

@(private)
level_terrain_nodegraph_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	level_terrain_graph_pressed(LEVEL_GRAPH_TOOL_KEY, "terrain")
}

@(private)
level_terrain_material_graph_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	level_terrain_graph_pressed(LEVEL_MATERIAL_GRAPH_TOOL_KEY, "terrain material")
}

@(private)
level_terrain_graph_pressed :: proc(key, label: string) {
	ep := EXT.ep
	if ep == nil || ep.set_tool_visible == nil {
		level_log(fmt.tprintf("terrain: the editor cannot open the %s panel\n", label), reveal = true)
		return
	}
	if !ep.set_tool_visible(ep.instance, editor_string(key), true) {
		level_log(fmt.tprintf("terrain: the %s graph tool is unavailable\n", label), reveal = true)
	}
}

// level_graph_panel_step refreshes a graph panel's inspector and fits the view
// once the rect is real. Returns false while the panel is hidden or unlaid.
@(private)
level_graph_panel_step :: proc(
	gui: ^CGUI.GUI,
	panel: u64,
	inspector, graph: CGUI.Widget_ID,
	fitted: ^bool,
) -> bool {
	if gui == nil do return false
	if w := EXT.widgets; w != nil && w.get_visible != nil && panel != 0 {
		if !w.get_visible(w.instance, EXT.ui_ctx, panel) do return false
	}
	if inspector.index != 0 do _ = NG.node_graph_inspector_refresh(gui, inspector)
	if !fitted^ {
		if w := CGUI.Widget_Get(gui, graph); w != nil && w.rect.w > 1 {
			NG.node_graph_fit_view(gui, graph)
			fitted^ = true
		}
	}
	return true
}

@(private)
level_graph_tooltip :: proc(id: CGUI.Widget_ID, text: string) {
	w := EXT.widgets
	if w == nil || w.set_tooltip == nil || id.index == 0 do return
	w.set_tooltip(
		w.instance, EXT.ui_ctx, level_graph_pack(id), raw_data(text), u32(len(text)),
	)
}

@(private)
level_graph_sync_generate_gate :: proc() {
	gui := LEVEL_GRAPH.gui
	if gui == nil || LEVEL_GRAPH.generate.index == 0 do return
	index := level_get_selected(LEVEL.terrain_method)
	if index < 0 do return
	if index == LEVEL_GRAPH.generate_method do return
	LEVEL_GRAPH.generate_method = index

	ok := int(index) < LEVEL_TERRAIN_METHOD_COUNT && LEVEL_TERRAIN_METHODS[int(index)].implemented
	CGUI.Widget_Set_Enabled(gui, LEVEL_GRAPH.generate, ok)
	if ok {
		level_graph_tooltip(
			LEVEL_GRAPH.generate,
			"Generate the terrain from this graph using the selected mesh method.",
		)
	} else {
		level_graph_tooltip(
			LEVEL_GRAPH.generate,
			"Not implemented: the selected mesh method has no builder. Pick Default (grid) in Level Tools > Terrain.",
		)
	}
}

// level_graph_set_frozen disables (or re-enables) the live node graph widget. A
// background terrain generation samples the graph on its worker, so the graph must
// not be editable until the build finishes.
@(private)
level_graph_set_frozen :: proc(frozen: bool) {
	gui := LEVEL_GRAPH.gui
	if gui == nil || LEVEL_GRAPH.graph.index == 0 do return
	CGUI.Widget_Set_Enabled(gui, LEVEL_GRAPH.graph, !frozen)
}

@(private)
level_graph_step :: proc() {
	if !LEVEL_GRAPH.built do return
	// The graph is frozen while a background build samples it; leave the widget
	// and its gate untouched until the build ends.
	if level_terrain_generation_active() do return
	level_graph_sync_generate_gate()
	_ = level_graph_panel_step(
		LEVEL_GRAPH.gui, LEVEL_GRAPH.panel, LEVEL_GRAPH.inspector, LEVEL_GRAPH.graph,
		&LEVEL_GRAPH.fitted,
	)
}
