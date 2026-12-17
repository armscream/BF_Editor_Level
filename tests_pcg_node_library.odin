// Expanded PCG node library, graph validation and node debug stats tests.
package BF_Editor_Level

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_lib_test_eval :: proc(
	graph: ^NG.Node_Graph,
	bounds: mth.AABB,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT = nil,
	sockets: []LEVEL_PCG_SOCKET_SNAPSHOT = nil,
) -> LEVEL_PCG_EVAL_RESULT {
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(404),
		seed         = 2025,
		bounds       = bounds,
		have_bounds  = true,
		terrain      = terrain,
		sockets      = sockets,
	}
	return level_pcg_evaluate_graph(graph, input, context.allocator)
}

@(private)
pcg_lib_test_has_diag :: proc(result: ^LEVEL_PCG_EVAL_RESULT, needle: string) -> bool {
	for diag in result.diagnostics {
		if strings.contains(diag.message, needle) do return true
	}
	return false
}

@(private)
pcg_lib_test_report_has :: proc(
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	needle: string,
	severity: LEVEL_PCG_VALIDATION_SEVERITY = .Warning,
) -> bool {
	for issue in report.issues {
		if issue.severity == severity && strings.contains(issue.message, needle) do return true
	}
	return false
}

@(private)
pcg_lib_test_bounds :: proc() -> mth.AABB {
	return mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
}

@(test)
test_pcg_library_catalog_registers_expanded_nodes :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_VOLUME_GRID_TYPE,
		LEVEL_PCG_LEVEL_SOCKETS_TYPE,
		LEVEL_PCG_MERGE_POINTS_TYPE,
		LEVEL_PCG_DIFFERENCE_TYPE,
		LEVEL_PCG_INTERSECT_TYPE,
		LEVEL_PCG_DENSITY_FILTER_TYPE,
		LEVEL_PCG_TRANSFORM_POINTS_TYPE,
		LEVEL_PCG_PROJECT_TERRAIN_TYPE,
		LEVEL_PCG_TO_POINT_SET_TYPE,
		LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE,
		LEVEL_PCG_DEBUG_TAG_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	merge_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_MERGE_POINTS_TYPE)
	if merge_index >= 0 {
		node_type := &graph.types[merge_index]
		testing.expect_value(t, node_type.category, "Set Operation")
		testing.expect_value(t, len(node_type.inputs), 2)
		testing.expect_value(t, len(node_type.outputs), 1)
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_POINTS)
		testing.expect(t, len(node_type.config) > 0)
	}
	convert_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_TO_POINT_SET_TYPE)
	if convert_index >= 0 {
		node_type := &graph.types[convert_index]
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_OBJECT_PIPELINE)
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_TYPE_POINTS)
	}
	to_pipeline_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE)
	if to_pipeline_index >= 0 {
		node_type := &graph.types[to_pipeline_index]
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_POINTS)
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_TYPE_OBJECT_PIPELINE)
	}
}

