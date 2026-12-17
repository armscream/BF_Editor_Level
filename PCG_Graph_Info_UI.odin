// PCG graph panel editing affordances: graph metadata editor rows, the
// persistent validation report browser and the selected-node documentation /
// live preview readout. The metadata and label formatting helpers live in
// PCG_Graph_Info.odin and PCG_Validation.odin.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strings"
import CGUI "../../Modules/BF_UI/facade"
import CG "../../Modules/BF_UI/CalcUI/src/GUI"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
level_pcg_graph_info_label :: proc(
	gui: ^CGUI.GUI,
	parent: CGUI.Widget_ID,
	name, text: string,
) -> CGUI.Widget_ID {
	return CGUI.Make_Label(gui, parent, CGUI.Label_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = name,
			size_flags_h = {.Fill, .Expand},
			size_flags_v = {.Fill},
			min_size     = {0, 20},
			use_theme    = true,
			style        = CGUI.Style{text = CGUI.Text_Style {
				colour  = CGUI.RGBA(0.72, 0.78, 0.86, 1),
				size    = 11,
				valign  = .Center,
				overrun = .Ellipsis,
			}},
		},
		text = text,
	})
}

@(private)
level_pcg_graph_info_ui_edit_visible :: proc(visible: bool) {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil do return
	if LEVEL_PCG_GRAPH.info_row1.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.info_row1, visible)
	}
	if LEVEL_PCG_GRAPH.info_row2.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.info_row2, visible)
	}
}

@(private)
level_pcg_graph_info_ui_close_editor :: proc() {
	LEVEL_PCG_GRAPH.info_editing = false
	level_pcg_graph_info_ui_edit_visible(false)
}

level_pcg_graph_info_ui_build :: proc(gui: ^CGUI.GUI, root: CGUI.Widget_ID) {
	LEVEL_PCG_GRAPH.docs_status = level_pcg_graph_info_label(
		gui, root, "level.pcg.docs", "Graph info: select a node for documentation.",
	)

	row := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.validation.row",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 24},
			separation   = 6,
			use_theme    = true,
		},
	})
	LEVEL_PCG_GRAPH.validation_row = row
	LEVEL_PCG_GRAPH.validation_label = level_pcg_graph_info_label(
		gui, row, "level.pcg.validation.label", "Validation: no report",
	)
	LEVEL_PCG_GRAPH.validation_prev = level_pcg_graph_params_button(
		gui, row, "level.pcg.validation.prev", "Prev", 50,
		level_pcg_graph_validation_prev_pressed,
	)
	LEVEL_PCG_GRAPH.validation_next = level_pcg_graph_params_button(
		gui, row, "level.pcg.validation.next", "Next", 50,
		level_pcg_graph_validation_next_pressed,
	)
	LEVEL_PCG_GRAPH.validation_select = level_pcg_graph_params_button(
		gui, row, "level.pcg.validation.select", "Select", 60,
		level_pcg_graph_validation_select_pressed,
	)
	LEVEL_PCG_GRAPH.validation_close = level_pcg_graph_params_button(
		gui, row, "level.pcg.validation.close", "Close", 60,
		level_pcg_graph_validation_close_pressed,
	)
	level_graph_tooltip(LEVEL_PCG_GRAPH.validation_prev, "Show the previous validation issue.")
	level_graph_tooltip(LEVEL_PCG_GRAPH.validation_next, "Show the next validation issue.")
	level_graph_tooltip(LEVEL_PCG_GRAPH.validation_select, "Select the node named by this validation issue.")
	level_graph_tooltip(LEVEL_PCG_GRAPH.validation_close, "Hide the validation report.")
	CG.Widget_Set_Visible(gui, row, false)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_prev, false)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_next, false)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_select, false)

	row1 := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.info.edit1",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 24},
			separation   = 6,
		},
	})
	LEVEL_PCG_GRAPH.info_row1 = row1
	_ = level_pcg_graph_params_field_label(gui, row1, "level.pcg.info.name.label", "Graph Info")
	_ = level_pcg_graph_params_field_label(gui, row1, "level.pcg.info.display.label", "Name")
	LEVEL_PCG_GRAPH.info_name_box = level_pcg_graph_params_box(
		gui, row1, "level.pcg.info.display", "", 140, LEVEL_PCG_GRAPH_INFO_NAME_MAX,
	)
	_ = level_pcg_graph_params_field_label(gui, row1, "level.pcg.info.version.label", "Version")
	LEVEL_PCG_GRAPH.info_version_box = level_pcg_graph_params_box(
		gui, row1, "level.pcg.info.version", "1", 50, 10,
	)
	LEVEL_PCG_GRAPH.info_save = level_pcg_graph_params_button(
		gui, row1, "level.pcg.info.save", "Save", 70,
		level_pcg_graph_info_save_pressed,
	)
	LEVEL_PCG_GRAPH.info_cancel = level_pcg_graph_params_button(
		gui, row1, "level.pcg.info.cancel", "Cancel", 70,
		level_pcg_graph_info_cancel_pressed,
	)

	row2 := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.pcg.info.edit2",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 24},
			separation   = 6,
		},
	})
	LEVEL_PCG_GRAPH.info_row2 = row2
	_ = level_pcg_graph_params_field_label(gui, row2, "level.pcg.info.desc.label", "Description")
	LEVEL_PCG_GRAPH.info_desc_box = level_pcg_graph_params_box(
		gui, row2, "level.pcg.info.desc", "", 260, LEVEL_PCG_GRAPH_INFO_DESC_MAX,
	)
	level_graph_tooltip(LEVEL_PCG_GRAPH.info_save, "Save the graph display name, description and version.")
	level_graph_tooltip(LEVEL_PCG_GRAPH.info_cancel, "Cancel graph info editing.")
	level_pcg_graph_info_ui_edit_visible(false)
}

