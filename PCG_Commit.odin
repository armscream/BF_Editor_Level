// PCG model asset references and bounded MapDB entity commit. Commit evaluates
// the generator synchronously, reconciles by stable point ID (preserving
// existing entities and their manual transforms), removes stale generated
// entities that still belong to the generator, and persists the stable-ID ↔
// entity_index mapping in `.blevel` section 12.
package BF_Editor_Level

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreSchema "../../Core/Schema"
import formats "../../Shared/Asset_Formats"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

// LEVEL_PCG_ENTITY_SNAPSHOT stores an owned descriptor for entities created or
// removed by a commit so undo/redo can recreate them through the commit hooks.
LEVEL_PCG_ENTITY_SNAPSHOT :: struct {
	stable_id:   CoreEditor.Level_Object_ID,
	entity_index: u32,
	name:        string,
	transform:   Core.Map_DB_Transform,
	has_transform: bool,
	model_source: string,
	has_model:   bool,
	asset_id:    Core.Asset_ID,
	asset_source: string,
	has_bounds:  bool,
	bounds:      mth.AABB,
	has_physics: bool,
	physics:     Core.Map_DB_Physics,
	// Owned compact shape/point copies; valid until the snapshot is freed.
	physics_shapes: []Core.Map_DB_Physics_Shape,
	physics_points: [][3]f32,
	// Owned Entity Spawner archetype applied to the spawned entity, empty when
	// the source point carried none.
	archetype: string,
}

@(private)
level_pcg_entity_snapshot_free :: proc(snapshot: ^LEVEL_PCG_ENTITY_SNAPSHOT, allocator := context.allocator) {
	if snapshot == nil do return
	if len(snapshot.name) > 0 do delete(snapshot.name, allocator)
	if len(snapshot.model_source) > 0 do delete(snapshot.model_source, allocator)
	if len(snapshot.asset_source) > 0 do delete(snapshot.asset_source, allocator)
	if len(snapshot.archetype) > 0 do delete(snapshot.archetype, allocator)
	Core.map_db_physics_shapes_destroy(snapshot.physics_shapes, snapshot.physics_points, allocator)
	snapshot^ = {}
}

@(private)
level_pcg_entity_snapshot_desc :: proc(
	snapshot: ^LEVEL_PCG_ENTITY_SNAPSHOT,
) -> Core.Map_DB_Entity_Desc {
	return Core.Map_DB_Entity_Desc {
		name          = snapshot.name,
		transform     = snapshot.transform,
		has_transform = snapshot.has_transform,
		render_model  = Core.Map_DB_Render_Model_Desc{
			source    = snapshot.model_source,
			has_model = snapshot.has_model,
		},
		has_bounds   = snapshot.has_bounds,
		bounds       = snapshot.bounds,
		asset_id     = snapshot.asset_id,
		asset_source = snapshot.asset_source,
		has_physics  = snapshot.has_physics,
		physics      = snapshot.physics,
		physics_shapes      = len(snapshot.physics_shapes) > 0 ? raw_data(snapshot.physics_shapes) : nil,
		physics_shape_count = u32(len(snapshot.physics_shapes)),
		physics_points      = len(snapshot.physics_points) > 0 ? raw_data(snapshot.physics_points) : nil,
		physics_point_count = u32(len(snapshot.physics_points)),
	}
}

@(private)
level_pcg_entity_snapshot_from_desc :: proc(
	stable_id: CoreEditor.Level_Object_ID,
	entity_index: u32,
	desc: Core.Map_DB_Entity_Desc,
	allocator := context.allocator,
	archetype := "",
) -> LEVEL_PCG_ENTITY_SNAPSHOT {
	snapshot := LEVEL_PCG_ENTITY_SNAPSHOT {
		stable_id     = stable_id,
		entity_index  = entity_index,
		transform     = desc.transform,
		has_transform = desc.has_transform,
		has_model     = desc.render_model.has_model,
		asset_id      = desc.asset_id,
		has_bounds    = desc.has_bounds,
		bounds        = desc.bounds,
		has_physics   = desc.has_physics,
		physics       = desc.physics,
		archetype     = len(archetype) > 0 ? strings.clone(archetype, allocator) : "",
	}
	if desc.has_physics {
		src := desc
		snapshot.physics_shapes, snapshot.physics_points = Core.map_db_physics_desc_shapes_clone(&src, allocator)
		snapshot.physics.shape_count = u16(len(snapshot.physics_shapes))
		snapshot.physics.shape_offset = 0
	}
	if len(desc.name) > 0 do snapshot.name = strings.clone(desc.name, allocator)
	if len(desc.render_model.source) > 0 {
		snapshot.model_source = strings.clone(desc.render_model.source, allocator)
	}
	if len(desc.asset_source) > 0 do snapshot.asset_source = strings.clone(desc.asset_source, allocator)
	return snapshot
}

