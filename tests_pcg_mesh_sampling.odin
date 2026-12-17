// PCG mesh sampling tests: cooked surface sampling, mesh-to-points conversion,
// validation rules, dependency hashing and job asset-root resolution.
package BF_Editor_Level

import "core:os"
import "core:sync"
import "core:testing"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import cook "../../Tools/asset_cook"

@(private)
pcg_mesh_test_eval :: proc(
	graph: ^NG.Node_Graph,
	asset_root: string,
) -> LEVEL_PCG_EVAL_RESULT {
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(606),
		seed         = 77,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 2, 2}},
		have_bounds  = true,
		asset_root   = asset_root,
	}
	return level_pcg_evaluate_graph(graph, input, context.allocator)
}

@(private)
pcg_mesh_test_write_duplicate_bmesh :: proc(t: ^testing.T, path: string) -> bool {
	records := make([]cook.Vertex_Record, 4, context.allocator)
	defer delete(records, context.allocator)
	normal := [3]f32{0, 0, 1}
	tangent := [4]f32{1, 0, 0, 1}
	records[0] = cook.Vertex_Record{position = {0, 0, 0}, normal = normal, tangent = tangent}
	records[1] = cook.Vertex_Record{position = {1, 0, 0}, normal = normal, uv = {1, 0}, tangent = tangent}
	records[2] = cook.Vertex_Record{position = {0, 1, 0}, normal = normal, uv = {0, 1}, tangent = tangent}
	records[3] = cook.Vertex_Record{position = {0, 0, 0}, normal = normal, tangent = tangent}
	indices := []u32{0, 1, 2, 3, 2, 1}
	lod_lists := [1][]u32{indices}
	lod_errors := [1]f32{0}
	bounds := cook.compute_mesh_bounds_records(records)
	submeshes := [1]cook.Cook_Submesh{{
		indices       = indices,
		records       = records,
		lod_indices   = lod_lists[:],
		lod_errors    = lod_errors[:],
		bounds        = bounds,
		material_name = "paint",
	}}
	settings := Core.DEFAULT_ASSET_PIPELINE_SETTINGS
	write := cook.cook_write_bmesh(path, submeshes[:], &settings, false)
	if !write.ok {
		testing.expectf(t, false, "duplicate bmesh write failed: %s", write.message)
		return false
	}
	return true
}

@(test)
test_pcg_mesh_sampling_catalog_and_validation :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_SURFACE_SAMPLER_TYPE,
		LEVEL_PCG_MESH_TO_POINTS_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	surface_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_SURFACE_SAMPLER_TYPE)
	if surface_index >= 0 {
		node_type := &graph.types[surface_index]
		testing.expect_value(t, node_type.category, "Sampling")
		testing.expect_value(t, len(node_type.outputs), 1)
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_TYPE_POINTS)
		found_mode := false
		for entry in node_type.config {
			if entry.key == "Mode" do found_mode = len(entry.options) == 2
		}
		testing.expect(t, found_mode, "Surface Sampler exposes a Mode option list")
	}

	surface := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SURFACE_SAMPLER_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, surface, "Asset", NG.Graph_Value(""))
	NG.Graph_Set_Config_Value(&graph, surface, "Mode", NG.Graph_Value("Bogus"))
	NG.Graph_Set_Config_Value(&graph, surface, "Count", NG.Graph_Value(i32(0)))
	NG.Graph_Set_Config_Value(&graph, surface, "Spacing", NG.Graph_Value(f32(0)))
	testing.expect(t, pcg_test_wire(t, &graph, surface, "Points", output, "Points").index != 0)
	mesh_points := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MESH_TO_POINTS_TYPE, {0, 160})
	NG.Graph_Set_Config_Value(&graph, mesh_points, "Asset", NG.Graph_Value(" "))
	report := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Surface Sampler needs an Asset source", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Surface Sampler has unknown mode", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Surface Sampler Count must be positive", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Surface Sampler Spacing must be positive", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "Mesh to Points needs an Asset source", .Error))

	NG.Graph_Set_Config_Value(&graph, surface, "Asset", NG.Graph_Value("model.bmodel"))
	NG.Graph_Set_Config_Value(&graph, surface, "Mode", NG.Graph_Value(LEVEL_PCG_SURFACE_MODE_SPACING))
	NG.Graph_Set_Config_Value(&graph, surface, "Count", NG.Graph_Value(i32(4)))
	NG.Graph_Set_Config_Value(&graph, surface, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, mesh_points, "Asset", NG.Graph_Value("model.bmodel"))
	level_pcg_graph_validation_free(&report, context.allocator)
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, !pcg_lib_test_report_has(&report, "Surface Sampler", .Error))
	testing.expect(t, pcg_lib_test_report_has(&report, "is not connected to the output", .Warning))
}