level_pcg_graph_info_ui_free :: proc() {
	level_pcg_graph_validation_free(&LEVEL_PCG_GRAPH.validation, EXT.allocator)
	if len(LEVEL_PCG_GRAPH.docs_text) > 0 {
		delete(LEVEL_PCG_GRAPH.docs_text, EXT.allocator)
	}
	LEVEL_PCG_GRAPH.docs_text = ""
	LEVEL_PCG_GRAPH.info_editing = false
}

// level_pcg_graph_info_ui_graph_changed clears stale validation and edit state
// after opening a different graph.
level_pcg_graph_info_ui_graph_changed :: proc() {
	LEVEL_PCG_GRAPH.validation_index = 0
	LEVEL_PCG_GRAPH.validation_visible = false
	level_pcg_graph_validation_free(&LEVEL_PCG_GRAPH.validation, EXT.allocator)
	level_pcg_graph_info_ui_close_editor()
	level_string_own(&LEVEL_PCG_GRAPH.docs_text, "", EXT.allocator)
	if gui := LEVEL_PCG_GRAPH.gui; gui != nil {
		if LEVEL_PCG_GRAPH.validation_row.index != 0 {
			CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.validation_row, false)
		}
		if LEVEL_PCG_GRAPH.docs_status.index != 0 {
			CG.Widget_Set_Text(
				gui, LEVEL_PCG_GRAPH.docs_status,
				"Graph info: select a node for documentation.",
			)
		}
	}
}

level_pcg_graph_info_ui_step :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.docs_status.index == 0 do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	preview: ^LEVEL_PCG_PREVIEW
	if index := level_pcg_preview_find(LEVEL.selected_generator_id); index >= 0 {
		preview = &LEVEL_PCG_STATE_VALUE.previews[index]
	}
	text := level_pcg_graph_node_live_text(model, preview, context.temp_allocator)
	if text == LEVEL_PCG_GRAPH.docs_text do return
	level_string_own(&LEVEL_PCG_GRAPH.docs_text, text, EXT.allocator)
	CG.Widget_Set_Text(gui, LEVEL_PCG_GRAPH.docs_status, text)
}

