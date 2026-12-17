// PCG hardening and post-v1 tests: spatial tiles/tile cache, node locality,
// entity-less runtime instance batches, variation verification metadata,
// socket catalog/constraint assembly, multi-select clipboard actions and
// manifest version migration.
package BF_Editor_Level

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(test)
test_pcg_spatial_index_locality_and_tile_cache :: proc(t: ^testing.T) {
	points := make([]LEVEL_PCG_POINT, 4, context.allocator)
	defer delete(points, context.allocator)
	points[0] = LEVEL_PCG_POINT{position = {0, 0, 0}}
	points[1] = LEVEL_PCG_POINT{position = {1, 0, 0}}
	points[2] = LEVEL_PCG_POINT{position = {20, 0, 0}}
	points[3] = LEVEL_PCG_POINT{position = {21, 0, 0}}

	index := level_pcg_spatial_index_build(points, 16, context.allocator)
	defer level_pcg_spatial_index_free(&index, context.allocator)
	testing.expect_value(t, index.point_count, 4)
	testing.expect_value(t, len(index.tiles), 2)
	tile, tile_index := level_pcg_spatial_index_tile(&index, 0, 0)
	testing.expect(t, tile != nil && tile_index == 0)
	if tile != nil do testing.expect_value(t, len(tile.points), 2)
	tile_at, _ := level_pcg_spatial_index_tile_at(&index, {20, 0, 0})
	testing.expect(t, tile_at != nil)
	if tile_at != nil do testing.expect_value(t, len(tile_at.points), 2)

	collected := make([dynamic]int, 0, 4, context.allocator)
	defer delete(collected)
	region := mth.AABB{min = {-1, -1, -1}, max = {2, 1, 2}}
	testing.expect_value(t, level_pcg_spatial_index_query_region(&index, points, region, &collected), 2)
	if len(collected) == 2 {
		testing.expect_value(t, collected[0], 0)
		testing.expect_value(t, collected[1], 1)
	}
	clear(&collected)
	testing.expect_value(
		t, level_pcg_spatial_index_query_radius(&index, points, {0, 0, 0}, 2, &collected), 2,
	)

	// Partial tile-cache rebuild removes only affected cells.
	cache: LEVEL_PCG_TILE_CACHE
	defer level_pcg_tile_cache_free(&cache, context.allocator)
	testing.expect(t, level_pcg_tile_cache_update(&cache, points, 11, 16, context.allocator))
	testing.expect(t, !level_pcg_tile_cache_update(&cache, points, 11, 16, context.allocator))
	points[2].position = {40, 0, 0}
	points[3].position = {41, 0, 0}
	region_b := mth.AABB{min = {35, -1, -1}, max = {45, 1, 1}}
	testing.expect_value(
		t, level_pcg_tile_cache_sync_region(&cache, points, region_b, 12, context.allocator), 1,
	)
	tile_zero, _ := level_pcg_spatial_index_tile(&cache.index, 0, 0)
	testing.expect(t, tile_zero != nil, "unaffected tile stays cached")
	tile_two, _ := level_pcg_spatial_index_tile(&cache.index, 2, 0)
	testing.expect(t, tile_two != nil, "affected region rebuilt")
	testing.expect_value(t, cache.source_hash, u64(12))
	clear(&collected)
	testing.expect_value(
		t, level_pcg_spatial_index_query_region(
			&cache.index, points, mth.AABB{min = {39, -1, -1}, max = {42, 1, 1}}, &collected,
		), 2,
	)

	testing.expect_value(t, level_pcg_node_locality_for_type("Transform Points"), LEVEL_PCG_NODE_LOCALITY.Point_Local)
	testing.expect_value(t, level_pcg_node_locality_for_type("Spacing Filter"), LEVEL_PCG_NODE_LOCALITY.Neighborhood_Dependent)
	testing.expect_value(t, level_pcg_node_locality_for_type("Terrain Grid"), LEVEL_PCG_NODE_LOCALITY.Global)
	testing.expect_value(t, level_pcg_node_locality_for_type("For Loop"), LEVEL_PCG_NODE_LOCALITY.Stateful)
	testing.expect_value(t, level_pcg_node_locality_name(.Neighborhood_Dependent), "neighborhood_dependent")
}

