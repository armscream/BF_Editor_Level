// Graph-panel UI for authoring PCG graph parameter declarations and exposing
// node config constants as `$Name` bindings. The metadata format and pure
// mutation helpers live in PCG_Parameters.odin; this file only wires widgets,
// undo and status text.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import CG "../../Modules/BF_UI/CalcUI/src/GUI"
import formats "../../Shared/Asset_Formats"

@(private)
level_pcg_graph_params_field_label :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	name, text: string,
) -> CGUI.Widget_ID {
	return CGUI.Make_Label(gui, parent, CGUI.Label_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = name,
			size_flags_h = {.Shrink_Center},
			size_flags_v = {.Fill},
			style        = CGUI.Style{text = CGUI.Text_Style {
				colour = CGUI.RGBA(0.55, 0.62, 0.72, 1),
				size   = 11,
				valign = .Center,
			}},
			use_theme = true,
		},
		text = text,
	})
}

@(private)
level_pcg_graph_params_button :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	name, text: string,
	min_width: f32,
	action: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID),
) -> CGUI.Widget_ID {
	return CGUI.Make_Button(gui, parent, CGUI.Button_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = name,
			min_size     = {min_width, 22},
			size_flags_h = {.Shrink_Center},
			size_flags_v = {.Fill},
			use_theme    = true,
		},
		text       = text,
		on_pressed = action,
	})
}

@(private)
level_pcg_graph_params_box :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	name, text: string,
	min_width: f32,
	max_length: int,
) -> CGUI.Widget_ID {
	return CG.Make_Text_Box(gui, parent, CG.Text_Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = name,
			min_size     = {min_width, 22},
			size_flags_h = {.Fill, .Expand},
			size_flags_v = {.Fill},
			use_theme    = true,
		},
		text        = text,
		rules       = CG.Text_Rules{max_length = max_length},
		shown_chars = -1,
	})
}

@(private)
level_pcg_graph_params_popup_add :: proc(
	items: ^[dynamic]CoreUI.UI_Menu_Item,
	texts: ^[dynamic]string,
	text: string,
	checked := false,
) {
	owned := strings.clone(text, context.allocator)
	append(texts, owned)
	flags: u32 = checked ? CoreUI.UI_MENU_ITEM_CHECKED : 0
	append(items, CoreUI.UI_Menu_Item {
		text = raw_data(owned), text_len = u32(len(owned)), flags = flags,
	})
}

@(private)
level_pcg_graph_params_box_text :: proc(gui: ^CGUI.GUI, box: CGUI.Widget_ID) -> string {
	if gui == nil || box.index == 0 do return ""
	data := CG.text_box_data(gui, box)
	if data == nil do return ""
	return data.text
}

@(private)
level_pcg_graph_params_set_box :: proc(gui: ^CGUI.GUI, box: CGUI.Widget_ID, text: string) {
	if gui == nil || box.index == 0 do return
	CG.Widget_Set_Text(gui, box, text)
}

@(private)
level_pcg_graph_params_scalar_text :: proc(value: NG.Graph_Value) -> string {
	#partial switch v in value {
	case bool:
		return v ? "true" : "false"
	case i32:
		return fmt.tprintf("%d", v)
	case f32:
		return fmt.tprintf("%v", v)
	}
	return ""
}

@(private)
level_pcg_graph_parameters_edit_visible :: proc(visible: bool) {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	if LEVEL_PCG_GRAPH.params_edit_row.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.params_edit_row, visible)
	}
	if LEVEL_PCG_GRAPH.params_edit_row2.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.params_edit_row2, visible)
	}
}

@(private)
level_pcg_graph_parameters_clear_state :: proc() {
	level_string_own(&LEVEL_PCG_GRAPH.params_original_name, "", EXT.allocator)
	level_string_own(&LEVEL_PCG_GRAPH.params_expose_key, "", EXT.allocator)
	LEVEL_PCG_GRAPH.params_expose_node = NG.INVALID_GRAPH_NODE_ID
	LEVEL_PCG_GRAPH.params_editing = false
}

@(private)
level_pcg_graph_parameters_free :: proc() {
	level_pcg_graph_parameters_clear_state()
}

