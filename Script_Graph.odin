// The Script node graph panel. The catalog is the CalcUI blueprint catalog
// (entries, flow, variables, math, logic, vectors and inputs) plus the v1 host
// effects, and the Script kind is an execution kind so exec pins and the
// kind-filtered palette follow it. Graphs save under assets/graphs/script/.
// The runtime evaluator lands with the BF_Graph module.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

LEVEL_SCRIPT_GRAPH_TOOL_KEY :: "level_script_graph"
LEVEL_DIALOG_SCRIPT_GRAPH :: u64(0x4C45_5645_4C11)
LEVEL_SCRIPT_GRAPH_KIND :: "Script"
LEVEL_SCRIPT_GRAPH_FILE :: "script.bgraph"

LEVEL_SCRIPT_TYPE_EXEC :: "exec"
LEVEL_SCRIPT_TYPE_BOOL :: "bool"
LEVEL_SCRIPT_TYPE_INT :: "int"
LEVEL_SCRIPT_TYPE_FLOAT :: "float"
LEVEL_SCRIPT_TYPE_VEC2 :: "vec2"
LEVEL_SCRIPT_TYPE_VEC3 :: "vec3"
LEVEL_SCRIPT_TYPE_STRING :: "string"

@(private)
LEVEL_SCRIPT_TYPES := [?]string{
	LEVEL_SCRIPT_TYPE_BOOL,
	LEVEL_SCRIPT_TYPE_INT,
	LEVEL_SCRIPT_TYPE_FLOAT,
	LEVEL_SCRIPT_TYPE_VEC2,
	LEVEL_SCRIPT_TYPE_VEC3,
	LEVEL_SCRIPT_TYPE_STRING,
}

@(private)
LEVEL_SCRIPT_UI :: struct {
	gui:       ^CGUI.GUI,
	panel:     u64,
	graph:     CGUI.Widget_ID,
	inspector: CGUI.Widget_ID,
	status:    CGUI.Widget_ID,
	built:     bool,
	fitted:    bool,
	path:      string,
}

@(private)
LEVEL_SCRIPT := LEVEL_SCRIPT_UI{}

@(private)
LEVEL_SCRIPT_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Script graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
LEVEL_SCRIPT_NODE_TEXT :: struct {
	name, description: string,
}

@(private)
LEVEL_SCRIPT_MATH_UNARY := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"Square Root", "The square root of a value"},
	{"Absolute", "The absolute value"},
	{"Negate", "The negated value"},
	{"Floor", "The value rounded down"},
	{"Ceil", "The value rounded up"},
	{"Round", "The nearest integer value"},
	{"Sign", "The sign of the value"},
	{"Fraction", "The fractional part"},
	{"One Minus", "One minus the value"},
	{"Saturate", "The value clamped to zero and one"},
	{"Sin", "The sine of an angle"},
	{"Cos", "The cosine of an angle"},
	{"Tan", "The tangent of an angle"},
}

@(private)
LEVEL_SCRIPT_MATH_BINARY := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"Subtract", "Subtracts the second value from the first"},
	{"Multiply", "Multiplies two values"},
	{"Divide", "Divides the first value by the second"},
	{"Modulo", "The remainder of a division"},
	{"Power", "The first value raised to the second"},
	{"Minimum", "The smaller of two values"},
	{"Maximum", "The larger of two values"},
	{"Atan2", "The angle of a two-dimensional vector"},
}

@(private)
LEVEL_SCRIPT_MATH_TERNARY := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"Clamp", "Clamps a value to a range"},
	{"Lerp", "Interpolates between two values"},
}

@(private)
LEVEL_SCRIPT_LOGIC_BOOL := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"And", "True when both inputs are true"},
	{"Or", "True when either input is true"},
}

@(private)
LEVEL_SCRIPT_LOGIC_COMPARE := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"Equal", "True when both values are equal"},
	{"Not Equal", "True when the values differ"},
	{"Less", "True when A is less than B"},
	{"Less Equal", "True when A is less than or equal to B"},
	{"Greater", "True when A is greater than B"},
	{"Greater Equal", "True when A is greater than or equal to B"},
}

@(private)
LEVEL_SCRIPT_VECTOR_BINARY := [?]LEVEL_SCRIPT_NODE_TEXT{
	{"Vector Add", "Adds two vectors"},
	{"Vector Subtract", "Subtracts two vectors"},
}

