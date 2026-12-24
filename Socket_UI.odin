// Inspector Socket tab: selection list plus editable socket transform and rule
// fields. Field edits coalesce into one socket undo command per focus session.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

@(private)
LEVEL_SOCKET_FIELDS :: struct {
	status:       u64,
	note:         u64,
	add:          u64,
	delete:       u64,
	combo_label:  u64,
	combo:        u64,
	combo_last:   i32,
	combo_sig:    u64,
	fields_box:   u64,
	owner_label:  u64,
	name_box:     u64,
	preview_box:  u64,
	preview_browse: u64,
	category_box: u64,
	tags_box:     u64,
	accept_box:   u64,
	reject_box:   u64,
	position_row: u64,
	position:     [3]u64,
	position_axis: [3]u64,
	rotation_row: u64,
	rotation:     [4]u64,
	rotation_axis: [4]u64,
	scale_row:    u64,
	scale:        [3]u64,
	scale_axis:   [3]u64,
	max_conn_box: u64,
	angle_box:    u64,
	scale_min_box: u64,
	scale_max_box: u64,
	edit_active:  bool,
	edit_dirty:   bool,
	edit_id:      CoreEditor.Level_Object_ID,
	edit_before:  LEVEL_SOCKET,
}

@(private)
level_socket_fields_equal :: proc(a, b: ^LEVEL_SOCKET) -> bool {
	if a == nil || b == nil do return false
	if a.id != b.id || a.owner != b.owner || a.position != b.position do return false
	if a.rotation != b.rotation || a.scale != b.scale do return false
	if a.max_connections != b.max_connections || a.angle_limit_deg != b.angle_limit_deg do return false
	if a.scale_min != b.scale_min || a.scale_max != b.scale_max do return false
	if a.name != b.name || a.category != b.category || a.tags != b.tags do return false
	if a.preview_mesh != b.preview_mesh do return false
	return a.accept_tags == b.accept_tags && a.reject_tags == b.reject_tags
}


@(private)
level_socket_fields_finish :: proc(f: ^LEVEL_SOCKET_FIELDS) {
	if !f.edit_active do return
	before := f.edit_before
	f.edit_before = {}
	f.edit_active = false
	dirty := f.edit_dirty
	f.edit_dirty = false
	if !dirty {
		level_socket_free(&before, EXT.allocator)
		return
	}
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, f.edit_id)
	if index < 0 {
		level_socket_free(&before, EXT.allocator)
		return
	}
	after := level_socket_clone(&LEVEL_DOC_VALUE.sockets[index], EXT.allocator)
	if level_socket_fields_equal(&before, &after) {
		level_socket_free(&before, EXT.allocator)
		level_socket_free(&after, EXT.allocator)
		return
	}
	_ = level_undo_push_socket_edit(before, after)
}

@(private)
level_socket_fields_release :: proc() {
	f := &LEVEL.socket_fields
	if f.edit_active {
		level_socket_free(&f.edit_before, EXT.allocator)
		f.edit_before = {}
		f.edit_active = false
		f.edit_dirty = false
	}
}

@(private)
level_socket_fields_focused :: proc(f: ^LEVEL_SOCKET_FIELDS, focused: u64) -> bool {
	if focused == 0 do return false
	if focused == f.combo do return false
	fields := [?]u64 {
		f.name_box, f.preview_box, f.category_box, f.tags_box, f.accept_box, f.reject_box,
		f.position[0], f.position[1], f.position[2],
		f.rotation[0], f.rotation[1], f.rotation[2], f.rotation[3],
		f.scale[0], f.scale[1], f.scale[2],
		f.max_conn_box, f.angle_box, f.scale_min_box, f.scale_max_box,
	}
	for widget in fields {
		if widget != 0 && widget == focused do return true
	}
	return false
}

