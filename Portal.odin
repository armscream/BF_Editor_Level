// Culling Portal authoring: the portal component's cull list stores target
// entity indices as decimal strings. The Inspector page below lets the user add
// and remove targets without hand-editing the component text field.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

@(private)
LEVEL_PORTAL_COMPONENT_KEY :: "culling_portal"
@(private)
LEVEL_PORTAL_CULL_FIELD :: "cull_list"
@(private)
LEVEL_PORTAL_MAX_FIELDS :: 32

@(private)
level_portal_component_fields_read :: proc(
	entity: u32,
	fields: []Core.Component_Field_Value,
) -> (count: int, ok: bool) {
	if len(fields) == 0 do return 0, false
	n, res := Core.engine_mapdb_get_component(
		entity, LEVEL_PORTAL_COMPONENT_KEY, "", fields,
	)
	if res.error != .None do return 0, false
	return min(int(n), len(fields)), true
}

@(private)
level_portal_cull_list_from_fields :: proc(fields: []Core.Component_Field_Value) -> []string {
	value, found := Core.component_field_values_find(fields, LEVEL_PORTAL_CULL_FIELD)
	if !found || value.value.type != .String_List do return nil
	return value.value.string_list
}

@(private)
level_portal_entity_is_portal :: proc(entity: u32) -> bool {
	count := Core.engine_mapdb_component_count(entity)
	for i in 0 ..< count {
		info: Core.Map_DB_Component_Info
		if Core.engine_mapdb_component_at(entity, i, &info).error != .None do continue
		if string(info.type_key[:info.type_key_length]) != LEVEL_PORTAL_COMPONENT_KEY do continue
		if info.name_length == 0 do return true
	}
	return false
}

@(private)
level_portal_entity_exists :: proc(entity: u32) -> bool {
	info: Core.Map_DB_Entity_Info
	return Core.engine_mapdb_get_entity(entity, &info).error == .None
}

@(private)
level_portal_entity_name :: proc(entity: u32) -> string {
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(entity, &info).error != .None do return ""
	if info.name_length == 0 do return ""
	return string(info.name[:info.name_length])
}

@(private)
level_portal_cull_entry_parse :: proc(entry: string) -> (u32, bool) {
	trimmed := strings.trim_space(entry)
	if len(trimmed) == 0 do return 0, false
	parsed, ok := strconv.parse_u64(trimmed)
	if !ok || parsed > u64(0xFFFF_FFFF) do return 0, false
	return u32(parsed), true
}

@(private)
level_portal_cull_entry_resolve :: proc(entry: string) -> (entity: u32, found: bool, name: string) {
	if index, parsed := level_portal_cull_entry_parse(entry); parsed {
		info: Core.Map_DB_Entity_Info
		if Core.engine_mapdb_get_entity(index, &info).error != .None {
			return index, false, ""
		}
		name = info.name_length > 0 ? string(info.name[:info.name_length]) : ""
		return index, true, name
	}
	trimmed := strings.trim_space(entry)
	if len(trimmed) == 0 do return 0, false, ""
	index, ok := Core.engine_mapdb_find_entity(trimmed)
	if !ok do return 0, false, ""
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(index, &info).error != .None do return 0, false, ""
	name = info.name_length > 0 ? string(info.name[:info.name_length]) : ""
	return index, true, name
}

@(private)
level_portal_cull_list_contains_index :: proc(entries: []string, target: u32) -> bool {
	for entry in entries {
		index, found, _ := level_portal_cull_entry_resolve(entry)
		if found && index == target do return true
	}
	return false
}

@(private)
level_portal_cull_list_clone :: proc(
	src: []string,
	allocator := context.allocator,
) -> []string {
	if len(src) == 0 do return nil
	out := make([]string, len(src), allocator)
	for entry, i in src {
		out[i] = len(entry) > 0 ? strings.clone(entry, allocator) : ""
	}
	return out
}

@(private)
level_portal_cull_list_free :: proc(entries: []string, allocator := context.allocator) {
	for entry in entries {
		if len(entry) > 0 do delete(entry, allocator)
	}
	if entries != nil do delete(entries, allocator)
}