@(private)
level_pcg_entity_snapshot_from_info :: proc(
	stable_id: CoreEditor.Level_Object_ID,
	entity_index: u32,
	info: ^Core.Map_DB_Entity_Info,
	allocator := context.allocator,
) -> LEVEL_PCG_ENTITY_SNAPSHOT {
	snapshot := LEVEL_PCG_ENTITY_SNAPSHOT {
		stable_id     = stable_id,
		entity_index  = entity_index,
		transform     = info.transform,
		has_transform = info.has_transform,
		has_model     = info.has_render_model,
		asset_id      = info.asset_id,
		has_bounds    = info.has_bounds,
		bounds        = info.bounds_local,
		has_physics   = info.has_physics,
		physics       = info.physics,
	}
	if info.has_physics {
		snapshot.physics_shapes, snapshot.physics_points = Core.map_db_physics_shapes_clone(info, allocator)
		snapshot.physics.shape_count = u16(len(snapshot.physics_shapes))
		snapshot.physics.shape_offset = 0
	}
	if info.name_length > 0 {
		snapshot.name = strings.clone(string(info.name[:info.name_length]), allocator)
	}
	if info.model_length > 0 {
		snapshot.model_source = strings.clone(string(info.model[:info.model_length]), allocator)
	}
	if info.asset_source_length > 0 {
		snapshot.asset_source = strings.clone(string(info.asset_source[:info.asset_source_length]), allocator)
	}
	if info.archetype_length > 0 {
		snapshot.archetype = strings.clone(string(info.archetype[:info.archetype_length]), allocator)
	}
	return snapshot
}

@(private)
level_pcg_override_index :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	stable_id: CoreEditor.Level_Object_ID,
) -> int {
	if generator == nil do return -1
	for override, index in generator.overrides {
		if override.stable_id == stable_id do return index
	}
	return -1
}

@(private)
level_pcg_generator_set_override :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	stable_id: CoreEditor.Level_Object_ID,
	position: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	allocator := context.allocator,
) -> int {
	if generator == nil || stable_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	override := LEVEL_PCG_OVERRIDE {
		stable_id     = stable_id,
		position      = position,
		rotation      = rotation,
		scale         = scale,
		has_transform = true,
	}
	if index := level_pcg_override_index(generator, stable_id); index >= 0 {
		override.has_asset_slot = generator.overrides[index].has_asset_slot
		override.asset_slot = generator.overrides[index].asset_slot
		generator.overrides[index] = override
		level_touch_authoring()
		return index
	}
	if generator.overrides == nil {
		generator.overrides = make([dynamic]LEVEL_PCG_OVERRIDE, 0, 4, allocator)
	}
	append(&generator.overrides, override)
	level_touch_authoring()
	return len(generator.overrides) - 1
}

@(private)
level_pcg_generator_set_override_asset_slot :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	stable_id: CoreEditor.Level_Object_ID,
	asset_slot: u32,
	allocator := context.allocator,
) -> int {
	if generator == nil || stable_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	index := level_pcg_override_index(generator, stable_id)
	if index < 0 {
		if generator.overrides == nil {
			generator.overrides = make([dynamic]LEVEL_PCG_OVERRIDE, 0, 4, allocator)
		}
		append(&generator.overrides, LEVEL_PCG_OVERRIDE {
			stable_id = stable_id,
			rotation  = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale     = {1, 1, 1},
		})
		index = len(generator.overrides) - 1
	}
	generator.overrides[index].has_asset_slot = true
	generator.overrides[index].asset_slot = asset_slot
	level_touch_authoring()
	return index
}

@(private)
level_pcg_generator_clear_overrides :: proc(generator: ^LEVEL_PCG_GENERATOR) -> bool {
	if generator == nil || len(generator.overrides) == 0 do return false
	clear(&generator.overrides)
	LEVEL_PCG_STATE_VALUE.selected_override_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	level_touch_authoring()
	return true
}

level_pcg_generator_override_find :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	stable_id: CoreEditor.Level_Object_ID,
) -> int {
	if generator == nil || stable_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for override, index in generator.overrides {
		if override.stable_id == stable_id do return index
	}
	return -1
}

