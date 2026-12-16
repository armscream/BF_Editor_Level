// Level Tools "Sockets" section and field editor. Edits coalesce into one
// extension undo command per focus session, matching the prefab transform fields.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

LEVEL_SOCKET_FIELDS :: struct {
	visible:        bool,
	name_label:     u64,
	name_box:       u64,
	owner_label:    u64,
	owner_box:      u64,
	bind_owner:     u64,
	pos_label:      u64,
	pos_row:        u64,
	pos:            [3]u64,
	rot_label:      u64,
	rot_row:        u64,
	rot:            [4]u64,
	scale_label:    u64,
	scale_row:      u64,
	scale:          [3]u64,
	category_label: u64,
	category_box:   u64,
	tags_label:     u64,
	tags_box:       u64,
	accept_label:   u64,
	accept_box:     u64,
	reject_label:   u64,
	reject_box:     u64,
	max_label:      u64,
	max_box:        u64,
	angle_label:    u64,
	angle_box:      u64,
	scale_min_label: u64,
	scale_min_box:   u64,
	scale_max_label: u64,
	scale_max_box:   u64,
	edit_active:    bool,
	edit_id:        CoreEditor.Level_Object_ID,
	edit_before:    LEVEL_SOCKET,
}

@(private)
level_sockets_field_focused :: proc(focused: u64) -> bool {
	if focused == 0 do return false
	f := &LEVEL.socket_fields
	for widget in ([]u64{
		f.name_box, f.owner_box,
		f.pos[0], f.pos[1], f.pos[2],
		f.rot[0], f.rot[1], f.rot[2], f.rot[3],
		f.scale[0], f.scale[1], f.scale[2],
		f.category_box, f.tags_box, f.accept_box, f.reject_box,
		f.max_box, f.angle_box, f.scale_min_box, f.scale_max_box,
	}) {
		if focused == widget do return true
	}
	return false
}

@(private)
level_set_socket_fields_visible :: proc(visible: bool) {
	f := &LEVEL.socket_fields
	f.visible = visible
	for widget in ([]u64{
		f.name_label, f.name_box,
		f.owner_label, f.owner_box, f.bind_owner,
		f.pos_label, f.pos_row, f.pos[0], f.pos[1], f.pos[2],
		f.rot_label, f.rot_row, f.rot[0], f.rot[1], f.rot[2], f.rot[3],
		f.scale_label, f.scale_row, f.scale[0], f.scale[1], f.scale[2],
		f.category_label, f.category_box,
		f.tags_label, f.tags_box,
		f.accept_label, f.accept_box,
		f.reject_label, f.reject_box,
		f.max_label, f.max_box,
		f.angle_label, f.angle_box,
		f.scale_min_label, f.scale_min_box,
		f.scale_max_label, f.scale_max_box,
		0,
	}) {
		if widget != 0 do level_set_visible(widget, visible)
	}
}

@(private)
level_socket_equal :: proc(a, b: LEVEL_SOCKET) -> bool {
	if a.id != b.id || a.owner != b.owner do return false
	if a.name != b.name || a.category != b.category || a.tags != b.tags do return false
	if a.accept_tags != b.accept_tags || a.reject_tags != b.reject_tags do return false
	if a.max_connections != b.max_connections do return false
	if abs(a.angle_limit_deg - b.angle_limit_deg) > 1e-5 do return false
	if abs(a.scale_min - b.scale_min) > 1e-5 || abs(a.scale_max - b.scale_max) > 1e-5 do return false
	for i in 0 ..< 3 {
		if abs(a.position[i] - b.position[i]) > 1e-5 do return false
		if abs(a.scale[i] - b.scale[i]) > 1e-5 do return false
	}
	return abs(a.rotation.x - b.rotation.x) <= 1e-5 &&
	       abs(a.rotation.y - b.rotation.y) <= 1e-5 &&
	       abs(a.rotation.z - b.rotation.z) <= 1e-5 &&
	       abs(a.rotation.w - b.rotation.w) <= 1e-5
}

@(private)
level_socket_edit_begin :: proc(socket: ^LEVEL_SOCKET) {
	f := &LEVEL.socket_fields
	if f.edit_active && f.edit_id == socket.id do return
	if f.edit_active do level_socket_edit_finish()
	f.edit_active = true
	f.edit_id = socket.id
	f.edit_before = level_socket_clone(socket, EXT.allocator)
}