// level_portal_cull_list_set rewrites the portal's cull_list while preserving
// every other component field. Existing fields are cloned before set_component
// because the MapDB mutation destroys the old field storage first.
@(private)
level_portal_cull_list_set :: proc(
	entity: u32,
	entries: []string,
	allocator := context.allocator,
) -> bool {
	fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
	count, ok := level_portal_component_fields_read(entity, fields_buf[:])
	if !ok do return false
	found_index := -1
	for field, i in fields_buf[:count] {
		if field.name == LEVEL_PORTAL_CULL_FIELD {
			found_index = i
			break
		}
	}
	total := count
	if found_index < 0 {
		if total >= len(fields_buf) do return false
		total += 1
	}
	fields := make([]Core.Component_Field_Value, total, allocator)
	defer Core.component_field_values_destroy(fields, allocator)
	for i in 0 ..< count {
		fields[i] = Core.component_field_value_clone(fields_buf[i], allocator)
	}
	if found_index >= 0 {
		Core.component_value_destroy(&fields[found_index].value, allocator)
		fields[found_index].value = Core.component_value_string_list(
			level_portal_cull_list_clone(entries, allocator),
		)
	} else {
		fields[count] = Core.Component_Field_Value {
			name  = strings.clone(LEVEL_PORTAL_CULL_FIELD, allocator),
			value = Core.component_value_string_list(
				level_portal_cull_list_clone(entries, allocator),
			),
		}
	}
	res := Core.engine_mapdb_set_component(entity, LEVEL_PORTAL_COMPONENT_KEY, "", fields)
	return res.error == .None
}