level_pcg_graph_parameters_reset_editor :: proc() {
	level_pcg_graph_parameters_clear_state()
	level_pcg_graph_parameters_edit_visible(false)
	if LEVEL_PCG_GRAPH.gui != nil && LEVEL_PCG_GRAPH.params_delete.index != 0 {
		CG.Widget_Set_Enabled(LEVEL_PCG_GRAPH.gui, LEVEL_PCG_GRAPH.params_delete, false)
	}
}

level_pcg_graph_parameters_build :: proc(gui: ^CGUI.GUI, root: CGUI.Widget_ID) {
	row := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.params",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 22},
			separation   = 6,
		},
	})
	open_button := level_pcg_graph_params_button(
		gui, row, "level.pcg.params.open", "Parameters...", 110,
		level_pcg_graph_parameters_picker_pressed,
	)
	level_graph_tooltip(open_button, "Create, edit or delete graph parameters.")
	expose_button := level_pcg_graph_params_button(
		gui, row, "level.pcg.params.expose", "Expose Config...", 120,
		level_pcg_graph_parameters_expose_pressed,
	)
	level_graph_tooltip(expose_button, "Expose the selected node's config as a graph parameter.")
	LEVEL_PCG_GRAPH.params_status = level_graph_status_label(
		gui, row, "level.pcg.params.status", "Parameters: none", 11,
	)

	LEVEL_PCG_GRAPH.params_edit_row = CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.params.edit1",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 24},
			separation   = 6,
		},
	})
	_ = level_pcg_graph_params_field_label(gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.name.label", "Name")
	LEVEL_PCG_GRAPH.params_name_box = level_pcg_graph_params_box(
		gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.name", "", 120, 64,
	)
	_ = level_pcg_graph_params_field_label(gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.default.label", "Default")
	LEVEL_PCG_GRAPH.params_default_box = level_pcg_graph_params_box(
		gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.default", "0", 60, 32,
	)
	_ = level_pcg_graph_params_field_label(gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.min.label", "Min")
	LEVEL_PCG_GRAPH.params_min_box = level_pcg_graph_params_box(
		gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.min", "", 60, 32,
	)
	_ = level_pcg_graph_params_field_label(gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.max.label", "Max")
	LEVEL_PCG_GRAPH.params_max_box = level_pcg_graph_params_box(
		gui, LEVEL_PCG_GRAPH.params_edit_row, "level.pcg.params.max", "", 60, 32,
	)

	LEVEL_PCG_GRAPH.params_edit_row2 = CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.params.edit2",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 24},
			separation   = 6,
		},
	})
	_ = level_pcg_graph_params_field_label(gui, LEVEL_PCG_GRAPH.params_edit_row2, "level.pcg.params.desc.label", "Description")
	LEVEL_PCG_GRAPH.params_desc_box = level_pcg_graph_params_box(
		gui, LEVEL_PCG_GRAPH.params_edit_row2, "level.pcg.params.desc", "", 160, 160,
	)
	LEVEL_PCG_GRAPH.params_save = level_pcg_graph_params_button(
		gui, LEVEL_PCG_GRAPH.params_edit_row2, "level.pcg.params.save", "Save", 70,
		level_pcg_graph_parameters_save_pressed,
	)
	LEVEL_PCG_GRAPH.params_delete = level_pcg_graph_params_button(
		gui, LEVEL_PCG_GRAPH.params_edit_row2, "level.pcg.params.delete", "Delete", 70,
		level_pcg_graph_parameters_delete_pressed,
	)
	LEVEL_PCG_GRAPH.params_cancel = level_pcg_graph_params_button(
		gui, LEVEL_PCG_GRAPH.params_edit_row2, "level.pcg.params.cancel", "Cancel", 70,
		level_pcg_graph_parameters_cancel_pressed,
	)
	level_pcg_graph_parameters_edit_visible(false)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.params_delete, false)

	if w := level_widgets(); w != nil && w.make_popup_menu != nil {
		picker_name := "level.pcg.params.picker"
		LEVEL_PCG_GRAPH.params_picker = w.make_popup_menu(
			w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.panel,
			raw_data(picker_name), u32(len(picker_name)), &LEVEL_NOTE_STYLE, true,
			level_pcg_graph_parameters_selected, nil,
		)
		config_name := "level.pcg.params.config.picker"
		LEVEL_PCG_GRAPH.params_config_picker = w.make_popup_menu(
			w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.panel,
			raw_data(config_name), u32(len(config_name)), &LEVEL_NOTE_STYLE, false,
			level_pcg_graph_parameters_config_selected, nil,
		)
	}
}

