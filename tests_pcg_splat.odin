// PCG splat routing tests: multi-layer masks, base wildcard, exclude mode,
// unknown layers, route fan-out pipeline tags, missing splat diagnostics and
// revision invalidation on paint/layer rename.
package BF_Editor_Level

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_splat_test_set_name :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	layer: u32,
	name: string,
) {
	if layer >= LEVEL_SPLAT_MAX_LAYERS do return
	entry := &snapshot.splat_names[layer]
	n := min(len(name), LEVEL_SPLAT_NAME_CAP)
	for i in 0 ..< n do entry.buf[i] = name[i]
	entry.len = u8(n)
}

@(private)
pcg_splat_test_snapshot :: proc() -> LEVEL_PCG_TERRAIN_SNAPSHOT {
	snapshot := LEVEL_PCG_TERRAIN_SNAPSHOT {
		valid             = true,
		cells             = 4,
		cell_size         = 1,
		origin            = {0, 0, 0},
		splat_width       = 4,
		splat_height      = 4,
		splat_layer_count = 3,
	}
	snapshot.splat_texels = make([]u8, 16, context.allocator)
	for z in 0 ..< 4 {
		for x in 0 ..< 4 {
			layer: u8
			switch {
			case x < 2: layer = 1
			case x == 2: layer = 2
			}
			snapshot.splat_texels[z * 4 + x] = layer
		}
	}
	pcg_splat_test_set_name(&snapshot, 0, "Base")
	pcg_splat_test_set_name(&snapshot, 1, "Grass")
	pcg_splat_test_set_name(&snapshot, 2, "Rock")
	return snapshot
}

@(private)
pcg_splat_test_wire :: proc(
	graph: ^NG.Node_Graph,
	from: NG.Graph_Node_ID,
	from_name: string,
	to: NG.Graph_Node_ID,
	to_name: string,
) -> bool {
	from_port := level_graph_port_id(graph, from, from_name, .Output)
	to_port := level_graph_port_id(graph, to, to_name, .Input)
	if from_port.index == 0 || to_port.index == 0 do return false
	return NG.Graph_Connect(graph, from, from_port, to, to_port, {}).index != 0
}

@(private)
pcg_splat_test_eval_filter :: proc(
	mode, layers: string,
	bounds: mth.AABB,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
) -> (points: int, diagnostics: int) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_FILTER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(mode))
	NG.Graph_Set_Config_Value(&graph, filter, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value(layers))
	_ = pcg_splat_test_wire(&graph, grid, "Points", filter, "Points")
	_ = pcg_splat_test_wire(&graph, filter, "Points", output, "Points")
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 11,
		bounds       = bounds,
		have_bounds  = true,
		terrain      = terrain,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	return len(result.points), len(result.diagnostics)
}

@(private)
pcg_splat_test_route_result :: proc(
	output_name: string,
	bounds: mth.AABB,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
) -> LEVEL_PCG_EVAL_RESULT {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	route := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_ROUTE_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	descs := []NG.Graph_Port_Desc {
		level_pcg_splat_input_desc("Points"),
		level_pcg_splat_port_desc("Base"),
		level_pcg_splat_port_desc("Grass"),
		level_pcg_splat_port_desc("Rock"),
	}
	NG.Graph_Set_Ports(&graph, route, descs)
	_ = pcg_splat_test_wire(&graph, grid, "Points", route, "Points")
	_ = pcg_splat_test_wire(&graph, route, output_name, output, "Points")
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 17,
		bounds       = bounds,
		have_bounds  = true,
		terrain      = terrain,
	}
	return level_pcg_evaluate_graph(&graph, input, context.allocator)
}

