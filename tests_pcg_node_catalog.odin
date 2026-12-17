// Second-wave PCG node catalog tests: cluster scatter, spline count sampling,
// bounds/distance/tag filters, surface/normal transforms, density scaling,
// transform copying, spacing guides, placement output and their validation.
package BF_Editor_Level

import "core:strings"
import "core:sync"
import "core:testing"

import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_catalog_test_bounds :: proc() -> mth.AABB {
	return mth.AABB{min = {0, 0, 0}, max = {2, 2, 2}}
}

@(private)
pcg_catalog_test_has_sampler :: proc(
	result: ^LEVEL_PCG_EVAL_RESULT,
	kind: LEVEL_PCG_SAMPLER_KIND,
) -> bool {
	for hint in result.samplers {
		if hint.kind == kind do return true
	}
	return false
}

@(test)
test_pcg_catalog_new_nodes_register :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_CLUSTER_SCATTER_TYPE,
		LEVEL_PCG_BOUNDS_FILTER_TYPE,
		LEVEL_PCG_DISTANCE_FILTER_TYPE,
		LEVEL_PCG_TAG_FILTER_TYPE,
		LEVEL_PCG_ALIGN_SURFACE_TYPE,
		LEVEL_PCG_ROTATE_NORMAL_TYPE,
		LEVEL_PCG_SCALE_DENSITY_TYPE,
		LEVEL_PCG_COPY_TRANSFORM_TYPE,
		LEVEL_PCG_SPACING_GUIDE_TYPE,
		LEVEL_PCG_PLACEMENT_OUTPUT_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	distance_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_DISTANCE_FILTER_TYPE)
	if distance_index >= 0 {
		node_type := &graph.types[distance_index]
		testing.expect_value(t, len(node_type.inputs), 2)
		testing.expect_value(t, node_type.inputs[0].name, "Points")
		testing.expect_value(t, node_type.inputs[1].name, "Reference")
	}
	copy_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_COPY_TRANSFORM_TYPE)
	if copy_index >= 0 {
		node_type := &graph.types[copy_index]
		testing.expect_value(t, len(node_type.inputs), 2)
		testing.expect_value(t, node_type.inputs[1].name, "Reference")
	}
	placement_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_PLACEMENT_OUTPUT_TYPE)
	if placement_index >= 0 {
		node_type := &graph.types[placement_index]
		testing.expect_value(t, len(node_type.inputs), 1)
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_OBJECT_PIPELINE)
	}
	spline_index := NG.Graph_Find_Type(&graph, "Spline Points")
	if spline_index >= 0 {
		found_mode := false
		for entry in graph.types[spline_index].config {
			if entry.key == "Mode" do found_mode = true
		}
		testing.expect(t, found_mode, "Spline Points exposes a Mode config")
	}
}

@(test)
test_pcg_catalog_cluster_scatter_is_deterministic :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	scatter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_CLUSTER_SCATTER_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, scatter, "Clusters", NG.Graph_Value(i32(4)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Points Per Cluster", NG.Graph_Value(i32(5)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Cluster Radius", NG.Graph_Value(f32(1.5)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Min Spacing", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Seed", NG.Graph_Value(i32(9)))
	testing.expect(t, pcg_test_wire(t, &graph, scatter, "Points", output, "Points").index != 0)
	bounds := mth.AABB{min = {0, 0, 0}, max = {10, 0, 10}}
	first := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "cluster scatter evaluates")
	testing.expect(t, len(first.points) > 0 && len(first.points) <= 20)
	testing.expect_value(t, len(first.points), len(second.points))
	testing.expect(t, pcg_catalog_test_has_sampler(&first, .Scatter))
	for point, i in first.points {
		testing.expect(t, point.position.x >= bounds.min.x && point.position.x <= bounds.max.x)
		testing.expect(t, point.position.z >= bounds.min.z && point.position.z <= bounds.max.z)
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.seed, second.points[i].seed)
	}
}

