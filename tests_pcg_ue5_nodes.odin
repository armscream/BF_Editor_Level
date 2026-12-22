// UE5-style PCG pin types, pin properties and expanded node catalog tests.
package BF_Editor_Level

import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

@(private)
pcg_ue5_test_eval_with_parameters :: proc(
	graph: ^NG.Node_Graph,
	bounds: mth.AABB,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	parameters: []LEVEL_PCG_PARAMETER_VALUE = nil,
) -> LEVEL_PCG_EVAL_RESULT {
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(505),
		seed         = 77,
		bounds       = bounds,
		have_bounds  = true,
		terrain      = terrain,
		parameters   = parameters,
	}
	return level_pcg_evaluate_graph(graph, input, context.allocator)
}

@(test)
test_pcg_ue5_pin_types_and_properties :: proc(t: ^testing.T) {
	testing.expect_value(t, LEVEL_PCG_DATA_POINT, LEVEL_PCG_DATA_TYPE(1 << 1))
	testing.expect_value(t, LEVEL_PCG_DATA_SPLINE, LEVEL_PCG_DATA_TYPE(1 << 2))
	testing.expect_value(t, LEVEL_PCG_DATA_LANDSCAPE_SPLINE, LEVEL_PCG_DATA_TYPE(1 << 3))
	testing.expect_value(t, LEVEL_PCG_DATA_LANDSCAPE, LEVEL_PCG_DATA_TYPE(1 << 4))
	testing.expect_value(t, LEVEL_PCG_DATA_TEXTURE, LEVEL_PCG_DATA_TYPE(1 << 5))
	testing.expect_value(t, LEVEL_PCG_DATA_RENDER_TARGET, LEVEL_PCG_DATA_TYPE(1 << 6))
	testing.expect_value(t, LEVEL_PCG_DATA_VOLUME, LEVEL_PCG_DATA_TYPE(1 << 7))
	testing.expect_value(t, LEVEL_PCG_DATA_COMPOSITE, LEVEL_PCG_DATA_TYPE(1 << 9))
	testing.expect_value(t, LEVEL_PCG_DATA_DYNAMIC_MESH, LEVEL_PCG_DATA_TYPE(1 << 10))
	testing.expect_value(t, LEVEL_PCG_DATA_STATIC_MESH_RESOURCE, LEVEL_PCG_DATA_TYPE(1 << 11))
	testing.expect_value(t, LEVEL_PCG_DATA_VIRTUAL_TEXTURE, LEVEL_PCG_DATA_TYPE(1 << 12))
	testing.expect_value(t, LEVEL_PCG_DATA_POLYGON_2D, LEVEL_PCG_DATA_TYPE(1 << 13))
	testing.expect_value(t, LEVEL_PCG_DATA_PROXY_FOR_GPU, LEVEL_PCG_DATA_TYPE(1 << 26))
	testing.expect_value(t, LEVEL_PCG_DATA_PARAM, LEVEL_PCG_DATA_TYPE(1 << 27))

	testing.expect_value(
		t,
		LEVEL_PCG_DATA_POLYLINE,
		LEVEL_PCG_DATA_SPLINE | LEVEL_PCG_DATA_LANDSCAPE_SPLINE | LEVEL_PCG_DATA_POLYGON_2D,
	)
	testing.expect_value(
		t,
		LEVEL_PCG_DATA_BASE_TEXTURE,
		LEVEL_PCG_DATA_TEXTURE | LEVEL_PCG_DATA_RENDER_TARGET,
	)
	testing.expect_value(
		t,
		LEVEL_PCG_DATA_SURFACE,
		LEVEL_PCG_DATA_LANDSCAPE | LEVEL_PCG_DATA_BASE_TEXTURE | LEVEL_PCG_DATA_VIRTUAL_TEXTURE,
	)
	testing.expect_value(
		t,
		LEVEL_PCG_DATA_CONCRETE,
		LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_POLYLINE | LEVEL_PCG_DATA_SURFACE |
			LEVEL_PCG_DATA_VOLUME | LEVEL_PCG_DATA_DYNAMIC_MESH,
	)
	testing.expect_value(t, LEVEL_PCG_DATA_SPATIAL, LEVEL_PCG_DATA_COMPOSITE | LEVEL_PCG_DATA_CONCRETE)
	testing.expect_value(t, LEVEL_PCG_DATA_POINT_OR_PARAM, LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_PARAM)
	testing.expect_value(t, LEVEL_PCG_DATA_RESOURCE, LEVEL_PCG_DATA_STATIC_MESH_RESOURCE)

	mask, ok := level_pcg_data_type_from_label("Spatial")
	testing.expect(t, ok)
	testing.expect_value(t, mask, LEVEL_PCG_DATA_SPATIAL)
	mask, ok = level_pcg_data_type_from_label("Attribute Set")
	testing.expect(t, ok)
	testing.expect_value(t, mask, LEVEL_PCG_DATA_PARAM)
	mask, ok = level_pcg_data_type_from_label("point | spline")
	testing.expect(t, ok)
	testing.expect_value(t, mask, LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_SPLINE)
	_, ok = level_pcg_data_type_from_label("bogus")
	testing.expect(t, !ok)

	label, label_ok := level_pcg_data_type_label(LEVEL_PCG_DATA_PARAM)
	testing.expect(t, label_ok)
	testing.expect_value(t, label, LEVEL_PCG_PIN_TYPE_PARAM)
	_, label_ok = level_pcg_data_type_label(LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_VOLUME)
	testing.expect(t, !label_ok)

	testing.expect(t, level_pcg_type_compatible(nil, "point", "spatial"))
	testing.expect(t, level_pcg_type_compatible(nil, "spatial", "point"))
	testing.expect(t, level_pcg_type_compatible(nil, "point", "concrete"))
	testing.expect(t, level_pcg_type_compatible(nil, "param", "point_or_param"))
	testing.expect(t, level_pcg_type_compatible(nil, "spline", "polyline"))
	testing.expect(t, !level_pcg_type_compatible(nil, "point", "param"))
	testing.expect(t, !level_pcg_type_compatible(nil, "asset_type", "param"))
	testing.expect(t, level_pcg_type_compatible(nil, "point_set", "point"))
	testing.expect(t, level_pcg_type_compatible(nil, "object_pipeline", "spatial"))
	testing.expect(t, level_pcg_type_compatible(nil, "asset_type", "asset_type"))

	props := level_pcg_pin_properties_make(
		"Filter", LEVEL_PCG_DATA_SURFACE | LEVEL_PCG_DATA_VOLUME, .Required, true,
	)
	testing.expect(t, level_pcg_pin_properties_allows(props, LEVEL_PCG_DATA_SURFACE))
	testing.expect(t, level_pcg_pin_properties_allows(props, LEVEL_PCG_DATA_VOLUME))
	testing.expect(t, !level_pcg_pin_properties_allows(props, LEVEL_PCG_DATA_POINT))
	testing.expect_value(t, props.usage, LEVEL_PCG_PIN_USAGE.Required)
	testing.expect(t, props.allow_multiple_data)

	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_MERGE_TYPE, "In", .Input),
		LEVEL_PCG_PIN_USAGE.Required,
	)
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_POINT_FILTER_TYPE, "Filter", .Input),
		LEVEL_PCG_PIN_USAGE.Required,
	)
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_SELECT_TYPE, "Selection", .Input),
		LEVEL_PCG_PIN_USAGE.Optional,
	)
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_DISTRIBUTE_POINTS_TYPE, "Target", .Input),
		LEVEL_PCG_PIN_USAGE.Optional,
	)
}

