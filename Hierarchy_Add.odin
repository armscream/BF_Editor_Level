// Scene Hierarchy "+ Add" popup: entry catalogue, popup lifecycle/layout and the
// MapDB/authoring creation actions behind its leaves.
package BF_Editor_Level

import "core:mem"
import "core:strings"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreSchema "../../Core/Schema"

@(private)
LEVEL_HIER_ADD_KIND :: enum u8 {
	Folder,
	Empty_Entity,
	Archetype,
	Brush,
	Light,
	GUI_Layer,
	Object,
	Volume,
	PCG_Bounds,
}

@(private)
LEVEL_HIER_ADD_OBJECT :: enum u8 {
	Camera,
	Audio_Source,
	Particle_Emitter,
	Player_Start,
	Decal,
	Reflection_Probe,
	Script,
}

@(private)
LEVEL_HIER_ADD_VOLUME :: enum u8 {
	Trigger_Box,
	Trigger_Sphere,
	Trigger_Capsule,
	Kill,
	Audio,
	Post_Process,
	Fog,
	Nav_Bounds,
	Light_Probe,
	Reflection_Probe,
	Occlusion,
	Streaming,
	Spawn,
	Culling_Portal,
}

@(private)
LEVEL_HIER_ADD_ENTRY :: struct {
	label:  string, // owned
	key:    string, // owned
	kind:   LEVEL_HIER_ADD_KIND,
	depth:  int,
	parent: int,
	param:  int,
}

@(private)
LEVEL_HIER_ADD_COMPONENT :: struct {
	type_key:      string,
	instance_name: string,
	fields:        []Core.Component_Field_Value,
}

@(private)
LEVEL_HIER_ADD_SYSTEM :: struct {
	type_key: string,
	enabled:  bool,
	config:   []Core.Component_Field_Value,
}

@(private)
LEVEL_HIER_ADD_SPEC :: struct {
	name:                string,
	transform:           Core.Map_DB_Transform,
	has_transform:       bool,
	archetype:           string,
	components:          []LEVEL_HIER_ADD_COMPONENT,
	systems:             []LEVEL_HIER_ADD_SYSTEM,
	has_physics:         bool,
	physics:             Core.Map_DB_Physics,
	physics_shapes:      [^]Core.Map_DB_Physics_Shape,
	physics_shape_count: u32,
	physics_points:      [^][3]f32,
	physics_point_count: u32,
}

@(private)
level_hierarchy_add_clone_string :: proc(s: string, allocator: mem.Allocator) -> string {
	return len(s) > 0 ? strings.clone(s, allocator) : ""
}

// level_hierarchy_add_component_fields clones the schema defaults for a
// component so the authored record is complete as soon as it is created.
@(private)
level_hierarchy_add_component_fields :: proc(
	type_key: string,
	overrides: []Core.Component_Field_Value = nil,
	allocator := EXT.allocator,
) -> []Core.Component_Field_Value {
	schemas := EXT.schemas
	if schemas == nil do return nil
	schema := CoreSchema.component_schema_find(&schemas.components, type_key)
	if schema == nil || len(schema.fields) == 0 do return nil
	fields := make([]Core.Component_Field_Value, len(schema.fields), allocator)
	for field, i in schema.fields {
		value := field.default_value
		if found, ok := Core.component_field_values_find(overrides, field.name); ok {
			value = found.value
		}
		fields[i] = Core.Component_Field_Value{name = field.name, value = value}
	}
	return fields
}

@(private)
level_hierarchy_add_entry :: proc(
	entries: ^[dynamic]LEVEL_HIER_ADD_ENTRY,
	label, key: string,
	kind: LEVEL_HIER_ADD_KIND,
	depth, parent, param: int,
	allocator: mem.Allocator,
) {
	append(entries, LEVEL_HIER_ADD_ENTRY {
		label  = strings.clone(label, allocator),
		key    = level_hierarchy_add_clone_string(key, allocator),
		kind   = kind,
		depth  = depth,
		parent = parent,
		param  = param,
	})
}