@(test)
test_pcg_catalog_spline_points_count_mode :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	spline := LEVEL_SPLINE {
		id       = 12,
		space    = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points   = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer level_spline_free(&spline, context.allocator)
	append(&spline.points, spline_test_point({0, 0, 0}, {}, {}), spline_test_point({0, 0, 4}, {}, {}))
	node := NG.Graph_Add_Typed_Node(&graph, "Spline Points", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, node, "Mode", NG.Graph_Value(LEVEL_PCG_SPLINE_MODE_COUNT))
	NG.Graph_Set_Config_Value(&graph, node, "Count", NG.Graph_Value(i32(5)))
	testing.expect(t, pcg_test_wire(t, &graph, node, "Points", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 3,
		seed         = 7,
		spline       = &spline,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "spline count mode evaluates")
	testing.expect_value(t, len(first.points), 5)
	previous_z := f32(-1)
	for point, i in first.points {
		testing.expect(t, point.position.z > previous_z, "count mode orders samples along the curve")
		previous_z = point.position.z
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
	}
	if len(first.points) > 0 {
		testing.expect(t, abs(first.points[0].position.z) < 1e-3, "count mode starts at the first point")
		testing.expect(t, abs(first.points[len(first.points) - 1].position.z - 4) < 1e-3, "count mode ends at the last point")
	}
	if len(first.samplers) == 1 {
		length := level_spline_length(&spline)
		testing.expect(t, abs(first.samplers[0].spacing - length / 4) < 1e-2)
	}
}

@(test)
test_pcg_catalog_bounds_distance_and_tag_filters :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	bounds := pcg_catalog_test_bounds()

	// Bounds Filter shrinks to the padded extents and supports Invert.
	flat := pcg_test_terrain_snapshot(false)
	defer level_pcg_terrain_snapshot_free(&flat, context.allocator)
	for &height in flat.heights do height = 0
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BOUNDS_FILTER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Padding", NG.Graph_Value(f32(-0.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	shrink_bounds := mth.AABB{min = {0, -1, 0}, max = {2, 1, 2}}
	kept := pcg_lib_test_eval(&graph, shrink_bounds, &flat)
	defer level_pcg_eval_result_free(&kept, context.allocator)
	testing.expect(t, kept.ok && len(kept.points) == 1, "negative padding shrinks to the center point")
	testing.expect_value(t, len(kept.rejected), 8)
	NG.Graph_Set_Config_Value(&graph, filter, "Invert", NG.Graph_Value(true))
	inverted := pcg_lib_test_eval(&graph, shrink_bounds, &flat)
	defer level_pcg_eval_result_free(&inverted, context.allocator)
	testing.expect(t, inverted.ok && len(inverted.points) == 8, "invert keeps outside points")
	testing.expect_value(t, len(inverted.rejected), 1)
	NG.Graph_Set_Config_Value(&graph, filter, "Invert", NG.Graph_Value(false))
	no_bounds := pcg_lib_test_eval(&graph, mth.AABB{}, nil)
	defer level_pcg_eval_result_free(&no_bounds, context.allocator)
	testing.expect(t, !no_bounds.ok)
	testing.expect(t, pcg_lib_test_has_diag(&no_bounds, "needs generator bounds"))
	NG.Graph_Free_Storage(&graph)

	// Distance Filter keeps points at a nearest-reference distance range.
	graph = pcg_test_model()
	points_grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	ref_grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 140})
	distance := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DISTANCE_FILTER_TYPE, {220, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, points_grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, ref_grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, distance, "Min Distance", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, distance, "Max Distance", NG.Graph_Value(f32(1.2)))
	testing.expect(t, pcg_test_wire(t, &graph, points_grid, "Points", distance, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, ref_grid, "Points", distance, "Reference").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, distance, "Points", output, "Points").index != 0)
	in_range := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&in_range, context.allocator)
	testing.expect(t, in_range.ok && len(in_range.points) == 4, "distance range keeps edge midpoints")
	testing.expect_value(t, len(in_range.rejected), 5)
	NG.Graph_Set_Config_Value(&graph, distance, "Invert", NG.Graph_Value(true))
	out_of_range := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&out_of_range, context.allocator)
	testing.expect(t, out_of_range.ok && len(out_of_range.points) == 5, "invert keeps corners and center")
	testing.expect_value(t, len(out_of_range.rejected), 4)
	NG.Graph_Free_Storage(&graph)

	// Tag Filter matches pipeline and layer tags with -1 wildcards.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	tag := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DEBUG_TAG_TYPE, {160, 0})
	tag_filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TAG_FILTER_TYPE, {320, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {520, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, tag, "Pipeline", NG.Graph_Value(i32(2)))
	NG.Graph_Set_Config_Value(&graph, tag, "Layer", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, tag_filter, "Pipeline", NG.Graph_Value(i32(2)))
	NG.Graph_Set_Config_Value(&graph, tag_filter, "Layer", NG.Graph_Value(i32(3)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", tag, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, tag, "Points", tag_filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, tag_filter, "Points", output, "Points").index != 0)
	matched := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&matched, context.allocator)
	testing.expect(t, matched.ok && len(matched.points) == 9, "matching tags pass")
	NG.Graph_Set_Config_Value(&graph, tag_filter, "Pipeline", NG.Graph_Value(i32(4)))
	unmatched := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&unmatched, context.allocator)
	testing.expect(t, unmatched.ok && len(unmatched.points) == 0, "mismatched pipeline is rejected")
	testing.expect_value(t, len(unmatched.rejected), 9)
	NG.Graph_Set_Config_Value(&graph, tag_filter, "Pipeline", NG.Graph_Value(i32(-1)))
	tagged := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&tagged, context.allocator)
	testing.expect(t, tagged.ok && len(tagged.points) == 9, "wildcard pipeline matches any")
}