@(test)
test_pcg_library_volume_grid_and_sockets :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_VOLUME_GRID_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, grid, "Height Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 4, 2}}
	first := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "volume grid evaluates")
	testing.expect_value(t, len(first.points), 27)
	testing.expect_value(t, len(second.points), 27)
	first_point := first.points[0]
	testing.expect(t, abs(first_point.position.x) < 1e-4)
	testing.expect(t, abs(first_point.position.y) < 1e-4)
	testing.expect(t, abs(first_point.position.z) < 1e-4)
	testing.expect(t, abs(first.points[1].position.x - 1) < 1e-4)
	testing.expect(t, abs(first.points[9].position.y - 2) < 1e-4)
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.seed, second.points[i].seed)
	}
	NG.Graph_Set_Config_Value(&graph, grid, "Jitter", NG.Graph_Value(f32(0.25)))
	jittered := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&jittered, context.allocator)
	jittered_again := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&jittered_again, context.allocator)
	testing.expect(t, jittered.ok && len(jittered.points) == 27)
	for point, i in jittered.points {
		testing.expect_value(t, point.position, jittered_again.points[i].position)
	}

	// Level Sockets emits socket transforms and honours filters.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_LEVEL_SOCKETS_TYPE, {0, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	sockets := []LEVEL_PCG_SOCKET_SNAPSHOT{
		{
			id          = CoreEditor.Level_Object_ID(101),
			name        = "Roof",
			category    = "Building",
			position    = {1, 2, 3},
			rotation    = quaternion(w = 0.7071068, x = 0, y = 0, z = 0.7071068),
			scale       = {2, 1, 1},
			max_connections = 1,
		},
		{
			id          = CoreEditor.Level_Object_ID(102),
			name        = "Door",
			category    = "Building",
			position    = {-1, 0, 5},
			rotation    = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale       = {1, 1, 1},
			max_connections = 1,
		},
	}
	all := pcg_lib_test_eval(&graph, bounds, nil, sockets)
	defer level_pcg_eval_result_free(&all, context.allocator)
	testing.expect(t, all.ok, "level sockets sampler evaluates")
	testing.expect_value(t, len(all.points), 2)
	if len(all.points) == 2 {
		testing.expect_value(t, all.points[0].source, CoreEditor.Level_Object_ID(101))
		testing.expect_value(t, all.points[0].position, [3]f32{1, 2, 3})
		testing.expect_value(t, all.points[0].scale, [3]f32{2, 1, 1})
		testing.expect(t, abs(all.points[0].normal.x) > 0.9, "socket rotation rotates the up normal")
		testing.expect_value(t, all.points[1].source, CoreEditor.Level_Object_ID(102))
	}
	NG.Graph_Set_Config_Value(&graph, grid, "Name Filter", NG.Graph_Value("roof"))
	filtered := pcg_lib_test_eval(&graph, bounds, nil, sockets)
	defer level_pcg_eval_result_free(&filtered, context.allocator)
	testing.expect(t, filtered.ok && len(filtered.points) == 1)
	if len(filtered.points) == 1 {
		testing.expect_value(t, filtered.points[0].source, CoreEditor.Level_Object_ID(101))
	}
	NG.Graph_Set_Config_Value(&graph, grid, "Name Filter", NG.Graph_Value("missing"))
	navoid := pcg_lib_test_eval(&graph, bounds, nil, sockets)
	defer level_pcg_eval_result_free(&navoid, context.allocator)
	testing.expect(t, !navoid.ok)
	testing.expect(t, pcg_lib_test_has_diag(&navoid, "matched no level sockets"))
	empty := pcg_lib_test_eval(&graph, bounds, nil, nil)
	defer level_pcg_eval_result_free(&empty, context.allocator)
	testing.expect(t, !empty.ok)
	testing.expect(t, pcg_lib_test_has_diag(&empty, "found no level sockets"))
}

@(test)
test_pcg_library_set_operations_are_deterministic :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	bounds := pcg_lib_test_bounds()

	// Merge no dedup / dedup on the same source identity.
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	merge := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MERGE_POINTS_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", merge, "A").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", merge, "B").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, merge, "Points", output, "Points").index != 0)
	merged := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&merged, context.allocator)
	testing.expect(t, merged.ok && len(merged.points) == 18, "merge concatenates both inputs")
	NG.Graph_Set_Config_Value(&graph, merge, "Deduplicate", NG.Graph_Value(true))
	deduped := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&deduped, context.allocator)
	testing.expect(t, deduped.ok && len(deduped.points) == 9, "dedup keeps one copy per stable ID")

	// Difference keeps A points outside B; Intersect keeps overlapping ids.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid_a := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	grid_b := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 140})
	diff := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DIFFERENCE_TYPE, {220, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid_a, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, grid_b, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, diff, "Distance", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid_a, "Points", diff, "A").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid_b, "Points", diff, "B").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, diff, "Points", output, "Points").index != 0)
	first := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok && len(first.points) == 5, "difference removes overlapping points")
	testing.expect_value(t, len(first.rejected), 4)
	for point, i in first.points {
		testing.expect_value(t, point.position, second.points[i].position)
	}

	// Rebuild the same nodes as Intersect.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid_a = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	grid_b = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 140})
	intersect := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_INTERSECT_TYPE, {220, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid_a, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, grid_b, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, intersect, "Distance", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid_a, "Points", intersect, "A").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid_b, "Points", intersect, "B").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, intersect, "Points", output, "Points").index != 0)
	overlap := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&overlap, context.allocator)
	testing.expect(t, overlap.ok && len(overlap.points) == 4, "intersect keeps overlapping points")
	testing.expect_value(t, len(overlap.rejected), 5)
}