@(test)
test_pcg_ue5_catalog_registration :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_GENERATE_POINTS_TYPE,
		LEVEL_PCG_CREATE_POINTS_TYPE,
		LEVEL_PCG_VOLUME_SAMPLER_TYPE,
		LEVEL_PCG_SPLINE_SAMPLER_TYPE,
		LEVEL_PCG_GET_LANDSCAPE_DATA_TYPE,
		LEVEL_PCG_GET_SPLINE_DATA_TYPE,
		LEVEL_PCG_MERGE_TYPE,
		LEVEL_PCG_UNION_TYPE,
		LEVEL_PCG_INTERSECTION_TYPE,
		LEVEL_PCG_COPY_POINTS_TYPE,
		LEVEL_PCG_SELF_PRUNING_TYPE,
		LEVEL_PCG_BOUNDS_MODIFIER_TYPE,
		LEVEL_PCG_DISTRIBUTE_POINTS_TYPE,
		LEVEL_PCG_PROJECT_POINTS_TYPE,
		LEVEL_PCG_POINT_FILTER_TYPE,
		LEVEL_PCG_POINT_FILTER_RANGE_TYPE,
		LEVEL_PCG_SELECT_TYPE,
		LEVEL_PCG_NORMAL_TO_DENSITY_TYPE,
		LEVEL_PCG_GET_POINT_COUNT_TYPE,
		LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE,
		LEVEL_PCG_DEBUG_DRAW_TYPE,
		LEVEL_PCG_LOG_TYPE,
		LEVEL_PCG_IF_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	merge_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_MERGE_TYPE)
	if merge_index >= 0 {
		node_type := &graph.types[merge_index]
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_PIN_TYPE_SPATIAL)
		testing.expect_value(t, node_type.inputs[0].capacity, i32(-1))
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_PIN_TYPE_SPATIAL)
	}
	filter_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_POINT_FILTER_TYPE)
	if filter_index >= 0 {
		node_type := &graph.types[filter_index]
		testing.expect_value(t, len(node_type.inputs), 2)
		testing.expect_value(t, node_type.inputs[1].name, "Filter")
		testing.expect_value(t, node_type.inputs[1].type, LEVEL_PCG_PIN_TYPE_SPATIAL)
		testing.expect_value(t, node_type.inputs[1].capacity, i32(-1))
	}
	count_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_GET_POINT_COUNT_TYPE)
	if count_index >= 0 {
		testing.expect_value(t, graph.types[count_index].outputs[0].type, LEVEL_PCG_PIN_TYPE_PARAM)
	}
	parameter_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE)
	if parameter_index >= 0 {
		testing.expect_value(t, graph.types[parameter_index].outputs[0].type, LEVEL_PCG_PIN_TYPE_PARAM)
	}
	if_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_IF_TYPE)
	if if_index >= 0 {
		node_type := &graph.types[if_index]
		testing.expect_value(t, node_type.inputs[0].name, LEVEL_PCG_BRANCH_TRUE_PORT)
		testing.expect_value(t, node_type.inputs[1].name, LEVEL_PCG_BRANCH_FALSE_PORT)
		testing.expect_value(t, node_type.outputs[0].name, LEVEL_PCG_BRANCH_TRUE_PORT)
	}
}