@(test)
test_pcg_surface_sampler_is_deterministic :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	sampler := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SURFACE_SAMPLER_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, sampler, "Asset", NG.Graph_Value("source.bmodel"))
	NG.Graph_Set_Config_Value(&graph, sampler, "Count", NG.Graph_Value(i32(32)))
	NG.Graph_Set_Config_Value(&graph, sampler, "Seed", NG.Graph_Value(i32(5)))
	testing.expect(t, pcg_test_wire(t, &graph, sampler, "Points", output, "Points").index != 0)

	report := level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	testing.expect_value(t, report.warning_count, 0)
	level_pcg_graph_validation_free(&report, context.allocator)

	first := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "surface sampler evaluates")
	testing.expect_value(t, len(first.points), 32)
	testing.expect_value(t, len(second.points), 32)
	discs := false
	for hint in first.samplers {
		if hint.kind == .Discs && hint.count == 32 do discs = true
	}
	testing.expect(t, discs, "surface sampler emits a spacing hint")
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.seed, second.points[i].seed)
		testing.expect(t, point.position.z >= -1e-4 && point.position.z <= 1e-4, "sample stays on the triangle plane")
		testing.expect(t, point.position.x >= -1e-4 && point.position.y >= -1e-4, "sample stays inside the triangle")
		testing.expect(t, point.position.x + point.position.y <= 1.001, "sample stays inside the triangle hypotenuse")
		testing.expect(t, point.normal.z > 0.99, "surface normal is interpolated from the mesh")
	}

	NG.Graph_Set_Config_Value(&graph, sampler, "Offset", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, sampler, "Align to Normal", NG.Graph_Value(true))
	offset := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&offset, context.allocator)
	testing.expect(t, offset.ok && len(offset.points) == 32)
	for point in offset.points {
		testing.expect(t, abs(point.position.z - 2) < 1e-3, "offset moves samples along the surface normal")
		up := brush_quat_rotate(point.rotation, {0, 1, 0})
		dot := up.x * point.normal.x + up.y * point.normal.y + up.z * point.normal.z
		testing.expect(t, dot > 0.98, "aligned rotation points up along the surface normal")
	}

	NG.Graph_Set_Config_Value(&graph, sampler, "Offset", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, sampler, "Align to Normal", NG.Graph_Value(false))
	NG.Graph_Set_Config_Value(&graph, sampler, "Mode", NG.Graph_Value(LEVEL_PCG_SURFACE_MODE_SPACING))
	NG.Graph_Set_Config_Value(&graph, sampler, "Spacing", NG.Graph_Value(f32(0.4)))
	spaced := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&spaced, context.allocator)
	testing.expect(t, spaced.ok && len(spaced.points) == 4, "spacing mode derives count from surface area")

	NG.Graph_Set_Config_Value(&graph, sampler, "Asset", NG.Graph_Value("missing.bmodel"))
	missing := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok, "missing mesh asset fails")
	testing.expect(t, pcg_lib_test_has_diag(&missing, "could not load"))
}