level_pcg_generator_remove_override :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	stable_id: CoreEditor.Level_Object_ID,
) -> bool {
	index := level_pcg_generator_override_find(generator, stable_id)
	if index < 0 do return false
	ordered_remove(&generator.overrides, index)
	if LEVEL_PCG_STATE_VALUE.selected_override_id == stable_id {
		LEVEL_PCG_STATE_VALUE.selected_override_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
	level_touch_authoring()
	return true
}

// level_pcg_bounds_rebase_overrides carries world-space manual overrides with
// the bounds when its transform moves/rotates/scales. Overrides stay in the
// same bounds-local frame, so moving the bounds carries them along.
level_pcg_bounds_rebase_overrides :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	old_transform, new_transform: Core.Map_DB_Transform,
) -> int {
	if generator == nil || len(generator.overrides) == 0 do return 0
	old_m := mth.mat4_from_trs(old_transform.position, old_transform.rotation, old_transform.scale)
	inv, inv_ok := mth.mat4_inverse(old_m)
	if !inv_ok do return 0
	new_m := mth.mat4_from_trs(new_transform.position, new_transform.rotation, new_transform.scale)
	delta := mth.mat4_mul(new_m, inv)
	rebased := 0
	for &override in generator.overrides {
		old_override := mth.mat4_from_trs(override.position, override.rotation, override.scale)
		new_override := mth.mat4_mul(delta, old_override)
		position, rotation, scale := mth.mat4_decompose_trs(new_override)
		if !level_pcg_transform_equal(
			override.position, override.rotation, override.scale, position, rotation, scale,
		) {
			override.position = position
			override.rotation = rotation
			override.scale = scale
			rebased += 1
		}
	}
	if rebased > 0 do level_touch_authoring()
	return rebased
}

level_pcg_override_select :: proc(stable_id: CoreEditor.Level_Object_ID) -> bool {
	LEVEL_PCG_STATE_VALUE.selected_override_id = stable_id
	return stable_id != CoreEditor.LEVEL_OBJECT_ID_INVALID
}

level_pcg_generator_selected_override :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
) -> (override: ^LEVEL_PCG_OVERRIDE, index: int) {
	index = level_pcg_generator_override_find(generator, LEVEL_PCG_STATE_VALUE.selected_override_id)
	if index < 0 do return nil, -1
	return &generator.overrides[index], index
}

level_pcg_override_translate_selected :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	delta: [3]f32,
) -> bool {
	override, index := level_pcg_generator_selected_override(generator)
	if override == nil do return false
	_ = index
	override.position += delta
	level_touch_authoring()
	return true
}

level_pcg_override_rotate_selected :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	rotation: quaternion128,
) -> bool {
	override, index := level_pcg_generator_selected_override(generator)
	if override == nil do return false
	_ = index
	override.rotation = level_pcg_brush_quat_normalize(mth.quat_mul(rotation, override.rotation))
	level_touch_authoring()
	return true
}

level_pcg_override_scale_selected :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	scale: [3]f32,
) -> bool {
	override, index := level_pcg_generator_selected_override(generator)
	if override == nil do return false
	_ = index
	for axis in 0 ..< 3 {
		if scale[axis] != 0 do override.scale[axis] *= scale[axis]
	}
	level_touch_authoring()
	return true
}

level_pcg_override_replace_selected_variant :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	asset_slot: u32,
	allocator := context.allocator,
) -> bool {
	override, index := level_pcg_generator_selected_override(generator)
	if override == nil do return false
	_ = index
	if int(asset_slot) >= len(generator.assets) do return false
	return level_pcg_generator_set_override_asset_slot(
		generator, override.stable_id, asset_slot, allocator,
	) >= 0
}

level_pcg_override_delete_selected :: proc(generator: ^LEVEL_PCG_GENERATOR) -> bool {
	return level_pcg_generator_remove_override(generator, LEVEL_PCG_STATE_VALUE.selected_override_id)
}

@(private)
level_pcg_transform_equal :: proc(
	a_pos: [3]f32, a_rot: quaternion128, a_scale: [3]f32,
	b_pos: [3]f32, b_rot: quaternion128, b_scale: [3]f32,
) -> bool {
	eps := f32(1e-3)
	for axis in 0 ..< 3 {
		if abs(a_pos[axis] - b_pos[axis]) > eps do return false
		if abs(a_scale[axis] - b_scale[axis]) > eps do return false
	}
	return abs(a_rot.x - b_rot.x) <= eps && abs(a_rot.y - b_rot.y) <= eps &&
	       abs(a_rot.z - b_rot.z) <= eps && abs(a_rot.w - b_rot.w) <= eps
}

