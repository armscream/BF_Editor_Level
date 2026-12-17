// PCG bounds authoring tests: shapes/transforms, graph asset metadata and
// registration, `.blevel` bounds persistence and legacy generator migration,
// placement/duplication undo and graph-change invalidation.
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
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_bounds_test_write_graph :: proc(
	path: string,
	spacing: f32,
	subgraph := "",
	dependency := "",
) -> bool {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(spacing))
	from_port := level_graph_port_id(&graph, grid, "Points", .Output)
	to_port := level_graph_port_id(&graph, output, "Points", .Input)
	if NG.Graph_Connect(&graph, grid, from_port, output, to_port, {}).index == 0 {
		return false
	}
	if len(subgraph) > 0 {
		NG.Graph_Metadata_Set(&graph, "subgraph", subgraph)
	}
	if len(dependency) > 0 {
		NG.Graph_Metadata_Set(&graph, "dependency", dependency)
	}
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	return os.write_entire_file(path, transmute([]byte)text) == nil
}

@(private)
pcg_bounds_test_temp_path :: proc(t: ^testing.T, suffix: string) -> string {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join(
		{dir, fmt.tprintf("bf_pcg_bounds_%v_%s", time.tick_now(), suffix)}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	return path
}

@(private)
pcg_bounds_test_setup :: proc() {
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
}

@(private)
pcg_bounds_test_teardown :: proc() {
	level_pcg_state_free_all()
	level_pcg_selection_clear()
	level_doc_reset_layers()
	LEVEL_DOC_VALUE = {}
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
}

@(test)
test_pcg_bounds_shapes_and_world_aabb :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	pcg_bounds_test_setup()
	defer {
		pcg_bounds_test_teardown()
		EXT.allocator = old_allocator
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]

	level_pcg_bounds_apply_default_box(record, {10, 2, -4})
	testing.expect(t, record.have_bounds)
	testing.expect(t, abs(record.bounds.min.x - 2) < 1e-4)
	testing.expect(t, abs(record.bounds.max.x - 18) < 1e-4)
	testing.expect(t, abs(record.bounds.min.y - 2) < 1e-4)
	testing.expect(t, abs(record.bounds.max.y - 18) < 1e-4)
	testing.expect(t, abs(record.bounds.min.z + 12) < 1e-4)

	record.transform.position = {}
	record.shape = .Sphere
	record.shape_params = {3, 0, 0}
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, abs(record.bounds.min.x + 3) < 1e-4)
	testing.expect(t, abs(record.bounds.max.y - 3) < 1e-4)

	record.shape = .Capsule
	record.shape_params = {2, 5, 0}
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, abs(record.bounds.min.y + 5) < 1e-4)
	testing.expect(t, abs(record.bounds.max.y - 5) < 1e-4)
	testing.expect(t, abs(record.bounds.max.x - 2) < 1e-4)

	// Rotating a 90-degree yaw swaps the local X/Z extents.
	record.shape = .Box
	record.local_bounds = mth.AABB{min = {-1, -2, -3}, max = {1, 2, 3}}
	record.transform = Core.Map_DB_Transform {
		position = {0, 0, 0},
		rotation = quaternion(w = 0.70710678, x = 0, y = 0.70710678, z = 0),
		scale    = {2, 1, 1},
	}
	record.shape_params = {}
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, abs(record.bounds.max.x - 3) < 1e-3)
	testing.expect(t, abs(record.bounds.max.z - 2) < 1e-3)
	testing.expect(t, abs(record.bounds.max.y - 2) < 1e-3)

	// Spline bounds derive their envelope from the referenced spline.
	spline := LEVEL_SPLINE{id = CoreEditor.Level_Object_ID(77)}
	append(&spline.points, level_spline_default_point({0, 0, 0}))
	append(&spline.points, level_spline_default_point({10, 0, 0}))
	append(&LEVEL_DOC_VALUE.splines, spline)
	level_pcg_generator_set_spline_input(record, spline.id, context.allocator)
	record.shape = .Spline
	record.shape_params = {1, 2, 0}
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, abs(record.bounds.min.x + 1) < 1e-4)
	testing.expect(t, abs(record.bounds.max.x - 11) < 1e-4)
	testing.expect(t, abs(record.bounds.min.y + 2) < 1e-4)

	// Terrain-region bounds follow the active terrain footprint and heights.
	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2, 8, {5, 1, 5}))
	for i in 0 ..< len(terrain.heights) do terrain.heights[i] = f32(1 + (i % 3))
	record.shape = .Terrain_Region
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, abs(record.bounds.min.x - 5) < 1e-4)
	testing.expect(t, abs(record.bounds.max.x - 13) < 1e-4)
	testing.expect(t, abs(record.bounds.min.y - 1) < 1e-4)
	testing.expect(t, abs(record.bounds.max.y - 3) < 1e-4)
}

