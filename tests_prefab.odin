// `.bprefab` round-trip, override, nested-prefab and cycle tests. The spawn
// callback records entity descriptors so unpacking is tested without MapDB.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

PREFAB_TEST_RECORD :: struct {
	name:          string,
	source:        string,
	asset_id:      Core.Asset_ID,
	asset_source:  string,
	parent:        u32,
	has_parent:    bool,
	has_transform: bool,
	transform:     Core.Map_DB_Transform,
	has_bounds:    bool,
	bounds:        mth.AABB,
	has_light:     bool,
	light:         Core.Map_DB_Light,
}

PREFAB_TEST_SPAWN :: struct {
	records: [dynamic]PREFAB_TEST_RECORD,
	fail_at: int,
}

@(private)
prefab_test_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	state := cast(^PREFAB_TEST_SPAWN)user
	index := len(state.records)
	if state.fail_at >= 0 && index == state.fail_at {
		return Core.Map_DB_Service_Result{error = .Invalid_Argument}, 0
	}
	append(&state.records, PREFAB_TEST_RECORD {
		name = strings.clone(desc.name, context.allocator),
		source = strings.clone(desc.render_model.source, context.allocator),
		asset_id = desc.asset_id,
		asset_source = strings.clone(desc.asset_source, context.allocator),
		parent = desc.parent,
		has_parent = desc.has_parent,
		has_transform = desc.has_transform,
		transform = desc.transform,
		has_bounds = desc.has_bounds,
		bounds = desc.bounds,
		has_light = desc.has_light,
		light = desc.light,
	})
	return {}, u32(index)
}

@(private)
prefab_test_free_spawn :: proc(state: ^PREFAB_TEST_SPAWN) {
	for &record in state.records {
		if len(record.name) > 0 do delete(record.name, context.allocator)
		if len(record.source) > 0 do delete(record.source, context.allocator)
		if len(record.asset_source) > 0 do delete(record.asset_source, context.allocator)
	}
	delete(state.records)
	state.records = nil
}

@(private)
prefab_test_path :: proc(suffix: string) -> string {
	return fmt.aprintf("bf_prefab_test_%v_%s.bprefab", time.tick_now(), suffix, allocator = context.allocator)
}

@(private)
prefab_test_build :: proc(name: string) -> PREFAB {
	prefab := prefab_create(name, context.allocator)
	root, _ := prefab_add_node(&prefab, .Node, "Root", PREFAB_NODE_ROOT)
	body, _ := prefab_add_node(&prefab, .Mesh, "Body", u32(root))
	prefab.nodes[body].asset_id = Core.Asset_ID(7)
	prefab.nodes[body].asset_source = strings.clone("models/body.bmodel", context.allocator)
	prefab.nodes[body].has_bounds = true
	prefab.nodes[body].bounds = mth.AABB{min = {-1, -1, -1}, max = {1, 1, 1}}
	prefab.nodes[body].transform.position = {1, 0, 0}

	lamp, _ := prefab_add_node(&prefab, .Light, "Lamp", u32(root))
	prefab.nodes[lamp].has_light = true
	prefab.nodes[lamp].light = Core.Map_DB_Light {
		kind = .Point,
		color = {1, 0.8, 0.6},
		intensity = 10,
		range = 5,
	}

	transform_override, _ := prefab_add_override(&prefab, prefab.nodes[body].id, .Transform)
	prefab.overrides[transform_override].has_transform = true
	prefab.overrides[transform_override].transform.position = {2, 0, 0}
	name_override, _ := prefab_add_override(&prefab, prefab.nodes[body].id, .Name)
	prefab.overrides[name_override].name = strings.clone("BodyOverride", context.allocator)

	return prefab
}

