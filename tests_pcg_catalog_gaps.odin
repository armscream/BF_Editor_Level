// PCG catalog gap tests: layer/texture masks, commit/bake output nodes,
// spline/cluster object-pipeline distribution variants and the richer
// attribute inspector text.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_gap_test_write_btex :: proc(t: ^testing.T, path: string) -> bool {
	pixels := []u8 {
		0, 0, 0, 255, 255, 255, 255, 255,
		0, 0, 0, 255, 255, 255, 255, 255,
	}
	payload := make([]u8, size_of(formats.BTEX_Header_Info) + size_of(formats.BTEX_Mip_Entry), context.allocator)
	defer delete(payload)
	(cast(^formats.BTEX_Header_Info)raw_data(payload))^ = formats.BTEX_Header_Info {
		width           = 2,
		height          = 2,
		mip_count       = 1,
		format          = formats.BTEX_FORMAT_RGBA8,
		bytes_per_block = 4,
	}
	(cast(^formats.BTEX_Mip_Entry)raw_data(payload[size_of(formats.BTEX_Header_Info):]))^ = formats.BTEX_Mip_Entry {
		width           = 2,
		height          = 2,
		offset          = 0,
		size            = u32(len(pixels)),
		block_row_pitch = 8,
	}
	sections := [?]formats.Container_Section_Data {
		{id = formats.BTEX_SECTION_HEADER, data = payload},
		{id = formats.BTEX_SECTION_MIP_CHAIN, data = pixels},
	}
	data, encoded := formats.container_encode(
		formats.BTEX_MAGIC, formats.BTEX_VERSION, formats.BTEX_FLAG_LITTLE_ENDIAN,
		sections[:], context.allocator,
	)
	if !encoded do return false
	defer delete(data, context.allocator)
	return os.write_entire_file(path, data) == nil
}

@(test)
test_pcg_catalog_gap_nodes_registered :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_LAYER_MASK_TYPE,
		LEVEL_PCG_TEXTURE_MASK_TYPE,
		LEVEL_PCG_COMMIT_OUTPUT_TYPE,
		LEVEL_PCG_BAKE_OUTPUT_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	place_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_PLACE_NODE)
	testing.expect(t, place_index >= 0)
	if place_index >= 0 {
		has_spline_option := false
		has_cluster_option := false
		for entry in graph.types[place_index].config {
			if entry.key != "Method" do continue
			for option in entry.options {
				if strings.equal_fold(option, LEVEL_PCG_PLACE_METHOD_SPLINE) do has_spline_option = true
				if strings.equal_fold(option, LEVEL_PCG_PLACE_METHOD_CLUSTERS) do has_cluster_option = true
			}
		}
		testing.expect(t, has_spline_option, "Place on Terrain exposes the Spline method")
		testing.expect(t, has_cluster_option, "Place on Terrain exposes the Clusters method")
	}
	testing.expect(t, level_pcg_texture_channel_valid(LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE))
	testing.expect(t, level_pcg_texture_channel_valid(LEVEL_PCG_TEXTURE_CHANNEL_ALPHA))
	testing.expect(t, !level_pcg_texture_channel_valid("Depth"))
	testing.expect(t, level_pcg_place_method_valid(LEVEL_PCG_PLACE_METHOD_SPLINE))
	testing.expect(t, level_pcg_place_method_valid(LEVEL_PCG_PLACE_METHOD_CLUSTERS))
	testing.expect(t, !level_pcg_place_method_valid("Orbit"))
}