@(test)
test_pcg_runtime_instances_and_manifest_versions :: proc(t: ^testing.T) {
	points := make([]LEVEL_PCG_POINT, 3, context.allocator)
	defer delete(points, context.allocator)
	points[0] = LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(1), position = {0, 0, 0}, scale = {1, 1, 1},
		asset_slot = 1, variant_id = 1, seed = 7,
	}
	points[1] = LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(2), position = {10, 0, 0}, scale = {1, 1, 1},
		asset_slot = 0, variant_id = 0, seed = 8,
	}
	points[2] = LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(3), position = {11, 0, 0}, scale = {1, 1, 1},
		asset_slot = 1, variant_id = 1, seed = 9,
	}
	instances := level_pcg_runtime_instances_build(points, 5, context.allocator)
	defer level_pcg_runtime_instances_free(&instances, context.allocator)
	testing.expect_value(t, instances.point_count, 3)
	testing.expect_value(t, len(instances.batches), 2)
	testing.expect_value(t, len(instances.instances), 3)
	// Cell order is z then x; cell (0,0) gets points 0,1,2 with cell size 5?
	// Point 0 is cell 0; points 1 and 2 are cell 2.
	testing.expect_value(t, instances.instances[0].cell.ix, i32(0))
	for instance in instances.instances {
		testing.expect(t, instance.id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
	}
	batch, batch_index := level_pcg_runtime_instances_batch_at_position(&instances, {10, 0, 0})
	testing.expect(t, batch != nil && batch_index >= 0)
	if batch != nil {
		testing.expect_value(t, batch.cell.ix, i32(2))
		testing.expect_value(t, batch.count, 2)
	}
	again := level_pcg_runtime_instances_build(points, 5, context.allocator)
	defer level_pcg_runtime_instances_free(&again, context.allocator)
	testing.expect_value(t, len(again.instances), len(instances.instances))
	for instance, i in again.instances {
		testing.expect_value(t, instance.id, instances.instances[i].id)
		testing.expect_value(t, instance.position, instances.instances[i].position)
		testing.expect_value(t, instance.cell, instances.instances[i].cell)
	}

	manifest_text := "bpcg version=1 stem=stream cell_size=5\n" +
		"batch ix=0 iz=0 points=1 vertices=3 triangles=1 model=m.bmodel mesh=m.bmesh min=0.000,0.000,0.000 max=1.000,1.000,1.000\n"
	manifest, ok := level_pcg_runtime_manifest_parse(manifest_text, context.allocator)
	testing.expect(t, ok, "manifest v1 parses")
	if ok do level_pcg_runtime_manifest_free(&manifest, context.allocator)
	future_text, _ := strings.replace(manifest_text, "version=1", "version=2", 1, context.temp_allocator)
	future_manifest, future_ok := level_pcg_runtime_manifest_parse(future_text, context.allocator)
	testing.expect(t, !future_ok, "future manifest version is rejected")
	if future_ok do level_pcg_runtime_manifest_free(&future_manifest, context.allocator)
	zero_text, _ := strings.replace(manifest_text, "version=1", "version=0", 1, context.temp_allocator)
	zero_manifest, zero_ok := level_pcg_runtime_manifest_parse(zero_text, context.allocator)
	testing.expect(t, !zero_ok, "zero manifest version is rejected")
	if zero_ok do level_pcg_runtime_manifest_free(&zero_manifest, context.allocator)
}