@(test)
test_pcg_mesh_to_points_is_deterministic :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	duplicate_path := pcg_bake_test_join_file(files.root, "duplicate.bmesh", t)
	defer {
		_ = os.remove(duplicate_path)
		delete(duplicate_path, context.allocator)
	}
	if !pcg_mesh_test_write_duplicate_bmesh(t, duplicate_path) do return

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	convert := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_MESH_TO_POINTS_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, convert, "Asset", NG.Graph_Value("source.bmodel"))
	testing.expect(t, pcg_test_wire(t, &graph, convert, "Points", output, "Points").index != 0)

	first := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "mesh to points evaluates")
	testing.expect_value(t, len(first.points), 3)
	testing.expect_value(t, len(second.points), 3)
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.seed, second.points[i].seed)
		testing.expect(t, point.normal.z > 0.99, "vertex normal is decoded from the mesh")
	}
	if len(first.points) == 3 {
		testing.expect_value(t, first.points[0].position, [3]f32{0, 0, 0})
		testing.expect_value(t, first.points[1].position, [3]f32{1, 0, 0})
		testing.expect_value(t, first.points[2].position, [3]f32{0, 1, 0})
	}

	NG.Graph_Set_Config_Value(&graph, convert, "Asset", NG.Graph_Value("duplicate.bmesh"))
	merged_input := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&merged_input, context.allocator)
	testing.expect(t, merged_input.ok && len(merged_input.points) == 4, "duplicate vertices are kept by default")
	NG.Graph_Set_Config_Value(&graph, convert, "Merge Vertices", NG.Graph_Value(true))
	merged := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&merged, context.allocator)
	testing.expect(t, merged.ok && len(merged.points) == 3, "Merge Vertices welds identical positions")
	NG.Graph_Set_Config_Value(&graph, convert, "Offset", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, convert, "Align to Normal", NG.Graph_Value(true))
	offset := pcg_mesh_test_eval(&graph, files.root)
	defer level_pcg_eval_result_free(&offset, context.allocator)
	testing.expect(t, offset.ok && len(offset.points) == 3)
	for point in offset.points {
		testing.expect(t, abs(point.position.z - 1) < 1e-3, "mesh points honour Offset along the normal")
		up := brush_quat_rotate(point.rotation, {0, 1, 0})
		dot := up.x * point.normal.x + up.y * point.normal.y + up.z * point.normal.z
		testing.expect(t, dot > 0.98, "mesh points honour Align to Normal")
	}
}

@(test)
test_pcg_graph_dependency_content_changes_hash :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	graph_path := pcg_bounds_test_temp_path(t, "dep_hash.bgraph")
	dep_path := pcg_bounds_test_temp_path(t, "dep_hash.bmodel")
	defer {
		delete(graph_path, context.allocator)
		delete(dep_path, context.allocator)
		_ = os.remove(graph_path)
		_ = os.remove(dep_path)
	}
	testing.expect(t, os.write_entire_file(dep_path, transmute([]byte)string("first")) == nil, "write dependency")
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 4, "", dep_path), "write graph")

	first := level_pcg_graph_asset_info_resolve(graph_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&first, context.allocator)
	testing.expect(t, first.ok, "graph resolves")
	testing.expect_value(t, len(first.dependencies), 1)
	first_hash := first.source_hash

	testing.expect(t, os.write_entire_file(dep_path, transmute([]byte)string("second")) == nil, "rewrite dependency")
	second := level_pcg_graph_asset_info_resolve(graph_path, context.allocator)
	defer level_pcg_graph_asset_info_free(&second, context.allocator)
	testing.expect(t, second.ok, "graph still resolves")
	testing.expect(t, second.source_hash != first_hash, "dependency content changes the graph hash")
}

@(test)
test_pcg_surface_sampler_generator_uses_asset_root :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	graph_path := pcg_bake_test_join_file(files.root, "surface.bgraph", t)
	defer {
		_ = os.remove(graph_path)
		delete(graph_path, context.allocator)
	}

	old_settings := EXT.settings
	defer EXT.settings = old_settings
	settings := Core.Project_Settings {
		asset_root          = "import",
		asset_root_absolute = files.root,
	}
	EXT.settings = &settings

	graph := pcg_test_model()
	sampler := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SURFACE_SAMPLER_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, sampler, "Asset", NG.Graph_Value("source.bmodel"))
	NG.Graph_Set_Config_Value(&graph, sampler, "Count", NG.Graph_Value(i32(12)))
	_ = pcg_test_wire(t, &graph, sampler, "Points", output, "Points")
	text := NG.Graph_Save(&graph, true)
	NG.Graph_Free_Storage(&graph)
	defer delete(text)
	testing.expect(t, os.write_entire_file(graph_path, transmute([]byte)text) == nil, "write graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	generator_id := generator.id
	level_string_own(&generator.graph_path, graph_path, context.allocator)
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {2, 2, 2}}
	generator.have_bounds = true

	testing.expect(t, level_pcg_evaluate_generator(generator_id, false), "evaluate generator")
	testing.expect_value(t, generator.last_status, LEVEL_PCG_STATUS.Ok)
	preview_index := level_pcg_preview_find(generator_id)
	testing.expect(t, preview_index >= 0, "preview state installed")
	if preview_index >= 0 {
		testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.previews[preview_index].points), 12)
	}
}