@(private)
level_socket_owner_selected :: proc() -> CoreEditor.Level_Object_ID {
	if LEVEL.selected_brush_id != CoreEditor.LEVEL_OBJECT_ID_INVALID &&
	   level_brush_index_by_id(LEVEL.selected_brush_id) >= 0 {
		return LEVEL.selected_brush_id
	}
	if len(LEVEL.selected_brush_ids) > 0 do return LEVEL.selected_brush_ids[0]
	if LEVEL.selected_spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_spline_id
	}
	if len(LEVEL.selected_generator_ids) > 0 do return LEVEL.selected_generator_ids[0]
	if LEVEL.selected_prefab_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_prefab_id
	}
	return CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_socket_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	level_socket_fields_finish(&LEVEL.socket_fields)
	owner := level_socket_owner_selected()
	name := "Socket"
	count := len(LEVEL_DOC_VALUE.sockets)
	position := level_socket_attach_position(owner)
	index := level_socket_add_default(owner, name, position, EXT.allocator)
	if index < 0 {
		level_log("socket: could not add socket\n", true)
		return
	}
	_ = level_undo_push_socket_add(index)
	socket_id := LEVEL_DOC_VALUE.sockets[index].id
	level_brush_selection_clear()
	level_spline_selection_clear()
	level_pcg_selection_clear()
	level_prefab_selection_clear()
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	_ = level_socket_selection_set(socket_id)
	LEVEL.hierarchy_selected = -1
	LEVEL.hierarchy_socket_signature = ~u64(0)
	LEVEL.socket_fields.combo_sig = ~u64(0)
	LEVEL.socket_fields.combo_last = -1
	level_touch_authoring()
	level_log(fmt.tprintf("socket: added %s (#%d)\n", name, count + 1), true)
}

@(private)
level_socket_preview_browse_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_dialog_request(
		LEVEL_DIALOG_SOCKET_PREVIEW, LEVEL_MESH_SOURCE_FILTERS[:],
		level_brush_source_dialog_location(), "socket preview mesh: ",
	)
}

@(private)
level_socket_preview_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	level_socket_fields_finish(&LEVEL.socket_fields)
	level_socket_selection_prune()
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 do return
	source := level_custom_mesh_source_from_path(string(path[:path_len]), EXT.allocator)
	defer delete(source, EXT.allocator)
	if len(source) == 0 do return
	socket := &LEVEL_DOC_VALUE.sockets[index]
	before := level_socket_clone(socket, EXT.allocator)
	level_string_own(&socket.preview_mesh, source, EXT.allocator)
	after := level_socket_clone(socket, EXT.allocator)
	_ = level_undo_push_socket_edit(before, after, "Set socket preview mesh")
	level_set_text(LEVEL.socket_fields.preview_box, socket.preview_mesh)
	level_touch_authoring()
	LEVEL.socket_fields.combo_sig = ~u64(0)
}

@(private)
level_socket_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	level_socket_fields_finish(&LEVEL.socket_fields)
	level_socket_selection_prune()
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 do return
	removed := level_socket_clone(&LEVEL_DOC_VALUE.sockets[index], EXT.allocator)
	if !level_socket_remove_at(&LEVEL_DOC_VALUE.sockets, index, EXT.allocator) {
		level_socket_free(&removed, EXT.allocator)
		return
	}
	_ = level_undo_push_socket_remove(index, removed)
	level_socket_selection_clear()
	LEVEL.socket_fields.combo_sig = ~u64(0)
	LEVEL.socket_fields.combo_last = -1
	level_touch_authoring()
}