@(private)
level_socket_edit_finish :: proc() {
	f := &LEVEL.socket_fields
	if !f.edit_active do return
	before := f.edit_before
	f.edit_before = {}
	f.edit_active = false
	f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, before.id)
	if index < 0 {
		level_socket_free(&before, EXT.allocator)
		return
	}
	live := &LEVEL_DOC_VALUE.sockets[index]
	if level_socket_equal(before, live^) {
		level_socket_free(&before, EXT.allocator)
		return
	}
	after := level_socket_clone(live, EXT.allocator)
	_ = level_undo_push_socket_edit(before, after, "Edit socket")
}

@(private)
level_socket_edit_release :: proc() {
	f := &LEVEL.socket_fields
	if f.edit_active {
		level_socket_free(&f.edit_before, EXT.allocator)
		f.edit_before = {}
		f.edit_active = false
		f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
}

@(private)
level_sockets_build :: proc(parent: u64) {
	body := level_section(parent, .Sockets, false)
	LEVEL.socket_status = level_label(
		body, "level.socket.status", "Sockets: none", &LEVEL_NOTE_STYLE,
	)
	level_label_tip(
		body, "level.socket.note",
		"Named socket frames attached to authoring objects. Rules reject incompatible categories/tags, connection limits and orientation/scale ranges.",
		&LEVEL_NOTE_STYLE,
		"Sockets persist in .blevel and draw on overlay line layer 4. World sockets use an empty owner.",
	)
	action_row := level_hbox(body, "level.socket.actions", &LEVEL_ROW_STYLE)
	LEVEL.socket_add = level_button_tip(
		action_row, "level.socket.add", "Add Socket", &LEVEL_BUTTON_STYLE,
		level_socket_add_pressed, nil,
		"Adds a socket at the selected authoring object (or the world origin) and selects it.",
	)
	LEVEL.socket_delete = level_button_tip(
		action_row, "level.socket.delete", "Delete Socket", &LEVEL_BUTTON_STYLE,
		level_socket_delete_pressed, nil,
		"Deletes the socket selected in Scene Hierarchy.",
	)
	LEVEL.socket_show_check = level_check_tip(
		body, "level.socket.show_frames", "Show socket frames", &LEVEL_CHECK_STYLE,
		true, "Draws socket frame axes on overlay line layer 4.",
	)
	LEVEL.socket_snap_check = level_check_tip(
		body, "level.socket.snap.gizmo", "Snap gizmo drags to sockets", &LEVEL_CHECK_STYLE,
		false,
		"Snaps spline points, prefab instances and PCG generator bounds to the nearest visible socket world position while dragging with the shared gizmo.",
	)
	LEVEL.socket_snap_radius = level_labeled_field(
		body, "level.socket.snap.radius", "Gizmo snap radius (m)", "0.25",
		"Maximum distance in metres from a dragged object's pivot to a visible socket for gizmo snapping.", 8,
	)

	f := &LEVEL.socket_fields
	f.name_label = level_label_tip(
		body, "level.socket.name.label", "Name", &LEVEL_LABEL_STYLE,
		"Sockets display name. Empty derives a label from the socket ID.",
	)
	f.name_box = level_text_box_tip(
		body, "level.socket.name", "Socket", &LEVEL_FIELD_STYLE, 64,
		"Sockets display name. Empty derives a label from the socket ID.",
	)
	owner_row := level_hbox(body, "level.socket.owner.row", &LEVEL_ROW_STYLE)
	f.owner_label = level_label(owner_row, "level.socket.owner.label", "Owner ID", &LEVEL_ROW_LABEL_STYLE)
	level_tip(f.owner_label, "Stable ID of the owning authoring object. Empty or 0 means a world socket.")
	f.owner_box = level_text_box_tip(
		owner_row, "level.socket.owner", "", &LEVEL_FIELD_STYLE, 32,
		"Stable ID of the owning authoring object. Empty or 0 means a world socket.",
	)
	f.bind_owner = level_button_tip(
		body, "level.socket.bind_owner", "Bind Selected Owner", &LEVEL_BUTTON_STYLE,
		level_socket_bind_owner_pressed, nil,
		"Binds the selected brush, spline, generator or prefab instance as the socket owner.",
	)

	f.pos_label = level_label_tip(
		body, "level.socket.pos.label", "Local position (m)", &LEVEL_LABEL_STYLE,
		"Sockets local position relative to its owner, in metres.",
	)
	f.pos_row = level_hbox(body, "level.socket.pos.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		f.pos[i] = level_text_box_tip(
			f.pos_row, fmt.tprintf("level.socket.pos.%d", i), "0", &LEVEL_FIELD_STYLE, 24,
			"Sockets local position axis in metres.",
		)
	}
	f.rot_label = level_label_tip(
		body, "level.socket.rot.label", "Local rotation (x, y, z, w)", &LEVEL_LABEL_STYLE,
		"Sockets local rotation quaternion.",
	)
	f.rot_row = level_hbox(body, "level.socket.rot.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 4 {
		initial := "0"
		if i == 3 do initial = "1"
		f.rot[i] = level_text_box_tip(
			f.rot_row, fmt.tprintf("level.socket.rot.%d", i), initial, &LEVEL_FIELD_STYLE, 24,
			"Quaternion component (x, y, z, w), not Euler degrees.",
		)
	}
	f.scale_label = level_label_tip(
		body, "level.socket.scale.label", "Local scale", &LEVEL_LABEL_STYLE,
		"Sockets local scale. Connection rules reject values outside the min/max range.",
	)
	f.scale_row = level_hbox(body, "level.socket.scale.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		f.scale[i] = level_text_box_tip(
			f.scale_row, fmt.tprintf("level.socket.scale.%d", i), "1", &LEVEL_FIELD_STYLE, 24,
			"Scale factor along this axis.",
		)
	}

	f.category_label = level_label_tip(
		body, "level.socket.category.label", "Category", &LEVEL_LABEL_STYLE,
		"Single category token matched by accept/reject rules on other sockets.",
	)
	f.category_box = level_text_box_tip(
		body, "level.socket.category", "", &LEVEL_FIELD_STYLE, 64,
		"Single category token matched by accept/reject rules on other sockets.",
	)
	f.tags_label = level_label_tip(
		body, "level.socket.tags.label", "Tags", &LEVEL_LABEL_STYLE,
		"Comma, semicolon or space separated tags matched by connection rules.",
	)
	f.tags_box = level_text_box_tip(
		body, "level.socket.tags", "", &LEVEL_FIELD_STYLE, 256,
		"Comma, semicolon or space separated tags matched by connection rules.",
	)
	f.accept_label = level_label_tip(
		body, "level.socket.accept.label", "Accept rules", &LEVEL_LABEL_STYLE,
		"Categories/tags accepted by this socket. Empty accepts every category/tag.",
	)
	f.accept_box = level_text_box_tip(
		body, "level.socket.accept", "", &LEVEL_FIELD_STYLE, 256,
		"Categories/tags accepted by this socket. Empty accepts every category/tag.",
	)
	f.reject_label = level_label_tip(
		body, "level.socket.reject.label", "Reject rules", &LEVEL_LABEL_STYLE,
		"Categories/tags rejected by this socket. Rejection wins over acceptance.",
	)
	f.reject_box = level_text_box_tip(
		body, "level.socket.reject", "", &LEVEL_FIELD_STYLE, 256,
		"Categories/tags rejected by this socket. Rejection wins over acceptance.",
	)
	f.max_label = level_label_tip(
		body, "level.socket.max.label", "Max connections", &LEVEL_LABEL_STYLE,
		"Maximum simultaneous connections; 0 means unlimited.",
	)
	f.max_box = level_text_box_tip(
		body, "level.socket.max", "0", &LEVEL_FIELD_STYLE, 16,
		"Maximum simultaneous connections; 0 means unlimited.",
	)
	f.angle_label = level_label_tip(
		body, "level.socket.angle.label", "Angle limit (deg)", &LEVEL_LABEL_STYLE,
		"Maximum deviation between opposing forward axes; 0 disables the check.",
	)
	f.angle_box = level_text_box_tip(
		body, "level.socket.angle", "0", &LEVEL_FIELD_STYLE, 16,
		"Maximum deviation between opposing forward axes in degrees; 0 disables the check.",
	)
	f.scale_min_label = level_label_tip(
		body, "level.socket.scale_min.label", "Scale min", &LEVEL_LABEL_STYLE,
		"Lower scale bound checked by connection rules; 0 disables the bound.",
	)
	f.scale_min_box = level_text_box_tip(
		body, "level.socket.scale_min", "0.01", &LEVEL_FIELD_STYLE, 16,
		"Lower scale bound checked by connection rules; 0 disables the bound.",
	)
	f.scale_max_label = level_label_tip(
		body, "level.socket.scale_max.label", "Scale max", &LEVEL_LABEL_STYLE,
		"Upper scale bound checked by connection rules; 0 disables the bound.",
	)
	f.scale_max_box = level_text_box_tip(
		body, "level.socket.scale_max", "1000", &LEVEL_FIELD_STYLE, 16,
		"Upper scale bound checked by connection rules; 0 disables the bound.",
	)
	level_set_socket_fields_visible(false)
}