@(test)
test_pcg_variation_metadata_and_verification :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)
	graph := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_GRID)
	defer NG.Graph_Free_Storage(&graph)
	NG.Graph_Set_Config_Value(
		&graph, level_pcg_test_find_type_node(&graph, LEVEL_PCG_PLACE_NODE),
		"Spacing", NG.Graph_Value(f32(2)),
	)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 812,
		seed         = 21,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok)
	testing.expect(t, len(result.points) > 0)
	if len(result.points) == 0 do return
	for point in result.points {
		testing.expect(t, .Verified in point.variation_flags)
		testing.expect(t, .Deterministic in point.variation_flags)
		testing.expect(t, point.variation_hash != 0)
		testing.expect_value(t, point.variant_id, point.asset_slot)
		testing.expect(t, int(point.variant_id) < len(assets))
	}
	varied, verified, unverified := level_pcg_variation_verify_points(result.points[:], assets)
	testing.expect_value(t, varied, len(result.points))
	testing.expect_value(t, verified, len(result.points))
	testing.expect_value(t, unverified, 0)

	tampered := result.points[0]
	tampered.variation_hash = 0
	varied, verified, unverified = level_pcg_variation_verify_points([]LEVEL_PCG_POINT{tampered}, assets)
	testing.expect_value(t, varied, 1)
	testing.expect_value(t, verified, 0)
	testing.expect_value(t, unverified, 1)
}