@(test)
test_pcg_layer_mask_filters_and_scales_density :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	mask := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_LAYER_MASK_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, mask, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED))
	NG.Graph_Set_Config_Value(&graph, mask, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value("Grass"))
	NG.Graph_Set_Config_Value(&graph, mask, "Inside Density", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, mask, "Outside Density", NG.Graph_Value(f32(0.5)))
	_ = pcg_splat_test_wire(&graph, grid, "Points", mask, "Points")
	_ = pcg_splat_test_wire(&graph, mask, "Points", output, "Points")

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 211,
		seed         = 11,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}},
		have_bounds  = true,
		terrain      = &terrain,
	}
	scaled := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&scaled, context.allocator)
	testing.expect(t, scaled.ok, "layer mask evaluates")
	testing.expect_value(t, len(scaled.points), 16)
	testing.expect_value(t, len(scaled.rejected), 0)
	for point in scaled.points {
		expected := point.position.x < 2 ? f32(2) : f32(0.5)
		testing.expectf(t, abs(point.density - expected) < 1e-4, "layer mask density scaling")
	}

	NG.Graph_Set_Config_Value(&graph, mask, "Drop Outside", NG.Graph_Value(true))
	dropped := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&dropped, context.allocator)
	testing.expect(t, dropped.ok, "layer mask drop evaluates")
	testing.expect_value(t, len(dropped.points), 8)
	testing.expect_value(t, len(dropped.rejected), 8)
	for point in dropped.points {
		testing.expect(t, point.position.x < 2, "only Grass points pass")
		testing.expect(t, abs(point.density - 2) < 1e-4)
	}
	for rejected in dropped.rejected do testing.expect_value(t, rejected.reason, LEVEL_PCG_REJECT_KIND.Splat)

	NG.Graph_Set_Config_Value(&graph, mask, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_ANY))
	any_result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&any_result, context.allocator)
	testing.expect_value(t, len(any_result.points), 16)
}

@(test)
test_pcg_texture_mask_samples_cooked_texture :: proc(t: ^testing.T) {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	texture_path := pcg_bounds_test_temp_path(t, "pcg_mask.btex")
	defer {
		delete(texture_path, context.allocator)
		_ = os.remove(texture_path)
	}
	testing.expect(t, pcg_gap_test_write_btex(t, texture_path), "write test btex")

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	mask := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_TEXTURE_MASK_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, mask, "Texture", NG.Graph_Value(texture_path))
	NG.Graph_Set_Config_Value(&graph, mask, "Channel", NG.Graph_Value(LEVEL_PCG_TEXTURE_CHANNEL_RED))
	NG.Graph_Set_Config_Value(&graph, mask, "Threshold", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, mask, "Density Scale", NG.Graph_Value(f32(3)))
	NG.Graph_Set_Config_Value(&graph, mask, "Drop Below", NG.Graph_Value(true))
	_ = pcg_splat_test_wire(&graph, grid, "Points", mask, "Points")
	_ = pcg_splat_test_wire(&graph, mask, "Points", output, "Points")

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 219,
		seed         = 31,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	diag_text := len(result.diagnostics) > 0 ? result.diagnostics[0].message : ""
	testing.expectf(t, result.ok, "texture mask evaluates: %s", diag_text)
	testing.expect_value(t, len(result.points), 6)
	testing.expect_value(t, len(result.rejected), 3)
	testing.expect_value(t, len(result.diagnostics), 0)
	for point in result.points {
		testing.expect(t, point.position.x >= 1, "dark texture column is dropped")
		testing.expect(t, abs(point.density - 3) < 1e-4)
	}
	for rejected in result.rejected do testing.expect_value(t, rejected.reason, LEVEL_PCG_REJECT_KIND.Texture)

	NG.Graph_Set_Config_Value(&graph, mask, "Texture", NG.Graph_Value("missing.btex"))
	input.asset_root = dir
	missing := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok, "missing texture fails")
	testing.expect(t, pcg_lib_test_has_diag(&missing, "could not read texture"))

	NG.Graph_Set_Config_Value(&graph, mask, "Texture", NG.Graph_Value(texture_path))
	NG.Graph_Set_Config_Value(&graph, mask, "Channel", NG.Graph_Value("Depth"))
	bad_channel := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&bad_channel, context.allocator)
	testing.expect(t, !bad_channel.ok, "unknown channel fails")
	testing.expect(t, pcg_lib_test_has_diag(&bad_channel, "unknown channel"))
}