@(private)
level_portal_cull_list_commit :: proc(
	entity: u32,
	before, after: []string,
	label: string,
) -> bool {
	before_copy := level_portal_cull_list_clone(before, EXT.allocator)
	after_copy := level_portal_cull_list_clone(after, EXT.allocator)
	if !level_portal_cull_list_set(entity, after) {
		level_portal_cull_list_free(before_copy, EXT.allocator)
		level_portal_cull_list_free(after_copy, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PORTAL_CULL_LIST {
		entity_index = entity,
		before       = before_copy,
		after        = after_copy,
	}
	_ = level_undo_push(command, label)
	return true
}

@(private)
level_portal_selected_entities :: proc(out: []u32) -> int {
	if len(out) == 0 do return 0
	ep := EXT.ep
	if ep == nil do return 0
	count := 0
	if ep.api_version >= 23 && ep.selected_entities != nil {
		n := ep.selected_entities(ep.instance, raw_data(out), u32(len(out)))
		count = min(int(n), len(out))
	}
	if count == 0 && ep.selected_entity != nil {
		entity: u32
		if ep.selected_entity(ep.instance, &entity) {
			out[0] = entity
			count = 1
		}
	}
	return count
}

// level_portal_active_entity resolves the portal shown by the Inspector page.
// The primary selection wins when it is a portal; otherwise the most recently
// selected portal in a multi-selection is used so shift-selecting cull targets
// with the portal kept the page focused on that portal.
@(private)
level_portal_active_entity :: proc() -> (u32, bool) {
	ep := EXT.ep
	if ep == nil do return 0, false
	if ep.selected_entity != nil {
		entity: u32
		if ep.selected_entity(ep.instance, &entity) && level_portal_entity_is_portal(entity) {
			return entity, true
		}
	}
	if ep.api_version >= 23 && ep.selected_entities != nil {
		buf: [64]u32
		n := ep.selected_entities(ep.instance, &buf[0], u32(len(buf)))
		count := min(int(n), len(buf))
		for i := count - 1; i >= 0; i -= 1 {
			if level_portal_entity_is_portal(buf[i]) do return buf[i], true
		}
	}
	return 0, false
}

@(private)
LEVEL_PORTAL_PALETTE := [12][4]f32{
	{1.00, 0.35, 0.35, 1},
	{1.00, 0.62, 0.20, 1},
	{1.00, 0.90, 0.25, 1},
	{0.45, 0.85, 0.35, 1},
	{0.25, 0.82, 0.75, 1},
	{0.30, 0.65, 1.00, 1},
	{0.55, 0.45, 1.00, 1},
	{0.90, 0.40, 0.90, 1},
	{1.00, 0.50, 0.70, 1},
	{0.65, 0.85, 0.50, 1},
	{0.40, 0.75, 0.95, 1},
	{0.95, 0.75, 0.55, 1},
}

@(private)
level_portal_palette_color :: proc(slot: int) -> [4]f32 {
	count := len(LEVEL_PORTAL_PALETTE)
	if count == 0 do return {0.5, 0.8, 1, 1}
	index := slot % count
	if index < 0 do index += count
	return LEVEL_PORTAL_PALETTE[index]
}

@(private)
level_portal_collect_children :: proc(entity: u32, out: ^[dynamic]u32, depth: int) {
	if depth > 64 do return
	if level_portal_entity_is_portal(entity) do append(out, entity)
	count := Core.engine_mapdb_children(entity, nil, 0)
	if count == 0 do return
	if count <= 64 {
		children: [64]u32
		n := Core.engine_mapdb_children(entity, &children[0], u32(len(children)))
		if n > u32(len(children)) do n = u32(len(children))
		for i in 0 ..< n {
			level_portal_collect_children(children[i], out, depth + 1)
		}
		return
	}
	wide := make([]u32, int(count), context.temp_allocator)
	n := Core.engine_mapdb_children(entity, raw_data(wide), u32(len(wide)))
	if n > u32(len(wide)) do n = u32(len(wide))
	for i in 0 ..< n {
		level_portal_collect_children(wide[i], out, depth + 1)
	}
}

@(private)
level_portal_entities_collect :: proc(allocator := context.temp_allocator) -> [dynamic]u32 {
	out := make([dynamic]u32, 0, 8, allocator)
	root_count := Core.engine_mapdb_roots(nil, 0)
	if root_count == 0 do return out
	if root_count <= 64 {
		roots: [64]u32
		n := Core.engine_mapdb_roots(&roots[0], u32(len(roots)))
		if n > u32(len(roots)) do n = u32(len(roots))
		for i in 0 ..< n do level_portal_collect_children(roots[i], &out, 0)
		return out
	}
	roots := make([]u32, int(root_count), context.temp_allocator)
	n := Core.engine_mapdb_roots(raw_data(roots), u32(len(roots)))
	if n > u32(len(roots)) do n = u32(len(roots))
	for i in 0 ..< n do level_portal_collect_children(roots[i], &out, 0)
	return out
}

@(private)
level_portal_collect_colors :: proc(
	colors: ^map[u32][4]f32,
	allocator := context.allocator,
) {
	if colors == nil do return
	clear(colors)
	portals := level_portal_entities_collect(context.temp_allocator)
	for portal, slot in portals {
		color := level_portal_palette_color(slot)
		if _, exists := colors[portal]; !exists do colors[portal] = color
		fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
		count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
		if !read_ok do continue
		entries := level_portal_cull_list_from_fields(fields_buf[:count])
		for entry in entries {
			target, found, _ := level_portal_cull_entry_resolve(entry)
			if !found do continue
			if _, exists := colors[target]; !exists do colors[target] = color
		}
	}
}

@(private)
level_portal_membership_signature :: proc() -> u64 {
	sig := u64(14695981039346656037)
	portals := level_portal_entities_collect(context.temp_allocator)
	for portal in portals {
		sig = (sig ~ u64(portal)) * 1099511628211
		fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
		count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
		if !read_ok do continue
		entries := level_portal_cull_list_from_fields(fields_buf[:count])
		for entry in entries {
			for c in entry do sig = (sig ~ u64(c)) * 1099511628211
			sig = (sig ~ u64(0xFF)) * 1099511628211
			index, found, _ := level_portal_cull_entry_resolve(entry)
			sig = (sig ~ u64(index)) * 1099511628211
			sig = (sig ~ (found ? u64(1) : u64(0))) * 1099511628211
		}
	}
	return sig
}

@(private)
level_portal_object_entity :: proc() -> (u32, bool) {
	ep := EXT.ep
	if ep == nil || ep.selected_entity == nil do return 0, false
	entity: u32
	if !ep.selected_entity(ep.instance, &entity) do return 0, false
	if !level_portal_entity_exists(entity) do return 0, false
	if level_portal_entity_is_portal(entity) do return 0, false
	return entity, true
}

@(private)
level_portal_object_signature :: proc(target: u32, portals: []u32) -> u64 {
	sig := u64(14695981039346656037) ~ u64(target)
	for portal in portals {
		sig = (sig ~ u64(portal)) * 1099511628211
		for c in level_portal_entity_name(portal) do sig = (sig ~ u64(c)) * 1099511628211
		sig = (sig ~ u64(0xFF)) * 1099511628211
		fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
		count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
		if !read_ok do continue
		entries := level_portal_cull_list_from_fields(fields_buf[:count])
		sig = (sig ~ u64(len(entries))) * 1099511628211
		contained := level_portal_cull_list_contains_index(entries, target)
		sig = (sig ~ (contained ? u64(1) : u64(0))) * 1099511628211
	}
	return sig
}

@(private)
level_portal_list_signature :: proc(portal: u32, entries: []string) -> u64 {
	sig := u64(14695981039346656037) ~ u64(portal)
	sig = (sig ~ Core.engine_mapdb_revision()) * 1099511628211
	for entry in entries {
		for c in entry do sig = (sig ~ u64(c)) * 1099511628211
		sig = (sig ~ u64(0xFF)) * 1099511628211
		index, found, name := level_portal_cull_entry_resolve(entry)
		sig = (sig ~ u64(index)) * 1099511628211
		sig = (sig ~ (found ? u64(1) : u64(0))) * 1099511628211
		for c in name do sig = (sig ~ u64(c)) * 1099511628211
		sig = (sig ~ u64(0xFF)) * 1099511628211
	}
	return sig
}

@(private)
level_portal_clear_container :: proc(container: u64) {
	w := level_widgets()
	if w == nil || w.widget_child_count == nil || w.widget_child == nil ||
	   w.widget_free == nil || container == 0 || EXT.ui_ctx == nil {
		return
	}
	count := int(w.widget_child_count(w.instance, EXT.ui_ctx, container))
	if count <= 0 do return
	children := make([]u64, count, context.temp_allocator)
	for i in 0 ..< count {
		children[i] = w.widget_child(w.instance, EXT.ui_ctx, container, i32(i))
	}
	for child in children {
		if child != 0 do _ = w.widget_free(w.instance, EXT.ui_ctx, child)
	}
}

@(private)
level_portal_rebuild_rows :: proc(entries: []string) {
	if LEVEL.portal_list == 0 do return
	level_portal_clear_container(LEVEL.portal_list)
	if len(entries) == 0 {
		_ = level_label(
			LEVEL.portal_list, "level.portal.empty",
			"No cull targets. Select targets with the portal and press Add Selected, or enter a name/index.",
			&LEVEL_NOTE_STYLE,
		)
		return
	}
	for entry, i in entries {
		index, found, name := level_portal_cull_entry_resolve(entry)
		display: string
		if found {
			if len(name) > 0 {
				display = fmt.tprintf("%s  (#%d)", name, index)
			} else {
				display = fmt.tprintf("Entity #%d", index)
			}
		} else {
			display = fmt.tprintf("Missing: %s", entry)
		}
		row := level_hbox(
			LEVEL.portal_list, fmt.tprintf("level.portal.row.%d", i), &LEVEL_ROW_STYLE,
		)
		_ = level_label(
			row, fmt.tprintf("level.portal.row.label.%d", i), display,
			&LEVEL_PORTAL_ROW_LABEL_STYLE,
		)
		_ = level_button_tip(
			row, fmt.tprintf("level.portal.row.remove.%d", i), "Remove",
			&LEVEL_PORTAL_REMOVE_STYLE, level_portal_remove_pressed, rawptr(uintptr(i)),
			"Removes this entity from the portal's cull list.",
		)
	}
}

@(private)
level_portal_rebuild_object_rows :: proc(target: u32, portals: []u32) {
	if LEVEL.portal_list == 0 do return
	level_portal_clear_container(LEVEL.portal_list)
	if len(portals) == 0 {
		_ = level_label(
			LEVEL.portal_list, "level.portal.object.empty",
			"No Culling Portals in this level. Add one from Scene Hierarchy > + Add > Volumes > Culling Portal.",
			&LEVEL_NOTE_STYLE,
		)
		return
	}
	for portal, i in portals {
		fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
		count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
		contained := false
		entries_len := 0
		if read_ok {
			entries := level_portal_cull_list_from_fields(fields_buf[:count])
			contained = level_portal_cull_list_contains_index(entries, target)
			entries_len = len(entries)
		}
		name := level_portal_entity_name(portal)
		portal_label := len(name) > 0 ? fmt.tprintf("%s (#%d)", name, portal) : fmt.tprintf("Portal #%d", portal)
		selected_suffix := contained ? "  [selected]" : ""
		display := fmt.tprintf("%s  |  %d target(s)%s", portal_label, entries_len, selected_suffix)
		row := level_hbox(
			LEVEL.portal_list, fmt.tprintf("level.portal.object.row.%d", i), &LEVEL_ROW_STYLE,
		)
		_ = level_label(
			row, fmt.tprintf("level.portal.object.row.label.%d", i), display,
			&LEVEL_PORTAL_ROW_LABEL_STYLE,
		)
		button_label := contained ? "Remove" : "Add"
		tip := contained ? "Removes the selected object from this portal's cull list." : "Adds the selected object to this portal's cull list."
		_ = level_button_tip(
			row, fmt.tprintf("level.portal.object.row.toggle.%d", i), button_label,
			&LEVEL_PORTAL_REMOVE_STYLE, level_portal_object_toggle_pressed,
			rawptr(uintptr(portal)), tip,
		)
	}
}

@(private)
level_portal_object_toggle_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	portal := u32(uintptr(user))
	target, has_target := level_portal_object_entity()
	if !has_target || portal == target || !level_portal_entity_is_portal(portal) do return
	fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
	count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
	if !read_ok do return
	current := level_portal_cull_list_from_fields(fields_buf[:count])
	contained := level_portal_cull_list_contains_index(current, target)
	after := make([dynamic]string, 0, len(current) + 1, context.temp_allocator)
	if contained {
		for entry in current {
			index, found, _ := level_portal_cull_entry_resolve(entry)
			if found && index == target do continue
			append(&after, entry)
		}
	} else {
		append(&after, ..current)
		append(&after, fmt.tprintf("%d", target))
	}
	label := contained ? "Remove portal cull target" : "Add portal cull target"
	if level_portal_cull_list_commit(portal, current, after[:], label) {
		LEVEL.portal_object_signature = ~u64(0)
		LEVEL.portal_list_signature = ~u64(0)
		if contained {
			level_log(fmt.tprintf("portal: removed entity #%d from portal #%d\n", target, portal), reveal = true)
		} else {
			level_log(fmt.tprintf("portal: added entity #%d to portal #%d\n", target, portal), reveal = true)
		}
	}
}

@(private)
level_portal_add_selected_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	portal, has_portal := level_portal_active_entity()
	if !has_portal {
		level_log("portal: select a Culling Portal first\n", reveal = true)
		return
	}
	fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
	count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
	if !read_ok {
		level_log("portal: could not read the culling portal component\n", reveal = true)
		return
	}
	current := level_portal_cull_list_from_fields(fields_buf[:count])
	selected: [64]u32
	selected_count := level_portal_selected_entities(selected[:])
	after := make([dynamic]string, 0, len(current) + selected_count, context.temp_allocator)
	append(&after, ..current)
	added := 0
	for i in 0 ..< selected_count {
		target := selected[i]
		if target == portal do continue
		if level_portal_entity_is_portal(target) do continue
		if !level_portal_entity_exists(target) do continue
		if level_portal_cull_list_contains_index(after[:], target) do continue
		append(&after, fmt.tprintf("%d", target))
		added += 1
	}
	if added == 0 {
		level_log("portal: no new selected entities to add\n", reveal = true)
		return
	}
	if level_portal_cull_list_commit(portal, current, after[:], "Add portal cull targets") {
		level_log(fmt.tprintf("portal: added %d cull target(s)\n", added), reveal = true)
	}
}

