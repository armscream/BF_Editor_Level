// PCG point attribute tests: columnar attribute store, Set Attribute /
// Attribute Filter determinism, attribute preservation across transforms and
// merges, diagnostics/validation and node/preview debug text.
package BF_Editor_Level

import "core:strings"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_attr_test_eval :: proc(graph: ^NG.Node_Graph) -> LEVEL_PCG_EVAL_RESULT {
	return level_pcg_evaluate_graph(graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(707),
		seed         = 4242,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
	}, context.allocator)
}

@(private)
pcg_attr_test_has_diag :: proc(result: ^LEVEL_PCG_EVAL_RESULT, needle: string) -> bool {
	for diag in result.diagnostics {
		if strings.contains(diag.message, needle) do return true
	}
	return false
}

@(private)
pcg_attr_test_has_stat :: proc(result: ^LEVEL_PCG_EVAL_RESULT, node_id: NG.Graph_Node_ID, needle: string) -> bool {
	stat, found := level_pcg_preview_node_stat_find(result.node_stats[:], node_id.index)
	return found && strings.contains(stat.attribute_text, needle)
}

@(private)
pcg_attr_test_set_value :: proc(
	graph: ^NG.Node_Graph,
	set: NG.Graph_Node_ID,
	name, type_name: string,
) {
	NG.Graph_Set_Config_Value(graph, set, "Name", NG.Graph_Value(name))
	NG.Graph_Set_Config_Value(graph, set, "Type", NG.Graph_Value(type_name))
}

@(test)
test_pcg_attribute_catalog_and_store :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{LEVEL_PCG_SET_ATTRIBUTE_TYPE, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	set_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE)
	if set_index >= 0 {
		node_type := &graph.types[set_index]
		testing.expect_value(t, node_type.category, "Attribute")
		testing.expect_value(t, len(node_type.inputs), 1)
		testing.expect_value(t, len(node_type.outputs), 1)
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_POINTS)
		testing.expect(t, len(node_type.config) > 0)
	}
	filter_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE)
	if filter_index >= 0 {
		node_type := &graph.types[filter_index]
		testing.expect_value(t, node_type.category, "Filter")
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_TYPE_POINTS)
		testing.expect(t, len(node_type.config) > 0)
	}

	store: LEVEL_PCG_ATTRIBUTE_STORE
	level_pcg_attribute_store_init(&store, context.allocator)
	defer level_pcg_attribute_store_free(&store, context.allocator)
	testing.expect_value(t, store.rows, u32(1))
	slope, slope_ok := level_pcg_attribute_store_ensure_column(&store, "slope", .Float, context.allocator)
	testing.expect(t, slope_ok && slope == 0)
	testing.expect_value(t, len(store.columns[slope].values), 1)
	conflict, conflict_ok := level_pcg_attribute_store_ensure_column(&store, "SLOPE", .Int, context.allocator)
	testing.expect(t, !conflict_ok && conflict == 0)
	row := level_pcg_attribute_store_row_new(&store, 0, context.allocator)
	testing.expect_value(t, row, u32(1))
	testing.expect(t, level_pcg_attribute_store_set(&store, row, slope, f32(0.5)))
	row_copy := level_pcg_attribute_store_row_new(&store, row, context.allocator)
	testing.expect(t, level_pcg_attribute_store_set(&store, row_copy, slope, f32(0.25)))
	first, first_ok := level_pcg_attribute_store_value(&store, row, slope)
	second, second_ok := level_pcg_attribute_store_value(&store, row_copy, slope)
	testing.expect(t, first_ok && second_ok)
	if first_ok && second_ok {
		first_float, first_is_float := first.(f32)
		second_float, second_is_float := second.(f32)
		testing.expect(t, first_is_float && second_is_float)
		if first_is_float && second_is_float {
			testing.expect_value(t, first_float, f32(0.5))
			testing.expect_value(t, second_float, f32(0.25))
		}
	}
}