@(private)
pcg_splat_test_write_graph :: proc(path: string, with_splat_filter: bool) -> bool {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	if with_splat_filter {
		filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_FILTER_TYPE, {200, 0})
		NG.Graph_Set_Config_Value(
			&graph, filter, LEVEL_PCG_SPLAT_MODE_KEY,
			NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
		)
		NG.Graph_Set_Config_Value(
			&graph, filter, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value("Grass"),
		)
		from_port := level_graph_port_id(&graph, grid, "Points", .Output)
		to_port := level_graph_port_id(&graph, filter, "Points", .Input)
		if NG.Graph_Connect(&graph, grid, from_port, filter, to_port, {}).index == 0 {
			return false
		}
		from_port = level_graph_port_id(&graph, filter, "Points", .Output)
		to_port = level_graph_port_id(&graph, output, "Points", .Input)
		if NG.Graph_Connect(&graph, filter, from_port, output, to_port, {}).index == 0 {
			return false
		}
	} else {
		from_port := level_graph_port_id(&graph, grid, "Points", .Output)
		to_port := level_graph_port_id(&graph, output, "Points", .Input)
		if NG.Graph_Connect(&graph, grid, from_port, output, to_port, {}).index == 0 {
			return false
		}
	}
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	return os.write_entire_file(path, transmute([]byte)text) == nil
}

@(test)
test_pcg_splat_mask_base_multiple_layers_and_exclude :: proc(t: ^testing.T) {
	snapshot := pcg_splat_test_snapshot()
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	bounds := mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}}

	points, diagnostics := pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_ANY, "", bounds, &snapshot,
	)
	testing.expect_value(t, points, 16)
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_SELECTED, "Grass", bounds, &snapshot,
	)
	testing.expect_value(t, points, 8)
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_SELECTED, "Grass, Rock", bounds, &snapshot,
	)
	testing.expect_value(t, points, 12)
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_EXCLUDE, "Rock", bounds, &snapshot,
	)
	testing.expect_value(t, points, 12)
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_SELECTED, "Sand", bounds, &snapshot,
	)
	testing.expect_value(t, points, 0)
	testing.expect(t, diagnostics > 0, "unknown layer reports a diagnostic")
}

@(test)
test_pcg_splat_mask_non_terrain_and_missing_splat :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {5, 0, 0}, max = {7, 0, 2}}
	snapshot := LEVEL_PCG_TERRAIN_SNAPSHOT {
		valid             = true,
		cells             = 4,
		cell_size         = 1,
		origin            = {0, 0, 0},
		splat_width       = 4,
		splat_height      = 4,
		splat_layer_count = 2,
	}
	snapshot.splat_texels = make([]u8, 16, context.allocator)
	pcg_splat_test_set_name(&snapshot, 1, "Grass")
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	points, diagnostics := pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_ANY, "", bounds, &snapshot,
	)
	testing.expect(t, points > 0, "base/any mask keeps non-terrain samples")
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_SELECTED, "Grass", bounds, &snapshot,
	)
	testing.expect_value(t, points, 0)
	testing.expect_value(t, diagnostics, 0)

	points, diagnostics = pcg_splat_test_eval_filter(
		LEVEL_PCG_SPLAT_MODE_SELECTED, "Grass", bounds, nil,
	)
	testing.expect_value(t, points, 0)
	testing.expect(t, diagnostics > 0, "missing splat data reports a diagnostic")
}

@(test)
test_pcg_splat_route_fans_out_by_layer_with_pipeline_tags :: proc(t: ^testing.T) {
	snapshot := pcg_splat_test_snapshot()
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	bounds := mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}}

	base := pcg_splat_test_route_result("Base", bounds, &snapshot)
	defer level_pcg_eval_result_free(&base, context.allocator)
	grass := pcg_splat_test_route_result("Grass", bounds, &snapshot)
	defer level_pcg_eval_result_free(&grass, context.allocator)
	rock := pcg_splat_test_route_result("Rock", bounds, &snapshot)
	defer level_pcg_eval_result_free(&rock, context.allocator)

	testing.expect(t, base.ok && grass.ok && rock.ok, "route graph evaluates")
	testing.expect_value(t, len(base.points), 4)
	testing.expect_value(t, len(grass.points), 8)
	testing.expect_value(t, len(rock.points), 4)
	for point in base.points {
		testing.expect_value(t, point.pipeline, u16(1))
		testing.expect_value(t, point.layer, u8(0))
	}
	for point in grass.points {
		testing.expect_value(t, point.pipeline, u16(2))
		testing.expect_value(t, point.layer, u8(1))
	}
	for point in rock.points {
		testing.expect_value(t, point.pipeline, u16(3))
		testing.expect_value(t, point.layer, u8(2))
	}

	stats: LEVEL_PCG_GHOST_STATS
	defer if stats.counts != nil do delete(stats.counts)
	level_pcg_ghost_stats_count(&stats, 2, 1)
	level_pcg_ghost_stats_count(&stats, 3, 2)
	text := level_pcg_ghost_stats_text(&stats)
	testing.expect(t, strings.contains(text, "p2/l1:1"), "pipeline/layer counts are visible")
	testing.expect(t, strings.contains(text, "p3/l2:1"), "pipeline/layer counts are visible")
}

