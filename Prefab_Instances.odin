// Prefab instance authoring records. A `.blevel` record stores the prefab source,
// a placement transform and a stable-ID ↔ MapDB entity mapping for the entities
// unpacked from the `.bprefab`. The spawn/remove/get hooks mirror PCG commit so
// placement, reconciliation and undo are testable without BF_MapDB.
package BF_Editor_Level

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_PREFAB_INSTANCE_ENTITY :: struct {
	stable_id:    CoreEditor.Level_Object_ID,
	entity_index: u32, // live MapDB reference; validated against the entity on reconcile
	is_root:      bool,
}

LEVEL_PREFAB_INSTANCE :: struct {
	id:        CoreEditor.Level_Object_ID,
	name:      string, // owned; empty derives a label from the source
	source:    string, // owned; relative to the project root or absolute
	transform: Core.Map_DB_Transform,
	overrides: [dynamic]PREFAB_OVERRIDE, // owned instance-local sparse overrides
	entities:  [dynamic]LEVEL_PREFAB_INSTANCE_ENTITY,
}

LEVEL_PREFAB_INSTANCE_HOOKS :: struct {
	user:          rawptr,
	spawn:         proc(user: rawptr, desc: Core.Map_DB_Entity_Desc) -> (Core.Map_DB_Service_Result, u32),
	remove:        proc(user: rawptr, entity_index: u32) -> Core.Map_DB_Service_Result,
	get:           proc(user: rawptr, entity_index: u32, out: ^Core.Map_DB_Entity_Info) -> Core.Map_DB_Service_Result,
	set_transform: proc(user: rawptr, entity_index: u32, transform: Core.Map_DB_Transform) -> Core.Map_DB_Service_Result,
}

@(private)
level_prefab_instance_default_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	_ = user
	return Core.engine_mapdb_add_entity(desc)
}

@(private)
level_prefab_instance_default_remove :: proc(
	user: rawptr,
	entity_index: u32,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_remove_entity(entity_index)
}

@(private)
level_prefab_instance_default_get :: proc(
	user: rawptr,
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_get_entity(entity_index, out)
}

@(private)
level_prefab_instance_default_set_transform :: proc(
	user: rawptr,
	entity_index: u32,
	transform: Core.Map_DB_Transform,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_set_entity_transform(entity_index, transform)
}

@(private)
level_prefab_instance_hooks_default :: proc() -> LEVEL_PREFAB_INSTANCE_HOOKS {
	return LEVEL_PREFAB_INSTANCE_HOOKS {
		spawn         = level_prefab_instance_default_spawn,
		remove        = level_prefab_instance_default_remove,
		get           = level_prefab_instance_default_get,
		set_transform = level_prefab_instance_default_set_transform,
	}
}

@(private)
level_prefab_instance_resolve_hooks :: proc(
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS,
) -> LEVEL_PREFAB_INSTANCE_HOOKS {
	if hooks_arg != nil do return hooks_arg^
	return level_prefab_instance_hooks_default()
}