@(test)
test_pcg_library_transform_density_project_and_conversions :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	bounds := pcg_lib_test_bounds()
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	transform := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset X", NG.Graph_Value(f32(10)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Y", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Z", NG.Graph_Value(f32(-2)))
	NG.Graph_Set_Config_Value(&graph, transform, "Yaw", NG.Graph_Value(f32(90)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale X", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Y", NG.Graph_Value(f32(3)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Z", NG.Graph_Value(f32(4)))
	NG.Graph_Set_Config_Value(&graph, transform, "Density Scale", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", output, "Points").index != 0)
	transformed := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&transformed, context.allocator)
	testing.expect(t, transformed.ok && len(transformed.points) == 9)
	if len(transformed.points) == 9 {
		point := transformed.points[0]
		testing.expect(t, abs(point.position.x - 10) < 1e-4)
		testing.expect(t, abs(point.position.y - 1) < 1e-4)
		testing.expect(t, abs(point.position.z + 2) < 1e-4)
		testing.expect(t, abs(point.scale.x - 2) < 1e-4)
		testing.expect(t, abs(point.scale.y - 3) < 1e-4)
		testing.expect(t, abs(point.scale.z - 4) < 1e-4)
		testing.expect(t, abs(point.density - 0.5) < 1e-4)
		testing.expect(t, abs(point.normal.y - 1) < 1e-3)
	}

	// Density Filter keeps the scaled density range and rejects outside points.
	NG.Graph_Set_Config_Value(&graph, transform, "Offset X", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Y", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Z", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale X", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Y", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Z", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Yaw", NG.Graph_Value(f32(0)))
	density := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DENSITY_FILTER_TYPE, {320, 120})
	NG.Graph_Set_Config_Value(&graph, density, "Min", NG.Graph_Value(f32(0.4)))
	NG.Graph_Set_Config_Value(&graph, density, "Max", NG.Graph_Value(f32(0.6)))
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	transform = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {180, 0})
	density = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DENSITY_FILTER_TYPE, {360, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {560, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Density Scale", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, density, "Min", NG.Graph_Value(f32(0.4)))
	NG.Graph_Set_Config_Value(&graph, density, "Max", NG.Graph_Value(f32(0.6)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", density, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, density, "Points", output, "Points").index != 0)
	kept := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&kept, context.allocator)
	testing.expect(t, kept.ok && len(kept.points) == 9, "density filter keeps matching density")
	NG.Graph_Set_Config_Value(&graph, density, "Min", NG.Graph_Value(f32(0.6)))
	NG.Graph_Set_Config_Value(&graph, density, "Max", NG.Graph_Value(f32(1)))
	dropped := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&dropped, context.allocator)
	testing.expect(t, dropped.ok && len(dropped.points) == 0, "density filter drops out-of-range points")
	testing.expect_value(t, len(dropped.rejected), 9)

	// Project to Terrain, explicit conversions and debug tagging in one chain.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	transform = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {160, 0})
	project := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PROJECT_TERRAIN_TYPE, {320, 0})
	to_pipeline := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE, {470, 0})
	to_points := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TO_POINT_SET_TYPE, {620, 0})
	tag := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DEBUG_TAG_TYPE, {760, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {920, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Y", NG.Graph_Value(f32(100)))
	NG.Graph_Set_Config_Value(&graph, project, "Offset", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, project, "Align to Surface", NG.Graph_Value(true))
	NG.Graph_Set_Config_Value(&graph, tag, "Pipeline", NG.Graph_Value(i32(7)))
	NG.Graph_Set_Config_Value(&graph, tag, "Layer", NG.Graph_Value(i32(3)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", project, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, project, "Points", to_pipeline, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, to_pipeline, "Object Pipeline", to_points, "Object Pipeline").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, to_points, "Points", tag, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, tag, "Points", output, "Points").index != 0)
	projected := pcg_lib_test_eval(&graph, bounds, &terrain)
	defer level_pcg_eval_result_free(&projected, context.allocator)
	testing.expect(t, projected.ok, "projection/conversion/debug chain evaluates")
	testing.expect_value(t, len(projected.points), 9)
	for point in projected.points {
		testing.expect(t, abs(point.position.y - (point.position.x + 0.5)) < 1e-3, "terrain height applied")
		testing.expect_value(t, point.pipeline, u16(7))
		testing.expect_value(t, point.layer, u8(3))
		testing.expect(t, point.normal.y > 0.65, "terrain normal sampled")
	}
	no_terrain := pcg_lib_test_eval(&graph, bounds, nil)
	defer level_pcg_eval_result_free(&no_terrain, context.allocator)
	testing.expect(t, !no_terrain.ok)
	testing.expect(t, pcg_lib_test_has_diag(&no_terrain, "needs terrain heights"))

	// Explicit type compatibility rejects point_set -> asset_type.
	place := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PLACE_NODE, {620, 180})
	out_port := level_graph_port_id(&graph, to_points, "Points", .Output)
	bad_port := level_graph_port_id(&graph, place, "Asset Type", .Input)
	testing.expect_value(t, NG.Graph_Connect(&graph, to_points, out_port, place, bad_port, {}).index, u32(0))
}

@(test)
test_pcg_library_validation_reports_issues :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	// Missing output and an unused/filter node with unconnected input.
	graph := pcg_test_model()
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {0, 120})
	report := level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, report.error_count > 0, "missing output is an error")
	testing.expect(t, pcg_lib_test_report_has(&report, "no PCG Output node", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "is not connected", .Warning))
	summary := level_pcg_graph_validation_summary(&report, context.temp_allocator)
	testing.expect(t, strings.contains(summary, "error(s)"), "summary names errors")
	level_pcg_graph_validation_free(&report, context.allocator)

	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {240, 0})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	testing.expect(t, report.warning_count >= 2, "unconnected input and unused node warnings")
	testing.expect(t, pcg_lib_test_report_has(&report, "input 'Points' is not connected", .Warning))
	testing.expect(t, pcg_lib_test_report_has(&report, "is not connected to the output", .Warning))
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Free_Storage(&graph)

	// Unknown parameter references are errors until metadata declares them.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {240, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value("$Spacing"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Unknown graph parameter: Spacing", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing", "4")
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	testing.expect_value(t, report.warning_count, 0)
	summary = level_pcg_graph_validation_summary(&report, context.temp_allocator)
	testing.expect_value(t, summary, "Validation: ok")
	level_pcg_graph_validation_free(&report, context.allocator)
	_ = filter

	// Pin type mismatches are reported and also block evaluation.
	source_port := NG.Node_Graph_Port_Of(&graph, grid, level_graph_port_id(&graph, grid, "Points", .Output))
	testing.expect(t, source_port != nil)
	if source_port != nil {
		delete(source_port.type)
		source_port.type = strings.clone(LEVEL_PCG_TYPE_ASSET_TYPE)
	}
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Type mismatch", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
	mismatched := pcg_lib_test_eval(&graph, pcg_lib_test_bounds())
	defer level_pcg_eval_result_free(&mismatched, context.allocator)
	testing.expect(t, !mismatched.ok)
	testing.expect(t, pcg_lib_test_has_diag(&mismatched, "Type mismatch"))
	NG.Graph_Free_Storage(&graph)

	// Multiple outputs warn; only the first is evaluated.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	first_out := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {240, 0})
	second_out := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {240, 120})
	_ = pcg_test_wire(t, &graph, grid, "Points", first_out, "Points")
	_ = pcg_test_wire(t, &graph, grid, "Points", second_out, "Points")
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "PCG Output nodes", .Warning))
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Free_Storage(&graph)

	// Cycles are detected even when the graph was built with cycles allowed.
	graph = pcg_test_model()
	graph.policy.allow_cycles = true
	a := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {0, 0})
	b := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {180, 0})
	testing.expect(t, pcg_test_wire(t, &graph, a, "Points", b, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, b, "Points", a, "Points").index != 0)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "cycle", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Free_Storage(&graph)

	// Subgraph assets validate through Subgraph Output nodes.
	graph = pcg_test_model()
	input := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_INPUT_TYPE, {0, 0})
	filter = NG.Graph_Add_Typed_Node(&graph, "Height Filter", {160, 0})
	sub_out := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {340, 0})
	NG.Graph_Set_Config_Value(&graph, input, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	NG.Graph_Set_Config_Value(&graph, sub_out, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_test_wire(t, &graph, input, LEVEL_PCG_SUBGRAPH_VALUE_PORT, filter, "Points").index != 0)
	wire_out := pcg_test_wire(t, &graph, filter, "Points", sub_out, LEVEL_PCG_SUBGRAPH_VALUE_PORT)
	testing.expect(t, wire_out.index != 0)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	testing.expect_value(t, report.warning_count, 0)
	summary = level_pcg_graph_validation_summary(&report, context.temp_allocator)
	testing.expect_value(t, summary, "Validation: ok")
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Disconnect(&graph, wire_out)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Subgraph Output input 'Value' is not connected", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
	NG.Graph_Free_Storage(&graph)
}