@(test)
test_pcg_attribute_set_filter_deterministic_and_debug_text :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-200, 0})
	set := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	pcg_attr_test_set_value(&graph, set, "slope", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	NG.Graph_Set_Config_Value(&graph, set, "Randomize", NG.Graph_Value(true))
	NG.Graph_Set_Config_Value(&graph, set, "Min", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, set, "Max", NG.Graph_Value(f32(1)))
	pcg_attr_test_set_value(&graph, filter, "slope", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	NG.Graph_Set_Config_Value(&graph, filter, "Comparison", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL))
	NG.Graph_Set_Config_Value(&graph, filter, "Value", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", set, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, set, "Points", filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, filter, "Points", output, "Points"))

	first := pcg_attr_test_eval(&graph)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_attr_test_eval(&graph)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "attribute filter graph evaluates")
	testing.expect(t, second.ok, "attribute filter graph re-evaluates")
	testing.expect(t, len(first.points) > 0 && len(first.points) < 9, "some grid points pass the threshold")
	testing.expect_value(t, len(first.points), len(second.points))
	testing.expect_value(t, len(first.attribute_store.defs), 1)
	testing.expect_value(t, len(first.attribute_store.columns), 1)
	if len(first.attribute_store.defs) == 1 {
		testing.expect_value(t, first.attribute_store.defs[0].name, "slope")
		testing.expect_value(t, first.attribute_store.defs[0].type, LEVEL_PCG_ATTRIBUTE_TYPE.Float)
	}
	testing.expect(t, len(first.rejected) > 0, "rejected points are recorded")
	for rejected in first.rejected {
		testing.expect_value(t, rejected.reason, LEVEL_PCG_REJECT_KIND.Attribute)
	}
	for point, i in first.points {
		value, value_ok := level_pcg_attribute_store_value(
			&first.attribute_store, point.attributes, 0,
		)
		testing.expect(t, value_ok, "each output point resolves its attribute row")
		float_value, is_float := value.(f32)
		testing.expect(t, is_float && float_value >= 0.5)
		if i < len(second.points) {
			other, other_ok := level_pcg_attribute_store_value(
				&second.attribute_store, second.points[i].attributes, 0,
			)
			other_float, other_is_float := other.(f32)
			testing.expect(t, other_ok && other_is_float && other_float == float_value)
			testing.expect(t, second.points[i].position == point.position)
		}
	}
	testing.expect(t, pcg_attr_test_has_stat(&first, set, "slope"))
	testing.expect(t, pcg_attr_test_has_stat(&first, set, "Float"))

	summary := level_pcg_attribute_store_summary(
		&first.attribute_store, first.points[:], context.allocator,
	)
	defer delete(summary, context.allocator)
	testing.expect(t, strings.contains(summary, "Attributes (1): slope:Float="))
	preview := LEVEL_PCG_PREVIEW {
		node_stats     = first.node_stats[:],
		diagnostics    = first.diagnostics[:],
		attribute_text = summary,
	}
	text := level_pcg_preview_debug_text_for(&preview, context.allocator)
	defer delete(text, context.allocator)
	testing.expect(t, strings.contains(text, "Nodes:"))
	testing.expect(t, strings.contains(text, "Attributes (1): slope:Float="))
}