@(private)
level_pcg_graph_info_edit_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	gui := LEVEL_PCG_GRAPH.gui
	_ = g
	_ = id
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	info := level_pcg_graph_metadata_read(model)
	LEVEL_PCG_GRAPH.info_editing = true
	if LEVEL_PCG_GRAPH.info_name_box.index != 0 {
		level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.info_name_box, info.display_name)
	}
	if LEVEL_PCG_GRAPH.info_version_box.index != 0 {
		version_text := info.have_version ? fmt.tprintf("%d", info.version) : "1"
		level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.info_version_box, version_text)
	}
	if LEVEL_PCG_GRAPH.info_desc_box.index != 0 {
		level_pcg_graph_params_set_box(gui, LEVEL_PCG_GRAPH.info_desc_box, info.description)
	}
	level_pcg_graph_info_ui_edit_visible(true)
	level_pcg_graph_set_status("Graph info: edit Name, Version and Description, then Save.")
}

@(private)
level_pcg_graph_info_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	gui := LEVEL_PCG_GRAPH.gui
	_ = g
	_ = id
	if gui == nil do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	name := strings.trim_space(level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.info_name_box))
	description := strings.trim_space(
		level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.info_desc_box),
	)
	version_text := strings.trim_space(
		level_pcg_graph_params_box_text(gui, LEVEL_PCG_GRAPH.info_version_box),
	)
	NG.node_graph_undo_begin(gui, LEVEL_PCG_GRAPH.graph)
	_, err := level_pcg_graph_metadata_write(model, name, description, version_text)
	if err != .Ok {
		NG.node_graph_undo_cancel(gui, LEVEL_PCG_GRAPH.graph)
		level_pcg_graph_set_status(fmt.tprintf(
			"Graph info: %s", level_pcg_graph_metadata_edit_error_text(err),
		))
		return
	}
	NG.node_graph_undo_commit(gui, LEVEL_PCG_GRAPH.graph, "graph info")
	CG.Widget_Invalidate(gui, LEVEL_PCG_GRAPH.graph, CG.Dirty_Flags{.Visual})
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	level_pcg_graph_info_ui_close_editor()
	level_pcg_graph_set_status(fmt.tprintf(
		"Saved graph info: %s",
		level_pcg_graph_metadata_summary(model, context.temp_allocator),
	))
}

@(private)
level_pcg_graph_info_cancel_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_pcg_graph_info_ui_close_editor()
	level_pcg_graph_set_status("Graph info editing cancelled.")
}

// level_pcg_graph_validation_ui_apply takes ownership of a validation report
// and shows it in the panel's report browser.
level_pcg_graph_validation_ui_apply :: proc(report: ^LEVEL_PCG_VALIDATION_REPORT) {
	if report == nil do return
	level_pcg_graph_validation_free(&LEVEL_PCG_GRAPH.validation, EXT.allocator)
	LEVEL_PCG_GRAPH.validation = report^
	report^ = {}
	LEVEL_PCG_GRAPH.validation_index = 0
	LEVEL_PCG_GRAPH.validation_visible = true
	if gui := LEVEL_PCG_GRAPH.gui; gui != nil &&
	   LEVEL_PCG_GRAPH.validation_row.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.validation_row, true)
	}
	level_pcg_graph_validation_ui_refresh()
}