@(test)
test_pcg_catalog_surface_normal_density_and_copy_transforms :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)

	// Align to Surface samples terrain normals and projects heights.
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	align := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ALIGN_SURFACE_TYPE, {180, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, align, "Offset", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, align, "Max Tilt Degrees", NG.Graph_Value(f32(180)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", align, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, align, "Points", output, "Points").index != 0)
	aligned := pcg_lib_test_eval(&graph, bounds, &terrain)
	defer level_pcg_eval_result_free(&aligned, context.allocator)
	testing.expect(t, aligned.ok && len(aligned.points) == 9, "align to surface evaluates")
	for point in aligned.points {
		testing.expect(t, abs(point.position.y - (point.position.x + 0.5)) < 1e-3)
		testing.expect(t, point.normal.y > 0.5)
		up := brush_quat_rotate(point.rotation, {0, 1, 0})
		dot := up.x * point.normal.x + up.y * point.normal.y + up.z * point.normal.z
		testing.expect(t, dot > 0.98, "aligned rotation points up along the surface normal")
	}
	no_terrain := pcg_lib_test_eval(&graph, bounds, nil)
	defer level_pcg_eval_result_free(&no_terrain, context.allocator)
	testing.expect(t, !no_terrain.ok)
	testing.expect(t, pcg_lib_test_has_diag(&no_terrain, "needs terrain heights"))
	NG.Graph_Free_Storage(&graph)

	// Rotate to Normal uses the point's stored normal.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	project := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PROJECT_TERRAIN_TYPE, {160, 0})
	rotate := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ROTATE_NORMAL_TYPE, {320, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {520, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, rotate, "Max Tilt Degrees", NG.Graph_Value(f32(180)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", project, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, project, "Points", rotate, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, rotate, "Points", output, "Points").index != 0)
	rotated := pcg_lib_test_eval(&graph, bounds, &terrain)
	defer level_pcg_eval_result_free(&rotated, context.allocator)
	testing.expect(t, rotated.ok && len(rotated.points) == 9)
	for point in rotated.points {
		up := brush_quat_rotate(point.rotation, {0, 1, 0})
		dot := up.x * point.normal.x + up.y * point.normal.y + up.z * point.normal.z
		testing.expect(t, dot > 0.98, "rotate to normal aligns with stored normal")
	}
	NG.Graph_Free_Storage(&graph)

	// Scale by Density maps density to a scale multiplier.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	transform := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {160, 0})
	scale := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SCALE_DENSITY_TYPE, {320, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {520, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Density Scale", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, scale, "Min Scale", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, scale, "Max Scale", NG.Graph_Value(f32(3)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", scale, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, scale, "Points", output, "Points").index != 0)
	scaled := pcg_lib_test_eval(&graph, pcg_catalog_test_bounds())
	defer level_pcg_eval_result_free(&scaled, context.allocator)
	testing.expect(t, scaled.ok && len(scaled.points) == 9)
	for point in scaled.points {
		testing.expect(t, abs(point.scale.x - 2) < 1e-3, "density 0.5 maps to multiplier 2")
		testing.expect(t, abs(point.density - 0.5) < 1e-3)
	}
	NG.Graph_Free_Storage(&graph)

	// Copy Transform matches stable IDs across branches and rejects unmatched.
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	transform = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {160, 0})
	copy := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_COPY_TRANSFORM_TYPE, {320, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {520, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset X", NG.Graph_Value(f32(5)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Y", NG.Graph_Value(f32(6)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Z", NG.Graph_Value(f32(7)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale X", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Y", NG.Graph_Value(f32(3)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Z", NG.Graph_Value(f32(4)))
	NG.Graph_Set_Config_Value(&graph, copy, "Drop Unmatched", NG.Graph_Value(true))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", copy, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", copy, "Reference").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, copy, "Points", output, "Points").index != 0)
	copied := pcg_lib_test_eval(&graph, pcg_catalog_test_bounds())
	defer level_pcg_eval_result_free(&copied, context.allocator)
	testing.expect(t, copied.ok && len(copied.points) == 9, "copy transform matches stable IDs")
	if len(copied.points) == 9 {
		point := copied.points[0]
		testing.expect(t, abs(point.position.x - 5) < 1e-3)
		testing.expect(t, abs(point.position.y - 6) < 1e-3)
		testing.expect(t, abs(point.position.z - 7) < 1e-3)
		testing.expect_value(t, point.scale, [3]f32{2, 3, 4})
	}
	// Filter the reference branch down to the center point, then drop the rest.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	grid = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BOUNDS_FILTER_TYPE, {160, 140})
	copy = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_COPY_TRANSFORM_TYPE, {320, 0})
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {520, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Padding", NG.Graph_Value(f32(-0.5)))
	NG.Graph_Set_Config_Value(&graph, copy, "Drop Unmatched", NG.Graph_Value(true))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", copy, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", copy, "Reference").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, copy, "Points", output, "Points").index != 0)
	copy_flat := pcg_test_terrain_snapshot(false)
	defer level_pcg_terrain_snapshot_free(&copy_flat, context.allocator)
	for &height in copy_flat.heights do height = 0
	partial := pcg_lib_test_eval(&graph, mth.AABB{min = {0, -1, 0}, max = {2, 1, 2}}, &copy_flat)
	defer level_pcg_eval_result_free(&partial, context.allocator)
	testing.expect(t, partial.ok && len(partial.points) == 1, "unmatched points are dropped")
	bounds_rejected := 0
	transform_rejected := 0
	for rejected in partial.rejected {
		#partial switch rejected.reason {
		case .Bounds: bounds_rejected += 1
		case .Transform: transform_rejected += 1
		case: testing.fail_now(t, "unexpected rejection reason")
		}
	}
	testing.expect_value(t, bounds_rejected, 8)
	testing.expect_value(t, transform_rejected, 8)
}