@(private)
level_socket_owner_position :: proc(owner: CoreEditor.Level_Object_ID) -> ([3]f32, bool) {
	world, ok := level_socket_owner_transform(owner)
	if !ok do return {}, false
	return {world[12], world[13], world[14]}, true
}

@(private)
level_socket_selected_authoring_id :: proc() -> CoreEditor.Level_Object_ID {
	if LEVEL.selected_brush_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_brush_id
	}
	if LEVEL.selected_spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_spline_id
	}
	if LEVEL.selected_generator_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_generator_id
	}
	if LEVEL.selected_prefab_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_prefab_id
	}
	return CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private = "file")
level_socket_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_doc_open() {
		level_log("socket: open a level first\n", reveal = true)
		return
	}
	owner := level_socket_selected_authoring_id()
	position: [3]f32
	if owner_position, ok := level_socket_owner_position(owner); ok {
		position = owner_position
	}
	index := level_socket_add_default(owner, "Socket", position, EXT.allocator)
	if index < 0 do return
	id := LEVEL_DOC_VALUE.sockets[index].id
	_ = level_socket_selection_set(id)
	_ = level_undo_push_socket_add(index)
	level_log(fmt.tprintf("socket: added #%v\n", u64(id)), reveal = true)
}

@(private = "file")
level_socket_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_socket_selection_prune()
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 {
		level_log("socket: select a socket in Scene Hierarchy first\n", reveal = true)
		return
	}
	socket := LEVEL_DOC_VALUE.sockets[index]
	LEVEL_DOC_VALUE.sockets[index] = {}
	level_socket_edit_release()
	ordered_remove(&LEVEL_DOC_VALUE.sockets, index)
	level_socket_selection_clear()
	level_touch_authoring()
	_ = level_undo_push_socket_remove(index, socket)
	level_log("socket: deleted\n", reveal = true)
}