@(test)
test_pcg_attributes_preserved_across_transform_and_merge :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid_a := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-260, -60})
	grid_b := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-260, 120})
	set_a := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {-40, -60})
	set_b := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {-40, 120})
	transform := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TRANSFORM_POINTS_TYPE, {160, -60})
	merge := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MERGE_POINTS_TYPE, {360, 20})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {560, 20})
	NG.Graph_Set_Config_Value(&graph, grid_a, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, grid_b, "Spacing", NG.Graph_Value(f32(1)))
	pcg_attr_test_set_value(&graph, set_a, "kind", LEVEL_PCG_ATTRIBUTE_TYPE_INT)
	NG.Graph_Set_Config_Value(&graph, set_a, "Int Value", NG.Graph_Value(i32(1)))
	pcg_attr_test_set_value(&graph, set_b, "kind", LEVEL_PCG_ATTRIBUTE_TYPE_INT)
	NG.Graph_Set_Config_Value(&graph, set_b, "Int Value", NG.Graph_Value(i32(2)))
	NG.Graph_Set_Config_Value(&graph, transform, "Offset Y", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid_a, "Points", set_a, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, set_a, "Points", transform, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, transform, "Points", merge, "A"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid_b, "Points", set_b, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, set_b, "Points", merge, "B"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, merge, "Points", output, "Points"))

	result := pcg_attr_test_eval(&graph)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "attribute merge graph evaluates")
	testing.expect_value(t, len(result.points), 18)
	testing.expect_value(t, len(result.attribute_store.defs), 1)
	if len(result.attribute_store.defs) == 1 {
		testing.expect_value(t, result.attribute_store.defs[0].name, "kind")
		testing.expect_value(t, result.attribute_store.defs[0].type, LEVEL_PCG_ATTRIBUTE_TYPE.Int)
	}
	seen_one := false
	seen_two := false
	for point in result.points {
		value, ok := level_pcg_attribute_store_value(&result.attribute_store, point.attributes, 0)
		testing.expect(t, ok)
		integer, is_int := value.(i64)
		testing.expect(t, is_int)
		if integer == 1 do seen_one = true
		if integer == 2 do seen_two = true
	}
	testing.expect(t, seen_one && seen_two, "merged rows keep each branch's attribute value")
}