@(test)
test_pcg_socket_catalog_constraints_and_modular_assembly :: proc(t: ^testing.T) {
	catalog: LEVEL_PCG_SOCKET_CATALOG
	defer level_pcg_socket_catalog_free(&catalog, context.allocator)
	testing.expect(t, level_pcg_socket_catalog_entry_add(&catalog, LEVEL_PCG_SOCKET_CATALOG_ENTRY {
		name = "root_out", category = "root", accept_tags = "child",
		max_connections = 1, scale_min = 0.01, scale_max = 1000,
	}, context.allocator) >= 0)
	testing.expect(t, level_pcg_socket_catalog_entry_add(&catalog, LEVEL_PCG_SOCKET_CATALOG_ENTRY {
		name = "child_in", category = "child", accept_tags = "root",
		max_connections = 1, scale_min = 0.01, scale_max = 1000,
	}, context.allocator) >= 0)
	testing.expect_value(
		t,
		level_pcg_socket_catalog_check_names(
			&catalog, "root_out", "child_in", quaternion(w = 1, x = 0, y = 0, z = 0),
			quaternion(w = 1, x = 0, y = 0, z = 0), 0, 0,
		),
		LEVEL_SOCKET_CONNECTION.Ok,
	)
	testing.expect_value(
		t,
		level_pcg_socket_catalog_check_names(
			&catalog, "root_out", "child_in", quaternion(w = 1, x = 0, y = 0, z = 0),
			quaternion(w = 1, x = 0, y = 0, z = 0), 1, 0,
		),
		LEVEL_SOCKET_CONNECTION.Connection_Limit,
	)

	assets := [2]LEVEL_PCG_ASSET {
		{source = "models/root.bmodel", weight = 1},
		{source = "models/child.bmodel", weight = 1, tags = "leaf"},
	}
	metas := [2]LEVEL_PCG_ASSET_META {}
	defer {
		for &meta in metas {
			for &socket in meta.sockets do delete(socket.name)
			delete(meta.sockets)
		}
	}
	metas[0].loaded = true
	metas[0].sockets = make([dynamic]LEVEL_PCG_ASSET_SOCKET, 0, 1, context.allocator)
	append(&metas[0].sockets, LEVEL_PCG_ASSET_SOCKET {
		name = strings.clone("root_out", context.allocator),
		position = {0, 1, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale = {1, 1, 1},
	})
	metas[1].loaded = true
	metas[1].sockets = make([dynamic]LEVEL_PCG_ASSET_SOCKET, 0, 1, context.allocator)
	append(&metas[1].sockets, LEVEL_PCG_ASSET_SOCKET {
		name = strings.clone("child_in", context.allocator),
		position = {0, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale = {1, 1, 1},
	})

	constraints: LEVEL_PCG_CONSTRAINT_SET
	defer level_pcg_constraint_set_free(&constraints, context.allocator)
	_ = level_pcg_constraint_set_add(&constraints, .Tag, text = "leaf", allocator = context.allocator)
	result := level_pcg_modular_assemble(
		0, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0),
		assets[:], metas[:], &catalog,
		LEVEL_PCG_ASSEMBLY_RULES{max_pieces = 4, max_depth = 2, constraints = constraints.items[:]},
		context.allocator,
	)
	defer level_pcg_assembly_result_free(&result, context.allocator)
	testing.expect(t, result.ok, result.message)
	testing.expect_value(t, len(result.pieces), 2)
	testing.expect(t, !result.partial, "single attachment fills root socket")
	if len(result.pieces) == 2 {
		testing.expect_value(t, result.pieces[1].asset_index, 1)
		testing.expect_value(t, result.pieces[1].parent_piece, 0)
		testing.expect(t, abs(result.pieces[1].position.y - 1) < 1e-4)
	}

	// A constraint that rejects the child reports partial failure.
	rejected_constraints: LEVEL_PCG_CONSTRAINT_SET
	defer level_pcg_constraint_set_free(&rejected_constraints, context.allocator)
	_ = level_pcg_constraint_set_add(
		&rejected_constraints, .Height, 10, 20, allocator = context.allocator,
	)
	rejected := level_pcg_modular_assemble(
		0, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0),
		assets[:], metas[:], &catalog,
		LEVEL_PCG_ASSEMBLY_RULES{max_pieces = 4, max_depth = 2, constraints = rejected_constraints.items[:]},
		context.allocator,
	)
	defer level_pcg_assembly_result_free(&rejected, context.allocator)
	testing.expect(t, rejected.ok)
	testing.expect_value(t, len(rejected.pieces), 1)
	testing.expect(t, rejected.partial)
	testing.expect(t, rejected.rejected > 0)

	point := LEVEL_PCG_POINT{position = {0, 12, 0}, normal = {0, 1, 0}}
	ctx := LEVEL_PCG_CONSTRAINT_CONTEXT {
		bounds = mth.AABB{min = {-1, -1, -1}, max = {1, 20, 1}},
		have_bounds = true,
		asset_tags = "leaf",
		asset_meta = &metas[1],
	}
	testing.expect_value(t, level_pcg_constraint_check(rejected_constraints.items[:], point, ctx), LEVEL_PCG_CONSTRAINT_VIOLATION.None)
	soft_constraints: LEVEL_PCG_CONSTRAINT_SET
	defer level_pcg_constraint_set_free(&soft_constraints, context.allocator)
	_ = level_pcg_constraint_set_add(&soft_constraints, .Height, 1, 100, allocator = context.allocator)
	testing.expect_value(t, level_pcg_constraint_check(soft_constraints.items[:], {position = {0, 12, 0}, normal = {0, 1, 0}}, ctx), LEVEL_PCG_CONSTRAINT_VIOLATION.None)
	_ = level_pcg_constraint_set_add(&soft_constraints, .Socket, text = "missing", allocator = context.allocator)
	testing.expect_value(t, level_pcg_constraint_check(soft_constraints.items[:], {position = {0, 12, 0}, normal = {0, 1, 0}}, ctx), LEVEL_PCG_CONSTRAINT_VIOLATION.Socket)
	_ = level_pcg_constraint_set_add(&soft_constraints, .Tag, text = "pine", allocator = context.allocator)
	testing.expect(t, level_pcg_constraint_violation_text(.Socket) != "")
}