level_pcg_graph_parameters_step :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.params_status.index == 0 do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	defs := level_pcg_graph_parameters_read(model, EXT.allocator)
	defer level_pcg_parameter_defs_free(&defs, EXT.allocator)
	summary := level_pcg_graph_parameters_summary(defs[:], context.temp_allocator)
	text := summary
	if LEVEL_PCG_GRAPH.params_editing {
		name := len(LEVEL_PCG_GRAPH.params_original_name) > 0 ? LEVEL_PCG_GRAPH.params_original_name : "(new)"
		text = fmt.tprintf("Editing %s | %s", name, summary)
	}
	CG.Widget_Set_Text(gui, LEVEL_PCG_GRAPH.params_status, text)
}

@(private)
level_pcg_graph_parameters_show_editor :: proc(
	name, default_text, min_text, max_text, desc_text: string,
	can_delete: bool,
) {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	level_pcg_graph_parameters_edit_visible(true)
	level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.params_name_box, name)
	level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.params_default_box, default_text)
	level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.params_min_box, min_text)
	level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.params_max_box, max_text)
	level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.params_desc_box, desc_text)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.params_delete, can_delete)
}

@(private)
level_pcg_graph_parameters_begin_new :: proc() {
	level_pcg_graph_parameters_clear_state()
	LEVEL_PCG_GRAPH.params_editing = true
	level_pcg_graph_parameters_show_editor("", "0", "", "", "", false)
	level_pcg_graph_set_status("New graph parameter: enter a name, default and optional Min/Max/Description, then Save.")
}

@(private)
level_pcg_graph_parameters_begin_existing :: proc(def: formats.PCG_Graph_Parameter) {
	level_pcg_graph_parameters_clear_state()
	LEVEL_PCG_GRAPH.params_editing = true
	LEVEL_PCG_GRAPH.params_original_name = strings.clone(def.name, EXT.allocator)
	min_text := def.have_min ? fmt.tprintf("%v", def.min_value) : ""
	max_text := def.have_max ? fmt.tprintf("%v", def.max_value) : ""
	level_pcg_graph_parameters_show_editor(
		def.name, fmt.tprintf("%v", def.default_value), min_text, max_text, def.description, true,
	)
	level_pcg_graph_set_status(fmt.tprintf("Editing graph parameter '%s'.", def.name))
}

@(private)
level_pcg_graph_parameters_begin_expose :: proc(node_id: NG.Graph_Node_ID, key: string) {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	value, err := level_pcg_graph_config_scalar(model, node_id, key)
	if err != .Ok {
		level_pcg_graph_set_status(fmt.tprintf("Expose config: %s", level_pcg_graph_parameter_edit_error_text(err)))
		return
	}
	node := NG.Node_Graph_Node_Of(model, node_id)
	if node == nil do return
	suggested := level_pcg_graph_parameter_unique_name(model, key, EXT.allocator)
	defer delete(suggested, EXT.allocator)
	level_pcg_graph_parameters_clear_state()
	LEVEL_PCG_GRAPH.params_editing = true
	LEVEL_PCG_GRAPH.params_expose_node = node_id
	LEVEL_PCG_GRAPH.params_expose_key = strings.clone(key, EXT.allocator)
	level_pcg_graph_parameters_show_editor(suggested, fmt.tprintf("%v", value), "", "", "", false)
	level_pcg_graph_set_status(fmt.tprintf(
		"Expose %s.%s as parameter '%s': edit the fields and Save to bind the config.",
		node.title, key, suggested,
	))
}

@(private)
level_pcg_graph_parameters_picker_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_pcg_graph_parameters_picker_open()
}