@(test)
test_pcg_ue5_generate_points_and_merge_multi_input :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	first := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GENERATE_POINTS_TYPE, {0, 0})
	second := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GENERATE_POINTS_TYPE, {0, 140})
	merge := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MERGE_TYPE, {220, 60})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 60})
	NG.Graph_Set_Config_Value(&graph, first, "Count", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, second, "Count", NG.Graph_Value(i32(4)))
	NG.Graph_Set_Config_Value(&graph, first, "Project To Terrain", NG.Graph_Value(false))
	NG.Graph_Set_Config_Value(&graph, second, "Project To Terrain", NG.Graph_Value(false))
	testing.expect(t, pcg_test_wire(t, &graph, first, "Out", merge, "In").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, second, "Out", merge, "In").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, merge, "Out", output, "Points").index != 0)
	bounds := mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}}
	first_result := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&first_result, context.allocator)
	second_result := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&second_result, context.allocator)
	testing.expect(t, first_result.ok, "generate + merge evaluates")
	testing.expect_value(t, len(first_result.points), 7)
	testing.expect_value(t, len(second_result.points), 7)
	for point, i in first_result.points {
		testing.expect(t, point.position.x >= bounds.min.x && point.position.x <= bounds.max.x)
		testing.expect(t, point.position.z >= bounds.min.z && point.position.z <= bounds.max.z)
		testing.expect_value(t, point.id, second_result.points[i].id)
		testing.expect_value(t, point.position, second_result.points[i].position)
		testing.expect_value(t, point.seed, second_result.points[i].seed)
	}
}