@(private)
level_pcg_graph_validation_ui_refresh :: proc() {
	gui := LEVEL_PCG_GRAPH.gui
	if gui == nil || LEVEL_PCG_GRAPH.validation_label.index == 0 do return
	report := &LEVEL_PCG_GRAPH.validation
	count := len(report.issues)
	if count == 0 {
		CG.Widget_Set_Text(gui, LEVEL_PCG_GRAPH.validation_label, "Validation: ok - no issues")
		CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_prev, false)
		CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_next, false)
		CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_select, false)
		return
	}
	if LEVEL_PCG_GRAPH.validation_index < 0 do LEVEL_PCG_GRAPH.validation_index = 0
	if LEVEL_PCG_GRAPH.validation_index >= count {
		LEVEL_PCG_GRAPH.validation_index = count - 1
	}
	index := LEVEL_PCG_GRAPH.validation_index
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	CG.Widget_Set_Text(
		gui, LEVEL_PCG_GRAPH.validation_label,
		level_pcg_validation_issue_label(model, report, index, context.temp_allocator),
	)
	navigate := count > 1
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_prev, navigate)
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_next, navigate)
	has_node := false
	issue := report.issues[index]
	if model != nil && issue.node_index != 0 {
		for &node in model.nodes {
			if node.alive && node.id.index == issue.node_index {
				has_node = true
				break
			}
		}
	}
	CG.Widget_Set_Enabled(gui, LEVEL_PCG_GRAPH.validation_select, has_node)
}

@(private)
level_pcg_graph_validation_prev_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	count := len(LEVEL_PCG_GRAPH.validation.issues)
	if count == 0 do return
	LEVEL_PCG_GRAPH.validation_index = (LEVEL_PCG_GRAPH.validation_index - 1 + count) % count
	level_pcg_graph_validation_ui_refresh()
}

@(private)
level_pcg_graph_validation_next_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	count := len(LEVEL_PCG_GRAPH.validation.issues)
	if count == 0 do return
	LEVEL_PCG_GRAPH.validation_index = (LEVEL_PCG_GRAPH.validation_index + 1) % count
	level_pcg_graph_validation_ui_refresh()
}

@(private)
level_pcg_graph_validation_select_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	gui := LEVEL_PCG_GRAPH.gui
	_ = g
	_ = id
	if gui == nil do return
	report := &LEVEL_PCG_GRAPH.validation
	index := LEVEL_PCG_GRAPH.validation_index
	if index < 0 || index >= len(report.issues) do return
	model := NG.node_graph_model(gui, LEVEL_PCG_GRAPH.graph)
	if model == nil do return
	issue := report.issues[index]
	if issue.node_index == 0 {
		level_pcg_graph_set_status("Validation issue is graph-level; no node to select.")
		return
	}
	node_id := NG.INVALID_GRAPH_NODE_ID
	title := ""
	for &node in model.nodes {
		if !node.alive || node.id.index != issue.node_index do continue
		node_id = node.id
		title = len(node.title) > 0 ? node.title : node.type_name
		break
	}
	if node_id.index == 0 {
		level_pcg_graph_set_status("The validation issue's node is no longer in the graph.")
		level_pcg_graph_validation_ui_refresh()
		return
	}
	NG.node_graph_select_node(gui, LEVEL_PCG_GRAPH.graph, node_id, false)
	NG.node_graph_fit_selection(gui, LEVEL_PCG_GRAPH.graph)
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_PCG_GRAPH.inspector)
	level_pcg_graph_set_status(fmt.tprintf("Selected node '%s' for validation issue.", title))
}

@(private)
level_pcg_graph_validation_close_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	gui := LEVEL_PCG_GRAPH.gui
	_ = g
	_ = id
	if gui == nil do return
	LEVEL_PCG_GRAPH.validation_visible = false
	LEVEL_PCG_GRAPH.validation_index = 0
	level_pcg_graph_validation_free(&LEVEL_PCG_GRAPH.validation, EXT.allocator)
	if LEVEL_PCG_GRAPH.validation_row.index != 0 {
		CG.Widget_Set_Visible(gui, LEVEL_PCG_GRAPH.validation_row, false)
	}
	level_pcg_graph_set_status("Validation report closed.")
}