@(test)
test_pcg_library_preview_debug_stats_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	graph_path := pcg_bounds_test_temp_path(t, "node_debug.bgraph")
	missing_path := pcg_bounds_test_temp_path(t, "node_debug_missing.bgraph")
	defer {
		delete(graph_path, context.allocator)
		delete(missing_path, context.allocator)
		_ = os.remove(graph_path)
		_ = os.remove(missing_path)
	}
	testing.expect(t, pcg_param_test_write_graph(graph_path, "$Spacing"), "write debug graph")
	testing.expect(t, pcg_param_test_write_graph(missing_path, "$Missing"), "write missing-param graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	level_pcg_bounds_apply_default_box(record, {})
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	testing.expect(t, level_pcg_evaluate_generator(record.id, false))
	preview_index := level_pcg_preview_find(record.id)
	testing.expect(t, preview_index >= 0)
	if preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect(t, len(preview.node_stats) >= 2, "node stats persisted on preview")
		found_grid := false
		grid_stat_index: u32
		for stat in preview.node_stats {
			if stat.type_name == "Terrain Grid" {
				found_grid = true
				grid_stat_index = stat.node_index
			}
		}
		testing.expect(t, found_grid, "terrain grid stat recorded")
		if found_grid {
			stat, found := level_pcg_preview_node_stat_find(preview.node_stats[:], grid_stat_index)
			testing.expect(t, found && stat.output_count > 0)
		}
		text := level_pcg_preview_debug_text_for(preview, context.allocator)
		defer delete(text, context.allocator)
		testing.expect(t, strings.contains(text, "Nodes:"))
		testing.expect(t, strings.contains(text, "Terrain Grid"))
	}

	// Failed evaluations keep their diagnostics on the preview for the debug view.
	level_pcg_generator_set_graph_source(record, missing_path, context.allocator)
	testing.expect(t, !level_pcg_evaluate_generator(record.id, false))
	preview_index = level_pcg_preview_find(record.id)
	testing.expect(t, preview_index >= 0)
	if preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect(t, len(preview.diagnostics) >= 1, "diagnostics persisted on preview")
		text := level_pcg_preview_debug_text_for(preview, context.allocator)
		defer delete(text, context.allocator)
		testing.expect(t, strings.contains(text, "diagnostic(s)"))
		testing.expect(t, strings.contains(text, "Unknown graph parameter"))
	}
}