@(private)
level_portal_add_text_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if LEVEL.portal_add_box == 0 do return
	buf: [96]u8
	text := strings.trim_space(level_get_text(LEVEL.portal_add_box, buf[:]))
	if len(text) == 0 do return
	portal, has_portal := level_portal_active_entity()
	if !has_portal {
		level_log("portal: select a Culling Portal first\n", reveal = true)
		return
	}
	target: u32
	found := false
	if parsed, parsed_ok := level_portal_cull_entry_parse(text); parsed_ok && level_portal_entity_exists(parsed) {
		target = parsed
		found = true
	} else if index, ok := Core.engine_mapdb_find_entity(text); ok {
		target = index
		found = true
	}
	if !found {
		level_log(fmt.tprintf("portal: entity '%s' not found\n", text), reveal = true)
		return
	}
	if target == portal || level_portal_entity_is_portal(target) {
		level_log("portal: a portal cannot cull itself or another portal\n", reveal = true)
		return
	}
	fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
	count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
	if !read_ok do return
	current := level_portal_cull_list_from_fields(fields_buf[:count])
	if level_portal_cull_list_contains_index(current, target) {
		level_log("portal: that entity is already in the cull list\n", reveal = true)
		return
	}
	after := make([dynamic]string, 0, len(current) + 1, context.temp_allocator)
	append(&after, ..current)
	append(&after, fmt.tprintf("%d", target))
	if level_portal_cull_list_commit(portal, current, after[:], "Add portal cull target") {
		level_set_text(LEVEL.portal_add_box, "")
		level_log(fmt.tprintf("portal: added entity #%d to the cull list\n", target), reveal = true)
	}
}