@(private)
level_prefab_transform_identity :: proc() -> Core.Map_DB_Transform {
	return Core.Map_DB_Transform {
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
}

@(private)
level_prefab_transform_position :: proc(position: [3]f32) -> Core.Map_DB_Transform {
	out := level_prefab_transform_identity()
	out.position = position
	return out
}

@(private)
level_prefab_transform_equal :: proc(a, b: Core.Map_DB_Transform) -> bool {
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
level_prefab_transform_mul :: proc(a, b: Core.Map_DB_Transform) -> Core.Map_DB_Transform {
	m := mth.mat4_mul(
		mth.mat4_from_trs(a.position, a.rotation, a.scale),
		mth.mat4_from_trs(b.position, b.rotation, b.scale),
	)
	pos, rot, scale := mth.mat4_decompose_trs(m)
	return Core.Map_DB_Transform {
		position = pos,
		rotation = level_brush_quat_normalize(rot),
		scale    = scale,
	}
}

@(private)
level_prefab_transform_inverse :: proc(t: Core.Map_DB_Transform) -> (Core.Map_DB_Transform, bool) {
	inv, ok := mth.mat4_inverse(mth.mat4_from_trs(t.position, t.rotation, t.scale))
	if !ok do return {}, false
	pos, rot, scale := mth.mat4_decompose_trs(inv)
	return Core.Map_DB_Transform {
		position = pos,
		rotation = level_brush_quat_normalize(rot),
		scale    = scale,
	}, true
}

// level_prefab_instance_gizmo_transform applies a shared gizmo delta around
// `pivot` to an instance placement transform.
@(private)
level_prefab_instance_gizmo_transform :: proc(
	start: Core.Map_DB_Transform,
	pivot, delta: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
) -> Core.Map_DB_Transform {
	factor := [3]f32 {
		max(scale[0], 1e-4),
		max(scale[1], 1e-4),
		max(scale[2], 1e-4),
	}
	offset := [3]f32 {
		(start.position[0] - pivot[0]) * factor[0],
		(start.position[1] - pivot[1]) * factor[1],
		(start.position[2] - pivot[2]) * factor[2],
	}
	rotated := brush_quat_rotate(rotation, offset)
	return Core.Map_DB_Transform {
		position = {
			pivot[0] + rotated[0] + delta[0],
			pivot[1] + rotated[1] + delta[1],
			pivot[2] + rotated[2] + delta[2],
		},
		rotation = level_brush_quat_normalize(mth.quat_mul(rotation, start.rotation)),
		scale = {
			start.scale[0] * factor[0],
			start.scale[1] * factor[1],
			start.scale[2] * factor[2],
		},
	}
}

@(private)
level_prefab_transform_delta :: proc(
	old_transform, new_transform: Core.Map_DB_Transform,
) -> (Core.Map_DB_Transform, bool) {
	inverse, ok := level_prefab_transform_inverse(old_transform)
	if !ok do return {}, false
	return level_prefab_transform_mul(new_transform, inverse), true
}

@(private)
level_prefab_transform_apply_delta :: proc(
	current, old_transform, new_transform: Core.Map_DB_Transform,
) -> (Core.Map_DB_Transform, bool) {
	delta, ok := level_prefab_transform_delta(old_transform, new_transform)
	if !ok do return current, false
	return level_prefab_transform_mul(delta, current), true
}

@(private)
level_prefab_source_resolve :: proc(source: string, allocator := context.allocator) -> string {
	if len(source) == 0 do return ""
	if filepath.is_abs(source) do return strings.clone(source, allocator)
	root, ok := level_project_root(allocator)
	if !ok do return ""
	defer delete(root, allocator)
	joined, err := filepath.join({root, source}, allocator)
	if err != nil do return ""
	return joined
}

@(private)
level_prefab_instance_label :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	allocator := context.temp_allocator,
) -> string {
	if instance == nil do return ""
	if len(instance.name) > 0 do return strings.clone(instance.name, allocator)
	if len(instance.source) > 0 {
		stem := filepath.stem(instance.source)
		if len(stem) > 0 do return strings.clone(stem, allocator)
	}
	return fmt.aprintf("Prefab #%v", u64(instance.id), allocator = allocator)
}

@(private)
level_prefab_instance_free :: proc(instance: ^LEVEL_PREFAB_INSTANCE, allocator := context.allocator) {
	if instance == nil do return
	if len(instance.name) > 0 do delete(instance.name, allocator)
	if len(instance.source) > 0 do delete(instance.source, allocator)
	for &override in instance.overrides {
		prefab_override_free(&override, allocator)
	}
	if instance.overrides != nil do delete(instance.overrides)
	if instance.entities != nil do delete(instance.entities)
	instance^ = {}
}

@(private)
level_prefab_instance_clone :: proc(
	src: ^LEVEL_PREFAB_INSTANCE,
	allocator := context.allocator,
) -> LEVEL_PREFAB_INSTANCE {
	out := src^
	out.name = ""
	out.source = ""
	out.overrides = nil
	out.entities = nil
	if len(src.name) > 0 do out.name = strings.clone(src.name, allocator)
	if len(src.source) > 0 do out.source = strings.clone(src.source, allocator)
	if len(src.overrides) > 0 {
		out.overrides = make([dynamic]PREFAB_OVERRIDE, 0, len(src.overrides), allocator)
		for &override in src.overrides {
			append(&out.overrides, prefab_override_clone(&override, allocator))
		}
	}
	if len(src.entities) > 0 {
		out.entities = make([dynamic]LEVEL_PREFAB_INSTANCE_ENTITY, 0, len(src.entities), allocator)
		for entry in src.entities do append(&out.entities, entry)
	}
	return out
}

@(private)
level_prefab_instance_override_index :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	node_id: u128,
	kind: PREFAB_OVERRIDE_KIND,
) -> int {
	if instance == nil do return -1
	for &override, index in instance.overrides {
		if override.node_id == node_id && override.kind == kind do return index
	}
	return -1
}