// level_hierarchy_add_entries_build builds the popup catalogue in tree order.
// The caller owns the entries and their label/key strings.
level_hierarchy_add_entries_build :: proc(
	schemas: ^CoreSchema.Schema_Registry,
	allocator: mem.Allocator,
) -> [dynamic]LEVEL_HIER_ADD_ENTRY {
	entries := make([dynamic]LEVEL_HIER_ADD_ENTRY, 0, 64, allocator)

	level_hierarchy_add_entry(
		&entries, "Empty Entity", "empty_entity", .Empty_Entity, 0, -1, 0, allocator,
	)

	folder := len(entries)
	level_hierarchy_add_entry(
		&entries, "Entity Types", "entity_types", .Folder, 0, -1, 0, allocator,
	)
	if schemas != nil {
		count := CoreSchema.archetype_count(&schemas.archetypes)
		for i in 0 ..< count {
			archetype := CoreSchema.archetype_at(&schemas.archetypes, i)
			if archetype == nil || len(archetype.key) == 0 do continue
			label := len(archetype.display_name) > 0 ? archetype.display_name : archetype.key
			level_hierarchy_add_entry(
				&entries, label, archetype.key, .Archetype, 1, folder, i, allocator,
			)
		}
	}

	folder = len(entries)
	level_hierarchy_add_entry(
		&entries, "Primitives", "primitives", .Folder, 0, -1, 0, allocator,
	)
	primitives := [?]struct {
		label: string,
		kind:  LEVEL_BRUSH_KIND,
	}{
		{"Cube", .Box},
		{"Sphere", .Sphere},
		{"Capsule", .Capsule},
		{"Cylinder", .Cylinder},
		{"Cone", .Cone},
		{"Plane", .Plane},
		{"Quad", .Quad},
		{"Wedge / Ramp", .Wedge},
		{"Stairs", .Stairs},
		{"Convex", .Convex},
		{"Torus", .Torus},
		{"Arch", .Arch},
		{"Pipe", .Pipe},
		{"Rounded Box", .Rounded_Box},
		{"Chamfer Box", .Chamfer_Box},
		{"Half-Cylinder", .Half_Cylinder},
		{"Custom Mesh", .Custom_Mesh},
	}
	for primitive in primitives {
		level_hierarchy_add_entry(
			&entries, primitive.label, primitive.label, .Brush, 1, folder,
			int(primitive.kind), allocator,
		)
	}

	folder = len(entries)
	level_hierarchy_add_entry(
		&entries, "Lights", "lights", .Folder, 0, -1, 0, allocator,
	)
	lights := [?]struct {
		label: string,
		kind:  Core.Map_DB_Light_Kind,
	}{
		{"Directional Light", .Directional},
		{"Point Light", .Point},
		{"Spot Light", .Spot},
		{"Area Light", .Area},
	}
	for light in lights {
		level_hierarchy_add_entry(
			&entries, light.label, light.label, .Light, 1, folder,
			int(light.kind), allocator,
		)
	}

	folder = len(entries)
	level_hierarchy_add_entry(&entries, "GUI", "gui", .Folder, 0, -1, 0, allocator)
	level_hierarchy_add_entry(
		&entries, "GUI Layer", "gui_layer", .GUI_Layer, 1, folder, 0, allocator,
	)

	folder = len(entries)
	level_hierarchy_add_entry(
		&entries, "Objects", "objects", .Folder, 0, -1, 0, allocator,
	)
	objects := [?]struct {
		label: string,
		kind:  LEVEL_HIER_ADD_OBJECT,
	}{
		{"Camera", .Camera},
		{"Audio Source", .Audio_Source},
		{"Particle Emitter", .Particle_Emitter},
		{"Player Start", .Player_Start},
		{"Decal", .Decal},
		{"Reflection Probe", .Reflection_Probe},
		{"Script", .Script},
	}
	for object in objects {
		level_hierarchy_add_entry(
			&entries, object.label, object.label, .Object, 1, folder,
			int(object.kind), allocator,
		)
	}

	folder = len(entries)
	level_hierarchy_add_entry(
		&entries, "Volumes", "volumes", .Folder, 0, -1, 0, allocator,
	)
	volumes := [?]struct {
		label: string,
		kind:  LEVEL_HIER_ADD_VOLUME,
	}{
		{"Trigger Volume (Box)", .Trigger_Box},
		{"Trigger Volume (Sphere)", .Trigger_Sphere},
		{"Trigger Volume (Capsule)", .Trigger_Capsule},
		{"Kill Volume", .Kill},
		{"Audio Volume", .Audio},
		{"Post-Process Volume", .Post_Process},
		{"Fog Volume", .Fog},
		{"Nav Mesh Bounds", .Nav_Bounds},
		{"Light Probe Volume", .Light_Probe},
		{"Reflection Probe Volume", .Reflection_Probe},
		{"Occlusion Volume", .Occlusion},
		{"Streaming Volume", .Streaming},
		{"Spawn Volume", .Spawn},
		{"Culling Portal", .Culling_Portal},
	}
	for volume in volumes {
		level_hierarchy_add_entry(
			&entries, volume.label, volume.label, .Volume, 1, folder,
			int(volume.kind), allocator,
		)
	}
	level_hierarchy_add_entry(
		&entries, "PCG Bounds", "pcg_bounds", .PCG_Bounds, 1, folder, 0, allocator,
	)

	return entries
}