@(private = "file")
level_socket_bind_owner_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 {
		level_log("socket: select a socket first\n", reveal = true)
		return
	}
	owner := level_socket_selected_authoring_id()
	if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		level_log("socket: select a brush, spline, generator or prefab instance first\n", reveal = true)
		return
	}
	socket := &LEVEL_DOC_VALUE.sockets[index]
	level_socket_edit_begin(socket)
	socket = &LEVEL_DOC_VALUE.sockets[index]
	socket.owner = owner
	level_touch_authoring()
}

@(private)
level_sync_socket_fields :: proc() {
	f := &LEVEL.socket_fields
	if f.name_box == 0 do return
	level_socket_selection_prune()
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	has_selected := index >= 0
	if f.visible != has_selected do level_set_socket_fields_visible(has_selected)
	if LEVEL.socket_show_check != 0 {
		LEVEL_SOCKET_STATE_VALUE.show_frames = level_get_checked(LEVEL.socket_show_check)
	}
	if !has_selected {
		level_socket_edit_finish()
		return
	}
	socket := &LEVEL_DOC_VALUE.sockets[index]
	focused := level_focused()
	if f.edit_active && (f.edit_id != socket.id || !level_sockets_field_focused(focused)) {
		level_socket_edit_finish()
	}
	if f.edit_active {
		index = level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
		if index < 0 do return
		socket = &LEVEL_DOC_VALUE.sockets[index]
	}

	changed := false
	level_socket_edit_begin(socket)

	if focused == f.name_box {
		buf: [128]u8
		text := level_get_text(f.name_box, buf[:])
		if text != socket.name {
			level_string_own(&socket.name, text, EXT.allocator)
			changed = true
		}
	} else {
		buf: [128]u8
		if level_get_text(f.name_box, buf[:]) != socket.name do level_set_text(f.name_box, socket.name)
	}

	if focused == f.owner_box {
		buf: [32]u8
		text := strings.trim_space(level_get_text(f.owner_box, buf[:]))
		next_owner := CoreEditor.LEVEL_OBJECT_ID_INVALID
		valid := len(text) == 0
		if !valid {
			if parsed, ok := strconv.parse_u64(text); ok {
				next_owner = CoreEditor.Level_Object_ID(parsed)
				valid = true
			}
		}
		if valid && next_owner != socket.owner {
			socket.owner = next_owner
			changed = true
		}
	} else {
		buf: [32]u8
		expected := ""
		if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			expected = fmt.bprintf(buf[:], "%v", u64(socket.owner))
		}
		if level_get_text(f.owner_box, buf[:]) != expected do level_set_text(f.owner_box, expected)
	}

	position := socket.position
	rotation := socket.rotation
	scale := socket.scale
	for i in 0 ..< 3 {
		if level_field_parse(f.pos[i], focused, &position[i], 3) do changed = true
		if level_field_parse(f.scale[i], focused, &scale[i], 3) do changed = true
	}
	rot_values := [4]f32{rotation.x, rotation.y, rotation.z, rotation.w}
	rot_changed := false
	for i in 0 ..< 4 {
		if level_field_parse(f.rot[i], focused, &rot_values[i], 4) do rot_changed = true
	}
	if rot_changed {
		next_rot := quaternion(x = rot_values[0], y = rot_values[1], z = rot_values[2], w = rot_values[3])
		if next_rot != socket.rotation {
			rotation = level_brush_quat_normalize(next_rot)
			changed = true
		}
	}

	string_field_edit :: proc(widget: u64, focused: u64, target: ^string) -> bool {
		if focused == widget {
			buf: [512]u8
			text := level_get_text(widget, buf[:])
			if text != target^ {
				level_string_own(target, text, EXT.allocator)
				return true
			}
		} else {
			buf: [512]u8
			if level_get_text(widget, buf[:]) != target^ do level_set_text(widget, target^)
		}
		return false
	}
	if string_field_edit(f.category_box, focused, &socket.category) do changed = true
	if string_field_edit(f.tags_box, focused, &socket.tags) do changed = true
	if string_field_edit(f.accept_box, focused, &socket.accept_tags) do changed = true
	if string_field_edit(f.reject_box, focused, &socket.reject_tags) do changed = true

	max_connections := socket.max_connections
	if focused == f.max_box {
		buf: [16]u8
		if parsed, ok := strconv.parse_int(strings.trim_space(level_get_text(f.max_box, buf[:]))); ok && parsed >= 0 {
			if u32(parsed) != socket.max_connections {
				max_connections = u32(parsed)
				changed = true
			}
		}
	} else {
		buf: [16]u8
		expected := fmt.bprintf(buf[:], "%d", socket.max_connections)
		if level_get_text(f.max_box, buf[:]) != expected do level_set_text(f.max_box, expected)
	}

	angle_limit := socket.angle_limit_deg
	scale_min := socket.scale_min
	scale_max := socket.scale_max
	if level_field_parse(f.angle_box, focused, &angle_limit, 2) do changed = true
	if level_field_parse(f.scale_min_box, focused, &scale_min, 3) do changed = true
	if level_field_parse(f.scale_max_box, focused, &scale_max, 3) do changed = true

	if changed {
		socket.position = position
		if rot_changed do socket.rotation = rotation
		socket.scale = scale
		socket.max_connections = max_connections
		socket.angle_limit_deg = angle_limit
		socket.scale_min = scale_min
		socket.scale_max = scale_max
		level_touch_authoring()
	}
}

