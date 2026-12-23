// Level authoring undo. Commands are owned here and published to BF_Editor's
// single undo stack through the extension point's external-command bridge.
package BF_Editor_Level

import "base:runtime"
import "core:strings"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
LEVEL_UNDO_TERRAIN_MAX_SAMPLES :: 1 << 18
LEVEL_UNDO_SPLAT_MAX_BYTES :: 1 << 20

@(private)
LEVEL_UNDO_TERRAIN :: struct {
	region_id: u64,
	before:    []f32,
	after:     []f32,
}

@(private)
LEVEL_UNDO_SPLAT :: struct {
	region_id: u64,
	before:    []u8,
	after:     []u8,
}

@(private)
LEVEL_UNDO_TERRAIN_STATE :: struct {
	before: LEVEL_TERRAIN_DOC_SNAPSHOT,
	after:  LEVEL_TERRAIN_DOC_SNAPSHOT,
}

@(private)
LEVEL_UNDO_BRUSH_ADD :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_REMOVE :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_GROUP :: struct {
	before: []LEVEL_BRUSH_STATE,
	after:  []LEVEL_BRUSH_STATE,
}

@(private)
LEVEL_UNDO_BRUSH_ENTRY :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_REMOVE_MANY :: struct {
	entries: []LEVEL_UNDO_BRUSH_ENTRY,
}

@(private)
LEVEL_UNDO_BRUSH_ADD_MANY :: struct {
	entries: []LEVEL_UNDO_BRUSH_ENTRY,
}

// LEVEL_UNDO_BRUSH_REPLACE_ENTRY stores one brush replaced by zero or more
// brushes (clip sides, subtract fragments). Indices are recorded for the
// before and after states because a replacement can change the brush count.
@(private)
LEVEL_UNDO_BRUSH_REPLACE_ENTRY :: struct {
	before_index: int,
	after_index:  int,
	before:       LEVEL_BRUSH,   // owned
	after:        []LEVEL_BRUSH, // owned
}

@(private)
LEVEL_UNDO_BRUSH_REPLACE :: struct {
	entries: []LEVEL_UNDO_BRUSH_REPLACE_ENTRY,
}

@(private)
LEVEL_UNDO_SPLINE_ADD :: struct {
	index:  int,
	spline: LEVEL_SPLINE,
}

@(private)
LEVEL_UNDO_SPLINE_REMOVE :: struct {
	index:  int,
	spline: LEVEL_SPLINE,
}

@(private)
LEVEL_UNDO_SPLINE_EDIT :: struct {
	before: LEVEL_SPLINE,
	after:  LEVEL_SPLINE,
}

// LEVEL_UNDO_SPLINE_SNAPSHOT stores the whole spline and branch lists for
// operations that change multiple splines or network links atomically.
@(private)
LEVEL_UNDO_SPLINE_SNAPSHOT :: struct {
	before:          []LEVEL_SPLINE,
	after:           []LEVEL_SPLINE,
	before_branches: []LEVEL_SPLINE_BRANCH,
	after_branches:  []LEVEL_SPLINE_BRANCH,
}