@(test)
test_pcg_commit_and_bake_output_nodes :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	commit := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_COMMIT_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, commit, "Name Prefix", NG.Graph_Value("Forest"))
	NG.Graph_Set_Config_Value(&graph, commit, "Max Entities", NG.Graph_Value(i32(4)))
	_ = pcg_splat_test_wire(&graph, grid, "Points", commit, "Points")

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 223,
		seed         = 5,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "commit output evaluates")
	testing.expect_value(t, len(result.points), 9)
	testing.expect_value(t, result.output_type, LEVEL_PCG_COMMIT_OUTPUT_TYPE)
	testing.expect_value(t, result.output_label, "Forest")
	testing.expect_value(t, result.output_cap, 4)

	// Deprecated/legacy graphs still expose a clear output request.
	bake := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BAKE_OUTPUT_TYPE, {220, 160})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, bake, "Model Name", NG.Graph_Value("Forest Baked"))
	NG.Graph_Set_Config_Value(&graph, bake, "Max Points", NG.Graph_Value(i32(8)))
	_ = pcg_splat_test_wire(&graph, grid, "Points", bake, "Points")
	// First output remains evaluated; a second output is a validation warning.
	baked := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&baked, context.allocator)
	testing.expect_value(t, baked.output_type, LEVEL_PCG_COMMIT_OUTPUT_TYPE)

	unconnected := pcg_test_model()
	defer NG.Graph_Free_Storage(&unconnected)
	_ = NG.Graph_Add_Typed_Node(&unconnected, LEVEL_PCG_COMMIT_OUTPUT_TYPE, {0, 0})
	report := level_pcg_graph_validate(&unconnected, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(
		&report, "Commit Output input 'Points' is not connected", .Error,
	))

	NG.Graph_Set_Config_Value(&graph, bake, "Max Points", NG.Graph_Value(i32(-1)))
	invalid := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&invalid, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(
		&invalid, "Bake Output Max Points must not be negative", .Error,
	))
}

@(test)
test_pcg_place_spline_and_cluster_distribution_variants :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	spline_graph := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_SPLINE)
	defer NG.Graph_Free_Storage(&spline_graph)
	place := level_pcg_test_find_type_node(&spline_graph, LEVEL_PCG_PLACE_NODE)
	NG.Graph_Set_Config_Value(&spline_graph, place, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&spline_graph, place, "Width", NG.Graph_Value(f32(0.5)))
	spline: LEVEL_SPLINE
	spline.id = CoreEditor.Level_Object_ID(55)
	append(&spline.points, level_spline_default_point({0, 0, 0}))
	append(&spline.points, level_spline_default_point({6, 0, 0}))
	defer delete(spline.points)
	spline_input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 227,
		seed         = 17,
		bounds       = mth.AABB{min = {0, 0, -2}, max = {6, 4, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
		spline       = &spline,
	}
	first := level_pcg_evaluate_graph(&spline_graph, spline_input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&spline_graph, spline_input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok && second.ok, "spline placement evaluates")
	testing.expect_value(t, len(first.points), 4)
	testing.expect_value(t, len(second.points), len(first.points))
	for point, i in first.points {
		other := second.points[i]
		testing.expect_value(t, point.position, other.position)
		testing.expect_value(t, point.rotation, other.rotation)
		testing.expect_value(t, point.asset_slot, other.asset_slot)
		testing.expect(t, point.position.y >= 0 && point.position.y <= 4)
	}

	cluster_graph := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_CLUSTERS)
	defer NG.Graph_Free_Storage(&cluster_graph)
	cluster_place := level_pcg_test_find_type_node(&cluster_graph, LEVEL_PCG_PLACE_NODE)
	NG.Graph_Set_Config_Value(&cluster_graph, cluster_place, "Clusters", NG.Graph_Value(i32(2)))
	NG.Graph_Set_Config_Value(&cluster_graph, cluster_place, "Points Per Cluster", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&cluster_graph, cluster_place, "Cluster Radius", NG.Graph_Value(f32(1)))
	cluster_input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 229,
		seed         = 19,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {4, 4, 4}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
	}
	cluster_first := level_pcg_evaluate_graph(&cluster_graph, cluster_input, context.allocator)
	defer level_pcg_eval_result_free(&cluster_first, context.allocator)
	cluster_second := level_pcg_evaluate_graph(&cluster_graph, cluster_input, context.allocator)
	defer level_pcg_eval_result_free(&cluster_second, context.allocator)
	testing.expect(t, cluster_first.ok && cluster_second.ok, "cluster placement evaluates")
	testing.expect_value(t, len(cluster_first.points), 6)
	for point, i in cluster_first.points {
		testing.expect_value(t, point.position, cluster_second.points[i].position)
		testing.expect(t, point.position.x >= 0 && point.position.x <= 4)
		testing.expect(t, point.position.z >= 0 && point.position.z <= 4)
		testing.expect_value(t, point.asset_slot, cluster_second.points[i].asset_slot)
	}
}