@(private)
level_pcg_graph_parameters_picker_open :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.params_picker == 0 do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	defs := level_pcg_graph_parameters_read(model, context.allocator)
	defer level_pcg_parameter_defs_free(&defs, context.allocator)
	items := make([dynamic]CoreUI.UI_Menu_Item, 0, len(defs) + 4, context.allocator)
	defer delete(items)
	texts := make([dynamic]string, 0, len(defs) + 4, context.allocator)
	defer {
		for text in texts do delete(text, context.allocator)
		delete(texts)
	}
	level_pcg_graph_params_popup_add(&items, &texts, "New Parameter...")
	level_pcg_graph_params_popup_add(&items, &texts, "Expose Selected Node Config...")
	append(&items, CoreUI.UI_Menu_Item{flags = CoreUI.UI_MENU_ITEM_SEPARATOR})
	for def in defs {
		checked := LEVEL_PCG_GRAPH.params_editing &&
			strings.equal_fold(LEVEL_PCG_GRAPH.params_original_name, def.name)
		level_pcg_graph_params_popup_add(
			&items, &texts, fmt.tprintf("%s = %v", def.name, def.default_value), checked,
		)
	}
	w := level_widgets()
	if w == nil || w.popup_menu_set_items == nil || w.popup_menu_open == nil do return
	w.popup_menu_set_items(
		w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.params_picker, raw_data(items[:]), u32(len(items)),
	)
	w.popup_menu_open(w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.params_picker)
}

@(private)
level_pcg_graph_parameters_selected :: proc "c" (user: rawptr, widget: u64, index: i32) {
	context = runtime.default_context()
	_ = user
	_ = widget
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	switch index {
	case 0:
		level_pcg_graph_parameters_begin_new()
		return
	case 1:
		level_pcg_graph_parameters_config_picker_open()
		return
	case 2:
		return
	}
	if index < 3 do return
	defs := level_pcg_graph_parameters_read(model, context.allocator)
	defer level_pcg_parameter_defs_free(&defs, context.allocator)
	param_index := int(index) - 3
	if param_index < 0 || param_index >= len(defs) do return
	level_pcg_graph_parameters_begin_existing(defs[param_index])
}

@(private)
level_pcg_graph_parameters_expose_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_pcg_graph_parameters_config_picker_open()
}

@(private)
level_pcg_graph_parameters_config_picker_open :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.params_config_picker == 0 do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	node := NG.Graph_Selected_Node(model)
	if node == nil {
		level_pcg_graph_set_status("Select a node with a numeric config constant to expose.")
		return
	}
	items := make([dynamic]CoreUI.UI_Menu_Item, 0, 8, context.allocator)
	defer delete(items)
	texts := make([dynamic]string, 0, 8, context.allocator)
	defer {
		for text in texts do delete(text, context.allocator)
		delete(texts)
	}
	count := 0
	for &entry in node.config {
		if entry.read_only do continue
		if _, err := level_pcg_graph_config_scalar(model, node.id, entry.key); err != .Ok do continue
		value_text := level_pcg_graph_params_scalar_text(entry.value)
		level_pcg_graph_params_popup_add(
			&items, &texts, fmt.tprintf("%s = %s", entry.key, value_text),
		)
		count += 1
	}
	if count == 0 {
		level_pcg_graph_set_status("The selected node has no bool, int or float config constants to expose.")
		return
	}
	LEVEL_PCG_GRAPH.params_expose_node = node.id
	w := level_widgets()
	if w == nil || w.popup_menu_set_items == nil || w.popup_menu_open == nil do return
	w.popup_menu_set_items(
		w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.params_config_picker,
		raw_data(items[:]), u32(len(items)),
	)
	w.popup_menu_open(w.instance, EXT.ui_ctx, LEVEL_PCG_GRAPH.params_config_picker)
}

@(private)
level_pcg_graph_parameters_config_selected :: proc "c" (user: rawptr, widget: u64, index: i32) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if index < 0 do return
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	node := NG.Node_Graph_Node_Of(model, LEVEL_PCG_GRAPH.params_expose_node)
	if node == nil || !node.alive do return
	nth := i32(0)
	for &entry in node.config {
		if entry.read_only do continue
		if _, err := level_pcg_graph_config_scalar(model, node.id, entry.key); err != .Ok do continue
		if nth == index {
			level_pcg_graph_parameters_begin_expose(node.id, entry.key)
			return
		}
		nth += 1
	}
}