@(private)
level_script_graph_free :: proc() {
	level_string_own(&LEVEL_SCRIPT.path, "", EXT.allocator)
	LEVEL_SCRIPT = {}
}

@(private)
level_script_graph_set_status :: proc(text: string) {
	if LEVEL_SCRIPT.status.index != 0 do level_set_text(level_graph_pack(LEVEL_SCRIPT.status), text)
}

@(private)
level_script_graph_asset_path :: proc(file: string) -> string {
	root, ok := level_project_root(EXT.allocator)
	if !ok do return ""
	defer delete(root, EXT.allocator)
	dir, dir_err := filepath.join({root, "assets", "graphs", "script"}, EXT.allocator)
	if dir_err != nil do return ""
	defer delete(dir, EXT.allocator)
	path, path_err := filepath.join({dir, file}, EXT.allocator)
	if path_err != nil do return ""
	return path
}

@(private)
level_script_graph_resolve_path :: proc() {
	path := level_script_graph_asset_path(LEVEL_SCRIPT_GRAPH_FILE)
	level_string_own(&LEVEL_SCRIPT.path, path, EXT.allocator)
	if len(path) > 0 do delete(path, EXT.allocator)
}

@(private)
level_script_graph_build :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets

	level_script_graph_free()
	gui := level_graph_gui()
	if gui == nil {
		level_log("script graph: the editor UI is unavailable\n", reveal = true)
		return
	}
	LEVEL_SCRIPT.gui = gui
	LEVEL_SCRIPT.panel = panel

	root, toolbar := level_graph_make_shell(gui, panel, "level.script.root", "level.script.toolbar")
	level_graph_toolbar_button(gui, toolbar, "New", level_script_graph_new_pressed)
	level_graph_toolbar_button(gui, toolbar, "Open...", level_script_graph_open_pressed)
	level_graph_toolbar_button(gui, toolbar, "Save", level_script_graph_save_pressed)
	LEVEL_SCRIPT.status = level_graph_status_label(
		gui, toolbar, "level.script.status", "Runs once the Script runtime lands.", 11,
	)
	LEVEL_SCRIPT.graph, LEVEL_SCRIPT.inspector = level_graph_make_canvas(
		gui, root, "level.script.area", "level.script.canvas", "level.script.inspector", 260,
	)
	level_script_graph_configure(gui)
	level_script_graph_resolve_path()
	level_script_graph_load_saved()
	LEVEL_SCRIPT.built = LEVEL_SCRIPT.graph.index != 0
}

@(private)
level_script_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_SCRIPT.graph
	if graph.index == 0 do return
	model := NG.node_graph_model(gui, graph)
	if model == nil do return
	level_script_graph_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_SCRIPT_GRAPH_KIND, level_script_type_compatible, true,
		NG.Graph_Callbacks {
			node_double_click   = level_script_graph_node_double_click,
			wire_connect_failed = level_script_graph_wire_connect_failed,
		},
	)
}

@(private)
level_script_graph_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: NG.Graph_Node_ID,
) {
	context = runtime.default_context()
	_ = graph
	_ = node
	level_graph_double_click(g, LEVEL_SCRIPT.inspector)
}

@(private)
level_script_graph_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: NG.Graph_Node_ID,
	from_port: NG.Graph_Port_ID,
	to_node: NG.Graph_Node_ID,
	to_port: NG.Graph_Port_ID,
) {
	context = runtime.default_context()
	_ = g
	_ = graph
	_ = from_node
	_ = from_port
	_ = to_node
	_ = to_port
	level_script_graph_set_status("That connection is not allowed.")
}

@(private)
level_script_graph_connect :: proc(
	gui: ^CGUI.GUI,
	from, to: NG.Graph_Node_ID,
	from_name, to_name: string,
) {
	graph := LEVEL_SCRIPT.graph
	model := NG.node_graph_model(gui, graph)
	if model == nil do return
	from_port := level_graph_port_id(model, from, from_name, .Output)
	to_port := level_graph_port_id(model, to, to_name, .Input)
	if from_port.index != 0 && to_port.index != 0 {
		_ = NG.node_graph_connect(gui, graph, from, from_port, to, to_port)
	}
}