// level_pcg_apply_overrides applies the generator's manual override records to a
// point slice. It returns how many overrides matched a point and how many no
// longer match generated output (source conflicts).
@(private)
level_pcg_apply_overrides :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	points: []LEVEL_PCG_POINT,
) -> (matched: int, conflicts: int) {
	if generator == nil || len(generator.overrides) == 0 do return 0, 0
	for override in generator.overrides {
		found := false
		for &point in points {
			if point.id != override.stable_id do continue
			if override.has_transform {
				point.position = override.position
				point.rotation = override.rotation
				point.scale = override.scale
			}
			if override.has_asset_slot do point.asset_slot = override.asset_slot
			point.flags |= {.Overridden}
			found = true
			matched += 1
			break
		}
		if !found do conflicts += 1
	}
	return
}

@(private)
level_pcg_resolve_asset_id :: proc(asset: ^LEVEL_PCG_ASSET) -> Core.Asset_ID {
	if asset == nil || len(asset.source) == 0 do return Core.ASSET_INVALID
	db := Core.engine_asset_db()
	if !Core.asset_db_is_valid(db) do return asset.asset_id
	if id := Core.asset_find(db, .Model, asset.source); id != Core.ASSET_INVALID {
		asset.asset_id = id
		return id
	}
	if id := Core.asset_intern(db, .Model, asset.source); id != Core.ASSET_INVALID {
		asset.asset_id = id
		return id
	}
	return asset.asset_id
}

@(private)
level_pcg_committed_equal :: proc(
	a, b: []LEVEL_PCG_COMMITTED_ENTITY,
) -> bool {
	if len(a) != len(b) do return false
	for entry, i in a {
		if entry.stable_id != b[i].stable_id || entry.entity_index != b[i].entity_index {
			return false
		}
	}
	return true
}

@(private)
level_pcg_overrides_equal :: proc(a, b: []LEVEL_PCG_OVERRIDE) -> bool {
	if len(a) != len(b) do return false
	for entry, i in a {
		other := b[i]
		if entry.stable_id != other.stable_id do return false
		if entry.has_asset_slot != other.has_asset_slot do return false
		if entry.has_asset_slot && entry.asset_slot != other.asset_slot do return false
		if !level_pcg_transform_equal(
			entry.position, entry.rotation, entry.scale,
			other.position, other.rotation, other.scale,
		) {
			return false
		}
	}
	return true
}

@(private)
level_pcg_generator_label :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	allocator := context.temp_allocator,
) -> string {
	if generator == nil do return ""
	if len(generator.name) > 0 do return strings.clone(generator.name, allocator)
	return fmt.aprintf("Bounds #%v", u64(generator.id), allocator = allocator)
}

@(private)
level_pcg_generator_add_asset :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	asset_id: Core.Asset_ID,
	source: string,
	weight := f32(1),
	allocator := context.allocator,
) -> int {
	if generator == nil || len(source) == 0 do return -1
	if strings.equal_fold(filepath.ext(source), formats.FOLIAGE_VARIANTS_EXTENSION) {
		added, ok := level_pcg_variation_manifest_expand(generator, source, weight, allocator)
		if ok && added > 0 {
			return len(generator.assets) - added
		}
	}
	return level_pcg_generator_append_asset(generator, asset_id, source, weight, "", allocator)
}

@(private)
level_pcg_generator_remove_asset :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	index: int,
	allocator := context.allocator,
) -> bool {
	if generator == nil || index < 0 || index >= len(generator.assets) do return false
	if len(generator.assets[index].source) > 0 {
		delete(generator.assets[index].source, allocator)
	}
	if len(generator.assets[index].tags) > 0 {
		delete(generator.assets[index].tags, allocator)
	}
	ordered_remove(&generator.assets, index)
	level_touch_authoring()
	return true
}

@(private)
level_pcg_commit_default_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	_ = user
	return Core.engine_mapdb_add_entity(desc)
}

@(private)
level_pcg_commit_default_remove :: proc(
	user: rawptr,
	entity_index: u32,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_remove_entity(entity_index)
}

@(private)
level_pcg_commit_default_get :: proc(
	user: rawptr,
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_get_entity(entity_index, out)
}