@(private)
level_portal_remove_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	index := int(uintptr(user))
	portal, has_portal := level_portal_active_entity()
	if !has_portal do return
	fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
	count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
	if !read_ok do return
	current := level_portal_cull_list_from_fields(fields_buf[:count])
	if index < 0 || index >= len(current) do return
	after := make([dynamic]string, 0, len(current) - 1, context.temp_allocator)
	for entry, i in current {
		if i != index do append(&after, entry)
	}
	if level_portal_cull_list_commit(portal, current, after[:], "Remove portal cull target") {
		level_log("portal: removed cull target\n", reveal = true)
	}
}

@(private)
LEVEL_PORTAL_NOTE_TEXT :: "Targets are culled when this portal leaves the view. Shift-select targets with the portal selected, or add by name/index."
@(private)
LEVEL_PORTAL_OBJECT_NOTE_TEXT :: "Toggle which Culling Portals include this object in their cull lists. Targets are culled when the portal leaves the view."

@(private)
level_portal_step :: proc() {
	portal, has_portal := level_portal_active_entity()
	if has_portal {
		if !LEVEL.portal_auto_valid || LEVEL.portal_auto_entity != portal {
			LEVEL.portal_auto_valid = true
			LEVEL.portal_auto_entity = portal
			ep := EXT.ep
			if ep != nil && ep.api_version >= 26 && ep.select_tool_tab != nil {
				_ = ep.select_tool_tab(
					ep.instance,
					CoreEditor.editor_string("inspector"),
					CoreEditor.editor_string("level_portal"),
				)
			}
		}
	} else {
		LEVEL.portal_auto_valid = false
	}
	if LEVEL.portal_page == 0 do return

	if has_portal {
		if LEVEL.portal_object_mode {
			LEVEL.portal_object_mode = false
			LEVEL.portal_object_entity = 0
			LEVEL.portal_object_signature = ~u64(0)
			LEVEL.portal_selected_entity = 0
			LEVEL.portal_list_signature = ~u64(0)
			level_set_visible(LEVEL.portal_add, true)
			level_set_visible(LEVEL.portal_add_row, true)
			if LEVEL.portal_note != 0 do level_set_text(LEVEL.portal_note, LEVEL_PORTAL_NOTE_TEXT)
			level_portal_clear_container(LEVEL.portal_list)
		}
		fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
		count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
		if !read_ok do return
		entries := level_portal_cull_list_from_fields(fields_buf[:count])
		signature := level_portal_list_signature(portal, entries)
		if signature == LEVEL.portal_list_signature && portal == LEVEL.portal_selected_entity {
			return
		}
		LEVEL.portal_list_signature = signature
		LEVEL.portal_selected_entity = portal
		level_set_enabled(LEVEL.portal_add, true)
		level_portal_rebuild_rows(entries)
		name := level_portal_entity_name(portal)
		portal_label := len(name) > 0 ? name : fmt.tprintf("Entity #%d", portal)
		level_set_text(
			LEVEL.portal_status,
			fmt.tprintf("Culling Portal: %s  |  %d cull target(s)", portal_label, len(entries)),
		)
		return
	}

	object, has_object := level_portal_object_entity()
	if has_object {
		if !LEVEL.portal_object_mode {
			LEVEL.portal_object_mode = true
			LEVEL.portal_selected_entity = 0
			LEVEL.portal_list_signature = ~u64(0)
			LEVEL.portal_object_entity = 0
			LEVEL.portal_object_signature = ~u64(0)
			level_set_visible(LEVEL.portal_add, false)
			level_set_visible(LEVEL.portal_add_row, false)
			if LEVEL.portal_note != 0 do level_set_text(LEVEL.portal_note, LEVEL_PORTAL_OBJECT_NOTE_TEXT)
			level_portal_clear_container(LEVEL.portal_list)
		}
		portals := level_portal_entities_collect(context.temp_allocator)
		signature := level_portal_object_signature(object, portals[:])
		if signature == LEVEL.portal_object_signature && object == LEVEL.portal_object_entity {
			return
		}
		LEVEL.portal_object_entity = object
		LEVEL.portal_object_signature = signature
		level_portal_rebuild_object_rows(object, portals[:])
		member_count := 0
		for portal in portals {
			fields_buf: [LEVEL_PORTAL_MAX_FIELDS]Core.Component_Field_Value
			count, read_ok := level_portal_component_fields_read(portal, fields_buf[:])
			if !read_ok do continue
			entries := level_portal_cull_list_from_fields(fields_buf[:count])
			if level_portal_cull_list_contains_index(entries, object) do member_count += 1
		}
		info: Core.Map_DB_Entity_Info
		entity_name := ""
		static_suffix := ""
		if Core.engine_mapdb_get_entity(object, &info).error == .None {
			if info.name_length > 0 do entity_name = string(info.name[:info.name_length])
			if .Static in info.flags do static_suffix = " [Static]"
		}
		display := len(entity_name) > 0 ? entity_name : fmt.tprintf("Entity #%d", object)
		level_set_text(
			LEVEL.portal_status,
			fmt.tprintf(
				"Selected: %s (#%d)%s  |  %d portal(s)", display, object, static_suffix, member_count,
			),
		)
		return
	}

	if LEVEL.portal_object_mode || LEVEL.portal_selected_entity != 0 ||
	   LEVEL.portal_list_signature != 0 || LEVEL.portal_object_signature != 0 ||
	   LEVEL.portal_object_entity != 0 {
		LEVEL.portal_object_mode = false
		LEVEL.portal_object_entity = 0
		LEVEL.portal_object_signature = ~u64(0)
		LEVEL.portal_selected_entity = 0
		LEVEL.portal_list_signature = ~u64(0)
		level_set_visible(LEVEL.portal_add, false)
		level_set_visible(LEVEL.portal_add_row, false)
		level_set_enabled(LEVEL.portal_add, false)
		level_set_text(LEVEL.portal_status, "Select a Culling Portal or an object.")
		if LEVEL.portal_note != 0 do level_set_text(LEVEL.portal_note, LEVEL_PORTAL_NOTE_TEXT)
		level_portal_clear_container(LEVEL.portal_list)
	}
}