@(test)
test_pcg_ue5_union_and_intersection :: proc(t: ^testing.T) {
	// Union deduplicates stable point IDs when both inputs share a source.
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	union_node := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_UNION_TYPE, {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", union_node, "Source").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", union_node, "Union").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, union_node, "Out", output, "Points").index != 0)
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	dedup := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&dedup, context.allocator)
	testing.expect(t, dedup.ok, "union evaluates")
	testing.expect_value(t, len(dedup.points), 4)
	NG.Graph_Free_Storage(&graph)

	// Intersection keeps the coarse grid points that exist in the fine grid.
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	source := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	other := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 160})
	intersection := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_INTERSECTION_TYPE, {220, 60})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 60})
	NG.Graph_Set_Config_Value(&graph, source, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, other, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, intersection, "Distance", NG.Graph_Value(f32(0.1)))
	testing.expect(t, pcg_test_wire(t, &graph, source, "Points", intersection, "Source").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, other, "Points", intersection, "Intersection").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, intersection, "Out", output, "Points").index != 0)
	result := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "intersection evaluates")
	testing.expect_value(t, len(result.points), 4)
}

@(test)
test_pcg_ue5_copy_points_self_pruning_and_bounds_modifier :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	copy_node := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_COPY_POINTS_TYPE, {200, 0})
	prune := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SELF_PRUNING_TYPE, {400, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {600, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, copy_node, "Copies", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, copy_node, "Radius", NG.Graph_Value(f32(0.25)))
	NG.Graph_Set_Config_Value(&graph, prune, "Distance", NG.Graph_Value(f32(1.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", copy_node, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, copy_node, "Out", output, "Points").index != 0)
	copied := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&copied, context.allocator)
	testing.expect(t, copied.ok, "copy points evaluates")
	testing.expect_value(t, len(copied.points), 27)
	seen: map[CoreEditor.Level_Object_ID]bool
	defer delete(seen)
	for point in copied.points {
		testing.expect(t, point.id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
		testing.expect(t, !seen[point.id], "copy points assigns distinct stable IDs")
		seen[point.id] = true
	}
	NG.Graph_Free_Storage(&graph)

	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	prune = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SELF_PRUNING_TYPE, {200, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, prune, "Distance", NG.Graph_Value(f32(1.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", prune, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, prune, "Out", output, "Points").index != 0)
	pruned := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&pruned, context.allocator)
	testing.expect(t, pruned.ok, "self pruning evaluates")
	testing.expect_value(t, len(pruned.points), 4)
	testing.expect_value(t, len(pruned.rejected), 5)
	for a, i in pruned.points {
		for b, j in pruned.points {
			if j <= i do continue
			delta := a.position - b.position
			testing.expect(t, mth.vec3_len(delta) >= 1.5 - 1e-4)
		}
	}
	NG.Graph_Free_Storage(&graph)

	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	modifier := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BOUNDS_MODIFIER_TYPE, {200, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, modifier, "Padding", NG.Graph_Value(f32(-0.5)))
	NG.Graph_Set_Config_Value(&graph, modifier, "Clamp", NG.Graph_Value(false))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", modifier, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, modifier, "Out", output, "Points").index != 0)
	shrunk := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&shrunk, context.allocator)
	testing.expect(t, shrunk.ok, "bounds modifier evaluates")
	testing.expect_value(t, len(shrunk.points), 1)
	testing.expect_value(t, len(shrunk.rejected), 8)
	NG.Graph_Set_Config_Value(&graph, modifier, "Clamp", NG.Graph_Value(true))
	clamped := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&clamped, context.allocator)
	testing.expect(t, clamped.ok)
	testing.expect_value(t, len(clamped.points), 9)
	for point in clamped.points {
		testing.expect(t, point.position.x >= 0.5 - 1e-4 && point.position.x <= 1.5 + 1e-4)
		testing.expect(t, point.position.z >= 0.5 - 1e-4 && point.position.z <= 1.5 + 1e-4)
	}
}

@(test)
test_pcg_ue5_point_filters_distribute_and_project :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter_source := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 160})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_POINT_FILTER_TYPE, {220, 60})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 60})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter_source, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, filter, "Max Distance", NG.Graph_Value(f32(0.25)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter_source, "Points", filter, "Filter").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Out", output, "Points").index != 0)
	filtered := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&filtered, context.allocator)
	testing.expect(t, filtered.ok, "point filter evaluates")
	testing.expect_value(t, len(filtered.points), 4)
	testing.expect_value(t, len(filtered.rejected), 5)
	NG.Graph_Free_Storage(&graph)

	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	range_filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_POINT_FILTER_RANGE_TYPE, {200, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, range_filter, "Start", NG.Graph_Value(i32(1)))
	NG.Graph_Set_Config_Value(&graph, range_filter, "End", NG.Graph_Value(i32(6)))
	NG.Graph_Set_Config_Value(&graph, range_filter, "Step", NG.Graph_Value(i32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", range_filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, range_filter, "Out", output, "Points").index != 0)
	ranged := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&ranged, context.allocator)
	testing.expect(t, ranged.ok, "point filter range evaluates")
	testing.expect_value(t, len(ranged.points), 3)
	testing.expect_value(t, len(ranged.rejected), 6)
	NG.Graph_Free_Storage(&graph)

	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	distribute := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DISTRIBUTE_POINTS_TYPE, {200, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, distribute, "Count", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, distribute, "Radius", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, distribute, "Project To Terrain", NG.Graph_Value(false))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", distribute, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, distribute, "Out", output, "Points").index != 0)
	distributed := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&distributed, context.allocator)
	testing.expect(t, distributed.ok, "distribute points evaluates")
	testing.expect_value(t, len(distributed.points), 12)
	for point in distributed.points {
		testing.expect(t, point.position.x >= bounds.min.x && point.position.x <= bounds.max.x)
		testing.expect(t, point.position.z >= bounds.min.z && point.position.z <= bounds.max.z)
	}
	NG.Graph_Free_Storage(&graph)

	// Project Points projects generated points onto the terrain height.
	snapshot := pcg_test_terrain_snapshot(false)
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	generate := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GENERATE_POINTS_TYPE, {0, 0})
	project := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PROJECT_POINTS_TYPE, {200, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, generate, "Count", NG.Graph_Value(i32(5)))
	NG.Graph_Set_Config_Value(&graph, generate, "Project To Terrain", NG.Graph_Value(false))
	testing.expect(t, pcg_test_wire(t, &graph, generate, "Out", project, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, project, "Out", output, "Points").index != 0)
	projected := pcg_lib_test_eval(&graph, bounds, &snapshot)
	defer level_pcg_eval_result_free(&projected, context.allocator)
	testing.expect(t, projected.ok, "project points evaluates")
	testing.expect_value(t, len(projected.points), 5)
	for point in projected.points do testing.expect(t, abs(point.position.y - 3) < 1e-4)
}