@(test)
test_pcg_bounds_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	pcg_bounds_test_setup()
	defer {
		pcg_bounds_test_teardown()
		EXT.allocator = old_allocator
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_bounds_apply_default_box(record, {1, 2, 3})
	level_string_own(&record.name, "Forest Bounds", context.allocator)
	level_string_own(&record.graph_path, "assets/graphs/pcg/forest.bgraph", context.allocator)
	record.graph_asset = Core.Asset_Ref{id = 12, type = .PCG_Graph}
	record.graph_version = 4
	record.seed = 424242
	record.shape = .Capsule
	record.shape_params = {3, 6, 0}
	record.transform = Core.Map_DB_Transform {
		position = {7, 8, 9},
		rotation = quaternion(w = 0.70710678, x = 0, y = 0.70710678, z = 0),
		scale    = {1.5, 2, 0.5},
	}
	record.preview_flags = {.Bounds, .Density}
	record.output_policy = .Bake_Assets
	record.last_graph_hash = 0xDEAD_BEEF
	level_pcg_generator_sync_bounds(record)
	testing.expect(t, level_pcg_bounds_parameter_set(record, "Density", 0.75, context.allocator) == 0)
	testing.expect(t, level_pcg_bounds_parameter_set(record, "Size", 2, context.allocator) == 1)

	path := pcg_bounds_test_temp_path(t, "bounds.blevel")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, level_file_save(path), "save PCG bounds")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load PCG bounds")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) != 1 do return
	loaded := &LEVEL_DOC_VALUE.generators[0]
	testing.expect_value(t, loaded.id, id)
	testing.expect_value(t, loaded.name, "Forest Bounds")
	testing.expect_value(t, loaded.graph_path, "assets/graphs/pcg/forest.bgraph")
	testing.expect_value(t, loaded.graph_asset, Core.Asset_Ref{id = 12, type = .PCG_Graph})
	testing.expect_value(t, loaded.graph_version, u32(4))
	testing.expect_value(t, loaded.seed, u64(424242))
	testing.expect_value(t, loaded.shape, LEVEL_PCG_BOUNDS_SHAPE.Capsule)
	testing.expect_value(t, loaded.shape_params, [3]f32{3, 6, 0})
	testing.expect(t, abs(loaded.transform.position.x - 7) < 1e-4)
	testing.expect(t, abs(loaded.transform.scale.y - 2) < 1e-4)
	testing.expect_value(t, loaded.preview_flags, bit_set[LEVEL_PCG_PREVIEW_FLAG; u8]{.Bounds, .Density})
	testing.expect_value(t, loaded.output_policy, LEVEL_PCG_OUTPUT_POLICY.Bake_Assets)
	testing.expect_value(t, loaded.last_graph_hash, u64(0xDEAD_BEEF))
	testing.expect_value(t, len(loaded.parameters), 2)
	if len(loaded.parameters) == 2 {
		testing.expect_value(t, loaded.parameters[0].name, "Density")
		testing.expect(t, abs(loaded.parameters[0].value - 0.75) < 1e-4)
		testing.expect_value(t, loaded.parameters[1].name, "Size")
		testing.expect(t, abs(loaded.parameters[1].value - 2) < 1e-4)
	}
}