@(test)
test_prefab_author_helpers_build_nodes :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	prefab := prefab_author_create("", context.allocator)
	defer prefab_destroy(&prefab)
	testing.expect_value(t, prefab.name, "Prefab")
	testing.expect_value(t, len(prefab.nodes), 1)
	testing.expect_value(t, prefab.nodes[0].kind, PREFAB_NODE_KIND.Node)
	testing.expect_value(t, prefab.nodes[0].parent, PREFAB_NODE_ROOT)

	mesh, mesh_ok := prefab_author_add_node(
		&prefab, .Mesh, "Body", 0, "models/body.bmodel",
	)
	testing.expect(t, mesh_ok, "mesh node added")
	testing.expect_value(t, prefab.nodes[mesh].kind, PREFAB_NODE_KIND.Mesh)
	testing.expect_value(t, prefab.nodes[mesh].parent, u32(0))
	testing.expect_value(t, prefab.nodes[mesh].asset_source, "models/body.bmodel")

	light, light_ok := prefab_author_add_node(&prefab, .Light, "", -1, "")
	testing.expect(t, light_ok, "light node added")
	testing.expect_value(t, prefab.nodes[light].name, "Light")
	testing.expect_value(t, prefab.nodes[light].parent, PREFAB_NODE_ROOT)
	testing.expect(t, prefab.nodes[light].has_light)
	testing.expect_value(t, prefab.nodes[light].light.kind, Core.Map_DB_Light_Kind.Point)

	nested, nested_ok := prefab_author_add_node(
		&prefab, .Prefab_Ref, "Child", 99, "child.bprefab",
	)
	testing.expect(t, nested_ok, "nested prefab node added")
	testing.expect_value(t, prefab.nodes[nested].parent, PREFAB_NODE_ROOT)
	testing.expect_value(t, prefab.nodes[nested].prefab_source, "child.bprefab")
}

@(test)
test_prefab_round_trip :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	path := prefab_test_path("round_trip")
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }

	prefab := prefab_test_build("TestPrefab")
	defer prefab_destroy(&prefab)

	testing.expect(t, prefab_save(&prefab, path), "save succeeds")
	loaded, ok := prefab_load(path, context.allocator)
	testing.expect(t, ok, "load succeeds")
	defer prefab_destroy(&loaded)

	testing.expect_value(t, len(loaded.nodes), 3)
	testing.expect_value(t, len(loaded.overrides), 2)
	testing.expect_value(t, loaded.name, "TestPrefab")
	testing.expect_value(t, loaded.nodes[1].kind, PREFAB_NODE_KIND.Mesh)
	testing.expect_value(t, loaded.nodes[1].asset_id, Core.Asset_ID(7))
	testing.expect_value(t, loaded.nodes[1].asset_source, "models/body.bmodel")
	testing.expect(t, loaded.nodes[1].has_bounds)
	testing.expect_value(t, loaded.nodes[2].light.kind, Core.Map_DB_Light_Kind.Point)
	testing.expect_value(t, loaded.nodes[2].light.intensity, f32(10))

	override, found := prefab_find_override(&loaded, loaded.nodes[1].id, .Transform)
	testing.expect(t, found, "transform override survives")
	if found {
		testing.expect(t, override.has_transform)
		testing.expect(t, abs(override.transform.position.x - 2) < 1e-4)
	}
	name_override, name_found := prefab_find_override(&loaded, loaded.nodes[1].id, .Name)
	testing.expect(t, name_found, "name override survives")
	if name_found do testing.expect_value(t, name_override.name, "BodyOverride")
}