@(private)
LEVEL_UNDO_PCG_ADD :: struct {
	index:     int,
	generator: LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_REMOVE :: struct {
	index:     int,
	generator: LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_ENTRY :: struct {
	index:     int,
	generator: LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_ADD_MANY :: struct {
	entries: []LEVEL_UNDO_PCG_ENTRY,
}

@(private)
LEVEL_UNDO_PCG_REMOVE_MANY :: struct {
	entries: []LEVEL_UNDO_PCG_ENTRY,
}

@(private)
LEVEL_UNDO_PCG_EDIT :: struct {
	before: LEVEL_PCG_GENERATOR,
	after:  LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_COMMIT :: struct {
	generator_id:     CoreEditor.Level_Object_ID,
	before_committed: []LEVEL_PCG_COMMITTED_ENTITY,
	after_committed:  []LEVEL_PCG_COMMITTED_ENTITY,
	before_overrides: []LEVEL_PCG_OVERRIDE,
	after_overrides:  []LEVEL_PCG_OVERRIDE,
	created:          []LEVEL_PCG_ENTITY_SNAPSHOT,
	removed:          []LEVEL_PCG_ENTITY_SNAPSHOT,
	hooks:            LEVEL_PCG_COMMIT_HOOKS,
}

@(private)
LEVEL_UNDO_PCG_GROUP_ENTRY :: struct {
	before: LEVEL_PCG_GENERATOR,
	after:  LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_GROUP :: struct {
	entries: []LEVEL_UNDO_PCG_GROUP_ENTRY,
}

@(private)
LEVEL_UNDO_PREFAB_ADD :: struct {
	index:    int,
	instance: LEVEL_PREFAB_INSTANCE,
	hooks:    LEVEL_PREFAB_INSTANCE_HOOKS,
}

@(private)
LEVEL_UNDO_PREFAB_REMOVE :: struct {
	index:    int,
	instance: LEVEL_PREFAB_INSTANCE,
	hooks:    LEVEL_PREFAB_INSTANCE_HOOKS,
}

@(private)
LEVEL_UNDO_PREFAB_EDIT :: struct {
	before: LEVEL_PREFAB_INSTANCE,
	after:  LEVEL_PREFAB_INSTANCE,
	hooks:  LEVEL_PREFAB_INSTANCE_HOOKS,
}

@(private)
LEVEL_UNDO_DECALS :: struct {
	before: []Terrain_Decal_Desc,
	after:  []Terrain_Decal_Desc,
}

@(private)
LEVEL_UNDO_SOCKET_ADD :: struct {
	index:  int,
	socket: LEVEL_SOCKET,
}

@(private)
LEVEL_UNDO_SOCKET_REMOVE :: struct {
	index:  int,
	socket: LEVEL_SOCKET,
}

@(private)
LEVEL_UNDO_SOCKET_EDIT :: struct {
	before: LEVEL_SOCKET,
	after:  LEVEL_SOCKET,
}

@(private)
LEVEL_UNDO_LAYERS :: struct {
	before: []LEVEL_LAYER,
	after:  []LEVEL_LAYER,
}

@(private)
LEVEL_UNDO_ENTITY_PARENT :: struct {
	entity_index: u32,
	old_parent:   u32,
	old_has:      bool,
	new_parent:   u32,
	new_has:      bool,
}

@(private)
LEVEL_UNDO_ENTITY_FLAGS :: struct {
	entity_index: u32,
	old_flags:    Core.Map_DB_Entity_Flags,
	new_flags:    Core.Map_DB_Entity_Flags,
}

@(private)
LEVEL_UNDO_ENTITY_COMPONENT :: struct {
	type_key:      string,
	instance_name: string,
	fields:        []Core.Component_Field_Value,
}

@(private)
LEVEL_UNDO_ENTITY_SYSTEM :: struct {
	type_key: string,
	enabled:  bool,
	config:   []Core.Component_Field_Value,
}

@(private)
LEVEL_UNDO_ENTITY_ADD :: struct {
	entity_index:    u32,
	name:            string,
	transform:       Core.Map_DB_Transform,
	has_transform:   bool,
	archetype:       string,
	components:      []LEVEL_UNDO_ENTITY_COMPONENT,
	systems:         []LEVEL_UNDO_ENTITY_SYSTEM,
	has_physics:     bool,
	physics:         Core.Map_DB_Physics,
	physics_shapes:  []Core.Map_DB_Physics_Shape,
	physics_points:  [][3]f32,
}

@(private)
LEVEL_UNDO_PORTAL_CULL_LIST :: struct {
	entity_index: u32,
	before:       []string,
	after:        []string,
}

@(private)
LEVEL_UNDO_COMMAND :: union {
	LEVEL_UNDO_TERRAIN,
	LEVEL_UNDO_TERRAIN_STATE,
	LEVEL_UNDO_SPLAT,
	LEVEL_UNDO_BRUSH_ADD,
	LEVEL_UNDO_BRUSH_REMOVE,
	LEVEL_UNDO_BRUSH_GROUP,
	LEVEL_UNDO_BRUSH_REMOVE_MANY,
	LEVEL_UNDO_BRUSH_ADD_MANY,
	LEVEL_UNDO_BRUSH_REPLACE,
	LEVEL_UNDO_SPLINE_ADD,
	LEVEL_UNDO_SPLINE_REMOVE,
	LEVEL_UNDO_SPLINE_EDIT,
	LEVEL_UNDO_SPLINE_SNAPSHOT,
	LEVEL_UNDO_PCG_ADD,
	LEVEL_UNDO_PCG_REMOVE,
	LEVEL_UNDO_PCG_ADD_MANY,
	LEVEL_UNDO_PCG_REMOVE_MANY,
	LEVEL_UNDO_PCG_EDIT,
	LEVEL_UNDO_PCG_COMMIT,
	LEVEL_UNDO_PCG_GROUP,
	LEVEL_UNDO_PREFAB_ADD,
	LEVEL_UNDO_PREFAB_REMOVE,
	LEVEL_UNDO_PREFAB_EDIT,
	LEVEL_UNDO_DECALS,
	LEVEL_UNDO_SOCKET_ADD,
	LEVEL_UNDO_SOCKET_REMOVE,
	LEVEL_UNDO_SOCKET_EDIT,
	LEVEL_UNDO_LAYERS,
	LEVEL_UNDO_ENTITY_PARENT,
	LEVEL_UNDO_ENTITY_FLAGS,
	LEVEL_UNDO_ENTITY_ADD,
	LEVEL_UNDO_PORTAL_CULL_LIST,
}

@(private)
level_undo_copy_f32 :: proc(src: []f32, allocator := context.allocator) -> []f32 {
	if len(src) == 0 do return nil
	out := make([]f32, len(src), allocator)
	copy(out, src)
	return out
}

@(private)
level_undo_copy_u8 :: proc(src: []u8, allocator := context.allocator) -> []u8 {
	if len(src) == 0 do return nil
	out := make([]u8, len(src), allocator)
	copy(out, src)
	return out
}

@(private)
level_brush_clone :: proc(src: ^LEVEL_BRUSH, allocator := context.allocator) -> LEVEL_BRUSH {
	out := src^
	if len(src.texture) > 0 do out.texture = strings.clone(src.texture, allocator)
	if len(src.source) > 0 do out.source = strings.clone(src.source, allocator)
	if len(src.planes) > 0 {
		out.planes = make([]LEVEL_PLANE, len(src.planes), allocator)
		copy(out.planes, src.planes)
	}
	out.faces, out.face_vertices = level_brush_faces_clone(src, allocator)
	return out
}

@(private)
level_brush_insert_copy :: proc(
	surface: ^LEVEL_SURFACE,
	index: int,
	src: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> bool {
	if index < 0 || index > len(surface.brushes) do return false
	level_surface_init(surface, allocator)
	append(&surface.brushes, LEVEL_BRUSH{})
	for i := len(surface.brushes) - 1; i > index; i -= 1 {
		surface.brushes[i] = surface.brushes[i - 1]
	}
	surface.brushes[index] = level_brush_clone(src, allocator)
	return true
}

@(private)
level_undo_free_brush_states :: proc(states: []LEVEL_BRUSH_STATE) {
	for &state in states do level_brush_state_free(&state, EXT.allocator)
	if states != nil do delete(states, EXT.allocator)
}

@(private)
level_undo_command_free :: proc(command: ^LEVEL_UNDO_COMMAND) {
	if command == nil do return
	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		if c.before != nil do delete(c.before, EXT.allocator)
		if c.after != nil do delete(c.after, EXT.allocator)
	case LEVEL_UNDO_TERRAIN_STATE:
		level_terrain_doc_snapshot_free(&c.before, EXT.allocator)
		level_terrain_doc_snapshot_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_SPLAT:
		if c.before != nil do delete(c.before, EXT.allocator)
		if c.after != nil do delete(c.after, EXT.allocator)
	case LEVEL_UNDO_BRUSH_ADD:
		level_brush_free(&c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REMOVE:
		level_brush_free(&c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		level_undo_free_brush_states(c.before)
		level_undo_free_brush_states(c.after)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		for &entry in c.entries do level_brush_free(&entry.brush, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		for &entry in c.entries do level_brush_free(&entry.brush, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REPLACE:
		for &entry in c.entries {
			level_brush_free(&entry.before, EXT.allocator)
			for &brush in entry.after do level_brush_free(&brush, EXT.allocator)
			if entry.after != nil do delete(entry.after, EXT.allocator)
		}
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_SPLINE_ADD:
		level_spline_free(&c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		level_spline_free(&c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		level_spline_free(&c.before, EXT.allocator)
		level_spline_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_SPLINE_SNAPSHOT:
		level_spline_free_list(c.before, EXT.allocator)
		level_spline_free_list(c.after, EXT.allocator)
		level_spline_branch_free_list(c.before_branches, EXT.allocator)
		level_spline_branch_free_list(c.after_branches, EXT.allocator)
	case LEVEL_UNDO_PCG_ADD:
		level_pcg_generator_free(&c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		level_pcg_generator_free(&c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_ADD_MANY:
		for &entry in c.entries do level_pcg_generator_free(&entry.generator, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE_MANY:
		for &entry in c.entries do level_pcg_generator_free(&entry.generator, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_PCG_EDIT:
		level_pcg_generator_free(&c.before, EXT.allocator)
		level_pcg_generator_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_PCG_COMMIT:
		if c.before_committed != nil do delete(c.before_committed, EXT.allocator)
		if c.after_committed != nil do delete(c.after_committed, EXT.allocator)
		if c.before_overrides != nil do delete(c.before_overrides, EXT.allocator)
		if c.after_overrides != nil do delete(c.after_overrides, EXT.allocator)
		for &snapshot in c.created do level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
		if c.created != nil do delete(c.created, EXT.allocator)
		for &snapshot in c.removed do level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
		if c.removed != nil do delete(c.removed, EXT.allocator)
	case LEVEL_UNDO_PCG_GROUP:
		for &entry in c.entries {
			level_pcg_generator_free(&entry.before, EXT.allocator)
			level_pcg_generator_free(&entry.after, EXT.allocator)
		}
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_PREFAB_ADD:
		level_prefab_instance_free(&c.instance, EXT.allocator)
	case LEVEL_UNDO_PREFAB_REMOVE:
		level_prefab_instance_free(&c.instance, EXT.allocator)
	case LEVEL_UNDO_PREFAB_EDIT:
		level_prefab_instance_free(&c.before, EXT.allocator)
		level_prefab_instance_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_DECALS:
		level_decals_free_list(c.before, EXT.allocator)
		level_decals_free_list(c.after, EXT.allocator)
	case LEVEL_UNDO_SOCKET_ADD:
		level_socket_free(&c.socket, EXT.allocator)
	case LEVEL_UNDO_SOCKET_REMOVE:
		level_socket_free(&c.socket, EXT.allocator)
	case LEVEL_UNDO_SOCKET_EDIT:
		level_socket_free(&c.before, EXT.allocator)
		level_socket_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_LAYERS:
		level_layers_free_list(c.before, EXT.allocator)
		level_layers_free_list(c.after, EXT.allocator)
	case LEVEL_UNDO_ENTITY_PARENT:
	case LEVEL_UNDO_ENTITY_FLAGS:
	case LEVEL_UNDO_ENTITY_ADD:
		level_undo_entity_add_free(&c, EXT.allocator)
	case LEVEL_UNDO_PORTAL_CULL_LIST:
		level_portal_cull_list_free(c.before, EXT.allocator)
		level_portal_cull_list_free(c.after, EXT.allocator)
	}
	free(command, EXT.allocator)
}

@(private)
level_undo_entity_add_free :: proc(c: ^LEVEL_UNDO_ENTITY_ADD, allocator := context.allocator) {
	if c == nil do return
	if len(c.name) > 0 do delete(c.name, allocator)
	if len(c.archetype) > 0 do delete(c.archetype, allocator)
	for &component in c.components {
		if len(component.type_key) > 0 do delete(component.type_key, allocator)
		if len(component.instance_name) > 0 do delete(component.instance_name, allocator)
		Core.component_field_values_destroy(component.fields, allocator)
	}
	if c.components != nil do delete(c.components, allocator)
	for &system in c.systems {
		if len(system.type_key) > 0 do delete(system.type_key, allocator)
		Core.component_field_values_destroy(system.config, allocator)
	}
	if c.systems != nil do delete(c.systems, allocator)
	Core.map_db_physics_shapes_destroy(c.physics_shapes, c.physics_points, allocator)
	c^ = {}
}

@(private)
level_undo_entity_add_desc :: proc(c: ^LEVEL_UNDO_ENTITY_ADD) -> Core.Map_DB_Entity_Desc {
	return Core.Map_DB_Entity_Desc {
		name          = c.name,
		has_transform = c.has_transform,
		transform     = c.transform,
		has_physics   = c.has_physics,
		physics       = c.physics,
		physics_shapes      = len(c.physics_shapes) > 0 ? raw_data(c.physics_shapes) : nil,
		physics_shape_count = u32(len(c.physics_shapes)),
		physics_points      = len(c.physics_points) > 0 ? raw_data(c.physics_points) : nil,
		physics_point_count = u32(len(c.physics_points)),
	}
}

@(private)
level_undo_entity_add_apply :: proc(c: ^LEVEL_UNDO_ENTITY_ADD) -> bool {
	svc := EXT.mapdb
	if svc == nil || svc.add_entity_at == nil do return false
	if svc.add_entity_at(c.entity_index, level_undo_entity_add_desc(c)).error != .None do return false
	if len(c.archetype) > 0 && svc.set_entity_archetype != nil {
		_ = svc.set_entity_archetype(c.entity_index, c.archetype)
	}
	for component in c.components {
		if svc.set_component == nil do continue
		fields: [^]Core.Component_Field_Value
		if len(component.fields) > 0 do fields = raw_data(component.fields)
		_ = svc.set_component(
			c.entity_index, component.type_key, component.instance_name,
			fields, u32(len(component.fields)),
		)
	}
	for system in c.systems {
		if svc.set_system_attachment == nil do continue
		config: [^]Core.Component_Field_Value
		if len(system.config) > 0 do config = raw_data(system.config)
		_ = svc.set_system_attachment(
			c.entity_index, system.type_key, system.enabled,
			config, u32(len(system.config)),
		)
	}
	return true
}

@(private)
level_undo_entity_add_remove :: proc(c: ^LEVEL_UNDO_ENTITY_ADD) -> bool {
	svc := EXT.mapdb
	if svc == nil || svc.remove_entity == nil do return false
	return svc.remove_entity(c.entity_index).error == .None
}

@(private)
LEVEL_ENTITY_PARENT_HOOK :: proc(
	entity: u32,
	parent: u32,
	has_parent: bool,
) -> Core.Map_DB_Service_Result

@(private)
LEVEL_ENTITY_PARENT_HOOK_VALUE: LEVEL_ENTITY_PARENT_HOOK

@(private)
level_entity_parent_apply :: proc(
	entity: u32,
	parent: u32,
	has_parent: bool,
) -> Core.Map_DB_Service_Result {
	if hook := LEVEL_ENTITY_PARENT_HOOK_VALUE; hook != nil {
		return hook(entity, parent, has_parent)
	}
	return Core.engine_mapdb_set_entity_parent(entity, parent, has_parent)
}

@(private)
level_undo_push_entity_parent :: proc(
	entity: u32,
	old_parent: u32,
	old_has: bool,
	new_parent: u32,
	new_has: bool,
	label := "Reparent entity",
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_ENTITY_PARENT {
		entity_index = entity,
		old_parent   = old_parent,
		old_has      = old_has,
		new_parent   = new_parent,
		new_has      = new_has,
	}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_entity_flags :: proc(
	entity: u32,
	old_flags, new_flags: Core.Map_DB_Entity_Flags,
	label := "Toggle visibility",
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_ENTITY_FLAGS {
		entity_index = entity,
		old_flags    = old_flags,
		new_flags    = new_flags,
	}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_entity_add :: proc(data: LEVEL_UNDO_ENTITY_ADD, label := "Add entity") -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_ENTITY_ADD(data)
	return level_undo_push(command, label)
}

@(private)
level_undo_push :: proc(command: ^LEVEL_UNDO_COMMAND, label: string) -> bool {
	ep := EXT.ep
	if ep == nil || ep.api_version < 11 {
		level_undo_command_free(command)
		return false
	}
	if !CoreEditor.editor_push_external_command(
		ep, rawptr(&EXT), rawptr(command), label,
		level_undo_apply, level_undo_revert, level_undo_drop,
	) {
		level_undo_command_free(command)
		return false
	}
	return true
}

@(private)
level_undo_push_decals :: proc(
	before, after: []Terrain_Decal_Desc,
	label := "Edit decals",
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_DECALS{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_socket_add :: proc(index: int) -> bool {
	sockets := &LEVEL_DOC_VALUE.sockets
	if index < 0 || index >= len(sockets^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SOCKET_ADD {
		index  = index,
		socket = level_socket_clone(&sockets^[index], EXT.allocator),
	}
	return level_undo_push(command, "Add socket")
}

@(private)
level_undo_push_socket_remove :: proc(index: int, socket: LEVEL_SOCKET) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SOCKET_REMOVE{index = index, socket = socket}
	return level_undo_push(command, "Delete socket")
}

@(private)
level_undo_push_socket_edit :: proc(
	before, after: LEVEL_SOCKET,
	label := "Edit socket",
) -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_socket_free(&before_local, EXT.allocator)
		level_socket_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SOCKET_EDIT{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_layers :: proc(
	before, after: []LEVEL_LAYER,
	label := "Edit layers",
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_LAYERS{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_capture_terrain_state :: proc() -> (snapshot: LEVEL_TERRAIN_DOC_SNAPSHOT, ok: bool) {
	snapshot, ok = level_terrain_doc_snapshot_capture(EXT.allocator)
	if !ok {
		level_log("authoring: terrain is too large or tiled for undo; operation not recorded\n")
	}
	return snapshot, ok
}

@(private)
level_undo_push_terrain_state :: proc(
	before: LEVEL_TERRAIN_DOC_SNAPSHOT,
	label: string,
) -> bool {
	after, captured := level_terrain_doc_snapshot_capture(EXT.allocator)
	if !captured {
		before_local := before
		level_terrain_doc_snapshot_free(&before_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_TERRAIN_STATE{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_terrain :: proc(
	before, after: []f32,
	region_id: u64,
	label := "Sculpt terrain",
) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		if before != nil do delete(before, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_TERRAIN{region_id = region_id, before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_splat :: proc(
	before, after: []u8,
	region_id: u64,
	label := "Paint splat",
) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		if before != nil do delete(before, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLAT{region_id = region_id, before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_brush_add :: proc(index: int) -> bool {
	surface := &LEVEL_DOC_VALUE.surface
	if index < 0 || index >= len(surface.brushes) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_ADD {
		index = index,
		brush = level_brush_clone(&surface.brushes[index], EXT.allocator),
	}
	return level_undo_push(command, "Add primitive")
}

@(private)
level_undo_push_brush_remove :: proc(index: int) -> bool {
	surface := &LEVEL_DOC_VALUE.surface
	if index < 0 || index >= len(surface.brushes) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REMOVE {
		index = index,
		brush = level_brush_clone(&surface.brushes[index], EXT.allocator),
	}
	return level_undo_push(command, "Delete primitive")
}

@(private)
level_undo_push_brush_group :: proc(
	before, after: []LEVEL_BRUSH_STATE, label := "Transform primitives",
) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		level_undo_free_brush_states(before)
		level_undo_free_brush_states(after)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_GROUP{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_brush_remove_many :: proc(entries: []LEVEL_UNDO_BRUSH_ENTRY) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REMOVE_MANY{entries = entries}
	return level_undo_push(command, "Delete primitives")
}

@(private)
level_undo_push_brush_add_many :: proc(
	entries: []LEVEL_UNDO_BRUSH_ENTRY,
	label := "Duplicate primitives",
) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_ADD_MANY{entries = entries}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_brush_replace :: proc(
	entries: []LEVEL_UNDO_BRUSH_REPLACE_ENTRY, label: string,
) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REPLACE{entries = entries}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_spline_add :: proc(index: int) -> bool {
	splines := &LEVEL_DOC_VALUE.splines
	if index < 0 || index >= len(splines^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_ADD {
		index = index,
		spline = level_spline_clone(&splines^[index], EXT.allocator),
	}
	return level_undo_push(command, "Add spline")
}

@(private)
level_undo_push_spline_remove :: proc(index: int) -> bool {
	splines := &LEVEL_DOC_VALUE.splines
	if index < 0 || index >= len(splines^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_REMOVE {
		index = index,
		spline = level_spline_clone(&splines^[index], EXT.allocator),
	}
	return level_undo_push(command, "Delete spline")
}

@(private)
level_undo_push_spline_edit :: proc(before, after: LEVEL_SPLINE, label := "Edit spline") -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_spline_free(&before_local, EXT.allocator)
		level_spline_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_EDIT{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_spline_clone_list :: proc(src: []LEVEL_SPLINE, allocator := context.allocator) -> []LEVEL_SPLINE {
	if len(src) == 0 do return nil
	out := make([]LEVEL_SPLINE, len(src), allocator)
	for &spline, index in src do out[index] = level_spline_clone(&spline, allocator)
	return out
}

@(private)
level_spline_free_list :: proc(list: []LEVEL_SPLINE, allocator := context.allocator) {
	if list == nil do return
	for &spline in list do level_spline_free(&spline, allocator)
	delete(list, allocator)
}

@(private)
level_spline_branch_lists_equal :: proc(a, b: []LEVEL_SPLINE_BRANCH) -> bool {
	if len(a) != len(b) do return false
	for branch, index in a {
		other := b[index]
		if branch.id != other.id || branch.from_spline != other.from_spline ||
		   branch.from_point != other.from_point || branch.to_spline != other.to_spline ||
		   branch.to_point != other.to_point {
			return false
		}
	}
	return true
}

@(private)
level_spline_lists_equal :: proc(a, b: []LEVEL_SPLINE) -> bool {
	if len(a) != len(b) do return false
	for &spline, index in a {
		if !level_spline_state_equal(spline, b[index]) do return false
	}
	return true
}

@(private)
level_spline_replace_all :: proc(
	source: []LEVEL_SPLINE,
	branches: []LEVEL_SPLINE_BRANCH,
) -> bool {
	next := make([dynamic]LEVEL_SPLINE, 0, len(source), EXT.allocator)
	for &spline in source do append(&next, level_spline_clone(&spline, EXT.allocator))
	next_branches := make([dynamic]LEVEL_SPLINE_BRANCH, 0, len(branches), EXT.allocator)
	for branch in branches do append(&next_branches, branch)
	level_spline_clear(&LEVEL_DOC_VALUE.splines, EXT.allocator)
	LEVEL_DOC_VALUE.splines = next
	level_spline_branches_clear(&LEVEL_DOC_VALUE.spline_branches)
	LEVEL_DOC_VALUE.spline_branches = next_branches
	level_touch_authoring()
	return true
}

@(private)
level_undo_push_spline_snapshot :: proc(
	before, after: []LEVEL_SPLINE,
	before_branches, after_branches: []LEVEL_SPLINE_BRANCH,
	label: string,
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_SNAPSHOT{
		before          = before,
		after           = after,
		before_branches = before_branches,
		after_branches  = after_branches,
	}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_pcg_add :: proc(index: int) -> bool {
	generators := &LEVEL_DOC_VALUE.generators
	if index < 0 || index >= len(generators^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_ADD {
		index = index,
		generator = level_pcg_generator_clone(&generators^[index], EXT.allocator),
	}
	return level_undo_push(command, "Add PCG generator")
}

@(private)
level_undo_push_pcg_remove :: proc(index: int, generator: LEVEL_PCG_GENERATOR) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_REMOVE{index = index, generator = generator}
	return level_undo_push(command, "Delete PCG generator")
}

@(private)
level_undo_push_pcg_add_many :: proc(
	entries: []LEVEL_UNDO_PCG_ENTRY,
	label := "Duplicate PCG generators",
) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_ADD_MANY{entries = entries}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_pcg_remove_many :: proc(entries: []LEVEL_UNDO_PCG_ENTRY) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_REMOVE_MANY{entries = entries}
	return level_undo_push(command, "Delete PCG generators")
}

@(private)
level_undo_push_pcg_edit :: proc(
	before: LEVEL_PCG_GENERATOR,
	after: LEVEL_PCG_GENERATOR,
	label := "Edit PCG generator",
) -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_pcg_generator_free(&before_local, EXT.allocator)
		level_pcg_generator_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_EDIT{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_pcg_commit :: proc(
	generator_id: CoreEditor.Level_Object_ID,
	before_committed, after_committed: []LEVEL_PCG_COMMITTED_ENTITY,
	before_overrides, after_overrides: []LEVEL_PCG_OVERRIDE,
	created, removed: []LEVEL_PCG_ENTITY_SNAPSHOT,
	hooks: LEVEL_PCG_COMMIT_HOOKS,
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_COMMIT {
		generator_id     = generator_id,
		before_committed = before_committed,
		after_committed  = after_committed,
		before_overrides = before_overrides,
		after_overrides  = after_overrides,
		created          = created,
		removed          = removed,
		hooks            = hooks,
	}
	return level_undo_push(command, "Commit PCG generator")
}

@(private)
level_undo_push_pcg_group :: proc(
	before, after: []LEVEL_PCG_GENERATOR,
	label := "Transform PCG generators",
) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		for &generator in before do level_pcg_generator_free(&generator, EXT.allocator)
		for &generator in after do level_pcg_generator_free(&generator, EXT.allocator)
		if before != nil do delete(before, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		return false
	}
	entries := make([]LEVEL_UNDO_PCG_GROUP_ENTRY, len(before), EXT.allocator)
	for generator, i in before {
		entries[i] = LEVEL_UNDO_PCG_GROUP_ENTRY{before = generator, after = after[i]}
	}
	delete(before, EXT.allocator)
	delete(after, EXT.allocator)
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_GROUP{entries = entries}
	return level_undo_push(command, label)
}

@(private)
level_undo_pcg_commit_spawn :: proc(
	hooks: LEVEL_PCG_COMMIT_HOOKS,
	snapshot: ^LEVEL_PCG_ENTITY_SNAPSHOT,
) -> (entity_index: u32, ok: bool) {
	desc := level_pcg_entity_snapshot_desc(snapshot)
	spawned_index := u32(0)
	spawned := false
	if hooks.spawn_at != nil {
		if hooks.spawn_at(hooks.user, snapshot.entity_index, desc).error == .None {
			spawned_index = snapshot.entity_index
			spawned = true
		}
	}
	if !spawned && hooks.spawn != nil {
		result, index := hooks.spawn(hooks.user, desc)
		if result.error == .None {
			spawned_index = index
			spawned = true
		}
	}
	if !spawned do return 0, false
	if len(snapshot.archetype) > 0 {
		if hooks.set_archetype == nil ||
		   hooks.set_archetype(hooks.user, spawned_index, snapshot.archetype).error != .None {
			if hooks.remove != nil do _ = hooks.remove(hooks.user, spawned_index)
			return 0, false
		}
	}
	return spawned_index, true
}

@(private)
level_undo_pcg_commit_apply_state :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	committed: []LEVEL_PCG_COMMITTED_ENTITY,
	overrides: []LEVEL_PCG_OVERRIDE,
) {
	if generator.committed != nil do delete(generator.committed)
	generator.committed = nil
	if len(committed) > 0 {
		generator.committed = make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(committed), EXT.allocator)
		for entry in committed do append(&generator.committed, entry)
	}
	if generator.overrides != nil do delete(generator.overrides)
	generator.overrides = nil
	if len(overrides) > 0 {
		generator.overrides = make([dynamic]LEVEL_PCG_OVERRIDE, 0, len(overrides), EXT.allocator)
		for entry in overrides do append(&generator.overrides, entry)
	}
}

@(private)
level_undo_push_prefab_add :: proc(
	index: int,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> bool {
	instances := &LEVEL_DOC_VALUE.prefabs
	if index < 0 || index >= len(instances^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PREFAB_ADD {
		index    = index,
		instance = level_prefab_instance_clone(&instances^[index], EXT.allocator),
		hooks    = level_prefab_instance_resolve_hooks(hooks_arg),
	}
	return level_undo_push(command, "Place prefab")
}

@(private)
level_undo_push_prefab_remove :: proc(
	index: int,
	instance: LEVEL_PREFAB_INSTANCE,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PREFAB_REMOVE {
		index    = index,
		instance = instance,
		hooks    = level_prefab_instance_resolve_hooks(hooks_arg),
	}
	return level_undo_push(command, "Delete prefab")
}

@(private)
level_undo_push_prefab_edit :: proc(
	before, after: LEVEL_PREFAB_INSTANCE,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
	label := "Edit prefab instance",
) -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_prefab_instance_free(&before_local, EXT.allocator)
		level_prefab_instance_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PREFAB_EDIT {
		before = before,
		after  = after,
		hooks  = level_prefab_instance_resolve_hooks(hooks_arg),
	}
	return level_undo_push(command, label)
}

@(private)
level_prefab_instance_insert_at :: proc(
	index: int,
	instance: LEVEL_PREFAB_INSTANCE,
	allocator := context.allocator,
) -> bool {
	instances := &LEVEL_DOC_VALUE.prefabs
	if instances^ == nil do instances^ = make([dynamic]LEVEL_PREFAB_INSTANCE, 0, 4, allocator)
	if index < 0 do return false
	insert_index := index
	if insert_index > len(instances^) do insert_index = len(instances^)
	append(instances, LEVEL_PREFAB_INSTANCE{})
	for i := len(instances^) - 1; i > insert_index; i -= 1 {
		instances^[i] = instances^[i - 1]
	}
	instances^[insert_index] = instance
	level_touch_authoring()
	return true
}

@(private)
level_prefab_instance_revive_for_undo :: proc(
	command_instance: ^LEVEL_PREFAB_INSTANCE,
	hooks: ^LEVEL_PREFAB_INSTANCE_HOOKS,
) -> (instance: LEVEL_PREFAB_INSTANCE, ok: bool) {
	instance = level_prefab_instance_clone(command_instance, EXT.allocator)
	if level_prefab_instance_spawn(&instance, hooks) != .None {
		level_prefab_instance_free(&instance, EXT.allocator)
		return {}, false
	}
	return instance, true
}

@(private)
level_undo_prefab_insert_command :: proc(
	index: ^int,
	command_instance: ^LEVEL_PREFAB_INSTANCE,
	hooks: ^LEVEL_PREFAB_INSTANCE_HOOKS,
) -> bool {
	instance, ok := level_prefab_instance_revive_for_undo(command_instance, hooks)
	if !ok do return false
	if !level_prefab_instance_insert_at(index^, instance, EXT.allocator) {
		level_prefab_instance_free(&instance, EXT.allocator)
		return false
	}
	inserted_index := level_prefab_instance_index_by_id(instance.id)
	if inserted_index < 0 do return false
	level_prefab_instance_free(command_instance, EXT.allocator)
	command_instance^ = level_prefab_instance_clone(&LEVEL_DOC_VALUE.prefabs[inserted_index], EXT.allocator)
	return true
}

@(private)
level_undo_prefab_remove_command :: proc(
	command_instance: ^LEVEL_PREFAB_INSTANCE,
	hooks: ^LEVEL_PREFAB_INSTANCE_HOOKS,
) -> bool {
	index := level_prefab_instance_index_by_id(command_instance.id)
	if index < 0 do return false
	instances := &LEVEL_DOC_VALUE.prefabs
	_ = level_prefab_instance_remove_mapping_entities(
		instances^[index].entities[:], command_instance.id, hooks^,
	)
	level_prefab_instance_free(&instances^[index], EXT.allocator)
	ordered_remove(instances, index)
	if LEVEL.selected_prefab_id == command_instance.id do level_prefab_selection_clear()
	level_touch_authoring()
	return true
}

@(private)
level_prefab_instance_apply_edit :: proc(
	command_instance: ^LEVEL_PREFAB_INSTANCE,
	old_transform, new_transform: Core.Map_DB_Transform,
	hooks: LEVEL_PREFAB_INSTANCE_HOOKS,
) -> bool {
	index := level_prefab_instance_index_by_id(command_instance.id)
	if index < 0 do return false
	live := &LEVEL_DOC_VALUE.prefabs[index]
	if !level_prefab_instance_overrides_equal(live, command_instance) {
		hooks_local := hooks
		_ = level_prefab_instance_remove_mapping_entities(
			live.entities[:], command_instance.id, hooks_local,
		)
		next := level_prefab_instance_clone(command_instance, EXT.allocator)
		level_prefab_instance_free(live, EXT.allocator)
		live^ = next
		spawn_hooks := hooks
		return level_prefab_instance_spawn(live, &spawn_hooks) == .None
	}
	view := live^
	hooks_local := hooks
	_ = level_prefab_instance_apply_transform_delta(&view, old_transform, new_transform, &hooks_local)
	next := level_prefab_instance_clone(command_instance, EXT.allocator)
	if next.entities != nil do delete(next.entities)
	next.entities = live.entities
	live.entities = nil
	level_prefab_instance_free(live, EXT.allocator)
	live^ = next
	level_touch_authoring()
	return true
}

@(private)
level_spline_insert_copy :: proc(
	splines: ^[dynamic]LEVEL_SPLINE,
	index: int,
	src: ^LEVEL_SPLINE,
	allocator := context.allocator,
) -> bool {
	if splines == nil || src == nil do return false
	if splines^ == nil do splines^ = make([dynamic]LEVEL_SPLINE, 0, 4, allocator)
	if index < 0 do return false
	insert_index := index
	if insert_index > len(splines^) do insert_index = len(splines^)
	append(splines, LEVEL_SPLINE{})
	for i := len(splines^) - 1; i > insert_index; i -= 1 {
		splines^[i] = splines^[i - 1]
	}
	splines^[insert_index] = level_spline_clone(src, allocator)
	level_touch_authoring()
	return true
}

@(private)
level_spline_remove_at :: proc(
	splines: ^[dynamic]LEVEL_SPLINE,
	index: int,
	allocator := context.allocator,
) -> bool {
	if splines == nil || index < 0 || index >= len(splines^) do return false
	level_spline_free(&splines^[index], allocator)
	ordered_remove(splines, index)
	level_touch_authoring()
	return true
}

@(private)
level_spline_replace_with_clone :: proc(
	id: CoreEditor.Level_Object_ID,
	source: ^LEVEL_SPLINE,
) -> bool {
	index := level_spline_index_by_id(id)
	if index < 0 do return false
	splines := &LEVEL_DOC_VALUE.splines
	level_spline_free(&splines^[index], EXT.allocator)
	splines^[index] = level_spline_clone(source, EXT.allocator)
	level_touch_authoring()
	return true
}

// level_brush_replace_span replaces `remove_count` brushes at `index` with
// clones of `inserts`. The caller keeps ownership of `inserts`.
@(private)
level_brush_replace_span :: proc(
	surface: ^LEVEL_SURFACE,
	index, remove_count: int,
	inserts: []LEVEL_BRUSH,
	allocator := context.allocator,
) -> bool {
	if index < 0 || remove_count < 0 || index + remove_count > len(surface.brushes) {
		return false
	}
	next := make([dynamic]LEVEL_BRUSH, 0, len(surface.brushes) - remove_count + len(inserts), allocator)
	for i in 0 ..< index do append(&next, surface.brushes[i])
	for &brush in inserts do append(&next, level_brush_clone(&brush, allocator))
	for i in index + remove_count ..< len(surface.brushes) do append(&next, surface.brushes[i])
	for i in index ..< index + remove_count do level_brush_free(&surface.brushes[i], allocator)
	delete(surface.brushes)
	surface.brushes = next
	return true
}

@(private)
level_undo_apply_brush_states :: proc(states: []LEVEL_BRUSH_STATE) -> bool {
	if len(states) == 0 do return false
	applied := 0
	for state in states {
		index := level_brush_index_by_id(state.id)
		if index < 0 do continue
		level_brush_state_apply(&LEVEL_DOC_VALUE.surface.brushes[index], state, EXT.allocator)
		applied += 1
	}
	if applied == 0 do return false
	level_touch_authoring()
	return true
}

@(private)
level_undo_apply :: proc "c" (user: rawptr) -> bool {
	context = runtime.default_context()
	command := cast(^LEVEL_UNDO_COMMAND)user
	if command == nil do return false

	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		terrain := level_terrain_region_by_id(c.region_id)
		if terrain == nil || terrain.heights == nil || len(terrain.heights) != len(c.after) do return false
		copy(terrain.heights, c.after)
		level_terrain_deltas_from_heights(terrain)
		terrain.revision += 1
		level_touch_authoring()
		return true
	case LEVEL_UNDO_TERRAIN_STATE:
		return level_terrain_doc_snapshot_apply(c.after, EXT.allocator)
	case LEVEL_UNDO_SPLAT:
		terrain := level_terrain_region_by_id(c.region_id)
		if terrain == nil do return false
		splat := &terrain.splat
		if splat.texels == nil || len(splat.texels) != len(c.after) do return false
		copy(splat.texels, c.after)
		level_splat_touch(splat)
		return true
	case LEVEL_UNDO_BRUSH_ADD:
		return level_brush_insert_copy(&LEVEL_DOC_VALUE.surface, c.index, &c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REMOVE:
		return level_brush_remove(&LEVEL_DOC_VALUE.surface, c.index, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		return level_undo_apply_brush_states(c.after)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		removed := 0
		for entry in c.entries {
			index := level_brush_index_by_id(entry.brush.id)
			if index >= 0 && level_brush_remove(&LEVEL_DOC_VALUE.surface, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		added := 0
		for &entry in c.entries {
			if level_brush_insert_copy(
				&LEVEL_DOC_VALUE.surface, entry.index, &entry.brush, EXT.allocator,
			) {
				added += 1
			}
		}
		if added > 0 do level_touch_authoring()
		return added > 0
	case LEVEL_UNDO_BRUSH_REPLACE:
		surface := &LEVEL_DOC_VALUE.surface
		for entry in c.entries {
			if entry.before_index < 0 || entry.before_index >= len(surface.brushes) do return false
			if surface.brushes[entry.before_index].id != entry.before.id do return false
		}
		for index := len(c.entries) - 1; index >= 0; index -= 1 {
			entry := c.entries[index]
			if !level_brush_replace_span(
				surface, entry.before_index, 1, entry.after, EXT.allocator,
			) {
				return false
			}
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLINE_ADD:
		return level_spline_insert_copy(&LEVEL_DOC_VALUE.splines, c.index, &c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		index := level_spline_index_by_id(c.spline.id)
		return level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		return level_spline_replace_with_clone(c.before.id, &c.after)
	case LEVEL_UNDO_SPLINE_SNAPSHOT:
		return level_spline_replace_all(c.after, c.after_branches)
	case LEVEL_UNDO_PCG_ADD:
		return level_pcg_generator_insert_copy(&LEVEL_DOC_VALUE.generators, c.index, &c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		index := level_pcg_generator_index_by_id(c.generator.id)
		return level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator)
	case LEVEL_UNDO_PCG_ADD_MANY:
		added := 0
		for &entry in c.entries {
			if level_pcg_generator_insert_copy(
				&LEVEL_DOC_VALUE.generators, entry.index, &entry.generator, EXT.allocator,
			) {
				added += 1
			}
		}
		return added > 0
	case LEVEL_UNDO_PCG_REMOVE_MANY:
		removed := 0
		for &entry in c.entries {
			index := level_pcg_generator_index_by_id(entry.generator.id)
			if index >= 0 && level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_PCG_EDIT:
		return level_pcg_generator_replace_with_clone(c.before.id, &c.after)
	case LEVEL_UNDO_PCG_COMMIT:
		index := level_pcg_generator_index_by_id(c.generator_id)
		if index < 0 do return false
		generator := &LEVEL_DOC_VALUE.generators[index]
		for &snapshot in c.removed {
			if c.hooks.remove != nil {
				if c.hooks.remove(c.hooks.user, snapshot.entity_index).error != .None do return false
			}
		}
		for &snapshot in c.created {
			new_index, spawned := level_undo_pcg_commit_spawn(c.hooks, &snapshot)
			if !spawned do return false
			snapshot.entity_index = new_index
			for &entry in c.after_committed {
				if entry.stable_id == snapshot.stable_id do entry.entity_index = new_index
			}
		}
		level_undo_pcg_commit_apply_state(generator, c.after_committed, c.after_overrides)
		level_touch_authoring()
		return true
	case LEVEL_UNDO_PCG_GROUP:
		for &entry in c.entries {
			if !level_pcg_generator_replace_with_clone(entry.after.id, &entry.after) do return false
		}
		return true
	case LEVEL_UNDO_PREFAB_ADD:
		return level_undo_prefab_insert_command(&c.index, &c.instance, &c.hooks)
	case LEVEL_UNDO_PREFAB_REMOVE:
		return level_undo_prefab_remove_command(&c.instance, &c.hooks)
	case LEVEL_UNDO_PREFAB_EDIT:
		return level_prefab_instance_apply_edit(&c.after, c.before.transform, c.after.transform, c.hooks)
	case LEVEL_UNDO_DECALS:
		level_decals_replace(c.after)
		return true
	case LEVEL_UNDO_SOCKET_ADD:
		return level_socket_insert_copy(&LEVEL_DOC_VALUE.sockets, c.index, &c.socket, EXT.allocator)
	case LEVEL_UNDO_SOCKET_REMOVE:
		index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, c.socket.id)
		return level_socket_remove_at(&LEVEL_DOC_VALUE.sockets, index, EXT.allocator)
	case LEVEL_UNDO_SOCKET_EDIT:
		return level_socket_replace_with_clone(c.before.id, &c.after)
	case LEVEL_UNDO_LAYERS:
		return level_layers_replace_all(c.after)
	case LEVEL_UNDO_ENTITY_PARENT:
		return level_entity_parent_apply(c.entity_index, c.new_parent, c.new_has).error == .None
	case LEVEL_UNDO_ENTITY_FLAGS:
		return Core.engine_mapdb_set_entity_flags(c.entity_index, c.new_flags).error == .None
	case LEVEL_UNDO_ENTITY_ADD:
		return level_undo_entity_add_apply(&c)
	case LEVEL_UNDO_PORTAL_CULL_LIST:
		return level_portal_cull_list_set(c.entity_index, c.after, EXT.allocator)
	}
	return false
}

@(private)
level_undo_revert :: proc "c" (user: rawptr) -> bool {
	context = runtime.default_context()
	command := cast(^LEVEL_UNDO_COMMAND)user
	if command == nil do return false

	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		terrain := level_terrain_region_by_id(c.region_id)
		if terrain == nil || terrain.heights == nil || len(terrain.heights) != len(c.before) do return false
		copy(terrain.heights, c.before)
		level_terrain_deltas_from_heights(terrain)
		terrain.revision += 1
		level_touch_authoring()
		return true
	case LEVEL_UNDO_TERRAIN_STATE:
		return level_terrain_doc_snapshot_apply(c.before, EXT.allocator)
	case LEVEL_UNDO_SPLAT:
		terrain := level_terrain_region_by_id(c.region_id)
		if terrain == nil do return false
		splat := &terrain.splat
		if splat.texels == nil || len(splat.texels) != len(c.before) do return false
		copy(splat.texels, c.before)
		level_splat_touch(splat)
		return true
	case LEVEL_UNDO_BRUSH_ADD:
		surface := &LEVEL_DOC_VALUE.surface
		if c.index < 0 || c.index >= len(surface.brushes) do return false
		level_brush_free(&surface.brushes[c.index], EXT.allocator)
		ordered_remove(&surface.brushes, c.index)
		level_touch_authoring()
		return true
	case LEVEL_UNDO_BRUSH_REMOVE:
		return level_brush_insert_copy(&LEVEL_DOC_VALUE.surface, c.index, &c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		return level_undo_apply_brush_states(c.before)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		surface := &LEVEL_DOC_VALUE.surface
		for &entry in c.entries {
			if !level_brush_insert_copy(surface, entry.index, &entry.brush, EXT.allocator) do return false
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		removed := 0
		for entry in c.entries {
			index := level_brush_index_by_id(entry.brush.id)
			if index >= 0 && level_brush_remove(&LEVEL_DOC_VALUE.surface, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_BRUSH_REPLACE:
		surface := &LEVEL_DOC_VALUE.surface
		for entry in c.entries {
			if entry.after_index < 0 do return false
			if entry.after_index + len(entry.after) > len(surface.brushes) do return false
			if len(entry.after) > 0 &&
			   surface.brushes[entry.after_index].id != entry.after[0].id {
				return false
			}
		}
		for index := len(c.entries) - 1; index >= 0; index -= 1 {
			entry := c.entries[index]
			single := [1]LEVEL_BRUSH{entry.before}
			if !level_brush_replace_span(
				surface, entry.after_index, len(entry.after), single[:], EXT.allocator,
			) {
				return false
			}
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLINE_ADD:
		index := level_spline_index_by_id(c.spline.id)
		return level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		return level_spline_insert_copy(&LEVEL_DOC_VALUE.splines, c.index, &c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		return level_spline_replace_with_clone(c.before.id, &c.before)
	case LEVEL_UNDO_SPLINE_SNAPSHOT:
		return level_spline_replace_all(c.before, c.before_branches)
	case LEVEL_UNDO_PCG_ADD:
		index := level_pcg_generator_index_by_id(c.generator.id)
		return level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		return level_pcg_generator_insert_copy(&LEVEL_DOC_VALUE.generators, c.index, &c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_ADD_MANY:
		removed := 0
		for &entry in c.entries {
			index := level_pcg_generator_index_by_id(entry.generator.id)
			if index >= 0 && level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_PCG_REMOVE_MANY:
		added := 0
		for &entry in c.entries {
			if level_pcg_generator_insert_copy(
				&LEVEL_DOC_VALUE.generators, entry.index, &entry.generator, EXT.allocator,
			) {
				added += 1
			}
		}
		return added > 0
	case LEVEL_UNDO_PCG_EDIT:
		return level_pcg_generator_replace_with_clone(c.before.id, &c.before)
	case LEVEL_UNDO_PCG_COMMIT:
		index := level_pcg_generator_index_by_id(c.generator_id)
		if index < 0 do return false
		generator := &LEVEL_DOC_VALUE.generators[index]
		for &snapshot in c.created {
			if c.hooks.remove != nil {
				if c.hooks.remove(c.hooks.user, snapshot.entity_index).error != .None do return false
			}
		}
		for &snapshot in c.removed {
			new_index, spawned := level_undo_pcg_commit_spawn(c.hooks, &snapshot)
			if !spawned do return false
			snapshot.entity_index = new_index
			for &entry in c.before_committed {
				if entry.stable_id == snapshot.stable_id do entry.entity_index = new_index
			}
		}
		level_undo_pcg_commit_apply_state(generator, c.before_committed, c.before_overrides)
		level_touch_authoring()
		return true
	case LEVEL_UNDO_PCG_GROUP:
		for &entry in c.entries {
			if !level_pcg_generator_replace_with_clone(entry.before.id, &entry.before) do return false
		}
		return true
	case LEVEL_UNDO_PREFAB_ADD:
		return level_undo_prefab_remove_command(&c.instance, &c.hooks)
	case LEVEL_UNDO_PREFAB_REMOVE:
		return level_undo_prefab_insert_command(&c.index, &c.instance, &c.hooks)
	case LEVEL_UNDO_PREFAB_EDIT:
		return level_prefab_instance_apply_edit(&c.before, c.after.transform, c.before.transform, c.hooks)
	case LEVEL_UNDO_DECALS:
		level_decals_replace(c.before)
		return true
	case LEVEL_UNDO_SOCKET_ADD:
		index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, c.socket.id)
		return level_socket_remove_at(&LEVEL_DOC_VALUE.sockets, index, EXT.allocator)
	case LEVEL_UNDO_SOCKET_REMOVE:
		return level_socket_insert_copy(&LEVEL_DOC_VALUE.sockets, c.index, &c.socket, EXT.allocator)
	case LEVEL_UNDO_SOCKET_EDIT:
		return level_socket_replace_with_clone(c.before.id, &c.before)
	case LEVEL_UNDO_LAYERS:
		return level_layers_replace_all(c.before)
	case LEVEL_UNDO_ENTITY_PARENT:
		return level_entity_parent_apply(c.entity_index, c.old_parent, c.old_has).error == .None
	case LEVEL_UNDO_ENTITY_FLAGS:
		return Core.engine_mapdb_set_entity_flags(c.entity_index, c.old_flags).error == .None
	case LEVEL_UNDO_ENTITY_ADD:
		return level_undo_entity_add_remove(&c)
	case LEVEL_UNDO_PORTAL_CULL_LIST:
		return level_portal_cull_list_set(c.entity_index, c.before, EXT.allocator)
	}
	return false
}

@(private)
level_undo_drop :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	level_undo_command_free(cast(^LEVEL_UNDO_COMMAND)user)
}

@(private)
level_undo_drop_all :: proc() {
	ep := EXT.ep
	if ep != nil && ep.drop_external_commands != nil {
		ep.drop_external_commands(ep.instance, rawptr(&EXT))
	}
}

@(private)
level_undo_begin_terrain_stroke :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	if LEVEL.sculpt_undo_before != nil || terrain.heights == nil do return
	if len(terrain.heights) > LEVEL_UNDO_TERRAIN_MAX_SAMPLES {
		level_log("authoring: terrain too large for undo; stroke not recorded\n")
		return
	}
	LEVEL.sculpt_undo_before = level_undo_copy_f32(terrain.heights, EXT.allocator)
	LEVEL.sculpt_undo_region_id = terrain.region_id
}

@(private)
level_undo_end_terrain_stroke :: proc() {
	if LEVEL.sculpt_undo_before == nil do return
	terrain := level_terrain_region_by_id(LEVEL.sculpt_undo_region_id)
	if terrain != nil && terrain.heights != nil && len(terrain.heights) == len(LEVEL.sculpt_undo_before) {
		after := level_undo_copy_f32(terrain.heights, EXT.allocator)
		if after != nil {
			// The push consumes both slices, including on failure.
			_ = level_undo_push_terrain(LEVEL.sculpt_undo_before, after, LEVEL.sculpt_undo_region_id)
			LEVEL.sculpt_undo_before = nil
			LEVEL.sculpt_undo_region_id = 0
			return
		}
	}
	delete(LEVEL.sculpt_undo_before, EXT.allocator)
	LEVEL.sculpt_undo_before = nil
	LEVEL.sculpt_undo_region_id = 0
}

@(private)
level_undo_begin_splat_stroke :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	splat := &terrain.splat
	if LEVEL.splat_undo_before != nil || splat.texels == nil do return
	if len(splat.texels) > LEVEL_UNDO_SPLAT_MAX_BYTES {
		level_log("authoring: splat too large for undo; stroke not recorded\n")
		return
	}
	LEVEL.splat_undo_before = level_undo_copy_u8(splat.texels, EXT.allocator)
	LEVEL.splat_undo_region_id = terrain.region_id
}

@(private)
level_undo_end_splat_stroke :: proc() {
	if LEVEL.splat_undo_before == nil do return
	terrain := level_terrain_region_by_id(LEVEL.splat_undo_region_id)
	if terrain != nil {
		splat := &terrain.splat
		if splat.texels != nil && len(splat.texels) == len(LEVEL.splat_undo_before) {
			after := level_undo_copy_u8(splat.texels, EXT.allocator)
			if after != nil {
				// The push consumes both slices, including on failure.
				_ = level_undo_push_splat(LEVEL.splat_undo_before, after, LEVEL.splat_undo_region_id)
				LEVEL.splat_undo_before = nil
				LEVEL.splat_undo_region_id = 0
				return
			}
		}
	}
	delete(LEVEL.splat_undo_before, EXT.allocator)
	LEVEL.splat_undo_before = nil
	LEVEL.splat_undo_region_id = 0
}