level_hierarchy_add_entries_free :: proc(
	entries: ^[dynamic]LEVEL_HIER_ADD_ENTRY,
	allocator := context.allocator,
) {
	if entries == nil do return
	for &entry in entries^ {
		if len(entry.label) > 0 do delete(entry.label, allocator)
		if len(entry.key) > 0 do delete(entry.key, allocator)
	}
	delete(entries^)
	entries^ = nil
}

@(private)
level_hierarchy_add_visible_rows :: proc() -> int {
	tree := LEVEL.hierarchy_add_tree
	if tree == 0 do return 0
	hidden_depth := -1
	count := 0
	for &entry, i in LEVEL.hierarchy_add_entries {
		if hidden_depth >= 0 && entry.depth > hidden_depth do continue
		hidden_depth = -1
		count += 1
		if entry.kind == .Folder && !level_tree_expanded(tree, i32(i)) {
			hidden_depth = entry.depth
		}
	}
	return count
}

@(private)
level_hierarchy_add_update_layout :: proc() {
	popup := LEVEL.hierarchy_add_popup
	if popup == 0 do return
	page, page_ok := level_rect(LEVEL.hierarchy_page)
	if !page_ok || page[2] <= 1 || page[3] <= 1 do return
	add_rect, add_ok := level_rect(LEVEL.hierarchy_add)
	if !add_ok {
		add_rect = [4]f32{
			page[0] + LEVEL_PAD, page[1] + LEVEL_PAD, LEVEL_HIER_ADD_W, LEVEL_HIER_ADD_H,
		}
	}

	visible_rows := level_hierarchy_add_visible_rows()
	if visible_rows < 1 do visible_rows = 1

	width := min(LEVEL_HIER_ADD_PANEL_W, page[2])
	x := clamp(add_rect[0], page[0], page[0] + max(page[2] - width, 0))
	y := add_rect[1] + add_rect[3] + 2
	min_height := LEVEL_HIER_MENU_PAD * 2 + LEVEL_HIER_ADD_ROW
	max_y := page[1] + page[3] - min_height
	if y > max_y do y = max_y
	if y < page[1] do y = page[1]

	available := page[1] + page[3] - y
	rows := min(visible_rows, LEVEL_HIER_ADD_MAX_ROWS)
	if available > 0 {
		fit := int((available - LEVEL_HIER_MENU_PAD * 2) / LEVEL_HIER_ADD_ROW)
		if fit < 1 do fit = 1
		if rows > fit do rows = fit
	}
	height := LEVEL_HIER_MENU_PAD * 2 + f32(rows) * LEVEL_HIER_ADD_ROW
	if available > 0 && height > available do height = available

	layout := [4]f32{x, y, x + width, y + height}
	if LEVEL.hierarchy_add_layout_valid &&
	   LEVEL.hierarchy_add_rows == rows &&
	   LEVEL.hierarchy_add_layout == layout {
		return
	}
	LEVEL.hierarchy_add_rows = rows
	LEVEL.hierarchy_add_layout = layout
	LEVEL.hierarchy_add_layout_valid = true
	level_set_offsets(popup, layout)
}

@(private)
level_hierarchy_add_clear :: proc() {
	if LEVEL.hierarchy_add_tree != 0 do level_tree_clear(LEVEL.hierarchy_add_tree)
	level_hierarchy_add_entries_free(&LEVEL.hierarchy_add_entries, EXT.allocator)
}