@(private)
level_pcg_commit_default_spawn_at :: proc(
	user: rawptr,
	entity_index: u32,
	desc: Core.Map_DB_Entity_Desc,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_add_entity_at(entity_index, desc)
}

@(private)
level_pcg_commit_default_set_transform :: proc(
	user: rawptr,
	entity_index: u32,
	transform: Core.Map_DB_Transform,
) -> Core.Map_DB_Service_Result {
	_ = user
	return Core.engine_mapdb_set_entity_transform(entity_index, transform)
}

// level_pcg_commit_default_apply_archetype adds the archetype's authored
// components and system attachments to a freshly committed entity. The point
// already owns the transform and the generator asset supplies the render model
// source, so those legacy keys are skipped (only the archetype's render flags
// are merged). Existing component/system records are left alone so manual
// tweaks on a committed entity survive a re-commit.
@(private)
level_pcg_commit_default_apply_archetype :: proc(entity_index: u32, archetype_key: string) {
	if EXT.schemas == nil || len(archetype_key) == 0 do return
	desc := CoreSchema.archetype_find(&EXT.schemas.archetypes, archetype_key)
	if desc == nil do return

	for component in desc.components {
		if component.type_key == "transform" || component.type_key == "light" do continue
		if component.type_key == "render_model" {
			for field in component.fields {
				if field.name != "flags" do continue
				flags := [1]Core.Component_Field_Value{field}
				_ = Core.engine_mapdb_set_component(entity_index, "render_model", "", flags[:])
			}
			continue
		}
		if level_pcg_commit_entity_has_component(entity_index, component.type_key, component.name) {
			continue
		}
		_ = Core.engine_mapdb_add_component(
			entity_index, component.type_key, component.name, component.fields,
		)
	}

	for system in desc.systems {
		if level_pcg_commit_entity_has_system(entity_index, system.type_key) do continue
		_ = Core.engine_mapdb_add_system_attachment(
			entity_index, system.type_key, system.enabled, system.config,
		)
	}
}

@(private)
level_pcg_commit_entity_has_component :: proc(entity_index: u32, type_key, name: string) -> bool {
	count := Core.engine_mapdb_component_count(entity_index)
	for i in 0 ..< count {
		info: Core.Map_DB_Component_Info
		if Core.engine_mapdb_component_at(entity_index, i, &info).error != .None do continue
		key := ""
		if info.type_key != nil && info.type_key_length > 0 {
			key = string(info.type_key[:info.type_key_length])
		}
		instance := ""
		if info.name != nil && info.name_length > 0 {
			instance = string(info.name[:info.name_length])
		}
		if strings.equal_fold(key, type_key) && strings.equal_fold(instance, name) do return true
	}
	return false
}

@(private)
level_pcg_commit_entity_has_system :: proc(entity_index: u32, type_key: string) -> bool {
	count := Core.engine_mapdb_system_count(entity_index)
	for i in 0 ..< count {
		info: Core.Map_DB_System_Info
		if Core.engine_mapdb_system_at(entity_index, i, &info).error != .None do continue
		key := ""
		if info.type_key != nil && info.type_key_length > 0 {
			key = string(info.type_key[:info.type_key_length])
		}
		if strings.equal_fold(key, type_key) do return true
	}
	return false
}

@(private)
level_pcg_commit_default_set_archetype :: proc(
	user: rawptr,
	entity_index: u32,
	archetype: string,
) -> Core.Map_DB_Service_Result {
	_ = user
	result := Core.engine_mapdb_set_entity_archetype(entity_index, archetype)
	if result.error == .None do level_pcg_commit_default_apply_archetype(entity_index, archetype)
	return result
}

@(private)
level_pcg_commit_hooks_default :: proc() -> LEVEL_PCG_COMMIT_HOOKS {
	return LEVEL_PCG_COMMIT_HOOKS {
		spawn  = level_pcg_commit_default_spawn,
		remove = level_pcg_commit_default_remove,
		get    = level_pcg_commit_default_get,
		spawn_at = level_pcg_commit_default_spawn_at,
		set_transform = level_pcg_commit_default_set_transform,
		set_archetype = level_pcg_commit_default_set_archetype,
	}
}

@(private)
level_pcg_commit_error_text :: proc(
	result: Core.Map_DB_Service_Result,
	allocator := context.temp_allocator,
) -> string {
	if len(result.message) > 0 do return strings.clone(result.message, allocator)
	return fmt.aprintf("map service error %v", result.error, allocator = allocator)
}