@(test)
test_pcg_attribute_types_and_filter_diagnostics :: proc(t: ^testing.T) {
	// Bool/Vec3 constants and Vec3 magnitude filtering.
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-200, 0})
	flag := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, -60})
	vector := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 80})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {200, 80})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 80})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	pcg_attr_test_set_value(&graph, flag, "enabled", LEVEL_PCG_ATTRIBUTE_TYPE_BOOL)
	NG.Graph_Set_Config_Value(&graph, flag, "Bool Value", NG.Graph_Value(true))
	pcg_attr_test_set_value(&graph, vector, "offset", LEVEL_PCG_ATTRIBUTE_TYPE_VEC3)
	NG.Graph_Set_Config_Value(&graph, vector, "Vec3 X", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, vector, "Vec3 Y", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, vector, "Vec3 Z", NG.Graph_Value(f32(3)))
	pcg_attr_test_set_value(&graph, filter, "offset", LEVEL_PCG_ATTRIBUTE_TYPE_VEC3)
	NG.Graph_Set_Config_Value(&graph, filter, "Comparison", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER))
	NG.Graph_Set_Config_Value(&graph, filter, "Value", NG.Graph_Value(f32(3)))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", flag, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, flag, "Points", vector, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, vector, "Points", filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, filter, "Points", output, "Points"))
	result := pcg_attr_test_eval(&graph)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "Bool/Vec3 attribute graph evaluates")
	testing.expect_value(t, len(result.points), 9)
	testing.expect_value(t, len(result.attribute_store.defs), 2)
	enabled_index := level_pcg_attribute_store_find(&result.attribute_store, "enabled")
	offset_index := level_pcg_attribute_store_find(&result.attribute_store, "offset")
	testing.expect(t, enabled_index >= 0 && offset_index >= 0)
	if len(result.points) > 0 && enabled_index >= 0 && offset_index >= 0 {
		point := result.points[0]
		flag_value, flag_ok := level_pcg_attribute_store_value(&result.attribute_store, point.attributes, enabled_index)
		offset_value, offset_ok := level_pcg_attribute_store_value(&result.attribute_store, point.attributes, offset_index)
		flag_bool, is_bool := flag_value.(bool)
		offset_vec, is_vec := offset_value.([3]f32)
		testing.expect(t, flag_ok && is_bool && flag_bool)
		testing.expect(t, offset_ok && is_vec && offset_vec == [3]f32{1, 2, 3})
	}

	conflict := pcg_test_model()
	defer NG.Graph_Free_Storage(&conflict)
	c_grid := NG.Graph_Add_Typed_Node(&conflict, "Terrain Grid", {-200, 0})
	c_first := NG.Graph_Add_Typed_Node(&conflict, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 0})
	c_second := NG.Graph_Add_Typed_Node(&conflict, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {200, 0})
	c_output := NG.Graph_Add_Typed_Node(&conflict, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	pcg_attr_test_set_value(&conflict, c_first, "a", LEVEL_PCG_ATTRIBUTE_TYPE_INT)
	pcg_attr_test_set_value(&conflict, c_second, "a", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	testing.expect(t, pcg_pipeline_test_wire(&conflict, c_grid, "Points", c_first, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&conflict, c_first, "Points", c_second, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&conflict, c_second, "Points", c_output, "Points"))
	conflict_result := pcg_attr_test_eval(&conflict)
	defer level_pcg_eval_result_free(&conflict_result, context.allocator)
	testing.expect(t, !conflict_result.ok)
	testing.expect(t, pcg_attr_test_has_diag(&conflict_result, "already has type"))

	missing := pcg_test_model()
	defer NG.Graph_Free_Storage(&missing)
	m_grid := NG.Graph_Add_Typed_Node(&missing, "Terrain Grid", {-200, 0})
	m_set := NG.Graph_Add_Typed_Node(&missing, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 0})
	m_filter := NG.Graph_Add_Typed_Node(&missing, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {200, 0})
	m_output := NG.Graph_Add_Typed_Node(&missing, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	pcg_attr_test_set_value(&missing, m_set, "a", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	pcg_attr_test_set_value(&missing, m_filter, "missing", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	testing.expect(t, pcg_pipeline_test_wire(&missing, m_grid, "Points", m_set, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&missing, m_set, "Points", m_filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&missing, m_filter, "Points", m_output, "Points"))
	missing_result := pcg_attr_test_eval(&missing)
	defer level_pcg_eval_result_free(&missing_result, context.allocator)
	testing.expect(t, !missing_result.ok)
	testing.expect(t, pcg_attr_test_has_diag(&missing_result, "needs attribute"))

	mismatch := pcg_test_model()
	defer NG.Graph_Free_Storage(&mismatch)
	x_grid := NG.Graph_Add_Typed_Node(&mismatch, "Terrain Grid", {-200, 0})
	x_set := NG.Graph_Add_Typed_Node(&mismatch, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 0})
	x_filter := NG.Graph_Add_Typed_Node(&mismatch, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {200, 0})
	x_output := NG.Graph_Add_Typed_Node(&mismatch, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	pcg_attr_test_set_value(&mismatch, x_set, "a", LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT)
	pcg_attr_test_set_value(&mismatch, x_filter, "a", LEVEL_PCG_ATTRIBUTE_TYPE_INT)
	testing.expect(t, pcg_pipeline_test_wire(&mismatch, x_grid, "Points", x_set, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&mismatch, x_set, "Points", x_filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&mismatch, x_filter, "Points", x_output, "Points"))
	mismatch_result := pcg_attr_test_eval(&mismatch)
	defer level_pcg_eval_result_free(&mismatch_result, context.allocator)
	testing.expect(t, !mismatch_result.ok)
	testing.expect(t, pcg_attr_test_has_diag(&mismatch_result, "expected Int"))
}

@(test)
test_pcg_attribute_validation_reports_bad_config :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-200, 0})
	set := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, set, "Name", NG.Graph_Value(""))
	NG.Graph_Set_Config_Value(&graph, set, "Type", NG.Graph_Value("Bogus"))
	NG.Graph_Set_Config_Value(&graph, filter, "Name", NG.Graph_Value("a"))
	NG.Graph_Set_Config_Value(&graph, filter, "Comparison", NG.Graph_Value("Sideways"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", set, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, set, "Points", filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, filter, "Points", output, "Points"))
	report := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "needs an attribute Name", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "unknown attribute type", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "unknown comparison", .Error))
}