@(private)
level_socket_gizmo_snap_settings :: proc() -> (enabled: bool, radius: f32) {
	radius = 0.25
	if LEVEL.socket_snap_check != 0 do enabled = level_get_checked(LEVEL.socket_snap_check)
	if LEVEL.socket_snap_radius != 0 {
		buf: [24]u8
		text := strings.trim_space(level_get_text(LEVEL.socket_snap_radius, buf[:]))
		if parsed, ok := strconv.parse_f32(text); ok && parsed > 0 {
			radius = parsed
		}
	}
	return
}

@(private)
level_sockets_sync :: proc() {
	if LEVEL.socket_status == 0 do return
	level_sync_socket_fields()
	level_socket_selection_prune()
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	level_set_enabled(LEVEL.socket_add, level_doc_open())
	level_set_enabled(LEVEL.socket_delete, index >= 0)
	if index < 0 {
		count := len(LEVEL_DOC_VALUE.sockets)
		if count == 0 {
			level_set_text(LEVEL.socket_status, "Sockets: none")
		} else {
			level_set_text(
				LEVEL.socket_status,
				fmt.tprintf("Sockets: %d (select a row in Scene Hierarchy)", count),
			)
		}
		return
	}
	socket := &LEVEL_DOC_VALUE.sockets[index]
	label := level_socket_label(socket, context.temp_allocator)
	level_set_text(
		LEVEL.socket_status,
		fmt.tprintf(
			"Sockets: %s (#%v, owner %s)",
			label, u64(socket.id),
			socket.owner == CoreEditor.LEVEL_OBJECT_ID_INVALID ? "world" : fmt.tprintf("#%v", u64(socket.owner)),
		),
	)
}