// level_pcg_commit_generator commits the generator's evaluated point set to
// MapDB entities. Only `.Commit_Entities` generators may commit, and the point
// count is bounded by LEVEL_PCG_COMMIT_CAP.
@(private)
level_pcg_commit_generator :: proc(
	id: CoreEditor.Level_Object_ID,
	hooks_arg: ^LEVEL_PCG_COMMIT_HOOKS = nil,
) -> bool {
	if !level_doc_open() do return false
	index := level_pcg_generator_index_by_id(id)
	if index < 0 do return false
	generator := &LEVEL_DOC_VALUE.generators[index]

	if generator.output_policy != .Commit_Entities {
		level_pcg_generator_set_status(
			generator, .Error,
			"Set the output policy to Commit Entities before committing",
		)
		return false
	}
	if len(generator.assets) == 0 {
		level_pcg_generator_set_status(
			generator, .Error,
			"Commit needs at least one model asset; add one in the PCG section",
		)
		return false
	}
	for &asset in generator.assets do _ = level_pcg_resolve_asset_id(&asset)

	if !level_pcg_evaluate_generator(id, false) {
		return false
	}
	preview_index := level_pcg_preview_find(id)
	if preview_index < 0 {
		level_pcg_generator_set_status(generator, .Error, "PCG commit failed: no preview was produced")
		return false
	}
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	commit_cap := LEVEL_PCG_COMMIT_CAP
	if preview.output_cap > 0 do commit_cap = min(preview.output_cap, LEVEL_PCG_COMMIT_CAP)
	points := preview.points
	if len(points) > commit_cap {
		level_pcg_generator_set_status(
			generator, .Error,
			fmt.tprintf(
				"Commit would create %d entities, above the %d entity budget",
				len(points), commit_cap,
			),
		)
		return false
	}
	for point in points {
		if int(point.asset_slot) >= len(generator.assets) {
			level_pcg_generator_set_status(
				generator, .Error,
				fmt.tprintf(
					"Point references missing asset slot %d; bind an Asset Selection asset",
					point.asset_slot,
				),
			)
			return false
		}
	}

	hooks := hooks_arg != nil ? hooks_arg^ : level_pcg_commit_hooks_default()
	if hooks.spawn == nil || hooks.remove == nil || hooks.get == nil {
		level_pcg_generator_set_status(generator, .Error, "PCG commit hooks are incomplete")
		return false
	}
	if hooks.set_archetype == nil {
		for &point in points {
			if len(level_pcg_point_archetype(&point)) > 0 {
				level_pcg_generator_set_status(
					generator, .Error,
					"PCG commit hooks cannot apply Entity Spawner archetypes",
				)
				return false
			}
		}
	}
	user := hooks_arg != nil ? hooks.user : nil

	before_committed := make([]LEVEL_PCG_COMMITTED_ENTITY, len(generator.committed), EXT.allocator)
	copy(before_committed, generator.committed[:])
	before_overrides := make([]LEVEL_PCG_OVERRIDE, len(generator.overrides), EXT.allocator)
	copy(before_overrides, generator.overrides[:])
	before_points := make([]LEVEL_PCG_POINT, len(points), EXT.allocator)
	copy(before_points, points)
	defer delete(before_points, EXT.allocator)
	before_bounds := preview.bounds
	before_have_bounds := preview.have_bounds

	prefix_label := len(preview.output_label) > 0 ? preview.output_label : "PCG"
	prefix := fmt.tprintf("%s #%v ", prefix_label, u64(generator.id))
	owner_marker := fmt.tprintf(" #%v ", u64(generator.id))
	point_by_id := make(map[CoreEditor.Level_Object_ID]int, len(points))
	defer delete(point_by_id)
	for point, i in points {
		if _, exists := point_by_id[point.id]; !exists {
			point_by_id[point.id] = i
		}
	}

	kept_by_id := make(map[CoreEditor.Level_Object_ID]u32, len(generator.committed))
	defer delete(kept_by_id)
	stale := make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(generator.committed))
	defer delete(stale)
	dropped_stale := 0

	for entry in generator.committed {
		if _, duplicate := kept_by_id[entry.stable_id]; duplicate do continue
		info: Core.Map_DB_Entity_Info
		if hooks.get(user, entry.entity_index, &info).error != .None {
			dropped_stale += 1
			continue
		}
		name := info.name_length > 0 ? string(info.name[:info.name_length]) : ""
		if !strings.contains(name, owner_marker) {
			// The index was recycled by an unrelated entity; never remove it.
			dropped_stale += 1
			continue
		}
		if _, still_generated := point_by_id[entry.stable_id]; still_generated {
			kept_by_id[entry.stable_id] = entry.entity_index
		} else {
			append(&stale, entry)
		}
	}

	// Manual entity transforms on kept entities become explicit override records so
	// they survive entity removal and regeneration.
	captured_overrides := 0
	for point, point_index in points {
		entity_index, kept := kept_by_id[point.id]
		if !kept do continue
		info: Core.Map_DB_Entity_Info
		if hooks.get(user, entity_index, &info).error != .None do continue
		if !info.has_transform do continue
		transform := info.transform
		if level_pcg_transform_equal(
			transform.position, transform.rotation, transform.scale,
			point.position, point.rotation, point.scale,
		) {
			continue
		}
		_ = level_pcg_generator_set_override(
			generator, point.id, transform.position, transform.rotation, transform.scale,
			EXT.allocator,
		)
		points[point_index].position = transform.position
		points[point_index].rotation = transform.rotation
		points[point_index].scale = transform.scale
		points[point_index].flags |= {.Overridden}
		captured_overrides += 1
	}

	// Kept entities follow the graph's Entity Spawner archetype when it changes.
	archetype_updates_failed := 0
	if hooks.set_archetype != nil {
		for &point in points {
			entity_index, kept := kept_by_id[point.id]
			if !kept do continue
			info: Core.Map_DB_Entity_Info
			if hooks.get(user, entity_index, &info).error != .None do continue
			current := ""
			if info.archetype_length > 0 {
				current = string(info.archetype[:info.archetype_length])
			}
			wanted := level_pcg_point_archetype(&point)
			if strings.equal_fold(current, wanted) do continue
			if hooks.set_archetype(user, entity_index, wanted).error != .None {
				archetype_updates_failed += 1
			}
		}
	}
	if captured_overrides > 0 && preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		if len(preview.points) > 0 {
			bounds := mth.AABB{min = preview.points[0].position, max = preview.points[0].position}
			for point in preview.points {
				bounds.min.x = min(bounds.min.x, point.position.x)
				bounds.min.y = min(bounds.min.y, point.position.y)
				bounds.min.z = min(bounds.min.z, point.position.z)
				bounds.max.x = max(bounds.max.x, point.position.x)
				bounds.max.y = max(bounds.max.y, point.position.y)
				bounds.max.z = max(bounds.max.z, point.position.z)
			}
			preview.bounds = bounds
			preview.have_bounds = true
		}
	}

	new_by_id := make(map[CoreEditor.Level_Object_ID]u32, len(points))
	defer delete(new_by_id)
	created := make([dynamic]u32, 0, len(points))
	defer delete(created)
	created_snapshots := make([dynamic]LEVEL_PCG_ENTITY_SNAPSHOT, 0, len(points), EXT.allocator)

	for &point, point_index in points {
		if _, existing := kept_by_id[point.id]; existing do continue
		if _, already := new_by_id[point.id]; already do continue
		asset := &generator.assets[int(point.asset_slot)]
		name := fmt.aprintf("%s#%d", prefix, point_index)
		desc := Core.Map_DB_Entity_Desc {
			name          = name,
			has_transform = true,
			transform     = Core.Map_DB_Transform {
				position = point.position,
				rotation = point.rotation,
				scale    = point.scale,
			},
			render_model = {source = asset.source, has_model = true},
			asset_id     = asset.asset_id,
			asset_source = asset.source,
		}
		archetype := level_pcg_point_archetype(&point)
		result, entity_index := hooks.spawn(user, desc)
		archetype_failed := false
		if result.error == .None && len(archetype) > 0 && hooks.set_archetype != nil {
			result = hooks.set_archetype(user, entity_index, archetype)
			archetype_failed = result.error != .None
		}
		if result.error != .None {
			if archetype_failed do _ = hooks.remove(user, entity_index)
			delete(name)
			message := level_pcg_commit_error_text(result)
			for created_index in created {
				_ = hooks.remove(user, created_index)
			}
			for &snapshot in created_snapshots {
				level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
			}
			delete(created_snapshots)
			delete(before_committed, EXT.allocator)
			if generator.overrides != nil do delete(generator.overrides)
			generator.overrides = nil
			if len(before_overrides) > 0 {
				generator.overrides = make(
					[dynamic]LEVEL_PCG_OVERRIDE, len(before_overrides), len(before_overrides), EXT.allocator,
				)
				copy(generator.overrides[:], before_overrides)
			}
			delete(before_overrides, EXT.allocator)
			if len(preview.points) == len(before_points) {
				copy(preview.points, before_points)
			}
			preview.bounds = before_bounds
			preview.have_bounds = before_have_bounds
			level_pcg_generator_set_status(
				generator, .Error,
				fmt.tprintf("PCG commit failed while creating entity #%d: %s", point_index, message),
			)
			return false
		}
		append(
			&created_snapshots,
			level_pcg_entity_snapshot_from_desc(
				point.id, entity_index, desc, EXT.allocator, archetype,
			),
		)
		delete(name)
		new_by_id[point.id] = entity_index
		append(&created, entity_index)
	}

	failed_entries := make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(stale))
	defer delete(failed_entries)
	removed_snapshots := make([dynamic]LEVEL_PCG_ENTITY_SNAPSHOT, 0, len(stale), EXT.allocator)
	for entry in stale {
		info: Core.Map_DB_Entity_Info
		if hooks.get(user, entry.entity_index, &info).error != .None {
			append(&failed_entries, entry)
			continue
		}
		snapshot := level_pcg_entity_snapshot_from_info(
			entry.stable_id, entry.entity_index, &info, EXT.allocator,
		)
		if hooks.remove(user, entry.entity_index).error != .None {
			level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
			append(&failed_entries, entry)
			continue
		}
		append(&removed_snapshots, snapshot)
	}
	removed := len(stale) - len(failed_entries)

	committed := make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(points) + len(failed_entries), EXT.allocator)
	for point in points {
		if entity_index, ok := kept_by_id[point.id]; ok {
			append(&committed, LEVEL_PCG_COMMITTED_ENTITY{stable_id = point.id, entity_index = entity_index})
			continue
		}
		if entity_index, ok := new_by_id[point.id]; ok {
			append(&committed, LEVEL_PCG_COMMITTED_ENTITY{stable_id = point.id, entity_index = entity_index})
		}
	}
	for entry in failed_entries do append(&committed, entry)
	if generator.committed != nil do delete(generator.committed)
	generator.committed = committed

	override_conflicts := 0
	for override in generator.overrides {
		if _, matched := point_by_id[override.stable_id]; !matched do override_conflicts += 1
	}

	after_committed := make([]LEVEL_PCG_COMMITTED_ENTITY, len(generator.committed), EXT.allocator)
	copy(after_committed, generator.committed[:])
	after_overrides := make([]LEVEL_PCG_OVERRIDE, len(generator.overrides), EXT.allocator)
	copy(after_overrides, generator.overrides[:])
	changed := !level_pcg_committed_equal(before_committed, after_committed) ||
		!level_pcg_overrides_equal(before_overrides, after_overrides) ||
		len(created_snapshots) > 0 || len(removed_snapshots) > 0
	if changed {
		_ = level_undo_push_pcg_commit(
			generator.id, before_committed, after_committed,
			before_overrides, after_overrides,
			created_snapshots[:], removed_snapshots[:], hooks,
		)
	} else {
		delete(before_committed, EXT.allocator)
		delete(before_overrides, EXT.allocator)
		delete(after_committed, EXT.allocator)
		delete(after_overrides, EXT.allocator)
		for &snapshot in created_snapshots do level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
		delete(created_snapshots)
		for &snapshot in removed_snapshots do level_pcg_entity_snapshot_free(&snapshot, EXT.allocator)
		delete(removed_snapshots)
	}

	conflict_suffix := ""
	if override_conflicts > 0 {
		conflict_suffix = fmt.tprintf(", %d override conflict(s)", override_conflicts)
	}
	if archetype_updates_failed > 0 {
		conflict_suffix = fmt.tprintf(
			"%s, %d archetype update(s) failed", conflict_suffix, archetype_updates_failed,
		)
	}
	if len(failed_entries) > 0 {
		level_pcg_generator_set_status(
			generator, .Error,
			fmt.tprintf(
				"Committed %d entities (%d new), but could not remove %d stale entities%s",
				len(committed), len(created), len(failed_entries), conflict_suffix,
			),
		)
		level_touch_authoring()
		return false
	}
	level_pcg_generator_set_status(
		generator, .Ok,
		fmt.tprintf(
			"Committed %d entities (%d new, %d removed, %d stale mappings dropped, %d overrides)%s",
			len(committed), len(created), removed, dropped_stale,
			len(generator.overrides), conflict_suffix,
		),
	)
	level_touch_authoring()
	return true
}
