// PCG model asset references and bounded MapDB entity commit. Commit evaluates
// the generator synchronously, reconciles by stable point ID (preserving
// existing entities and their manual transforms), removes stale generated
// entities that still belong to the generator, and persists the stable-ID ↔
// entity_index mapping in `.blevel` section 12.
package BF_Editor_Level

import "core:fmt"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(private)
level_pcg_generator_label :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	allocator := context.temp_allocator,
) -> string {
	if generator == nil do return ""
	if len(generator.name) > 0 do return strings.clone(generator.name, allocator)
	return fmt.aprintf("Generator #%v", u64(generator.id), allocator = allocator)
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
	for i in 0 ..< len(generator.assets) {
		if !strings.equal_fold(generator.assets[i].source, source) do continue
		generator.assets[i].asset_id = asset_id
		if weight > 0 do generator.assets[i].weight = weight
		level_touch_authoring()
		return i
	}
	if generator.assets == nil {
		generator.assets = make([dynamic]LEVEL_PCG_ASSET, 0, 4, allocator)
	}
	append(&generator.assets, LEVEL_PCG_ASSET {
		asset_id = asset_id,
		source   = strings.clone(source, allocator),
		weight   = weight > 0 ? weight : f32(1),
	})
	level_touch_authoring()
	return len(generator.assets) - 1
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
level_pcg_commit_hooks_default :: proc() -> LEVEL_PCG_COMMIT_HOOKS {
	return LEVEL_PCG_COMMIT_HOOKS {
		spawn  = level_pcg_commit_default_spawn,
		remove = level_pcg_commit_default_remove,
		get    = level_pcg_commit_default_get,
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

	if !level_pcg_evaluate_generator(id, false) {
		return false
	}
	preview_index := level_pcg_preview_find(id)
	if preview_index < 0 {
		level_pcg_generator_set_status(generator, .Error, "PCG commit failed: no preview was produced")
		return false
	}
	points := LEVEL_PCG_STATE_VALUE.previews[preview_index].points
	if len(points) > LEVEL_PCG_COMMIT_CAP {
		level_pcg_generator_set_status(
			generator, .Error,
			fmt.tprintf(
				"Commit would create %d entities, above the %d entity budget",
				len(points), LEVEL_PCG_COMMIT_CAP,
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
	user := hooks_arg != nil ? hooks.user : nil

	prefix := fmt.tprintf("PCG #%v ", u64(generator.id))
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
		if !strings.has_prefix(name, prefix) {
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

	new_by_id := make(map[CoreEditor.Level_Object_ID]u32, len(points))
	defer delete(new_by_id)
	created := make([dynamic]u32, 0, len(points))
	defer delete(created)

	for point, point_index in points {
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
		result, entity_index := hooks.spawn(user, desc)
		delete(name)
		if result.error != .None {
			message := level_pcg_commit_error_text(result)
			for created_index in created {
				_ = hooks.remove(user, created_index)
			}
			level_pcg_generator_set_status(
				generator, .Error,
				fmt.tprintf("PCG commit failed while creating entity #%d: %s", point_index, message),
			)
			return false
		}
		new_by_id[point.id] = entity_index
		append(&created, entity_index)
	}

	failed_entries := make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(stale))
	defer delete(failed_entries)
	for entry in stale {
		if hooks.remove(user, entry.entity_index).error != .None {
			append(&failed_entries, entry)
		}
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

	if len(failed_entries) > 0 {
		level_pcg_generator_set_status(
			generator, .Error,
			fmt.tprintf(
				"Committed %d entities (%d new), but could not remove %d stale entities",
				len(committed), len(created), len(failed_entries),
			),
		)
		level_touch_authoring()
		return false
	}
	level_pcg_generator_set_status(
		generator, .Ok,
		fmt.tprintf(
			"Committed %d entities (%d new, %d removed, %d stale mappings dropped)",
			len(committed), len(created), removed, dropped_stale,
		),
	)
	level_touch_authoring()
	return true
}