@(private)
level_build_socket_panel :: proc(parent: u64) {
	f := &LEVEL.socket_fields
	f.status = level_label(parent, "level.socket.status", "Sockets: none", &LEVEL_NOTE_STYLE)
	f.note = level_label_tip(
		parent, "level.socket.note",
		"Author named connection frames on a selected primitive, spline, generator or prefab; an invalid owner is a world socket.",
		&LEVEL_NOTE_STYLE,
		"Socket mode (6) opens this Inspector tab. Sockets persist in .blevel and scene rows appear under their owner in Scene Hierarchy.",
	)
	row := level_hbox(parent, "level.socket.actions", &LEVEL_ROW_STYLE)
	f.add = level_button_tip(
		row, "level.socket.add", "Add Socket", &LEVEL_ROW_BUTTON_STYLE,
		level_socket_add_pressed, nil,
		"Adds a socket centered on the selected authoring object, or a world socket in front of the viewport when none is selected.",
	)
	f.delete = level_button_tip(
		row, "level.socket.delete", "Delete Socket", &LEVEL_ROW_BUTTON_STYLE,
		level_socket_delete_pressed, nil,
		"Deletes the selected socket.",
	)
	f.combo_label = level_label_tip(
		parent, "level.socket.combo.label", "Socket", &LEVEL_LABEL_STYLE,
		"Selects a socket for editing. Scene Hierarchy socket rows also select here.",
	)
	empty_items := [1]CoreUI.UI_Widget_String{{}}
	f.combo = level_combo(parent, "level.socket.combo", &LEVEL_CONTROL_STYLE, empty_items[:], -1)
	level_tip(f.combo, "Selects a socket for editing.")
	f.combo_last = -1
	f.combo_sig = ~u64(0)

	f.fields_box = level_vbox(parent, "level.socket.fields", &LEVEL_BODY_STYLE)
	body := f.fields_box
	f.owner_label = level_label_tip(
		body, "level.socket.owner", "Owner: world", &LEVEL_LABEL_STYLE,
		"Owner authoring object; sockets follow the owner's world transform.",
	)
	level_label_tip(
		body, "level.socket.name.label", "Name", &LEVEL_LABEL_STYLE,
		"Socket name shown in Scene Hierarchy and PCG socket rules.",
	)
	f.name_box = level_text_box_tip(
		body, "level.socket.name", "", &LEVEL_FIELD_STYLE, 96, "Socket name.",
	)
	level_label_tip(
		body, "level.socket.category.label", "Category", &LEVEL_LABEL_STYLE,
		"Single category token matched by socket accept/reject rules.",
	)
	f.category_box = level_text_box_tip(
		body, "level.socket.category", "", &LEVEL_FIELD_STYLE, 96, "Socket category token.",
	)
	level_label_tip(
		body, "level.socket.tags.label", "Tags", &LEVEL_LABEL_STYLE,
		"Comma, semicolon or space separated tags used by connection rules.",
	)
	f.tags_box = level_text_box_tip(
		body, "level.socket.tags", "", &LEVEL_FIELD_STYLE, 128, "Socket tags.",
	)
	level_label_tip(
		body, "level.socket.accept.label", "Accept tags", &LEVEL_LABEL_STYLE,
		"Accepted categories/tags; empty accepts any socket.",
	)
	f.accept_box = level_text_box_tip(
		body, "level.socket.accept", "", &LEVEL_FIELD_STYLE, 128, "Accepted socket categories/tags.",
	)
	level_label_tip(
		body, "level.socket.reject.label", "Reject tags", &LEVEL_LABEL_STYLE,
		"Rejected categories/tags.",
	)
	f.reject_box = level_text_box_tip(
		body, "level.socket.reject", "", &LEVEL_FIELD_STYLE, 128, "Rejected socket categories/tags.",
	)

	level_label_tip(
		body, "level.socket.position.label", "Position (x, y, z)", &LEVEL_LABEL_STYLE,
		"Socket position in owner-local space, or world space for a world socket.",
	)
	f.position_row = level_hbox(body, "level.socket.position.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.position_row, "level.socket.position", f.position_axis[:], f.position[:], i, i, "",
			"Socket local position component in metres.",
		)
	}
	level_label_tip(
		body, "level.socket.rotation.label", "Rotation (w, x, y, z)", &LEVEL_LABEL_STYLE,
		"Socket local-space orientation quaternion.",
	)
	f.rotation_row = level_hbox(body, "level.socket.rotation.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 4 {
		level_axis_field(
			f.rotation_row, "level.socket.rotation", f.rotation_axis[:], f.rotation[:], i, i, "",
			"Socket rotation quaternion component.",
		)
	}
	level_label_tip(
		body, "level.socket.scale.label", "Scale (x, y, z)", &LEVEL_LABEL_STYLE,
		"Socket local scale.",
	)
	f.scale_row = level_hbox(body, "level.socket.scale.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.scale_row, "level.socket.scale", f.scale_axis[:], f.scale[:], i, i, "",
			"Socket local scale factor.",
		)
	}

	level_label_tip(
		body, "level.socket.preview.label", "Preview mesh (.bmodel / .bmesh)", &LEVEL_LABEL_STYLE,
		"Editor-only mesh shown at the socket transform in Socket mode, like an Unreal socket preview mesh.",
	)
	f.preview_box = level_text_box_tip(
		body, "level.socket.preview", "", &LEVEL_FIELD_STYLE, 256,
		"Cooked .bmodel or .bmesh path displayed at the socket.",
	)
	f.preview_browse = level_button_tip(
		body, "level.socket.preview.browse", "Browse Preview Mesh...", &LEVEL_ROW_BUTTON_STYLE,
		level_socket_preview_browse_pressed, nil,
		"Picks a cooked .bmodel or .bmesh preview for the selected socket.",
	)

	level_label_tip(
		body, "level.socket.max.label", "Max connections (0 = unlimited)", &LEVEL_LABEL_STYLE,
		"Maximum compatible connections; zero is unlimited.",
	)
	f.max_conn_box = level_text_box_tip(
		body, "level.socket.max_connections", "", &LEVEL_FIELD_STYLE, 16,
		"Maximum compatible connections; 0 is unlimited.",
	)
	level_label_tip(
		body, "level.socket.angle.label", "Angle limit degrees (0 = unlimited)", &LEVEL_LABEL_STYLE,
		"Maximum forward-axis opposition angle in degrees; zero is unlimited.",
	)
	f.angle_box = level_text_box_tip(
		body, "level.socket.angle_limit", "", &LEVEL_FIELD_STYLE, 16,
		"Maximum socket angle limit in degrees; 0 is unlimited.",
	)
	level_label_tip(
		body, "level.socket.scale_min.label", "Scale minimum", &LEVEL_LABEL_STYLE,
		"Lower compatible scale bound; values <= 0 disable it.",
	)
	f.scale_min_box = level_text_box_tip(
		body, "level.socket.scale_min", "", &LEVEL_FIELD_STYLE, 16,
		"Lower compatible scale bound; values <= 0 disable it.",
	)
	level_label_tip(
		body, "level.socket.scale_max.label", "Scale maximum", &LEVEL_LABEL_STYLE,
		"Upper compatible scale bound; values <= 0 disable it.",
	)
	f.scale_max_box = level_text_box_tip(
		body, "level.socket.scale_max", "", &LEVEL_FIELD_STYLE, 16,
		"Upper compatible scale bound; values <= 0 disable it.",
	)
	level_set_visible(body, false)
}