@(test)
test_pcg_bounds_migrates_legacy_blevel :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	pcg_bounds_test_setup()
	defer {
		pcg_bounds_test_teardown()
		EXT.allocator = old_allocator
	}

	legacy := LEVEL_PCG_GENERATOR {
		id            = CoreEditor.Level_Object_ID(7),
		name          = strings.clone("Legacy", context.allocator),
		graph_path    = strings.clone("assets/graphs/pcg/legacy.bgraph", context.allocator),
		graph_version = 3,
		seed          = 99,
		bounds        = mth.AABB{min = {-4, 0, -2}, max = {6, 4, 2}},
		have_bounds   = true,
		output_policy = .Commit_Entities,
		last_status   = .Ok,
	}
	defer {
		level_pcg_generator_free(&legacy, context.allocator)
	}

	doc_writer: LEVEL_WRITER
	level_writer_u64(&doc_writer, 20)
	defer delete(doc_writer.buf)
	pcg_writer: LEVEL_WRITER
	level_file_write_pcg_generators(&pcg_writer, []LEVEL_PCG_GENERATOR{legacy})
	defer delete(pcg_writer.buf)
	sections := [?]formats.Container_Section_Data{
		{id = LEVEL_FILE_SECTION_DOC, data = doc_writer.buf[:]},
		{id = LEVEL_FILE_SECTION_PCG_GENERATORS, data = pcg_writer.buf[:]},
	}
	data, encoded := formats.container_encode(
		LEVEL_FILE_MAGIC, LEVEL_FILE_VERSION, 0, sections[:], context.allocator,
	)
	testing.expect(t, encoded, "encode legacy sidecar")
	defer if data != nil do delete(data, context.allocator)
	testing.expect(t, level_file_decode(data, ""), "decode legacy sidecar")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) != 1 do return
	loaded := &LEVEL_DOC_VALUE.generators[0]
	testing.expect_value(t, loaded.id, CoreEditor.Level_Object_ID(7))
	testing.expect_value(t, loaded.name, "Legacy")
	testing.expect_value(t, loaded.graph_path, "assets/graphs/pcg/legacy.bgraph")
	testing.expect_value(t, loaded.graph_asset.type, Core.Asset_Type.PCG_Graph)
	testing.expect_value(t, loaded.shape, LEVEL_PCG_BOUNDS_SHAPE.Box)
	testing.expect_value(t, loaded.preview_flags, bit_set[LEVEL_PCG_PREVIEW_FLAG; u8]{.Bounds, .Spacing, .Applied})
	testing.expect(t, loaded.have_bounds)
	testing.expect(t, abs(loaded.bounds.min.x + 4) < 1e-4)
	testing.expect(t, abs(loaded.bounds.max.x - 6) < 1e-4)
	testing.expect(t, abs(loaded.bounds.max.y - 4) < 1e-4)
	testing.expect(t, abs(loaded.transform.position.x - 1) < 1e-4)
	testing.expect(t, abs(loaded.transform.position.y - 2) < 1e-4)
	testing.expect(t, abs(loaded.local_bounds.max.x - 5) < 1e-4)
	testing.expect(t, abs(loaded.local_bounds.max.y - 2) < 1e-4)
}

@(test)
test_pcg_bounds_place_duplicate_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_bounds_test_temp_path(t, "place.bgraph")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(path, 4), "write PCG graph")

	testing.expect(t, level_pcg_bounds_place_from_graph(path, {10, 2, -4}, false), "place bounds")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) != 1 do return
	record := &LEVEL_DOC_VALUE.generators[0]
	first_id := record.id
	testing.expect_value(t, record.graph_path, path)
	testing.expect_value(t, record.shape, LEVEL_PCG_BOUNDS_SHAPE.Box)
	testing.expect(t, abs(record.transform.position.y - 10) < 1e-4)
	testing.expect(t, record.id == LEVEL.selected_generator_id)
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)

	duplicate_index := level_pcg_duplicate_selected_generator()
	testing.expect(t, duplicate_index == 1, "duplicate inserts after source")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 2)
	if len(LEVEL_DOC_VALUE.generators) == 2 {
		copy := &LEVEL_DOC_VALUE.generators[1]
		testing.expect(t, copy.id != first_id)
		testing.expect_value(t, copy.seed, record.seed + 1)
		testing.expect(t, abs(copy.transform.position.x - (record.transform.position.x + 2)) < 1e-4)
		testing.expect(t, copy.id == LEVEL.selected_generator_id)
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	if len(TEST_UNDO_STACK) == 2 {
		command := TEST_UNDO_STACK[1]
		testing.expect(t, command.revert(command.user), "undo duplicate")
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
		testing.expect(t, command.apply(command.user), "redo duplicate")
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 2)
	}
}

@(test)
test_pcg_graph_change_reevaluates_bounds :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	graph_path := pcg_bounds_test_temp_path(t, "change.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 4), "write graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_bounds_apply_default_box(record, {})
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	testing.expect(t, level_pcg_evaluate_generator(id, false), "initial evaluation")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	first_hash := record.last_graph_hash
	first_source := record.last_source_hash
	preview_index := level_pcg_preview_find(id)
	first_points := preview_index >= 0 ? len(LEVEL_PCG_STATE_VALUE.previews[preview_index].points) : 0
	testing.expect(t, first_points > 0, "initial preview has points")

	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 2), "rewrite graph with denser grid")
	testing.expect_value(t, level_pcg_refresh_graph_changes(false), 1)
	testing.expect(t, record.last_graph_hash != first_hash, "graph hash changed")
	testing.expect(t, record.last_source_hash != first_source, "source hash changed")
	preview_index = level_pcg_preview_find(id)
	second_points := preview_index >= 0 ? len(LEVEL_PCG_STATE_VALUE.previews[preview_index].points) : 0
	testing.expect(t, second_points > first_points, "re-evaluation used the new graph")
}