@(test)
test_pcg_ue5_normal_to_density_and_param_pipeline :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}}
	snapshot := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	normal := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_NORMAL_TO_DENSITY_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", normal, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, normal, "Out", output, "Points").index != 0)
	converted := pcg_lib_test_eval(&graph, bounds, &snapshot)
	defer level_pcg_eval_result_free(&converted, context.allocator)
	testing.expect(t, converted.ok, "normal to density evaluates")
	testing.expect_value(t, len(converted.points), 25)
	saw_sloped := false
	for point in converted.points {
		expected := clamp(mth.vec3_norm(point.normal).y, 0, 1)
		testing.expect(t, abs(point.density - expected) < 1e-4)
		if expected < 0.99 do saw_sloped = true
	}
	testing.expect(t, saw_sloped, "sloped terrain produces fraction density")
	NG.Graph_Free_Storage(&graph)

	// Get Graph Parameter -> Select decides whether points pass.
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	NG.Graph_Metadata_Set(&graph, "parameter:Keep", "1")
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	get_parameter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE, {0, 160})
	select := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SELECT_TYPE, {220, 60})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 60})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, get_parameter, "Name", NG.Graph_Value("Keep"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", select, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, get_parameter, "Value", select, "Selection").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, select, "Out", output, "Points").index != 0)
	plain_bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	enabled := pcg_ue5_test_eval_with_parameters(&graph, plain_bounds, nil)
	defer level_pcg_eval_result_free(&enabled, context.allocator)
	testing.expect(t, enabled.ok, "Get Graph Parameter -> Select evaluates")
	testing.expect_value(t, len(enabled.points), 4)
	overrides := []LEVEL_PCG_PARAMETER_VALUE{{name = "Keep", value = 0}}
	disabled := pcg_ue5_test_eval_with_parameters(&graph, plain_bounds, nil, overrides)
	defer level_pcg_eval_result_free(&disabled, context.allocator)
	testing.expect(t, disabled.ok, "disabled Select still evaluates")
	testing.expect_value(t, len(disabled.points), 0)
	testing.expect_value(t, len(disabled.rejected), 4)
	for rejected in disabled.rejected do testing.expect_value(t, rejected.reason, LEVEL_PCG_REJECT_KIND.Selection)
	NG.Graph_Free_Storage(&graph)

	// Get Point Count outputs an integer Param that Select treats as non-zero.
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	count_node := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GET_POINT_COUNT_TYPE, {100, 160})
	select = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SELECT_TYPE, {240, 60})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {460, 60})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", count_node, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", select, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, count_node, "Count", select, "Selection").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, select, "Out", output, "Points").index != 0)
	counted := pcg_lib_test_eval(&graph, plain_bounds)
	defer level_pcg_eval_result_free(&counted, context.allocator)
	testing.expect(t, counted.ok, "Get Point Count -> Select evaluates")
	testing.expect_value(t, len(counted.points), 4)
}