@(test)
test_prefab_component_overrides_round_trip_and_unpack :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	path := prefab_test_path("component_overrides")
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }

	prefab := prefab_test_build("Overrides")
	body_id := prefab.nodes[1].id
	lamp_id := prefab.nodes[2].id

	// Updating an existing override kind must not append a duplicate record.
	testing.expect(t, prefab_set_override_name(&prefab, body_id, "RenamedBody"))
	testing.expect(t, prefab_set_override_name(&prefab, body_id, "FinalBody"))
	asset_override := Core.Asset_ID(19)
	testing.expect(t, prefab_set_override_asset(&prefab, body_id, asset_override, "models/override.bmodel"))
	bounds_override := mth.AABB{min = {-4, -2, -1}, max = {4, 2, 1}}
	testing.expect(t, prefab_set_override_bounds(&prefab, body_id, bounds_override))
	light_override := Core.Map_DB_Light {
		kind        = .Spot,
		color       = {0.2, 0.4, 0.9},
		intensity   = 42,
		range       = 17,
		inner_cone  = 12,
		outer_cone  = 34,
		casts_shadow = true,
	}
	testing.expect(t, prefab_set_override_light(&prefab, lamp_id, light_override))

	testing.expect(t, prefab_save(&prefab, path), "save succeeds")
	prefab_destroy(&prefab)

	loaded, ok := prefab_load(path, context.allocator)
	testing.expect(t, ok, "load succeeds")
	if !ok do return
	defer prefab_destroy(&loaded)
	testing.expect_value(t, len(loaded.overrides), 5)

	asset, asset_found := prefab_find_override(&loaded, body_id, .Asset)
	testing.expect(t, asset_found, "asset override survives")
	if asset_found {
		testing.expect(t, asset.has_asset)
		testing.expect_value(t, asset.asset_id, asset_override)
		testing.expect_value(t, asset.asset_source, "models/override.bmodel")
	}
	bounds, bounds_found := prefab_find_override(&loaded, body_id, .Bounds)
	testing.expect(t, bounds_found, "bounds override survives")
	if bounds_found {
		testing.expect(t, bounds.has_bounds)
		testing.expect_value(t, bounds.bounds.min, bounds_override.min)
		testing.expect_value(t, bounds.bounds.max, bounds_override.max)
	}
	light, light_found := prefab_find_override(&loaded, lamp_id, .Light)
	testing.expect(t, light_found, "light override survives")
	if light_found {
		testing.expect(t, light.has_light)
		testing.expect_value(t, light.light.kind, Core.Map_DB_Light_Kind.Spot)
		testing.expect_value(t, light.light.intensity, f32(42))
		testing.expect_value(t, light.light.range, f32(17))
		testing.expect_value(t, light.light.inner_cone, f32(12))
		testing.expect_value(t, light.light.outer_cone, f32(34))
		testing.expect(t, light.light.casts_shadow)
	}

	state := PREFAB_TEST_SPAWN{fail_at = -1}
	defer prefab_test_free_spawn(&state)
	entities, _, error := prefab_unpack_file(path, 0, false, prefab_test_spawn, &state, context.allocator)
	defer delete(entities, context.allocator)
	testing.expect_value(t, error, PREFAB_ERROR.None)
	testing.expect_value(t, len(state.records), 3)
	testing.expect_value(t, state.records[1].name, "FinalBody")
	testing.expect_value(t, state.records[1].source, "models/override.bmodel")
	testing.expect_value(t, state.records[1].asset_source, "models/override.bmodel")
	testing.expect_value(t, state.records[1].asset_id, asset_override)
	testing.expect(t, state.records[1].has_bounds)
	testing.expect_value(t, state.records[1].bounds.min, bounds_override.min)
	testing.expect_value(t, state.records[1].bounds.max, bounds_override.max)
	testing.expect(t, state.records[2].has_light)
	testing.expect_value(t, state.records[2].light.kind, Core.Map_DB_Light_Kind.Spot)
	testing.expect_value(t, state.records[2].light.intensity, f32(42))
	testing.expect(t, state.records[2].light.casts_shadow)
}

@(test)
test_prefab_unpack_applies_overrides_and_parents :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	path := prefab_test_path("unpack")
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }

	prefab := prefab_test_build("Unpack")
	testing.expect(t, prefab_save(&prefab, path), "save succeeds")
	prefab_destroy(&prefab)

	state := PREFAB_TEST_SPAWN{fail_at = -1}
	defer prefab_test_free_spawn(&state)

	entities, root, error := prefab_unpack_file(path, 0, false, prefab_test_spawn, &state, context.allocator)
	defer delete(entities, context.allocator)
	testing.expect_value(t, error, PREFAB_ERROR.None)
	testing.expect_value(t, len(state.records), 3)
	testing.expect_value(t, root, u32(0))
	testing.expect_value(t, state.records[0].name, "Root")
	testing.expect(t, !state.records[0].has_parent)
	testing.expect_value(t, state.records[1].name, "BodyOverride")
	testing.expect(t, state.records[1].has_parent)
	testing.expect_value(t, state.records[1].parent, u32(0))
	testing.expect_value(t, state.records[1].source, "models/body.bmodel")
	testing.expect_value(t, state.records[1].asset_id, Core.Asset_ID(7))
	testing.expect_value(t, state.records[1].asset_source, "models/body.bmodel")
	testing.expect(t, abs(state.records[1].transform.position.x - 2) < 1e-4)
	testing.expect(t, state.records[2].has_light)
	testing.expect_value(t, state.records[2].parent, u32(0))
}