@(private)
level_pcg_graph_parameters_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	name := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.params_name_box))
	default_text := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.params_default_box))
	min_text := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.params_min_box))
	max_text := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.params_max_box))
	desc_text := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.params_desc_box))
	if len(name) == 0 {
		level_pcg_graph_set_status("Parameter: a name is required.")
		return
	}
	default_value, default_ok := strconv.parse_f32(default_text)
	if !default_ok {
		level_pcg_graph_set_status("Parameter: Default must be a number.")
		return
	}
	def := formats.PCG_Graph_Parameter {
		name          = name,
		description   = desc_text,
		default_value = default_value,
	}
	if len(min_text) > 0 {
		parsed, ok := strconv.parse_f32(min_text)
		if !ok {
			level_pcg_graph_set_status("Parameter: Min must be a number or empty.")
			return
		}
		def.min_value = parsed
		def.have_min = true
	}
	if len(max_text) > 0 {
		parsed, ok := strconv.parse_f32(max_text)
		if !ok {
			level_pcg_graph_set_status("Parameter: Max must be a number or empty.")
			return
		}
		def.max_value = parsed
		def.have_max = true
	}
	exposing := LEVEL_PCG_GRAPH.params_expose_node.index != 0 &&
		len(LEVEL_PCG_GRAPH.params_expose_key) > 0
	NG.node_graph_undo_begin(gui, LEVEL_PCG_GRAPH.graph)
	err: LEVEL_PCG_PARAMETER_EDIT_ERROR
	if exposing {
		err = level_pcg_graph_parameter_expose(
			model, LEVEL_PCG_GRAPH.params_expose_node, LEVEL_PCG_GRAPH.params_expose_key, def,
		)
	} else {
		err = level_pcg_graph_parameter_replace(model, LEVEL_PCG_GRAPH.params_original_name, def)
	}
	if err != .Ok {
		NG.node_graph_undo_cancel(gui, LEVEL_PCG_GRAPH.graph)
		level_pcg_graph_set_status(fmt.tprintf(
			"Parameter: %s", level_pcg_graph_parameter_edit_error_text(err, name),
		))
		return
	}
	label := exposing ? "expose graph parameter" : "edit graph parameter"
	NG.node_graph_undo_commit(gui, LEVEL_PCG_GRAPH.graph, label)
	CG.Widget_Invalidate(gui, LEVEL_PCG_GRAPH.graph, CG.Dirty_Flags{.Visual})
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	level_string_own(&LEVEL_PCG_GRAPH.params_original_name, name, EXT.allocator)
	level_string_own(&LEVEL_PCG_GRAPH.params_expose_key, "", EXT.allocator)
	LEVEL_PCG_GRAPH.params_expose_node = NG.INVALID_GRAPH_NODE_ID
	LEVEL_PCG_GRAPH.params_editing = true
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.params_delete, true)
	level_pcg_graph_set_status(fmt.tprintf("Saved graph parameter '%s'.", name))
}

@(private)
level_pcg_graph_parameters_delete_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	if len(LEVEL_PCG_GRAPH.params_original_name) == 0 {
		level_pcg_graph_set_status("Parameter: save a new parameter before deleting it.")
		return
	}
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	name := LEVEL_PCG_GRAPH.params_original_name
	NG.node_graph_undo_begin(gui, LEVEL_PCG_GRAPH.graph)
	if !level_pcg_graph_parameter_remove(model, name) {
		NG.node_graph_undo_cancel(gui, LEVEL_PCG_GRAPH.graph)
		level_pcg_graph_set_status(fmt.tprintf("Parameter '%s' was not found.", name))
		return
	}
	NG.node_graph_undo_commit(gui, LEVEL_PCG_GRAPH.graph, "delete graph parameter")
	CG.Widget_Invalidate(gui, LEVEL_PCG_GRAPH.graph, CG.Dirty_Flags{.Visual})
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	status := fmt.tprintf(
		"Removed graph parameter '%s'; any $ references now need attention.", name,
	)
	level_pcg_graph_parameters_reset_editor()
	level_pcg_graph_set_status(status)
}

@(private)
level_pcg_graph_parameters_cancel_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_pcg_graph_parameters_reset_editor()
	level_pcg_graph_set_status("Parameter editing cancelled.")
}