@(test)
test_pcg_splat_route_unknown_output_diagnostic :: proc(t: ^testing.T) {
	snapshot := pcg_splat_test_snapshot()
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	route := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_ROUTE_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Ports(&graph, route, []NG.Graph_Port_Desc{
		level_pcg_splat_input_desc("Points"),
		level_pcg_splat_port_desc("Sand"),
	})
	_ = pcg_splat_test_wire(&graph, grid, "Points", route, "Points")
	_ = pcg_splat_test_wire(&graph, route, "Sand", output, "Points")
	result := level_pcg_evaluate_graph(&graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = 19,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}},
		have_bounds  = true,
		terrain      = &snapshot,
	}, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect_value(t, len(result.points), 0)
	testing.expect(t, len(result.diagnostics) > 0, "unknown route output is reported")
}

@(test)
test_pcg_splat_revision_invalidation_reevaluates_routing_bounds :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	terrain := &LEVEL_DOC_VALUE.terrain
	terrain.cells = 4
	terrain.cell_size = 1
	terrain.origin = {0, 0, 0}
	testing.expect(t, level_splat_reserve(&terrain.splat, 4, 4, context.allocator))
	testing.expect(t, level_splat_fill(&terrain.splat, 2))
	testing.expect(t, level_splat_fill(&terrain.splat, 1))
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 1, "Grass"))
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 2, "Rock"))

	splat_graph := pcg_bounds_test_temp_path(t, "splat_route.bgraph")
	plain_graph := pcg_bounds_test_temp_path(t, "plain.bgraph")
	defer {
		delete(splat_graph, context.allocator)
		delete(plain_graph, context.allocator)
		_ = os.remove(splat_graph)
		_ = os.remove(plain_graph)
	}
	testing.expect(t, pcg_splat_test_write_graph(splat_graph, true), "write splat graph")
	testing.expect(t, pcg_splat_test_write_graph(plain_graph, false), "write plain graph")

	add_record :: proc(path: string) -> (id: CoreEditor.Level_Object_ID, slot: int) {
		slot = level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
		record := &LEVEL_DOC_VALUE.generators[slot]
		record.bounds = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
		record.have_bounds = true
		level_pcg_generator_set_graph_source(record, path, context.allocator)
		return record.id, slot
	}
	splat_id, splat_index := add_record(splat_graph)
	plain_id, plain_index := add_record(plain_graph)
	testing.expect(t, splat_index >= 0 && plain_index >= 0)
	testing.expect(t, level_pcg_evaluate_generator(splat_id, false), "evaluate splat bounds")
	testing.expect(t, level_pcg_evaluate_generator(plain_id, false), "evaluate plain bounds")
	testing.expect(t, LEVEL_DOC_VALUE.generators[splat_index].uses_splat_routing)
	testing.expect(t, !LEVEL_DOC_VALUE.generators[plain_index].uses_splat_routing)

	splat_preview := level_pcg_preview_find(splat_id)
	if !testing.expect(t, splat_preview >= 0, "splat preview exists") do return
	testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.previews[splat_preview].points), 9)
	plain_hash := LEVEL_DOC_VALUE.generators[plain_index].last_source_hash

	testing.expect_value(t, level_pcg_refresh_splat_changes(false), 0)
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 1, "Meadow"))
	testing.expect_value(t, level_pcg_refresh_splat_changes(false), 1)
	splat_preview = level_pcg_preview_find(splat_id)
	testing.expect(t, splat_preview >= 0)
	if splat_preview >= 0 {
		testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.previews[splat_preview].points), 0)
	}
	testing.expect_value(t, LEVEL_DOC_VALUE.generators[plain_index].last_source_hash, plain_hash)
}