@(private)
level_sync_socket_fields :: proc() {
	f := &LEVEL.socket_fields
	if f.combo == 0 do return
	level_socket_selection_prune()
	sockets := &LEVEL_DOC_VALUE.sockets
	sig := level_socket_signature()
	index := level_socket_index_by_id(sockets, LEVEL.selected_socket_id)
	if sig != f.combo_sig {
		names := make([dynamic]string, 0, len(sockets^), context.temp_allocator)
		for &socket in sockets^ {
			append(&names, level_socket_label(&socket, context.temp_allocator))
		}
		level_set_combo_items(f.combo, names[:])
		f.combo_sig = sig
		f.combo_last = -1
		level_set_selected(f.combo, i32(index))
		f.combo_last = i32(index)
	} else {
		selected := level_get_selected(f.combo)
		if selected != f.combo_last {
			if selected >= 0 && int(selected) < len(sockets^) {
				level_socket_fields_finish(f)
				_ = level_socket_selection_set(sockets^[int(selected)].id)
				index = int(selected)
				f.combo_last = selected
			} else {
				level_set_selected(f.combo, i32(index))
				f.combo_last = i32(index)
			}
		} else if selected != i32(index) {
			level_set_selected(f.combo, i32(index))
			f.combo_last = i32(index)
		}
	}

	socket: ^LEVEL_SOCKET
	if index >= 0 do socket = &sockets^[index]
	level_set_enabled(f.delete, socket != nil)
	if socket == nil {
		if f.edit_active {
			level_socket_free(&f.edit_before, EXT.allocator)
			f.edit_before = {}
			f.edit_active = false
			f.edit_dirty = false
		}
		level_set_visible(f.fields_box, false)
		count := len(sockets^)
		if count == 0 {
			level_set_text(f.status, "Sockets: none")
		} else {
			level_set_text(f.status, fmt.tprintf("Sockets: %d (select a socket)", count))
		}
		return
	}
	level_set_visible(f.fields_box, true)
	level_set_text(
		f.status,
		fmt.tprintf(
			"Sockets: %s (%d total)", level_socket_label(socket, context.temp_allocator), len(sockets^),
		),
	)
	if socket.owner == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		level_set_text(f.owner_label, "Owner: world")
	} else {
		level_set_text(f.owner_label, fmt.tprintf("Owner: authoring object #%d", u64(socket.owner)))
	}

	focused := level_focused()
	if f.edit_active && f.edit_id != socket.id do level_socket_fields_finish(f)
	focused_is_field := level_socket_fields_focused(f, focused)
	changed := false
	before_snapshot: LEVEL_SOCKET
	if focused_is_field do before_snapshot = level_socket_clone(socket, EXT.allocator)

	read_text :: proc(widget: u64, focused: u64, target: ^string) -> bool {
		buf: [256]u8
		text := level_get_text(widget, buf[:])
		if focused == widget {
			if text != target^ {
				level_string_own(target, text, EXT.allocator)
				return true
			}
		} else if text != target^ {
			level_set_text(widget, target^)
		}
		return false
	}
	if read_text(f.name_box, focused, &socket.name) do changed = true
	if read_text(f.preview_box, focused, &socket.preview_mesh) do changed = true
	if read_text(f.category_box, focused, &socket.category) do changed = true
	if read_text(f.tags_box, focused, &socket.tags) do changed = true
	if read_text(f.accept_box, focused, &socket.accept_tags) do changed = true
	if read_text(f.reject_box, focused, &socket.reject_tags) do changed = true

	position := socket.position
	position_changed := false
	for i in 0 ..< 3 {
		if level_field_parse(f.position[i], focused, &position[i], 3) do position_changed = true
	}
	if position_changed {
		socket.position = position
		changed = true
	}
	scale := socket.scale
	scale_changed := false
	for i in 0 ..< 3 {
		if level_field_parse(f.scale[i], focused, &scale[i], 3) do scale_changed = true
	}
	if scale_changed {
		socket.scale = scale
		changed = true
	}
	rot := socket.rotation
	rot_values := [4]f32{rot.w, rot.x, rot.y, rot.z}
	rot_changed := false
	for i in 0 ..< 4 {
		if level_field_parse(f.rotation[i], focused, &rot_values[i], 4) do rot_changed = true
	}
	if rot_changed {
		next := quaternion(w = rot_values[0], x = rot_values[1], y = rot_values[2], z = rot_values[3])
		if next.w != 0 || next.x != 0 || next.y != 0 || next.z != 0 {
			socket.rotation = level_brush_quat_normalize(next)
			changed = true
		}
	}

	if focused == f.max_conn_box {
		buf: [32]u8
		text := strings.trim_space(level_get_text(f.max_conn_box, buf[:]))
		if len(text) > 0 {
			if parsed, ok := strconv.parse_int(text); ok && parsed >= 0 &&
			   u32(parsed) != socket.max_connections {
				socket.max_connections = u32(parsed)
				changed = true
			}
		}
	} else {
		buf: [32]u8
		text := fmt.tprintf("%d", socket.max_connections)
		if level_get_text(f.max_conn_box, buf[:]) != text do level_set_text(f.max_conn_box, text)
	}
	angle := socket.angle_limit_deg
	if level_field_parse(f.angle_box, focused, &angle, 2) {
		socket.angle_limit_deg = angle
		changed = true
	}
	scale_min := socket.scale_min
	if level_field_parse(f.scale_min_box, focused, &scale_min, 3) {
		socket.scale_min = scale_min
		changed = true
	}
	scale_max := socket.scale_max
	if level_field_parse(f.scale_max_box, focused, &scale_max, 3) {
		socket.scale_max = scale_max
		changed = true
	}

	if changed {
		if !f.edit_active {
			f.edit_active = true
			f.edit_id = socket.id
			f.edit_before = before_snapshot
			before_snapshot = {}
		} else {
			level_socket_free(&before_snapshot, EXT.allocator)
		}
		f.edit_dirty = true
		f.combo_sig = ~u64(0)
		level_touch_authoring()
		LEVEL.hierarchy_socket_signature = ~u64(0)
	} else {
		level_socket_free(&before_snapshot, EXT.allocator)
	}
	if f.edit_active && !focused_is_field {
		level_socket_fields_finish(f)
	}
}

@(private)
level_build_socket_page :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	_ = user
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	level_shared_init()
	LEVEL.socket_page = panel
	if !level_build_column(
		panel, "level.socket.scroll", 0,
		&LEVEL.socket_scroll, &LEVEL.socket_column, "level.socket.column",
	) {
		return
	}
	level_build_socket_panel(LEVEL.socket_column)
	level_modes_gate()
}