@(test)
test_prefab_nested_unpacks_under_container :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	child_path := prefab_test_path("child")
	defer delete(child_path, context.allocator)
	defer { _ = os.remove(child_path) }

	child := prefab_create("Child", context.allocator)
	_, _ = prefab_add_node(&child, .Mesh, "ChildBody", PREFAB_NODE_ROOT)
	child.nodes[0].asset_source = strings.clone("models/child.bmodel", context.allocator)
	testing.expect(t, prefab_save(&child, child_path), "child saves")
	prefab_destroy(&child)

	parent_path := prefab_test_path("parent")
	defer delete(parent_path, context.allocator)
	defer { _ = os.remove(parent_path) }

	parent := prefab_create("Parent", context.allocator)
	root, _ := prefab_add_node(&parent, .Node, "ParentRoot", PREFAB_NODE_ROOT)
	_, _ = prefab_add_node(&parent, .Prefab_Ref, "ChildInstance", u32(root))
	parent.nodes[1].prefab_source = strings.clone(child_path, context.allocator)
	testing.expect(t, prefab_save(&parent, parent_path), "parent saves")
	prefab_destroy(&parent)

	state := PREFAB_TEST_SPAWN{fail_at = -1}
	defer prefab_test_free_spawn(&state)
	entities, _, error := prefab_unpack_file(parent_path, 0, false, prefab_test_spawn, &state, context.allocator)
	defer delete(entities, context.allocator)
	testing.expect_value(t, error, PREFAB_ERROR.None)
	testing.expect_value(t, len(state.records), 3)
	testing.expect_value(t, state.records[0].name, "ParentRoot")
	testing.expect_value(t, state.records[1].name, "ChildInstance")
	testing.expect_value(t, state.records[1].parent, u32(0))
	testing.expect_value(t, state.records[2].name, "ChildBody")
	testing.expect_value(t, state.records[2].parent, u32(1))
	testing.expect_value(t, state.records[2].source, "models/child.bmodel")
}

@(test)
test_prefab_cycle_is_detected :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	path := prefab_test_path("cycle")
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }

	prefab := prefab_create("Cycle", context.allocator)
	_, _ = prefab_add_node(&prefab, .Prefab_Ref, "Self", PREFAB_NODE_ROOT)
	prefab.nodes[0].prefab_source = strings.clone(path, context.allocator)
	testing.expect(t, prefab_save(&prefab, path), "save succeeds")
	prefab_destroy(&prefab)

	state := PREFAB_TEST_SPAWN{fail_at = -1}
	defer prefab_test_free_spawn(&state)
	entities, _, error := prefab_unpack_file(path, 0, false, prefab_test_spawn, &state, context.allocator)
	defer if entities != nil do delete(entities, context.allocator)
	testing.expect_value(t, error, PREFAB_ERROR.Cycle)
	testing.expect_value(t, len(state.records), 0)
}

@(private)
PREFAB_TEST_ENTITY :: struct {
	name:          string,
	transform:     Core.Map_DB_Transform,
	has_transform: bool,
	has_parent:    bool,
	parent:        u32,
	has_bounds:    bool,
	bounds:        mth.AABB,
	has_light:     bool,
	light:         Core.Map_DB_Light,
	alive:         bool,
}

@(private)
PREFAB_TEST_WORLD :: struct {
	entities:     [dynamic]PREFAB_TEST_ENTITY,
	remove_count: int,
	set_count:    int,
}

@(private)
prefab_test_world_free :: proc(world: ^PREFAB_TEST_WORLD) {
	for &entity in world.entities {
		if len(entity.name) > 0 do delete(entity.name, EXT.allocator)
	}
	delete(world.entities)
	world^ = {}
}

@(private)
prefab_test_world_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	world := cast(^PREFAB_TEST_WORLD)user
	index := u32(len(world.entities))
	append(&world.entities, PREFAB_TEST_ENTITY {
		name          = strings.clone(desc.name, EXT.allocator),
		transform     = desc.transform,
		has_transform = desc.has_transform,
		has_parent    = desc.has_parent,
		parent        = desc.parent,
		has_bounds    = desc.has_bounds,
		bounds        = desc.bounds,
		has_light     = desc.has_light,
		light         = desc.light,
		alive         = true,
	})
	return {}, index
}