@(private)
level_hierarchy_add_popup_rebuild :: proc() {
	tree := LEVEL.hierarchy_add_tree
	if tree == 0 do return
	level_hierarchy_add_clear()
	LEVEL.hierarchy_add_entries = level_hierarchy_add_entries_build(EXT.schemas, EXT.allocator)
	for &entry, i in LEVEL.hierarchy_add_entries {
		_ = level_tree_add(tree, entry.label, i32(entry.parent))
	}
	for &entry, i in LEVEL.hierarchy_add_entries {
		if entry.kind == .Folder do level_tree_set_expanded(tree, i32(i), false)
	}
	level_tree_set_selected(tree, -1)
}

@(private)
level_hierarchy_open_add_popup :: proc() {
	if LEVEL.hierarchy_add_popup == 0 || LEVEL.hierarchy_add_tree == 0 do return
	level_set_visible(LEVEL.hierarchy_context, false)
	level_hierarchy_add_popup_rebuild()
	LEVEL.hierarchy_add_open = true
	LEVEL.hierarchy_add_rows = 0
	LEVEL.hierarchy_add_layout_valid = false
	level_hierarchy_add_update_layout()
	level_popup_panel_open(LEVEL.hierarchy_add_popup)
}

@(private)
level_hierarchy_close_add_popup :: proc() {
	if LEVEL.hierarchy_add_popup != 0 && level_popup_panel_is_open(LEVEL.hierarchy_add_popup) {
		level_popup_panel_close(LEVEL.hierarchy_add_popup)
	}
	if LEVEL.hierarchy_add_tree != 0 do level_tree_set_selected(LEVEL.hierarchy_add_tree, -1)
	level_hierarchy_add_clear()
	LEVEL.hierarchy_add_open = false
	LEVEL.hierarchy_add_rows = 0
	LEVEL.hierarchy_add_layout = {}
	LEVEL.hierarchy_add_layout_valid = false
}

@(private)
level_hierarchy_add_popup_toggle :: proc() {
	if LEVEL.hierarchy_add_open {
		level_hierarchy_close_add_popup()
	} else {
		level_hierarchy_open_add_popup()
	}
}