@(private)
level_prefab_instance_overrides_equal :: proc(a, b: ^LEVEL_PREFAB_INSTANCE) -> bool {
	if a == nil || b == nil do return false
	if len(a.overrides) != len(b.overrides) do return false
	for i in 0 ..< len(a.overrides) {
		if !prefab_override_equal(&a.overrides[i], &b.overrides[i]) do return false
	}
	return true
}

@(private)
level_prefab_instance_editable_equal :: proc(a, b: ^LEVEL_PREFAB_INSTANCE) -> bool {
	if a == nil || b == nil do return false
	if a.id != b.id || a.name != b.name || a.source != b.source do return false
	if !level_prefab_transform_equal(a.transform, b.transform) do return false
	return level_prefab_instance_overrides_equal(a, b)
}

@(private)
level_prefab_instance_set_override :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	override: PREFAB_OVERRIDE,
	allocator := context.allocator,
) -> bool {
	if instance == nil do return false
	local := override
	index := level_prefab_instance_override_index(
		instance, local.node_id, local.kind,
	)
	if index >= 0 {
		prefab_override_assign(&instance.overrides[index], &local, allocator)
		return true
	}
	if len(instance.overrides) >= int(PREFAB_MAX_OVERRIDES) do return false
	append(&instance.overrides, prefab_override_clone(&local, allocator))
	return true
}

@(private)
level_prefab_instance_clear_override :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	node_id: u128,
	kind: PREFAB_OVERRIDE_KIND,
	allocator := context.allocator,
) -> bool {
	index := level_prefab_instance_override_index(instance, node_id, kind)
	if index < 0 do return false
	prefab_override_free(&instance.overrides[index], allocator)
	ordered_remove(&instance.overrides, index)
	return true
}

@(private)
level_prefab_instances_clear :: proc(
	instances: ^[dynamic]LEVEL_PREFAB_INSTANCE,
	allocator := context.allocator,
) {
	if instances == nil do return
	for &instance in instances^ do level_prefab_instance_free(&instance, allocator)
	if instances^ != nil do delete(instances^)
	instances^ = nil
}

@(private)
level_prefab_instance_index_by_id :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &instance, index in LEVEL_DOC_VALUE.prefabs {
		if instance.id == id do return index
	}
	return -1
}

@(private)
level_prefab_selection_clear :: proc() {
	LEVEL.selected_prefab_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_prefab_selection_set :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	if level_prefab_instance_index_by_id(id) < 0 || !level_layer_object_selectable(id) {
		level_prefab_selection_clear()
		return false
	}
	LEVEL.selected_prefab_id = id
	return true
}

@(private)
level_prefab_selection_prune :: proc() {
	if LEVEL.selected_prefab_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return
	if level_prefab_instance_index_by_id(LEVEL.selected_prefab_id) < 0 ||
	   !level_layer_object_selectable(LEVEL.selected_prefab_id) {
		level_prefab_selection_clear()
	}
}

@(private)
level_prefab_instance_signature :: proc() -> u64 {
	sig := u64(len(LEVEL_DOC_VALUE.prefabs))
	for &instance in LEVEL_DOC_VALUE.prefabs {
		sig = sig * 0x100_0000_01B3 ~ u64(instance.id)
		sig = sig * 0x100_0000_01B3 ~ u64(len(instance.entities))
	}
	return sig
}

@(private)
level_prefab_instance_prefix :: proc(
	instance_id: CoreEditor.Level_Object_ID,
	buf: []u8,
) -> string {
	return fmt.bprintf(buf, "Prefab #%v ", u64(instance_id))
}

@(private)
level_prefab_instance_entity_valid :: proc(
	instance_id: CoreEditor.Level_Object_ID,
	entity_index: u32,
	hooks: LEVEL_PREFAB_INSTANCE_HOOKS,
) -> bool {
	if hooks.get == nil do return false
	info: Core.Map_DB_Entity_Info
	if hooks.get(hooks.user, entity_index, &info).error != .None do return false
	prefix_buf: [64]u8
	prefix := level_prefab_instance_prefix(instance_id, prefix_buf[:])
	name := info.name_length > 0 ? string(info.name[:info.name_length]) : ""
	return strings.has_prefix(name, prefix)
}

@(private)
LEVEL_PREFAB_INSTANCE_SPAWN_CONTEXT :: struct {
	hooks:       LEVEL_PREFAB_INSTANCE_HOOKS,
	instance_id: CoreEditor.Level_Object_ID,
	transform:   Core.Map_DB_Transform,
	reuse:       []LEVEL_PREFAB_INSTANCE_ENTITY,
	spawn_index: int,
	entities:    [dynamic]LEVEL_PREFAB_INSTANCE_ENTITY,
}