@(test)
test_pcg_attribute_inspector_text_and_preview_store :: proc(t: ^testing.T) {
	old_alloc := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_alloc

	store: LEVEL_PCG_ATTRIBUTE_STORE
	level_pcg_attribute_store_init(&store, context.allocator)
	defer level_pcg_attribute_store_free(&store, context.allocator)
	column, ok := level_pcg_attribute_store_ensure_column(&store, "Height", .Float, context.allocator)
	testing.expect(t, ok)
	label, label_ok := level_pcg_attribute_store_ensure_column(&store, "Biome", .Int, context.allocator)
	testing.expect(t, label_ok)
	points := [3]LEVEL_PCG_POINT{}
	for &point, i in points {
		row := level_pcg_attribute_store_row_new(&store, 0, context.allocator)
		points[i].attributes = row
		_ = level_pcg_attribute_store_set(&store, row, column, f32(1) + f32(i) * 2.5)
		_ = level_pcg_attribute_store_set(&store, row, label, i64(i + 1))
	}
	all_text := level_pcg_attribute_store_inspector_text(&store, points[:], -1, context.temp_allocator)
	testing.expect(t, strings.contains(all_text, "Attributes (2)"))
	testing.expect(t, strings.contains(all_text, "Height:Float n=3 min=1.000 avg=3.500 max=6.000"))
	testing.expect(t, strings.contains(all_text, "Biome:Int n=3 min=1"))
	selected := level_pcg_attribute_store_inspector_text(&store, points[:], 1, context.temp_allocator)
	testing.expect(t, strings.contains(selected, "Attribute Biome:Int n=3 min=1.000 avg=2.000 max=3.000"))
	testing.expect(t, strings.contains(selected, "sample=1"))

	clone := level_pcg_attribute_store_clone(&store, context.allocator)
	defer level_pcg_attribute_store_free(&clone, context.allocator)
	testing.expect_value(t, len(clone.defs), 2)
	testing.expect_value(t, clone.rows, store.rows)
	value, has := level_pcg_attribute_store_value(&clone, points[2].attributes, column)
	testing.expect(t, has)
	if has {
		parsed, parsed_ok := value.(f32)
		testing.expect(t, parsed_ok && abs(parsed - 6) < 1e-4)
	}

	level_pcg_state_ensure()
	defer level_pcg_state_free_all()
	preview_id := CoreEditor.Level_Object_ID(230)
	level_pcg_preview_set(
		preview_id, points[:], {}, false, .Ok, "ok", 99, nil, nil, nil, nil, "attrs",
		&store, LEVEL_PCG_COMMIT_OUTPUT_TYPE, "Forest", 4,
	)
	preview_index := level_pcg_preview_find(preview_id)
	testing.expect(t, preview_index >= 0)
	if preview_index < 0 do return
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	testing.expect_value(t, len(preview.attribute_store.defs), 2)
	testing.expect_value(t, preview.output_type, LEVEL_PCG_COMMIT_OUTPUT_TYPE)
	testing.expect_value(t, preview.output_label, "Forest")
	testing.expect_value(t, preview.output_cap, 4)
	text := level_pcg_attribute_store_inspector_text(&preview.attribute_store, preview.points, 0, context.temp_allocator)
	testing.expect(t, strings.contains(text, "Attribute Height:Float"))
}