@(test)
test_pcg_graph_metadata_dependencies_cycles_and_registration :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	child_path := pcg_bounds_test_temp_path(t, "child.bgraph")
	main_path := pcg_bounds_test_temp_path(t, "main.bgraph")
	defer {
		delete(child_path, context.allocator)
		delete(main_path, context.allocator)
		_ = os.remove(child_path)
		_ = os.remove(main_path)
	}
	child_forward, _ := strings.replace_all(child_path, "\\", "/", context.temp_allocator)
	testing.expect(t, pcg_bounds_test_write_graph(child_path, 4), "write child graph")
	testing.expect(
		t,
		pcg_bounds_test_write_graph(main_path, 4, child_forward, "models/tree.bmodel"),
		"write main graph with subgraph and dependency",
	)

	// Parse metadata directly.
	main_text, read_err := os.read_entire_file(main_path, context.temp_allocator)
	testing.expect(t, read_err == nil, "read main graph")
	if read_err == nil {
		meta := formats.pcg_graph_metadata_parse(string(main_text), context.temp_allocator)
		testing.expect(t, meta.is_pcg, "kind=PCG detected")
		testing.expect_value(t, meta.node_count, 2)
		testing.expect_value(t, len(meta.subgraphs), 1)
		testing.expect_value(t, len(meta.dependencies), 1)
		delete(main_text, context.temp_allocator)
	}

	info := level_pcg_graph_asset_info_resolve(main_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&info, context.allocator)
	testing.expect(t, info.ok && info.is_pcg, "main graph resolves")
	testing.expect(t, !info.cycle, "no cycle")
	testing.expect_value(t, len(info.subgraphs), 1)
	testing.expect_value(t, len(info.dependencies), 1)
	hash_before := info.source_hash

	testing.expect(t, pcg_bounds_test_write_graph(child_path, 8), "change child graph")
	child_info := level_pcg_graph_asset_info_resolve(main_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&child_info, context.allocator)
	testing.expect(t, child_info.source_hash != hash_before, "subgraph change alters combined hash")

	// Registration caches hash/version/refs on the Core asset DB.
	was_valid := Core.asset_db_is_valid(Core.engine_asset_db())
	if !was_valid do testing.expect(t, Core.asset_db_init(&Core.GLOBAL_ASSET_DB, context.allocator))
	defer if !was_valid do Core.asset_db_destroy(&Core.GLOBAL_ASSET_DB)

	record := LEVEL_PCG_GENERATOR {
		graph_path  = strings.clone(main_path, context.allocator),
		graph_asset = Core.Asset_Ref{type = .PCG_Graph},
	}
	defer {
		level_string_own(&record.graph_path, "", context.allocator)
		level_pcg_generator_free(&record, context.allocator)
	}
	registration_info := level_pcg_graph_asset_info_resolve(main_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&registration_info, context.allocator)
	level_string_own(&registration_info.source, "assets/graphs/pcg/test_main.bgraph", context.allocator)
	level_pcg_graph_asset_register(&record, &registration_info)
	testing.expect(t, record.graph_asset.id != Core.ASSET_INVALID)
	testing.expect_value(t, record.graph_asset.type, Core.Asset_Type.PCG_Graph)
	db := Core.engine_asset_db()
	asset := Core.asset_get(db, record.graph_asset.id)
	testing.expect(t, asset != nil)
	if asset != nil {
		testing.expect_value(t, asset.source, "assets/graphs/pcg/test_main.bgraph")
		testing.expect_value(t, asset.type, Core.Asset_Type.PCG_Graph)
		testing.expect_value(t, asset.source_hash, registration_info.source_hash)
		testing.expect(t, len(asset.refs) >= 1, "dependencies stored as refs")
	}

	// Cycle detection across subgraph references.
	cycle_a_path := pcg_bounds_test_temp_path(t, "cycle_a.bgraph")
	cycle_b_path := pcg_bounds_test_temp_path(t, "cycle_b.bgraph")
	defer {
		delete(cycle_a_path, context.allocator)
		delete(cycle_b_path, context.allocator)
		_ = os.remove(cycle_a_path)
		_ = os.remove(cycle_b_path)
	}
	a_forward, _ := strings.replace_all(cycle_a_path, "\\", "/", context.temp_allocator)
	b_forward, _ := strings.replace_all(cycle_b_path, "\\", "/", context.temp_allocator)
	testing.expect(t, pcg_bounds_test_write_graph(cycle_b_path, 4, a_forward), "write cycle B -> A")
	testing.expect(t, pcg_bounds_test_write_graph(cycle_a_path, 4, b_forward), "write cycle A -> B")
	cycle_info := level_pcg_graph_asset_info_resolve(cycle_a_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&cycle_info, context.allocator)
	testing.expect(t, cycle_info.cycle, "subgraph cycle detected")
	testing.expect(t, !cycle_info.ok, "cycle is rejected")
	testing.expect(t, strings.contains(cycle_info.error, "cycle"), "cycle error has a reason")
}