@(private)
level_prefab_instance_spawn_callback :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	ctx := cast(^LEVEL_PREFAB_INSTANCE_SPAWN_CONTEXT)user
	if ctx == nil || ctx.hooks.spawn == nil {
		return Core.Map_DB_Service_Result{error = .Invalid_Argument}, 0
	}

	out := desc
	is_root := !out.has_parent
	if is_root {
		base := out.has_transform ? out.transform : level_prefab_transform_identity()
		out.transform = level_prefab_transform_mul(ctx.transform, base)
		out.has_transform = true
	}

	prefix_buf: [64]u8
	prefix := level_prefab_instance_prefix(ctx.instance_id, prefix_buf[:])
	name_buf: [320]u8
	out.name = fmt.bprintf(name_buf[:], "%s%s", prefix, out.name)

	result, entity_index := ctx.hooks.spawn(ctx.hooks.user, out)
	if result.error != .None do return result, 0

	stable_id: CoreEditor.Level_Object_ID
	if ctx.spawn_index < len(ctx.reuse) {
		stable_id = ctx.reuse[ctx.spawn_index].stable_id
	} else {
		stable_id = level_id_next()
	}
	append(&ctx.entities, LEVEL_PREFAB_INSTANCE_ENTITY {
		stable_id    = stable_id,
		entity_index = entity_index,
		is_root      = is_root,
	})
	ctx.spawn_index += 1
	return result, entity_index
}

@(private)
level_prefab_instance_remove_mapping_entities :: proc(
	entries: []LEVEL_PREFAB_INSTANCE_ENTITY,
	instance_id: CoreEditor.Level_Object_ID,
	hooks: LEVEL_PREFAB_INSTANCE_HOOKS,
) -> int {
	if hooks.remove == nil || hooks.get == nil do return 0
	removed := 0
	for entry in entries {
		if !entry.is_root do continue
		if !level_prefab_instance_entity_valid(instance_id, entry.entity_index, hooks) do continue
		if hooks.remove(hooks.user, entry.entity_index).error == .None do removed += 1
	}
	return removed
}

// level_prefab_instance_spawn unpacks the instance's `.bprefab` into entities
// through the hooks, applying the instance transform to root nodes. Existing
// mapping entries are reused for stable IDs on undo, then replaced.
@(private)
level_prefab_instance_spawn :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> PREFAB_ERROR {
	if instance == nil || len(instance.source) == 0 do return .Invalid_Argument
	hooks := level_prefab_instance_resolve_hooks(hooks_arg)
	if hooks.spawn == nil || hooks.remove == nil || hooks.get == nil do return .Invalid_Argument

	path := level_prefab_source_resolve(instance.source, EXT.allocator)
	if len(path) == 0 do return .Bad_File
	defer delete(path, EXT.allocator)

	prefab, loaded := prefab_load(path, EXT.allocator)
	if !loaded do return .Bad_File
	defer prefab_destroy(&prefab)

	for &override in instance.overrides {
		if !prefab_apply_override(&prefab, &override) do return .Bad_File
	}

	reuse := make([]LEVEL_PREFAB_INSTANCE_ENTITY, len(instance.entities), EXT.allocator)
	defer delete(reuse, EXT.allocator)
	copy(reuse, instance.entities[:])

	ctx := LEVEL_PREFAB_INSTANCE_SPAWN_CONTEXT {
		hooks       = hooks,
		instance_id = instance.id,
		transform   = instance.transform,
		reuse       = reuse,
		entities    = make([dynamic]LEVEL_PREFAB_INSTANCE_ENTITY, 0, len(prefab.nodes), EXT.allocator),
	}

	entities, _, error := prefab_unpack(
		&prefab, path, 0, false, level_prefab_instance_spawn_callback, &ctx, EXT.allocator,
	)
	if entities != nil do delete(entities, EXT.allocator)
	if error != .None {
		_ = level_prefab_instance_remove_mapping_entities(
			ctx.entities[:], instance.id, hooks,
		)
		delete(ctx.entities)
		return error
	}

	if instance.entities != nil do delete(instance.entities)
	instance.entities = ctx.entities
	level_touch_authoring()
	return .None
}