@(private)
prefab_test_world_remove :: proc(
	user: rawptr,
	entity_index: u32,
) -> Core.Map_DB_Service_Result {
	world := cast(^PREFAB_TEST_WORLD)user
	if int(entity_index) >= len(world.entities) do return Core.Map_DB_Service_Result{error = .Not_Found}
	world.entities[entity_index].alive = false
	for &entity, index in world.entities {
		if index == int(entity_index) do continue
		if entity.alive && entity.has_parent && entity.parent == entity_index {
			entity.alive = false
		}
	}
	world.remove_count += 1
	return {}
}

@(private)
prefab_test_world_get :: proc(
	user: rawptr,
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	world := cast(^PREFAB_TEST_WORLD)user
	if int(entity_index) >= len(world.entities) || !world.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	entity := &world.entities[entity_index]
	out^ = {
		entity_index  = entity_index,
		parent        = entity.parent,
		has_parent    = entity.has_parent,
		transform     = entity.transform,
		has_transform = entity.has_transform,
	}
	if len(entity.name) > 0 {
		out.name = raw_data(entity.name)
		out.name_length = u32(len(entity.name))
	}
	return {}
}

@(private)
prefab_test_world_set_transform :: proc(
	user: rawptr,
	entity_index: u32,
	transform: Core.Map_DB_Transform,
) -> Core.Map_DB_Service_Result {
	world := cast(^PREFAB_TEST_WORLD)user
	if int(entity_index) >= len(world.entities) || !world.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	world.entities[entity_index].transform = transform
	world.entities[entity_index].has_transform = true
	world.set_count += 1
	return {}
}

@(private)
prefab_test_world_hooks :: proc(world: ^PREFAB_TEST_WORLD) -> LEVEL_PREFAB_INSTANCE_HOOKS {
	return LEVEL_PREFAB_INSTANCE_HOOKS {
		user          = world,
		spawn         = prefab_test_world_spawn,
		remove        = prefab_test_world_remove,
		get           = prefab_test_world_get,
		set_transform = prefab_test_world_set_transform,
	}
}