@(private)
level_script_graph_populate_default :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_SCRIPT.graph
	if graph.index == 0 do return
	entry := NG.node_graph_add_typed_node(gui, graph, "On Begin Play", CGUI.Vec2{40, 120})
	log := NG.node_graph_add_typed_node(gui, graph, "Log", CGUI.Vec2{340, 120})
	message := NG.node_graph_add_typed_node(gui, graph, "String Input", CGUI.Vec2{40, 260})
	if model := NG.node_graph_model(gui, graph); model != nil && message.index != 0 {
		NG.Graph_Set_Config_Value(model, message, "value", NG.Graph_Value("Hello from script"))
	}
	level_script_graph_connect(gui, entry, log, "Exec", "Exec")
	level_script_graph_connect(gui, message, log, "Value", "Value")
	LEVEL_SCRIPT.fitted = false
}

@(private)
level_script_graph_load_saved :: proc() {
	gui := LEVEL_SCRIPT.gui
	if level_graph_live_nodes(gui, LEVEL_SCRIPT.graph) == 0 do level_script_graph_populate_default(gui)
	if len(LEVEL_SCRIPT.path) == 0 || !os.exists(LEVEL_SCRIPT.path) do return
	if loaded, read_ok := level_graph_load_path(gui, LEVEL_SCRIPT.graph, LEVEL_SCRIPT.path); read_ok {
		if loaded {
			level_script_graph_set_status("Loaded the saved script graph.")
		} else {
			level_script_graph_set_status("The saved script graph could not be loaded.")
		}
	}
}

@(private)
level_script_graph_save :: proc() -> bool {
	return level_graph_write(
		LEVEL_SCRIPT.gui, LEVEL_SCRIPT.graph, LEVEL_SCRIPT.path,
		"script graph", level_script_graph_set_status,
	)
}

@(private)
level_script_graph_new_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if LEVEL_SCRIPT.graph.index == 0 do return
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_SCRIPT_GRAPH_KIND)
	if !NG.node_graph_load(LEVEL_SCRIPT.gui, LEVEL_SCRIPT.graph, header) do return
	NG.node_graph_set_kind(LEVEL_SCRIPT.gui, LEVEL_SCRIPT.graph, LEVEL_SCRIPT_GRAPH_KIND)
	level_script_graph_populate_default(LEVEL_SCRIPT.gui)
	level_script_graph_set_status("New script graph.")
}

@(private)
level_script_graph_open_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_dialog_request(
		LEVEL_DIALOG_SCRIPT_GRAPH, LEVEL_SCRIPT_FILTERS[:],
		level_dialog_location("assets/graphs/script"), "script graph: ",
	)
}

@(private)
level_script_graph_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if level_script_graph_save() do level_log("script graph: saved\n")
}

@(private)
level_script_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	file := string(path[:path_len])
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("script graph: could not read %s\n", file), reveal = true)
		return
	}
	defer delete(data, EXT.allocator)
	if !NG.node_graph_load(LEVEL_SCRIPT.gui, LEVEL_SCRIPT.graph, string(data)) {
		level_log(fmt.tprintf("script graph: %s is not a script graph\n", file), reveal = true)
		return
	}
	level_graph_clear_baked_colours(LEVEL_SCRIPT.gui, LEVEL_SCRIPT.graph)
	level_string_own(&LEVEL_SCRIPT.path, file, EXT.allocator)
	LEVEL_SCRIPT.fitted = false
	level_script_graph_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	level_log(fmt.tprintf("script graph: loaded %s\n", file), reveal = true)
}

@(private)
level_script_graph_step :: proc() {
	if !LEVEL_SCRIPT.built do return
	_ = level_graph_panel_step(
		LEVEL_SCRIPT.gui, LEVEL_SCRIPT.panel, LEVEL_SCRIPT.inspector,
		LEVEL_SCRIPT.graph, &LEVEL_SCRIPT.fitted,
	)
}

@(private)
level_script_data_in :: proc(name, type: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Input,
		port_kind = .Data,
		type      = type,
		capacity  = 1,
		visible   = true,
	}
}

@(private)
level_script_data_out :: proc(name, type: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Output,
		port_kind = .Data,
		type      = type,
		capacity  = -1,
		visible   = true,
	}
}