// level_prefab_instance_rebuild removes the spawned entities and respawns the
// instance with its current placement and overrides.
@(private)
level_prefab_instance_rebuild :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> PREFAB_ERROR {
	if instance == nil do return .Invalid_Argument
	hooks := level_prefab_instance_resolve_hooks(hooks_arg)
	_ = level_prefab_instance_remove_mapping_entities(instance.entities[:], instance.id, hooks)
	if instance.entities != nil do delete(instance.entities)
	instance.entities = nil
	return level_prefab_instance_spawn(instance, &hooks)
}

@(private)
level_prefab_instance_remove_entities :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> int {
	if instance == nil do return 0
	hooks := level_prefab_instance_resolve_hooks(hooks_arg)
	removed := level_prefab_instance_remove_mapping_entities(
		instance.entities[:], instance.id, hooks,
	)
	if instance.entities != nil do delete(instance.entities)
	instance.entities = nil
	return removed
}

// level_prefab_instance_apply_transform_delta transforms live root entities by
// the delta old_transform -> new_transform, preserving manual child/root edits.
@(private)
level_prefab_instance_apply_transform_delta :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	old_transform, new_transform: Core.Map_DB_Transform,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> int {
	if instance == nil do return 0
	hooks := level_prefab_instance_resolve_hooks(hooks_arg)
	if hooks.get == nil || hooks.set_transform == nil do return 0
	if level_prefab_transform_equal(old_transform, new_transform) do return 0

	applied := 0
	for entry in instance.entities {
		if !entry.is_root do continue
		if !level_prefab_instance_entity_valid(instance.id, entry.entity_index, hooks) do continue
		info: Core.Map_DB_Entity_Info
		if hooks.get(hooks.user, entry.entity_index, &info).error != .None do continue
		current := info.has_transform ? info.transform : level_prefab_transform_identity()
		next, ok := level_prefab_transform_apply_delta(current, old_transform, new_transform)
		if !ok do continue
		if hooks.set_transform(hooks.user, entry.entity_index, next).error == .None do applied += 1
	}
	return applied
}

@(private)
level_prefab_instance_set_transform :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	transform: Core.Map_DB_Transform,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> int {
	if instance == nil do return 0
	applied := level_prefab_instance_apply_transform_delta(
		instance, instance.transform, transform, hooks_arg,
	)
	instance.transform = transform
	level_touch_authoring()
	return applied
}

// level_prefab_instance_place_transform creates an instance record and unpacks
// its prefab into MapDB entities at `transform`.
@(private)
level_prefab_instance_place_transform :: proc(
	source: string,
	name: string,
	transform: Core.Map_DB_Transform,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> (id: CoreEditor.Level_Object_ID, ok: bool) {
	if len(source) == 0 do return CoreEditor.LEVEL_OBJECT_ID_INVALID, false
	instance := LEVEL_PREFAB_INSTANCE {
		id        = level_id_next(),
		source    = strings.clone(source, EXT.allocator),
		transform = transform,
	}
	if len(name) > 0 do instance.name = strings.clone(name, EXT.allocator)
	if level_prefab_instance_spawn(&instance, hooks_arg) != .None {
		level_prefab_instance_free(&instance, EXT.allocator)
		return CoreEditor.LEVEL_OBJECT_ID_INVALID, false
	}
	instances := &LEVEL_DOC_VALUE.prefabs
	if instances^ == nil do instances^ = make([dynamic]LEVEL_PREFAB_INSTANCE, 0, 4, EXT.allocator)
	append(instances, instance)
	level_touch_authoring()
	return instance.id, true
}

@(private)
level_prefab_instance_place :: proc(
	source: string,
	name: string,
	position: [3]f32,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> (id: CoreEditor.Level_Object_ID, ok: bool) {
	return level_prefab_instance_place_transform(
		source, name, level_prefab_transform_position(position), hooks_arg,
	)
}

@(private)
level_prefab_instance_delete :: proc(
	id: CoreEditor.Level_Object_ID,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> bool {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return false
	hooks := level_prefab_instance_resolve_hooks(hooks_arg)
	instances := &LEVEL_DOC_VALUE.prefabs
	index := level_prefab_instance_index_by_id(id)
	if index < 0 do return false

	before := level_prefab_instance_clone(&instances^[index], EXT.allocator)
	_ = level_prefab_instance_remove_mapping_entities(
		instances^[index].entities[:], id, hooks,
	)
	level_prefab_instance_free(&instances^[index], EXT.allocator)
	ordered_remove(instances, index)
	if LEVEL.selected_prefab_id == id do level_prefab_selection_clear()
	level_touch_authoring()
	_ = level_undo_push_prefab_remove(index, before, &hooks)
	return true
}