@(test)
test_pcg_catalog_spacing_guide_and_placement_output :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	guide := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPACING_GUIDE_TYPE, {180, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PLACEMENT_OUTPUT_TYPE, {380, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, guide, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", guide, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, guide, "Points", output, "Placements").index != 0)
	report := level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	testing.expect_value(t, report.warning_count, 0)
	level_pcg_graph_validation_free(&report, context.allocator)
	result := pcg_lib_test_eval(&graph, pcg_catalog_test_bounds())
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok && len(result.points) == 9, "placement output evaluates")
	discs := false
	for hint in result.samplers {
		if hint.kind == .Discs && abs(hint.spacing - 2) < 1e-3 do discs = true
	}
	testing.expect(t, discs, "spacing guide adds a discs hint")

	// An unconnected Placement Output is a validation error and fails evaluation.
	NG.Graph_Free_Storage(&graph)
	graph = pcg_test_model()
	output = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PLACEMENT_OUTPUT_TYPE, {180, 0})
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(
		&report, "Placement Output input 'Placements' is not connected", .Error,
	))
	level_pcg_graph_validation_free(&report, context.allocator)
	failed := pcg_lib_test_eval(&graph, pcg_catalog_test_bounds())
	defer level_pcg_eval_result_free(&failed, context.allocator)
	testing.expect(t, !failed.ok)
	testing.expect(t, pcg_lib_test_has_diag(&failed, "Placements"))
}

@(test)
test_pcg_catalog_new_node_validation_rules :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	spline := NG.Graph_Add_Typed_Node(&graph, "Spline Points", {0, 160})
	NG.Graph_Set_Config_Value(&graph, spline, "Mode", NG.Graph_Value("Bogus"))
	scatter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_CLUSTER_SCATTER_TYPE, {0, 300})
	NG.Graph_Set_Config_Value(&graph, scatter, "Clusters", NG.Graph_Value(i32(0)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Points Per Cluster", NG.Graph_Value(i32(0)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Cluster Radius", NG.Graph_Value(f32(0)))
	distance := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DISTANCE_FILTER_TYPE, {0, 440})
	NG.Graph_Set_Config_Value(&graph, distance, "Min Distance", NG.Graph_Value(f32(-1)))
	NG.Graph_Set_Config_Value(&graph, distance, "Max Distance", NG.Graph_Value(f32(0.5)))
	guide := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPACING_GUIDE_TYPE, {0, 580})
	NG.Graph_Set_Config_Value(&graph, guide, "Spacing", NG.Graph_Value(f32(0)))
	report := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Spline Points has unknown mode", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Cluster Scatter Clusters must be positive", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Cluster Scatter Points Per Cluster", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Cluster Scatter Cluster Radius", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Distance Filter Min Distance", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Spacing Guide Spacing must be positive", .Error))
	NG.Graph_Set_Config_Value(&graph, guide, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, distance, "Min Distance", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, distance, "Max Distance", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, spline, "Mode", NG.Graph_Value(LEVEL_PCG_SPLINE_MODE_COUNT))
	NG.Graph_Set_Config_Value(&graph, spline, "Count", NG.Graph_Value(i32(0)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Clusters", NG.Graph_Value(i32(1)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Points Per Cluster", NG.Graph_Value(i32(1)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Cluster Radius", NG.Graph_Value(f32(1)))
	level_pcg_graph_validation_free(&report, context.allocator)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Distance Filter Max Distance is below Min Distance", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Spline Points Count must be positive", .Error))
	testing.expect(t, !strings.contains(level_pcg_graph_validation_summary(&report, context.temp_allocator), "Validation: ok"))
}