@(test)
test_pcg_bounds_multi_select_copy_paste_duplicate_delete :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	first_index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	second_index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, first_index >= 0 && second_index >= 0)
	if first_index < 0 || second_index < 0 do return
	first_id := LEVEL_DOC_VALUE.generators[0].id
	second_id := LEVEL_DOC_VALUE.generators[1].id
	LEVEL_DOC_VALUE.generators[0].seed = 100
	LEVEL_DOC_VALUE.generators[1].seed = 200
	level_string_own(&LEVEL_DOC_VALUE.generators[0].name, "First", context.allocator)
	level_string_own(&LEVEL_DOC_VALUE.generators[1].name, "Second", context.allocator)
	level_pcg_bounds_apply_default_box(&LEVEL_DOC_VALUE.generators[0], {0, 0, 0})
	level_pcg_bounds_apply_default_box(&LEVEL_DOC_VALUE.generators[1], {4, 0, 0})
	testing.expect(t, level_pcg_selection_set(first_id))
	testing.expect(t, level_pcg_selection_add(second_id))

	duplicate_index := level_pcg_duplicate_selected_generator()
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 4)
	testing.expect(t, duplicate_index == 1, "first copy inserted after first source")
	if len(LEVEL_DOC_VALUE.generators) == 4 {
		testing.expect(t, LEVEL_DOC_VALUE.generators[1].id != first_id)
		testing.expect(t, LEVEL_DOC_VALUE.generators[1].id != second_id)
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[1].seed, u64(101))
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[3].seed, u64(201))
		testing.expect(t, abs(LEVEL_DOC_VALUE.generators[1].transform.position.x - 2) < 1e-4)
		testing.expect_value(t, len(LEVEL.selected_generator_ids), 2)
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)

	copied := level_pcg_copy_selected_generators()
	testing.expect_value(t, copied, 2)
	testing.expect_value(t, level_pcg_clipboard_count(), 2)
	testing.expect_value(t, level_pcg_paste_clipboard_generators(), 2)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 6)
	if len(LEVEL_DOC_VALUE.generators) == 6 {
		testing.expect(t, strings.has_suffix(LEVEL_DOC_VALUE.generators[4].name, " Copy"))
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[4].seed, LEVEL_DOC_VALUE.generators[1].seed)
	}
	testing.expect_value(t, level_pcg_paste_clipboard_generators(), 2)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 8)
	testing.expect_value(t, len(TEST_UNDO_STACK), 3)

	testing.expect(t, level_pcg_delete_selected_generator())
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 6)
	testing.expect_value(t, len(TEST_UNDO_STACK), 4)
	if len(TEST_UNDO_STACK) == 4 {
		command := TEST_UNDO_STACK[3]
		testing.expect(t, command.revert(command.user), "undo multi delete")
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 8)
		testing.expect(t, command.apply(command.user), "redo multi delete")
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 6)
	}
}

@(test)
test_pcg_hardening_large_level_budget_and_spatial_benchmark :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	for i in 0 ..< LEVEL_PCG_MAX_GENERATORS {
		index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
		if !testing.expectf(t, index == i, "add generator %d within budget", i) do return
	}
	testing.expect_value(
		t, level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator), -1,
	)

	points := make([]LEVEL_PCG_POINT, 4096, context.allocator)
	defer delete(points, context.allocator)
	for i in 0 ..< len(points) {
		points[i] = LEVEL_PCG_POINT {
			position = {f32(i % 64) * 2, 0, f32(i / 64) * 2},
			scale = {1, 1, 1},
		}
	}
	start := time.tick_now()
	for _ in 0 ..< 8 {
		index := level_pcg_spatial_index_build(points, 16, context.allocator)
		testing.expect(t, len(index.tiles) > 0)
		level_pcg_spatial_index_free(&index, context.allocator)
		instances := level_pcg_runtime_instances_build(points, 16, context.allocator)
		testing.expect_value(t, len(instances.instances), len(points))
		level_pcg_runtime_instances_free(&instances, context.allocator)
	}
	elapsed_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	testing.expectf(t, elapsed_ms < 5000, "spatial/runtime batch build stayed bounded (%.1f ms)", elapsed_ms)
}