@(test)
test_pcg_ue5_if_debug_passthrough_and_validation :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	if_node := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_IF_TYPE, {200, 0})
	debug := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DEBUG_DRAW_TYPE, {380, 0})
	log_node := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_LOG_TYPE, {540, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {700, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, log_node, "Message", NG.Graph_Value("points"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", if_node, LEVEL_PCG_BRANCH_TRUE_PORT).index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, if_node, LEVEL_PCG_BRANCH_TRUE_PORT, debug, "In").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, debug, "Out", log_node, "In").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, log_node, "Out", output, "Points").index != 0)
	taken := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&taken, context.allocator)
	testing.expect(t, taken.ok, "If -> Debug Draw -> Log evaluates")
	testing.expect_value(t, len(taken.points), 4)
	NG.Graph_Set_Config_Value(&graph, if_node, "Condition", NG.Graph_Value(false))
	untaken := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&untaken, context.allocator)
	testing.expect(t, untaken.ok)
	testing.expect_value(t, len(untaken.points), 0)
	NG.Graph_Free_Storage(&graph)

	// Validation reports required pin inputs and unknown graph parameters.
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	_ = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MERGE_TYPE, {0, 0})
	_ = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_POINT_FILTER_TYPE, {0, 160})
	get_parameter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE, {0, 320})
	_ = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {260, 0})
	NG.Graph_Set_Config_Value(&graph, get_parameter, "Name", NG.Graph_Value("Missing"))
	report := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Merge input 'In' is not connected", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Point Filter input 'Points' is not connected", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Unknown graph parameter", .Error))
}