@(private)
level_script_exec_in :: proc(name: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Input,
		port_kind = .Exec,
		type      = LEVEL_SCRIPT_TYPE_EXEC,
		capacity  = -1,
		visible   = true,
	}
}

@(private)
level_script_exec_out :: proc(name: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Output,
		port_kind = .Exec,
		type      = LEVEL_SCRIPT_TYPE_EXEC,
		capacity  = -1,
		visible   = true,
	}
}

@(private)
LEVEL_SCRIPT_TYPED_CONFIG := [?]NG.Graph_Config_Entry{
	{key = "name", value = NG.Graph_Value("value")},
	{key = "type", value = NG.Graph_Value(LEVEL_SCRIPT_TYPE_FLOAT), options = LEVEL_SCRIPT_TYPES[:]},
}

@(private)
level_script_typed_config :: proc() -> []NG.Graph_Config_Entry {
	return LEVEL_SCRIPT_TYPED_CONFIG[:]
}

@(private)
level_script_register :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	desc: NG.Graph_Node_Type_Desc,
) {
	if NG.Graph_Register_Type(model, desc) >= 0 do append(allowed, desc.name)
}

@(private)
level_script_register_unary_math :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	name, description: string,
) {
	level_script_register(model, allowed, lg_type(name, "Math", description,
		[]NG.Graph_Port_Desc{level_script_data_in("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))
}

@(private)
level_script_register_binary_math :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	name, description: string,
	policy: NG.Graph_Port_Policy = {},
) {
	node_type := lg_type(name, "Math", description,
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	)
	node_type.policy = policy
	level_script_register(model, allowed, node_type)
}

@(private)
level_script_register_ternary_math :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	name, description: string,
) {
	level_script_register(model, allowed, lg_type(name, "Math", description,
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("C", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))
}

@(private)
level_script_register_bool_binary :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	name, description: string,
) {
	level_script_register(model, allowed, lg_type(name, "Logic", description,
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_BOOL),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_BOOL),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_BOOL)},
	))
}

@(private)
level_script_register_float_compare :: proc(
	model: ^NG.Node_Graph,
	allowed: ^[dynamic]string,
	name, description: string,
) {
	level_script_register(model, allowed, lg_type(name, "Logic", description,
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_BOOL)},
	))
}