@(private)
level_build_portal_inspector :: proc(parent: u64) {
	LEVEL.portal_status = level_label(
		parent, "level.portal.status", "Select a Culling Portal or an object.", &LEVEL_NOTE_STYLE,
	)
	LEVEL.portal_note = level_label_tip(
		parent, "level.portal.note", LEVEL_PORTAL_NOTE_TEXT,
		&LEVEL_NOTE_STYLE,
		"The cull list is stored on the culling_portal component and is saved with the map.",
	)
	LEVEL.portal_add = level_button_tip(
		parent, "level.portal.add", "Add Selected", &LEVEL_BUTTON_STYLE,
		level_portal_add_selected_pressed, nil,
		"Adds every other selected entity to this portal's cull list. Keep the portal selected and shift-click targets.",
	)
	LEVEL.portal_add_row = level_hbox(parent, "level.portal.add.row", &LEVEL_ROW_STYLE)
	LEVEL.portal_add_box = level_text_box_tip(
		LEVEL.portal_add_row, "level.portal.add.box", "", &LEVEL_TIGHT_FIELD_STYLE, 96,
		"Entity name or index to add to the portal's cull list.",
	)
	LEVEL.portal_add_text = level_button_tip(
		LEVEL.portal_add_row, "level.portal.add.text", "Add", &LEVEL_ROW_BUTTON_STYLE,
		level_portal_add_text_pressed, nil,
		"Adds the named or indexed entity to the portal's cull list.",
	)
	LEVEL.portal_list = level_vbox(parent, "level.portal.list", &LEVEL_BODY_STYLE)
}

@(private)
level_build_portal_page :: proc "c" (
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
	LEVEL.portal_page = panel
	if !level_build_column(
		panel, "level.portal.scroll", 0,
		&LEVEL.portal_scroll, &LEVEL.portal_column, "level.portal.column",
	) {
		return
	}
	level_build_portal_inspector(LEVEL.portal_column)
}
