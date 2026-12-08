// `.bprefab` round-trip, override, nested-prefab and cycle tests. The spawn
// callback records entity descriptors so unpacking is tested without MapDB.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import Core "../../Core"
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