// level_script_graph_register_catalog installs the Script catalog and kind. It
// is GUI-free so the tests can exercise it on a stack graph.
@(private)
level_script_graph_register_catalog :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	allowed: [dynamic]string
	defer delete(allowed)

	// Entries.
	level_script_register(model, &allowed, lg_type("On Begin Play", "Entry",
		"Runs once when the script instance starts",
		nil,
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))
	tick := lg_type("On Tick", "Entry", "Runs every tick",
		nil,
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Exec"),
			level_script_data_out("Delta Seconds", LEVEL_SCRIPT_TYPE_FLOAT),
		},
	)
	level_script_register(model, &allowed, tick)
	level_script_register(model, &allowed, lg_type("On Event", "Entry",
		"Runs when the named event fires",
		nil,
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Exec"),
			level_script_data_out("Event", LEVEL_SCRIPT_TYPE_STRING),
		},
		[]NG.Graph_Config_Entry{
			{key = "event", value = NG.Graph_Value("")},
		},
	))
	level_script_register(model, &allowed, lg_type("On Interact", "Entry",
		"Runs when the script entity is interacted with",
		nil,
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))
	level_script_register(model, &allowed, lg_type("Run Once", "Entry",
		"Runs only the first time the entry executes",
		nil,
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))

	// Flow.
	level_script_register(model, &allowed, lg_type("Branch", "Flow",
		"Chooses one of two execution paths",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Condition", LEVEL_SCRIPT_TYPE_BOOL),
		},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("True"),
			level_script_exec_out("False"),
		},
	))
	sequence := lg_type("Sequence", "Flow", "Runs every execution path in order",
		[]NG.Graph_Port_Desc{level_script_exec_in("Exec")},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Exec 1"),
			level_script_exec_out("Exec 2"),
		},
	)
	sequence.policy = NG.Graph_Port_Policy {
		add_outputs = true,
		max_outputs = 8,
		output_prefix = "Exec",
	}
	level_script_register(model, &allowed, sequence)
	level_script_register(model, &allowed, lg_type("Do Once", "Flow",
		"Runs its output only on the first execution",
		[]NG.Graph_Port_Desc{level_script_exec_in("Exec")},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))
	level_script_register(model, &allowed, lg_type("Gate", "Flow",
		"Runs its output while the gate is open",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Open", LEVEL_SCRIPT_TYPE_BOOL),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))
	level_script_register(model, &allowed, lg_type("Flip Flop", "Flow",
		"Alternates between two execution paths",
		[]NG.Graph_Port_Desc{level_script_exec_in("Exec")},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("A"),
			level_script_exec_out("B"),
		},
	))
	level_script_register(model, &allowed, lg_type("Multi Gate", "Flow",
		"Runs every gate that has been opened",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Open 1", LEVEL_SCRIPT_TYPE_BOOL),
			level_script_data_in("Open 2", LEVEL_SCRIPT_TYPE_BOOL),
		},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Out 1"),
			level_script_exec_out("Out 2"),
		},
	))
	level_script_register(model, &allowed, lg_type("For Loop", "Loop",
		"Runs its body for every value of the range",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Start", LEVEL_SCRIPT_TYPE_INT),
			level_script_data_in("End", LEVEL_SCRIPT_TYPE_INT),
		},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Body"),
			level_script_exec_out("Completed"),
			level_script_data_out("Index", LEVEL_SCRIPT_TYPE_INT),
		},
	))
	level_script_register(model, &allowed, lg_type("While Loop", "Loop",
		"Runs its body while the condition holds",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Condition", LEVEL_SCRIPT_TYPE_BOOL),
		},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Body"),
			level_script_exec_out("Completed"),
		},
	))
	level_script_register(model, &allowed, lg_type("Return", "Flow",
		"Stops the current execution",
		[]NG.Graph_Port_Desc{level_script_exec_in("Exec")},
		nil,
	))
	level_script_register(model, &allowed, lg_type("Pass Through", "Flow",
		"Forwards a value unchanged",
		[]NG.Graph_Port_Desc{level_script_data_in("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		[]NG.Graph_Config_Entry{
			{key = "type", value = NG.Graph_Value(LEVEL_SCRIPT_TYPE_FLOAT), options = LEVEL_SCRIPT_TYPES[:]},
		},
	))

	// Variables.
	level_script_register(model, &allowed, lg_type("Set Variable", "Variable",
		"Stores a value in a graph variable",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Value", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
		level_script_typed_config(),
	))
	level_script_register(model, &allowed, lg_type("Get Variable", "Variable",
		"Reads a value from a graph variable",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		level_script_typed_config(),
	))
	level_script_register(model, &allowed, lg_type("Variable Input", "Input",
		"A named value whose type can be chosen",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		[]NG.Graph_Config_Entry{
			{key = "name", value = NG.Graph_Value("value")},
			{key = "type", value = NG.Graph_Value(LEVEL_SCRIPT_TYPE_FLOAT), options = LEVEL_SCRIPT_TYPES[:]},
			{key = "value", value = NG.Graph_Value(f32(0))},
		},
	))

	// Constant inputs.
	level_script_register(model, &allowed, lg_type("Float Input", "Input",
		"A constant float value",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_FLOAT)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(f32(0))}},
	))
	level_script_register(model, &allowed, lg_type("Integer Input", "Input",
		"A constant integer value",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_INT)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(i32(0))}},
	))
	level_script_register(model, &allowed, lg_type("Boolean Input", "Input",
		"A constant boolean value",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_BOOL)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(false)}},
	))
	level_script_register(model, &allowed, lg_type("Vector2 Input", "Input",
		"A constant two-dimensional vector",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_VEC2)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(CGUI.Vec2{})}},
	))
	level_script_register(model, &allowed, lg_type("Vector3 Input", "Input",
		"A constant three-dimensional vector",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_VEC3)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(CGUI.Vec3{})}},
	))
	level_script_register(model, &allowed, lg_type("String Input", "Input",
		"A constant text value",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_STRING)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value("")}},
	))
	level_script_register(model, &allowed, lg_type("Text", "Input",
		"A constant text value",
		nil,
		[]NG.Graph_Port_Desc{level_script_data_out("Value", LEVEL_SCRIPT_TYPE_STRING)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value("")}},
	))

	// Math.
	for def in LEVEL_SCRIPT_MATH_UNARY {
		level_script_register_unary_math(model, &allowed, def.name, def.description)
	}
	level_script_register_binary_math(
		model, &allowed, "Add", "Adds two values",
		NG.Graph_Port_Policy{add_inputs = true, max_inputs = 8, input_prefix = "Input"},
	)
	for def in LEVEL_SCRIPT_MATH_BINARY {
		level_script_register_binary_math(model, &allowed, def.name, def.description)
	}
	for def in LEVEL_SCRIPT_MATH_TERNARY {
		level_script_register_ternary_math(model, &allowed, def.name, def.description)
	}

	// Logic.
	for def in LEVEL_SCRIPT_LOGIC_BOOL {
		level_script_register_bool_binary(model, &allowed, def.name, def.description)
	}
	level_script_register(model, &allowed, lg_type("Not", "Logic",
		"Inverts a boolean",
		[]NG.Graph_Port_Desc{level_script_data_in("Value", LEVEL_SCRIPT_TYPE_BOOL)},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_BOOL)},
	))
	for def in LEVEL_SCRIPT_LOGIC_COMPARE {
		level_script_register_float_compare(model, &allowed, def.name, def.description)
	}
	level_script_register(model, &allowed, lg_type("Select", "Logic",
		"Chooses one of two values",
		[]NG.Graph_Port_Desc{
			level_script_data_in("Condition", LEVEL_SCRIPT_TYPE_BOOL),
			level_script_data_in("True", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("False", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))

	// Vectors.
	level_script_register(model, &allowed, lg_type("Make Vector2", "Vector",
		"Builds a two-dimensional vector",
		[]NG.Graph_Port_Desc{
			level_script_data_in("X", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("Y", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Vector", LEVEL_SCRIPT_TYPE_VEC2)},
	))
	level_script_register(model, &allowed, lg_type("Break Vector2", "Vector",
		"Splits a two-dimensional vector",
		[]NG.Graph_Port_Desc{level_script_data_in("Vector", LEVEL_SCRIPT_TYPE_VEC2)},
		[]NG.Graph_Port_Desc{
			level_script_data_out("X", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_out("Y", LEVEL_SCRIPT_TYPE_FLOAT),
		},
	))
	level_script_register(model, &allowed, lg_type("Make Vector3", "Vector",
		"Builds a three-dimensional vector",
		[]NG.Graph_Port_Desc{
			level_script_data_in("X", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("Y", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_in("Z", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Vector", LEVEL_SCRIPT_TYPE_VEC3)},
	))
	level_script_register(model, &allowed, lg_type("Break Vector3", "Vector",
		"Splits a three-dimensional vector",
		[]NG.Graph_Port_Desc{level_script_data_in("Vector", LEVEL_SCRIPT_TYPE_VEC3)},
		[]NG.Graph_Port_Desc{
			level_script_data_out("X", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_out("Y", LEVEL_SCRIPT_TYPE_FLOAT),
			level_script_data_out("Z", LEVEL_SCRIPT_TYPE_FLOAT),
		},
	))
	for def in LEVEL_SCRIPT_VECTOR_BINARY {
		level_script_register(model, &allowed, lg_type(def.name, "Vector", def.description,
			[]NG.Graph_Port_Desc{
				level_script_data_in("A", LEVEL_SCRIPT_TYPE_VEC3),
				level_script_data_in("B", LEVEL_SCRIPT_TYPE_VEC3),
			},
			[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_VEC3)},
		))
	}
	level_script_register(model, &allowed, lg_type("Vector Scale", "Vector",
		"Scales a vector",
		[]NG.Graph_Port_Desc{
			level_script_data_in("Vector", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("Scale", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_VEC3)},
	))
	level_script_register(model, &allowed, lg_type("Dot", "Vector",
		"The dot product of two vectors",
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))
	level_script_register(model, &allowed, lg_type("Cross", "Vector",
		"The cross product of two vectors",
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_VEC3)},
	))
	level_script_register(model, &allowed, lg_type("Distance", "Vector",
		"The distance between two vectors",
		[]NG.Graph_Port_Desc{
			level_script_data_in("A", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("B", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))
	level_script_register(model, &allowed, lg_type("Length", "Vector",
		"The length of a vector",
		[]NG.Graph_Port_Desc{level_script_data_in("Vector", LEVEL_SCRIPT_TYPE_VEC3)},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_FLOAT)},
	))
	level_script_register(model, &allowed, lg_type("Normalize", "Vector",
		"The unit vector",
		[]NG.Graph_Port_Desc{level_script_data_in("Vector", LEVEL_SCRIPT_TYPE_VEC3)},
		[]NG.Graph_Port_Desc{level_script_data_out("Result", LEVEL_SCRIPT_TYPE_VEC3)},
	))

	// Output.
	level_script_register(model, &allowed, lg_type("Output", "Output",
		"The result of the graph",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Value", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		nil,
		[]NG.Graph_Config_Entry{
			{key = "type", value = NG.Graph_Value(LEVEL_SCRIPT_TYPE_FLOAT), options = LEVEL_SCRIPT_TYPES[:]},
			{key = "result", value = NG.Graph_Value(f32(0)), read_only = true},
		},
	))

	// v1 host effects.
	level_script_register(model, &allowed, lg_type("Log", "Host",
		"Writes a value to the log through the host API",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Value", LEVEL_SCRIPT_TYPE_STRING),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
		[]NG.Graph_Config_Entry{
			{key = "type", value = NG.Graph_Value(LEVEL_SCRIPT_TYPE_STRING), options = LEVEL_SCRIPT_TYPES[:]},
		},
	))
	level_script_register(model, &allowed, lg_type("Get Transform", "Host",
		"Reads the target entity transform",
		[]NG.Graph_Port_Desc{level_script_exec_in("Exec")},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Exec"),
			level_script_data_out("Position", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_out("Rotation", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_out("Scale", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Config_Entry{
			{key = "Target", value = NG.Graph_Value("self")},
		},
	))
	level_script_register(model, &allowed, lg_type("Set Transform", "Host",
		"Writes the target entity transform",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Position", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("Rotation", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("Scale", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
		[]NG.Graph_Config_Entry{
			{key = "Target", value = NG.Graph_Value("self")},
		},
	))
	level_script_register(model, &allowed, lg_type("Spawn Entity", "Host",
		"Spawns an entity from an asset through the host API",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Position", LEVEL_SCRIPT_TYPE_VEC3),
			level_script_data_in("Rotation", LEVEL_SCRIPT_TYPE_VEC3),
		},
		[]NG.Graph_Port_Desc{
			level_script_exec_out("Exec"),
			level_script_data_out("Entity", LEVEL_SCRIPT_TYPE_INT),
		},
		[]NG.Graph_Config_Entry{
			{key = "Asset", value = NG.Graph_Value("")},
		},
	))
	level_script_register(model, &allowed, lg_type("Destroy Entity", "Host",
		"Destroys an entity through the host API",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Entity", LEVEL_SCRIPT_TYPE_INT),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
	))
	level_script_register(model, &allowed, lg_type("Set Material Parameter", "Host",
		"Sets a material parameter through the host API",
		[]NG.Graph_Port_Desc{
			level_script_exec_in("Exec"),
			level_script_data_in("Value", LEVEL_SCRIPT_TYPE_FLOAT),
		},
		[]NG.Graph_Port_Desc{level_script_exec_out("Exec")},
		[]NG.Graph_Config_Entry{
			{key = "Target", value = NG.Graph_Value("self")},
			{key = "Parameter", value = NG.Graph_Value("Parameter")},
		},
	))

	NG.Graph_Register_Kind(model, NG.Graph_Kind_Desc {
		name          = LEVEL_SCRIPT_GRAPH_KIND,
		description   = "Gameplay script execution graph",
		execution     = true,
		allowed_nodes = allowed[:],
	})
}

// level_script_type_compatible mirrors the blueprint connection rule: a wire
// carries one value type to a pin of the same type, case-insensitively. An
// empty type is a wildcard.
@(private)
level_script_type_compatible :: proc(user_data: rawptr, from_type, to_type: string) -> bool {
	_ = user_data
	if from_type == "" || to_type == "" do return true
	if len(from_type) != len(to_type) do return false
	for i in 0 ..< len(from_type) {
		left := from_type[i]
		right := to_type[i]
		if left >= 'A' && left <= 'Z' do left += 'a' - 'A'
		if right >= 'A' && right <= 'Z' do right += 'a' - 'A'
		if left != right do return false
	}
	return true
}