@(private)
level_hierarchy_add_identity_transform :: proc(position: [3]f32 = {}) -> Core.Map_DB_Transform {
	return Core.Map_DB_Transform {
		position = position,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
}

// level_hierarchy_add_placement_position mirrors the Add Light button: the
// selected entity's position, else the scene bounds centre, plus a Y offset.
@(private)
level_hierarchy_add_placement_position :: proc(y_offset: f32) -> [3]f32 {
	position: [3]f32
	have_position := false
	if EXT.ep != nil && EXT.ep.selected_entity != nil {
		selected: u32
		if EXT.ep.selected_entity(EXT.ep.instance, &selected) {
			info: Core.Map_DB_Entity_Info
			if Core.engine_mapdb_get_entity(selected, &info).error == .None {
				position = info.has_world ? info.world_position : info.transform.position
				have_position = true
			}
		}
	}
	if !have_position && EXT.renderer != nil && EXT.renderer.scene_bounds != nil {
		lo, hi: [3]f32
		if EXT.renderer.scene_bounds(&lo, &hi) {
			position = {
				(lo[0] + hi[0]) * 0.5,
				(lo[1] + hi[1]) * 0.5,
				(lo[2] + hi[2]) * 0.5,
			}
			have_position = true
		}
	}
	if !have_position do position = {0, 3, 0}
	position.y += y_offset
	return position
}

@(private)
level_hierarchy_add_build_undo :: proc(
	spec: LEVEL_HIER_ADD_SPEC,
	index: u32,
	desc: ^Core.Map_DB_Entity_Desc,
	allocator: mem.Allocator,
) -> LEVEL_UNDO_ENTITY_ADD {
	command := LEVEL_UNDO_ENTITY_ADD {
		entity_index  = index,
		name          = level_hierarchy_add_clone_string(spec.name, allocator),
		transform     = spec.transform,
		has_transform = spec.has_transform,
		archetype     = level_hierarchy_add_clone_string(spec.archetype, allocator),
		has_physics   = spec.has_physics,
		physics       = spec.physics,
	}
	if len(spec.components) > 0 {
		command.components = make([]LEVEL_UNDO_ENTITY_COMPONENT, len(spec.components), allocator)
		for component, i in spec.components {
			out := &command.components[i]
			out.type_key = level_hierarchy_add_clone_string(component.type_key, allocator)
			out.instance_name = level_hierarchy_add_clone_string(component.instance_name, allocator)
			out.fields = Core.component_field_values_clone(component.fields, allocator)
		}
	}
	if len(spec.systems) > 0 {
		command.systems = make([]LEVEL_UNDO_ENTITY_SYSTEM, len(spec.systems), allocator)
		for system, i in spec.systems {
			out := &command.systems[i]
			out.type_key = level_hierarchy_add_clone_string(system.type_key, allocator)
			out.enabled = system.enabled
			out.config = Core.component_field_values_clone(system.config, allocator)
		}
	}
	if spec.has_physics && desc != nil {
		command.physics_shapes, command.physics_points = Core.map_db_physics_desc_shapes_clone(
			desc, allocator,
		)
		command.physics.shape_count = u16(len(command.physics_shapes))
		command.physics.shape_offset = 0
	}
	return command
}

@(private)
level_hierarchy_add_entity :: proc(spec: LEVEL_HIER_ADD_SPEC) -> int {
	svc := EXT.mapdb
	if svc == nil || svc.add_entity == nil do return -1
	if svc.has_map != nil && !svc.has_map() do return -1

	desc := Core.Map_DB_Entity_Desc {
		name                = spec.name,
		has_transform       = spec.has_transform,
		transform           = spec.transform,
		has_physics         = spec.has_physics,
		physics             = spec.physics,
		physics_shapes      = spec.physics_shapes,
		physics_shape_count = spec.physics_shape_count,
		physics_points      = spec.physics_points,
		physics_point_count = spec.physics_point_count,
	}
	res, index := svc.add_entity(desc)
	if res.error != .None do return -1

	if len(spec.archetype) > 0 && svc.set_entity_archetype != nil {
		_ = svc.set_entity_archetype(index, spec.archetype)
	}
	for component in spec.components {
		if svc.set_component == nil do continue
		fields: [^]Core.Component_Field_Value
		if len(component.fields) > 0 do fields = raw_data(component.fields)
		_ = svc.set_component(
			index, component.type_key, component.instance_name, fields, u32(len(component.fields)),
		)
	}
	for system in spec.systems {
		if svc.set_system_attachment == nil do continue
		config: [^]Core.Component_Field_Value
		if len(system.config) > 0 do config = raw_data(system.config)
		_ = svc.set_system_attachment(
			index, system.type_key, system.enabled, config, u32(len(system.config)),
		)
	}

	undo_data := level_hierarchy_add_build_undo(spec, index, &desc, EXT.allocator)
	_ = level_undo_push_entity_add(undo_data, "Add entity")
	if EXT.ep != nil && EXT.ep.select_entity != nil {
		_ = EXT.ep.select_entity(EXT.ep.instance, index)
	}
	return int(index)
}

@(private)
level_hierarchy_add_empty_entity :: proc() {
	ep := EXT.ep
	if ep == nil || ep.add_entity == nil do return
	name := "Entity"
	_ = ep.add_entity(
		ep.instance,
		CoreEditor.Editor_String{data = raw_data(name), len = u32(len(name))},
		nil,
	)
}

@(private)
level_hierarchy_add_archetype :: proc(key: string) {
	schemas := EXT.schemas
	if schemas == nil do return
	archetype := CoreSchema.archetype_find(&schemas.archetypes, key)
	if archetype == nil do return
	name := len(archetype.display_name) > 0 ? archetype.display_name : archetype.key
	if len(name) == 0 do return

	components := make([]LEVEL_HIER_ADD_COMPONENT, len(archetype.components), EXT.allocator)
	defer delete(components, EXT.allocator)
	for component, i in archetype.components {
		components[i] = LEVEL_HIER_ADD_COMPONENT {
			type_key      = component.type_key,
			instance_name = component.name,
			fields        = component.fields,
		}
	}
	systems := make([]LEVEL_HIER_ADD_SYSTEM, len(archetype.systems), EXT.allocator)
	defer delete(systems, EXT.allocator)
	for system, i in archetype.systems {
		systems[i] = LEVEL_HIER_ADD_SYSTEM {
			type_key = system.type_key,
			enabled  = system.enabled,
			config   = system.config,
		}
	}

	_ = level_hierarchy_add_entity(LEVEL_HIER_ADD_SPEC {
		name          = name,
		transform     = level_hierarchy_add_identity_transform(),
		has_transform = true,
		archetype     = archetype.key,
		components    = components,
		systems       = systems,
	})
}

@(private)
level_hierarchy_add_brush :: proc(kind: LEVEL_BRUSH_KIND) {
	for brush_type, i in LEVEL_BRUSH_TYPES {
		if brush_type.kind != kind do continue
		if level_geometry_add(i) && LEVEL_MODES.active != .Geometry {
			_ = level_mode_activate(.Geometry)
		}
		return
	}
}

@(private)
level_hierarchy_add_light :: proc(kind: Core.Map_DB_Light_Kind, name: string) {
	color := [3]f32{1.0, 0.82, 0.62}
	intensity := f32(360)
	light_range := f32(0)
	casts_shadow := false
	switch kind {
	case .Directional:
		intensity = 3
		casts_shadow = true
	case .Point:
		light_range = 11
	case .Spot:
		light_range = 16
	case .Area:
		light_range = 12
	}
	fields := [5]Core.Component_Field_Value {
		{name = "kind", value = Core.component_value_i32(i32(kind))},
		{name = "color", value = Core.component_value_vec3(color)},
		{name = "intensity", value = Core.component_value_f32(intensity)},
		{name = "range", value = Core.component_value_f32(light_range)},
		{name = "casts_shadow", value = Core.component_value_bool(casts_shadow)},
	}
	components := [1]LEVEL_HIER_ADD_COMPONENT {
		{type_key = "light", instance_name = "", fields = fields[:]},
	}
	_ = level_hierarchy_add_entity(LEVEL_HIER_ADD_SPEC {
		name          = name,
		transform     = level_hierarchy_add_identity_transform(
			level_hierarchy_add_placement_position(1.5),
		),
		has_transform = true,
		components    = components[:],
	})
}

@(private)
level_hierarchy_add_gui_layer :: proc() {
	fields := level_hierarchy_add_component_fields("gui_layer", nil, EXT.allocator)
	defer if fields != nil do delete(fields, EXT.allocator)
	components := [1]LEVEL_HIER_ADD_COMPONENT {
		{type_key = "gui_layer", instance_name = "", fields = fields},
	}
	_ = level_hierarchy_add_entity(LEVEL_HIER_ADD_SPEC {
		name          = "GUI Layer",
		transform     = level_hierarchy_add_identity_transform(),
		has_transform = true,
		components    = components[:],
	})
}

@(private)
level_hierarchy_add_object_info :: proc(
	kind: LEVEL_HIER_ADD_OBJECT,
) -> (name, type_key: string, y_offset: f32) {
	switch kind {
	case .Camera:           return "Camera", "camera", 1.5
	case .Audio_Source:     return "Audio Source", "audio_source", 1.0
	case .Particle_Emitter: return "Particle Emitter", "particle_emitter", 1.0
	case .Player_Start:     return "Player Start", "player_start", 0.0
	case .Decal:            return "Decal", "decal", 0.0
	case .Reflection_Probe: return "Reflection Probe", "reflection_probe", 1.5
	case .Script:           return "Script", "script", 0.0
	}
	return "", "", 0
}

@(private)
level_hierarchy_add_object :: proc(kind: LEVEL_HIER_ADD_OBJECT) {
	name, type_key, y_offset := level_hierarchy_add_object_info(kind)
	if len(name) == 0 do return
	fields := level_hierarchy_add_component_fields(type_key, nil, EXT.allocator)
	defer if fields != nil do delete(fields, EXT.allocator)
	components := [1]LEVEL_HIER_ADD_COMPONENT {
		{type_key = type_key, instance_name = "", fields = fields},
	}
	_ = level_hierarchy_add_entity(LEVEL_HIER_ADD_SPEC {
		name          = name,
		transform     = level_hierarchy_add_identity_transform(
			level_hierarchy_add_placement_position(y_offset),
		),
		has_transform = true,
		components    = components[:],
	})
}

@(private)
level_hierarchy_add_volume_info :: proc(
	kind: LEVEL_HIER_ADD_VOLUME,
) -> (
	name, type_key: string,
	shape_type: Core.Physics_Shape_Type,
	params: [3]f32,
) {
	switch kind {
	case .Trigger_Box:
		return "Trigger Volume", "trigger_volume", .Box, {2, 1, 2}
	case .Trigger_Sphere:
		return "Trigger Volume", "trigger_volume", .Sphere, {2, 0, 0}
	case .Trigger_Capsule:
		return "Trigger Volume", "trigger_volume", .Capsule, {1, 2, 0}
	case .Kill:
		return "Kill Volume", "kill_volume", .Box, {2, 1, 2}
	case .Audio:
		return "Audio Volume", "audio_volume", .Box, {2, 1, 2}
	case .Post_Process:
		return "Post-Process Volume", "post_process_volume", .Box, {2, 1, 2}
	case .Fog:
		return "Fog Volume", "fog_volume", .Box, {2, 1, 2}
	case .Nav_Bounds:
		return "Nav Mesh Bounds", "nav_bounds", .Box, {2, 1, 2}
	case .Light_Probe:
		return "Light Probe Volume", "light_probe_volume", .Box, {2, 1, 2}
	case .Reflection_Probe:
		return "Reflection Probe Volume", "reflection_probe_volume", .Box, {2, 1, 2}
	case .Occlusion:
		return "Occlusion Volume", "occlusion_volume", .Box, {2, 1, 2}
	case .Streaming:
		return "Streaming Volume", "streaming_volume", .Box, {2, 1, 2}
	case .Spawn:
		return "Spawn Volume", "spawn_volume", .Box, {2, 1, 2}
	case .Culling_Portal:
		return "Culling Portal", "culling_portal", .Box, {1.5, 2, 0.5}
	}
	return "", "", .Box, {}
}

@(private)
level_hierarchy_add_volume :: proc(kind: LEVEL_HIER_ADD_VOLUME) {
	name, type_key, shape_type, dims := level_hierarchy_add_volume_info(kind)
	if len(name) == 0 do return
	shape := Core.Map_DB_Physics_Shape {
		type           = u8(shape_type),
		local_rotation = {0, 0, 0, 1},
		local_scale    = {1, 1, 1},
		surface        = {0, 0, 0, 1},
		flags          = 1 << u32(Core.Physics_Shape_Flag.Sensor),
	}
	shape.params[0] = dims[0]
	shape.params[1] = dims[1]
	shape.params[2] = dims[2]
	shapes := [1]Core.Map_DB_Physics_Shape{shape}
	fields := level_hierarchy_add_component_fields(type_key, nil, EXT.allocator)
	defer if fields != nil do delete(fields, EXT.allocator)
	components := [1]LEVEL_HIER_ADD_COMPONENT {
		{type_key = type_key, instance_name = "", fields = fields},
	}
	_ = level_hierarchy_add_entity(LEVEL_HIER_ADD_SPEC {
		name                = name,
		transform           = level_hierarchy_add_identity_transform(
			level_hierarchy_add_placement_position(1.0),
		),
		has_transform       = true,
		has_physics         = true,
		physics             = Core.Map_DB_Physics {
			body_type   = 0,
			shape_count = 1,
			profile     = u32(Core.PHYSICS_COLLISION_PROFILE_TRIGGER),
		},
		physics_shapes      = raw_data(shapes[:]),
		physics_shape_count = 1,
		components          = components[:],
	})
}

@(private)
level_hierarchy_add_entry_run :: proc(entry: LEVEL_HIER_ADD_ENTRY) {
	switch entry.kind {
	case .Folder:
	case .Empty_Entity:
		level_hierarchy_add_empty_entity()
	case .Archetype:
		level_hierarchy_add_archetype(entry.key)
	case .Brush:
		level_hierarchy_add_brush(LEVEL_BRUSH_KIND(entry.param))
	case .Light:
		level_hierarchy_add_light(Core.Map_DB_Light_Kind(entry.param), entry.label)
	case .GUI_Layer:
		level_hierarchy_add_gui_layer()
	case .Object:
		level_hierarchy_add_object(LEVEL_HIER_ADD_OBJECT(entry.param))
	case .Volume:
		level_hierarchy_add_volume(LEVEL_HIER_ADD_VOLUME(entry.param))
	case .PCG_Bounds:
		_ = level_pcg_add_default_generator_entry()
	}
}