@(private)
prefab_test_instance_file :: proc(t: ^testing.T) -> string {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	name := fmt.aprintf("bf_prefab_instance_%v.bprefab", time.tick_now(), allocator = context.allocator)
	defer delete(name, context.allocator)
	path, join_err := filepath.join({dir, name}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	return path
}

@(test)
test_prefab_instance_gizmo_transform :: proc(t: ^testing.T) {
	start := Core.Map_DB_Transform {
		position = {2, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	scaled := level_prefab_instance_gizmo_transform(
		start, {0, 0, 0}, {1, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2},
	)
	testing.expect(t, abs(scaled.position.x - 5) < 1e-4)
	testing.expect(t, abs(scaled.position.y) < 1e-4)
	testing.expect_value(t, scaled.scale, [3]f32{2, 2, 2})
}

@(test)
test_prefab_instance_transform_math :: proc(t: ^testing.T) {
	identity := level_prefab_transform_identity()
	parent := Core.Map_DB_Transform {
		position = {10, 2, -3},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {2, 2, 2},
	}
	child := Core.Map_DB_Transform {
		position = {1, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	combined := level_prefab_transform_mul(parent, child)
	testing.expect(t, abs(combined.position.x - 12) < 1e-4)
	testing.expect(t, abs(combined.position.y - 2) < 1e-4)
	testing.expect(t, abs(combined.position.z + 3) < 1e-4)

	inverse, inverse_ok := level_prefab_transform_inverse(parent)
	testing.expect(t, inverse_ok)
	if inverse_ok {
		round_trip := level_prefab_transform_mul(parent, inverse)
		testing.expect(t, level_prefab_transform_equal(round_trip, identity))
	}

	relocated := parent
	relocated.position = {15, 2, -3}
	moved, moved_ok := level_prefab_transform_apply_delta(child, parent, relocated)
	testing.expect(t, moved_ok)
	testing.expect(t, abs(moved.position.x - 6) < 1e-4, "delta moves the child by the parent-only offset")
}

@(test)
test_prefab_instance_place_transform_and_persist :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_prefab_edit_release()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {10, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if !placed do return
	instance := &LEVEL_DOC_VALUE.prefabs[0]
	testing.expect_value(t, instance.id, id)
	testing.expect_value(t, instance.name, "Inst")
	testing.expect_value(t, instance.source, prefab_path)
	testing.expect_value(t, len(instance.entities), 3)
	testing.expect_value(t, len(world.entities), 3)
	if len(instance.entities) == 3 && len(world.entities) == 3 {
		testing.expect(t, instance.entities[0].is_root, "the prefab root is marked")
		testing.expect(t, !instance.entities[1].is_root, "children keep parent links")
		testing.expect_value(t, world.entities[0].parent, u32(0))
		testing.expect(t, world.entities[1].has_parent)
		testing.expect_value(t, world.entities[1].parent, u32(0))
		testing.expect(t, strings.has_prefix(world.entities[0].name, "Prefab #"), "spawned names carry the instance prefix")
		testing.expect(t, abs(world.entities[0].transform.position.x - 10) < 1e-4)
	}

	test_prefab_instance_transform_math(t)

	before_entities := make([]LEVEL_PREFAB_INSTANCE_ENTITY, len(instance.entities), context.allocator)
	defer delete(before_entities, context.allocator)
	copy(before_entities, instance.entities[:])

	next := instance.transform
	next.position = {20, 5, 0}
	applied := level_prefab_instance_set_transform(instance, next, &hooks)
	testing.expect_value(t, applied, 1)
	testing.expect(t, abs(world.entities[0].transform.position.x - 20) < 1e-4)
	testing.expect(t, abs(world.entities[0].transform.position.y - 5) < 1e-4)
	testing.expect(t, abs(world.entities[1].transform.position.x - 2) < 1e-4, "children keep their local transform")

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	blevel_path, join_err := filepath.join({dir, "bf_prefab_instance_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build blevel path")
	defer delete(blevel_path, context.allocator)
	defer { _ = os.remove(blevel_path) }

	testing.expect(t, level_file_save(blevel_path), "blevel saves")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(blevel_path), "blevel loads")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) == 1 {
		loaded := &LEVEL_DOC_VALUE.prefabs[0]
		testing.expect_value(t, loaded.id, id)
		testing.expect_value(t, loaded.name, "Inst")
		testing.expect_value(t, loaded.source, prefab_path)
		testing.expect(t, abs(loaded.transform.position.x - 20) < 1e-4)
		testing.expect_value(t, len(loaded.entities), 3)
		for entry, index in loaded.entities {
			testing.expect_value(t, entry.stable_id, before_entities[index].stable_id)
			testing.expect_value(t, entry.entity_index, before_entities[index].entity_index)
			testing.expect_value(t, entry.is_root, before_entities[index].is_root)
		}
	}
}

@(test)
test_prefab_instance_edit_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {1, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	if !placed do return
	instance := &LEVEL_DOC_VALUE.prefabs[0]
	before := level_prefab_instance_clone(instance, EXT.allocator)
	next := instance.transform
	next.position = {7, 0, 0}
	_ = level_prefab_instance_set_transform(instance, next, &hooks)
	after := level_prefab_instance_clone(instance, EXT.allocator)
	testing.expect(t, level_undo_push_prefab_edit(before, after, &hooks, "Edit prefab instance"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert edit")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect(t, abs(instance.transform.position.x - 1) < 1e-4)
	testing.expect(t, abs(world.entities[0].transform.position.x - 1) < 1e-4, "root entity follows undo")
	testing.expect(t, command.apply(command.user), "redo edit")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect(t, abs(instance.transform.position.x - 7) < 1e-4)
	testing.expect(t, abs(world.entities[0].transform.position.x - 7) < 1e-4, "root entity follows redo")
}

@(test)
test_prefab_instance_local_overrides_apply_persist_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	body_node_id := prefab.nodes[1].id
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {1, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	if !placed do return
	instance := &LEVEL_DOC_VALUE.prefabs[0]
	before := level_prefab_instance_clone(instance, EXT.allocator)
	override := PREFAB_OVERRIDE{node_id = body_node_id, kind = .Name, name = "InstanceBody"}
	testing.expect(t, level_prefab_instance_set_override(instance, override, EXT.allocator))
	testing.expect_value(t, level_prefab_instance_rebuild(instance, &hooks), PREFAB_ERROR.None)
	after := level_prefab_instance_clone(instance, EXT.allocator)
	body_entity := instance.entities[1].entity_index
	if int(body_entity) < len(world.entities) {
		testing.expect(
			t, strings.has_suffix(world.entities[body_entity].name, "InstanceBody"),
			"instance override replaces the prefab file override",
		)
	}

	testing.expect(t, level_undo_push_prefab_edit(before, after, &hooks, "Override prefab node name"))
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert override")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect_value(t, len(instance.overrides), 0)
	if len(instance.entities) > 1 {
		restored := instance.entities[1].entity_index
		if int(restored) < len(world.entities) {
			testing.expect(
				t, strings.has_suffix(world.entities[restored].name, "BodyOverride"),
				"undo restores the base prefab override",
			)
		}
	}
	testing.expect(t, command.apply(command.user), "redo override")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect_value(t, len(instance.overrides), 1)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	blevel_path, join_err := filepath.join({dir, "bf_prefab_override_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build blevel path")
	defer delete(blevel_path, context.allocator)
	defer { _ = os.remove(blevel_path) }
	testing.expect(t, level_file_save(blevel_path), "blevel saves")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(blevel_path), "blevel loads")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) == 1 {
		loaded := &LEVEL_DOC_VALUE.prefabs[0]
		testing.expect_value(t, len(loaded.overrides), 1)
		if len(loaded.overrides) == 1 {
			testing.expect_value(t, loaded.overrides[0].node_id, body_node_id)
			testing.expect_value(t, loaded.overrides[0].kind, PREFAB_OVERRIDE_KIND.Name)
			testing.expect_value(t, loaded.overrides[0].name, "InstanceBody")
		}
	}
}

@(test)
test_prefab_instance_bounds_light_overrides_rebuild_persist_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	body_node_id := prefab.nodes[1].id
	lamp_node_id := prefab.nodes[2].id
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {2, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	if !placed do return
	instance := &LEVEL_DOC_VALUE.prefabs[0]
	before := level_prefab_instance_clone(instance, EXT.allocator)

	bounds_override := mth.AABB{min = {-3, -1, -2}, max = {3, 1, 2}}
	light_override := Core.Map_DB_Light {
		kind = .Spot,
		color = {0.2, 0.4, 0.6},
		intensity = 4,
		range = 12,
		inner_cone = 0.3,
		outer_cone = 0.6,
		casts_shadow = true,
	}
	testing.expect(t, level_prefab_instance_set_override(instance, PREFAB_OVERRIDE {
		node_id = body_node_id, kind = .Bounds, has_bounds = true, bounds = bounds_override,
	}, EXT.allocator))
	testing.expect(t, level_prefab_instance_set_override(instance, PREFAB_OVERRIDE {
		node_id = lamp_node_id, kind = .Light, has_light = true, light = light_override,
	}, EXT.allocator))
	testing.expect_value(t, level_prefab_instance_rebuild(instance, &hooks), PREFAB_ERROR.None)
	body_entity := instance.entities[1].entity_index
	lamp_entity := instance.entities[2].entity_index
	if int(body_entity) < len(world.entities) {
		testing.expect(t, world.entities[body_entity].has_bounds, "bounds override reaches spawned entity")
		testing.expect_value(t, world.entities[body_entity].bounds.min, bounds_override.min)
		testing.expect_value(t, world.entities[body_entity].bounds.max, bounds_override.max)
	}
	if int(lamp_entity) < len(world.entities) {
		testing.expect(t, world.entities[lamp_entity].has_light, "light override reaches spawned entity")
		testing.expect_value(t, world.entities[lamp_entity].light.kind, Core.Map_DB_Light_Kind.Spot)
		testing.expect_value(t, world.entities[lamp_entity].light.outer_cone, f32(0.6))
		testing.expect(t, world.entities[lamp_entity].light.casts_shadow)
	}

	after := level_prefab_instance_clone(instance, EXT.allocator)
	testing.expect(t, level_undo_push_prefab_edit(before, after, &hooks, "Override prefab node bounds/light"))
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert bounds/light overrides")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect_value(t, len(instance.overrides), 0)
	body_entity = instance.entities[1].entity_index
	lamp_entity = instance.entities[2].entity_index
	if int(body_entity) < len(world.entities) {
		testing.expect_value(t, world.entities[body_entity].bounds.min, [3]f32{-1, -1, -1})
	}
	if int(lamp_entity) < len(world.entities) {
		testing.expect_value(t, world.entities[lamp_entity].light.kind, Core.Map_DB_Light_Kind.Point)
	}
	testing.expect(t, command.apply(command.user), "redo bounds/light overrides")
	instance = &LEVEL_DOC_VALUE.prefabs[level_prefab_instance_index_by_id(id)]
	testing.expect_value(t, len(instance.overrides), 2)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	blevel_path, join_err := filepath.join({dir, "bf_prefab_override_bounds_light_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build blevel path")
	defer delete(blevel_path, context.allocator)
	defer { _ = os.remove(blevel_path) }
	testing.expect(t, level_file_save(blevel_path), "blevel saves")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(blevel_path), "blevel loads")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) == 1 {
		loaded := &LEVEL_DOC_VALUE.prefabs[0]
		testing.expect_value(t, len(loaded.overrides), 2)
		for override in loaded.overrides {
			if override.kind == .Bounds {
				testing.expect_value(t, override.bounds.min, bounds_override.min)
				testing.expect_value(t, override.bounds.max, bounds_override.max)
			} else if override.kind == .Light {
				testing.expect_value(t, override.light.kind, Core.Map_DB_Light_Kind.Spot)
				testing.expect_value(t, override.light.intensity, f32(4))
				testing.expect(t, override.light.casts_shadow)
			}
		}
	}
}

@(test)
test_prefab_instance_add_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {4, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	if !placed do return
	testing.expect(t, level_undo_push_prefab_add(0, &hooks), "add undo pushes")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "undo place removes the instance")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 0)
	testing.expect(t, !world.entities[0].alive, "spawned root removed")
	testing.expect(t, command.apply(command.user), "redo place recreates the instance")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) == 1 {
		instance := &LEVEL_DOC_VALUE.prefabs[0]
		testing.expect_value(t, instance.id, id)
		testing.expect_value(t, len(instance.entities), 3)
		for entry in instance.entities {
			testing.expect(t, world.entities[entry.entity_index].alive)
		}
	}
}

@(test)
test_prefab_instance_delete_undo_preserves_ids :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	prefab_path := prefab_test_instance_file(t)
	defer delete(prefab_path, context.allocator)
	defer { _ = os.remove(prefab_path) }
	prefab := prefab_test_build("Instance")
	defer prefab_destroy(&prefab)
	testing.expect(t, prefab_save(&prefab, prefab_path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	id, placed := level_prefab_instance_place(prefab_path, "Inst", {3, 0, 0}, &hooks)
	testing.expect(t, placed, "instance places")
	if !placed do return
	stable := [3]CoreEditor.Level_Object_ID {
		LEVEL_DOC_VALUE.prefabs[0].entities[0].stable_id,
		LEVEL_DOC_VALUE.prefabs[0].entities[1].stable_id,
		LEVEL_DOC_VALUE.prefabs[0].entities[2].stable_id,
	}
	LEVEL.selected_prefab_id = id
	testing.expect(t, level_prefab_instance_delete(id, &hooks), "delete succeeds")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 0)
	testing.expect(t, !world.entities[1].alive, "root subtree removed")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "undo delete recreates the instance")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) != 1 do return
	instance := &LEVEL_DOC_VALUE.prefabs[0]
	testing.expect_value(t, instance.id, id)
	testing.expect_value(t, len(instance.entities), 3)
	for entry, index in instance.entities {
		testing.expect_value(t, entry.stable_id, stable[index])
		testing.expect(t, world.entities[entry.entity_index].alive, "recreated entity is live")
	}
	testing.expect(t, abs(instance.transform.position.x - 3) < 1e-4)
	testing.expect(t, command.apply(command.user), "redo delete")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 0)
	testing.expect(t, command.revert(command.user), "undo delete again")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
}

@(test)
test_prefab_spawn_failure_is_reported :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	path := prefab_test_path("spawn_fail")
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }

	prefab := prefab_test_build("Fail")
	testing.expect(t, prefab_save(&prefab, path), "save succeeds")
	prefab_destroy(&prefab)

	state := PREFAB_TEST_SPAWN{fail_at = 1}
	defer prefab_test_free_spawn(&state)
	entities, _, error := prefab_unpack_file(path, 0, false, prefab_test_spawn, &state, context.allocator)
	testing.expect_value(t, error, PREFAB_ERROR.Spawn_Failed)
	testing.expect(t, entities == nil, "a failed unpack returns no entities")
	testing.expect_value(t, len(state.records), 1)
}
