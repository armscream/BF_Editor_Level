// PCG asset pipeline tests: Asset Type inputs, placement/variation rules,
// deterministic variant picks, socket anchoring, cooked model metadata and
// variant override persistence.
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
import cook "../../Tools/asset_cook"
import NG "../../Modules/BF_UI/facade"

@(private)
pcg_pipeline_test_wire :: proc(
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
pcg_pipeline_test_assets :: proc() -> []LEVEL_PCG_ASSET {
	assets := make([]LEVEL_PCG_ASSET, 2, context.allocator)
	assets[0] = LEVEL_PCG_ASSET {
		asset_id = Core.Asset_ID(1),
		source   = strings.clone("models/pine.bmodel", context.allocator),
		weight   = 1,
	}
	assets[1] = LEVEL_PCG_ASSET {
		asset_id = Core.Asset_ID(2),
		source   = strings.clone("models/oak.bmodel", context.allocator),
		weight   = 1,
	}
	return assets
}

@(private)
pcg_pipeline_test_assets_free :: proc(assets: []LEVEL_PCG_ASSET) {
	for &asset in assets {
		if len(asset.source) > 0 do delete(asset.source, context.allocator)
	}
	delete(assets, context.allocator)
}

@(private)
pcg_pipeline_test_flat_terrain :: proc() -> LEVEL_PCG_TERRAIN_SNAPSHOT {
	snapshot := LEVEL_PCG_TERRAIN_SNAPSHOT {
		valid             = true,
		has_heights       = true,
		cells             = 4,
		cell_size         = 1,
		origin            = {0, 0, 0},
		splat_width       = 4,
		splat_height      = 4,
		splat_layer_count = 3,
	}
	snapshot.heights = make([]f32, 25, context.allocator)
	for i in 0 ..< len(snapshot.heights) do snapshot.heights[i] = 0
	snapshot.splat_texels = make([]u8, 16, context.allocator)
	for z in 0 ..< 4 {
		for x in 0 ..< 4 {
			snapshot.splat_texels[z * 4 + x] = x < 2 ? u8(1) : u8(2)
		}
	}
	pcg_splat_test_set_name(&snapshot, 0, "Base")
	pcg_splat_test_set_name(&snapshot, 1, "Grass")
	pcg_splat_test_set_name(&snapshot, 2, "Rock")
	return snapshot
}

@(private)
pcg_pipeline_test_graph :: proc(
	method := LEVEL_PCG_PLACE_METHOD_SCATTER,
	pick_mode := LEVEL_PCG_VARIANT_PICK_WEIGHTED,
	with_points_input := false,
	with_splat_filter := false,
	with_transform := false,
	anchor_socket := "",
	target_socket := "",
) -> NG.Node_Graph {
	graph := pcg_test_model()
	asset_type := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ASSET_TYPE_NODE, {0, 0})
	place := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PLACE_NODE, {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {700, 0})
	NG.Graph_Set_Config_Value(&graph, asset_type, "Pick Mode", NG.Graph_Value(pick_mode))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Seed Stream", NG.Graph_Value(i32(7)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale X Min", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale X Max", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale Y Min", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale Y Max", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale Z Min", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, asset_type, "Scale Z Max", NG.Graph_Value(f32(2)))
	if len(anchor_socket) > 0 {
		NG.Graph_Set_Config_Value(&graph, asset_type, "Anchor Socket", NG.Graph_Value(anchor_socket))
	}
	NG.Graph_Set_Config_Value(&graph, place, "Method", NG.Graph_Value(method))
	NG.Graph_Set_Config_Value(&graph, place, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, place, "Min Spacing", NG.Graph_Value(f32(0)))
	if len(target_socket) > 0 {
		NG.Graph_Set_Config_Value(&graph, place, "Target Socket", NG.Graph_Value(target_socket))
	}
	_ = pcg_pipeline_test_wire(&graph, asset_type, "Asset Type", place, "Asset Type")
	head := place
	if with_points_input {
		grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-220, 0})
		NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
		_ = pcg_pipeline_test_wire(&graph, grid, "Points", place, "Points")
	}
	if with_splat_filter {
		filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_FILTER_TYPE, {380, 0})
		NG.Graph_Set_Config_Value(
			&graph, filter, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
		)
		NG.Graph_Set_Config_Value(&graph, filter, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value("Grass"))
		_ = pcg_pipeline_test_wire(&graph, head, "Placements", filter, "Points")
		head = filter
	}
	if with_transform {
		transform := NG.Graph_Add_Typed_Node(&graph, "Random Transform", {540, 0})
		NG.Graph_Set_Config_Value(&graph, transform, "Yaw Range", NG.Graph_Value(f32(90)))
		_ = pcg_pipeline_test_wire(&graph, head, "Points", transform, "Points")
		head = transform
	}
	final_port := head == place ? "Placements" : "Points"
	_ = pcg_pipeline_test_wire(&graph, head, final_port, output, "Points")
	return graph
}

@(test)
test_pcg_asset_pipeline_catalog_and_types :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	testing.expect(t, NG.Graph_Find_Type(&graph, LEVEL_PCG_ASSET_TYPE_NODE) >= 0)
	testing.expect(t, NG.Graph_Find_Type(&graph, LEVEL_PCG_PLACE_NODE) >= 0)
	testing.expect(t, level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_ASSET_TYPE, LEVEL_PCG_TYPE_ASSET_TYPE))
	testing.expect(t, !level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_POINTS, LEVEL_PCG_TYPE_ASSET_TYPE))
	testing.expect(t, !level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_ASSET_TYPE, LEVEL_PCG_TYPE_OBJECT_PIPELINE))
	testing.expect(t, level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_OBJECT_PIPELINE, LEVEL_PCG_TYPE_POINTS))
}

@(test)
test_pcg_asset_type_placement_variation_and_routing :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_GRID,
		with_splat_filter = true,
		with_transform = true,
	)
	defer NG.Graph_Free_Storage(&graph)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 101,
		seed         = 77,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok && second.ok, "asset pipeline evaluates")
	testing.expect_value(t, len(first.points), 8)
	testing.expect_value(t, len(second.points), len(first.points))
	testing.expect_value(t, len(first.diagnostics), 0)
	for point, i in first.points {
		other := second.points[i]
		testing.expect_value(t, point.id, other.id)
		testing.expect_value(t, point.position, other.position)
		testing.expect_value(t, point.rotation, other.rotation)
		testing.expect_value(t, point.seed, other.seed)
		testing.expect_value(t, point.asset_slot, other.asset_slot)
		testing.expect(t, point.asset_slot < 2)
		testing.expect(t, point.pipeline != 0, "asset type branch tags pipeline")
		testing.expect(t, abs(point.scale.x - 2) < 1e-3, "variation scale applies")
		testing.expect_value(t, point.layer, u8(1))
	}
}

@(test)
test_pcg_asset_type_round_robin_and_foliage_seed_semantics :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	round_robin := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_GRID,
		pick_mode = LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN,
	)
	defer NG.Graph_Free_Storage(&round_robin)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 102,
		seed         = 11,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
	}
	result := level_pcg_evaluate_graph(&round_robin, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect_value(t, len(result.points), 9)
	for point, i in result.points {
		testing.expect_value(t, point.asset_slot, u32(i % 2))
	}

	stable_a := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_SCATTER,
		pick_mode = LEVEL_PCG_VARIANT_PICK_STABLE_CELL,
	)
	defer NG.Graph_Free_Storage(&stable_a)
	NG.Graph_Set_Config_Value(
		&stable_a, level_pcg_test_find_type_node(&stable_a, LEVEL_PCG_ASSET_TYPE_NODE),
		"Yaw Range", NG.Graph_Value(f32(360)),
	)
	first := level_pcg_evaluate_graph(&stable_a, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&stable_a, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect_value(t, len(first.points), len(second.points))
	expect_difference := false
	for point, i in first.points {
		other := second.points[i]
		testing.expect_value(t, point.position, other.position)
		testing.expect_value(t, point.asset_slot, other.asset_slot)
		testing.expect_value(t, point.rotation, other.rotation)
		if point.rotation != quaternion(w = 1, x = 0, y = 0, z = 0) do expect_difference = true
	}
	_ = expect_difference

	// Foliage seed semantics change the variation stream deterministically.
	foliage_a := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_SCATTER)
	defer NG.Graph_Free_Storage(&foliage_a)
	asset_node := level_pcg_test_find_type_node(&foliage_a, LEVEL_PCG_ASSET_TYPE_NODE)
	NG.Graph_Set_Config_Value(&foliage_a, asset_node, "Yaw Range", NG.Graph_Value(f32(360)))
	plain := level_pcg_evaluate_graph(&foliage_a, input, context.allocator)
	defer level_pcg_eval_result_free(&plain, context.allocator)
	NG.Graph_Set_Config_Value(&foliage_a, asset_node, "Use Foliage Seed Semantics", NG.Graph_Value(true))
	foliage := level_pcg_evaluate_graph(&foliage_a, input, context.allocator)
	defer level_pcg_eval_result_free(&foliage, context.allocator)
	foliage_again := level_pcg_evaluate_graph(&foliage_a, input, context.allocator)
	defer level_pcg_eval_result_free(&foliage_again, context.allocator)
	testing.expect_value(t, len(plain.points), len(foliage.points))
	differed := false
	for point, i in plain.points {
		other := foliage.points[i]
		testing.expect_value(t, other.rotation, foliage_again.points[i].rotation)
		testing.expect_value(t, other.asset_slot, foliage_again.points[i].asset_slot)
		if point.rotation != other.rotation || point.asset_slot != other.asset_slot do differed = true
	}
	testing.expect(t, differed, "foliage seed semantics drive a distinct deterministic stream")
}

@(private)
level_pcg_test_find_type_node :: proc(graph: ^NG.Node_Graph, type_name: string) -> NG.Graph_Node_ID {
	for &node in graph.nodes {
		if node.alive && node.type_name == type_name do return node.id
	}
	return NG.INVALID_GRAPH_NODE_ID
}

@(private)
pcg_builtin_eval :: proc(
	t: ^testing.T,
	graph: ^NG.Node_Graph,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	assets: []LEVEL_PCG_ASSET,
	parameters: []LEVEL_PCG_PARAMETER_VALUE,
) -> LEVEL_PCG_EVAL_RESULT {
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 150,
		seed         = 23,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = terrain,
		assets       = assets,
		parameters   = parameters,
	}
	result := level_pcg_evaluate_graph(graph, input, context.allocator)
	testing.expect(t, result.ok && len(result.points) > 0, "builtin parameter evaluation")
	return result
}

@(test)
test_pcg_builtin_scale_and_variation_parameters :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	graph := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_GRID)
	defer NG.Graph_Free_Storage(&graph)
	asset_node := level_pcg_test_find_type_node(&graph, LEVEL_PCG_ASSET_TYPE_NODE)
	for key in ([6]string{"Scale X Min", "Scale X Max", "Scale Y Min", "Scale Y Max", "Scale Z Min", "Scale Z Max"}) {
		value := f32(1)
		if key == "Scale X Max" || key == "Scale Y Max" || key == "Scale Z Max" do value = 3
		NG.Graph_Set_Config_Value(&graph, asset_node, key, NG.Graph_Value(value))
	}

	uniform := pcg_builtin_eval(t, &graph, &terrain, assets, []LEVEL_PCG_PARAMETER_VALUE{
		{name = "Scale", value = 0.5},
		{name = "Variation", value = 0},
	})
	defer level_pcg_eval_result_free(&uniform, context.allocator)
	for point in uniform.points {
		testing.expect(t, abs(point.scale.x - 1) < 1e-3 && abs(point.scale.y - 1) < 1e-3 &&
			abs(point.scale.z - 1) < 1e-3, "Scale and Variation=0 give deterministic midpoint scale")
		testing.expect_value(t, point.asset_slot, u32(0))
	}

	exaggerated := pcg_builtin_eval(t, &graph, &terrain, assets, []LEVEL_PCG_PARAMETER_VALUE{
		{name = "Scale", value = 1},
		{name = "Variation", value = 2},
	})
	defer level_pcg_eval_result_free(&exaggerated, context.allocator)
	lo := f32(1e30)
	hi := f32(-1e30)
	for point in exaggerated.points {
		lo = min(lo, point.scale.x)
		hi = max(hi, point.scale.x)
	}
	testing.expectf(t, hi - lo > 1.5, "Variation above 1 expands the scale range (%.2f..%.2f)", lo, hi)

	defaults := pcg_builtin_eval(t, &graph, &terrain, assets, nil)
	defer level_pcg_eval_result_free(&defaults, context.allocator)
	for point in defaults.points {
		testing.expect(
			t, point.scale.x >= 1 - 1e-3 && point.scale.x <= 3 + 1e-3,
			"default variation keeps authored scale range",
		)
	}
}

@(test)
test_pcg_asset_type_named_socket_anchoring :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	socket_snapshot := []LEVEL_PCG_SOCKET_SNAPSHOT {
		{
			id       = CoreEditor.Level_Object_ID(501),
			name     = "branch_anchor",
			position = {4, 1, -2},
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {1, 1, 1},
		},
		{
			id       = CoreEditor.Level_Object_ID(502),
			name     = "other_anchor",
			position = {9, 9, 9},
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {1, 1, 1},
		},
	}
	graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_SOCKETS,
		target_socket = "branch_anchor",
	)
	defer NG.Graph_Free_Storage(&graph)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 103,
		seed         = 4,
		bounds       = mth.AABB{min = {-10, 0, -10}, max = {10, 10, 10}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
		sockets      = socket_snapshot,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok)
	testing.expect_value(t, len(result.points), 1)
	if len(result.points) == 1 {
		point := result.points[0]
		testing.expect(t, abs(point.position.x - 4) < 1e-3 && abs(point.position.y - 1) < 1e-3 &&
			abs(point.position.z + 2) < 1e-3, "placement anchored at the named level socket")
		testing.expect_value(t, point.source, CoreEditor.Level_Object_ID(501))
	}

	// An asset-side cooked socket anchors the model socket to the placement frame.
	anchor_position := [3]f32{0, 2, 0}
	meta := LEVEL_PCG_ASSET_META {
		loaded          = true,
		has_provenance  = true,
		provenance_part = strings.clone("combined", context.allocator),
		provenance_tool = strings.clone("BF_Foliage", context.allocator),
		source_species_lo = 0xCAFE,
	}
	meta.sockets = make([dynamic]LEVEL_PCG_ASSET_SOCKET, 0, 1, context.allocator)
	append(&meta.sockets, LEVEL_PCG_ASSET_SOCKET {
		name     = strings.clone("attach", context.allocator),
		position = anchor_position,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	})
	metas := make([]LEVEL_PCG_ASSET_META, 2, context.allocator)
	metas[0] = meta
	defer level_pcg_asset_meta_free(&metas[0], context.allocator)
	defer delete(metas, context.allocator)

	anchor_graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_GRID, anchor_socket = "attach",
	)
	defer NG.Graph_Free_Storage(&anchor_graph)
	NG.Graph_Set_Config_Value(
		&anchor_graph, level_pcg_test_find_type_node(&anchor_graph, LEVEL_PCG_PLACE_NODE),
		"Spacing", NG.Graph_Value(f32(10)),
	)
	anchor_input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 104,
		seed         = 4,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {1, 0, 1}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
		asset_metas  = metas,
	}
	anchored := level_pcg_evaluate_graph(&anchor_graph, anchor_input, context.allocator)
	defer level_pcg_eval_result_free(&anchored, context.allocator)
	testing.expect_value(t, len(anchored.points), 1)
	if len(anchored.points) == 1 {
		point := anchored.points[0]
		// Variation scales by 2, so the 2m local socket offset becomes 4m.
		testing.expect(t, abs(point.position.y + 4) < 1e-3, "asset socket anchored to placement")
	}

	missing_graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_GRID, anchor_socket = "missing",
	)
	defer NG.Graph_Free_Storage(&missing_graph)
	NG.Graph_Set_Config_Value(
		&missing_graph, level_pcg_test_find_type_node(&missing_graph, LEVEL_PCG_PLACE_NODE),
		"Spacing", NG.Graph_Value(f32(10)),
	)
	missing := level_pcg_evaluate_graph(&missing_graph, anchor_input, context.allocator)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect_value(t, len(missing.points), 0)
	testing.expect(t, len(missing.diagnostics) > 0, "missing asset socket is diagnosed")
}

@(test)
test_pcg_cooked_model_metadata_probe :: proc(t: ^testing.T) {
	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(temp, context.allocator)
	path, join_err := filepath.join(
		{temp, fmt.tprintf("bf_pcg_pipeline_%v.bmodel", time.tick_now())}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build temp path")
	defer {
		_ = os.remove(path)
		delete(path, context.allocator)
	}
	nodes := [1]cook.Cook_Model_Node {{
		name     = "branch_tip_42",
		parent   = cook.COOK_NODE_ROOT,
		position = {1, 2, 3},
		rotation = {0, 0, 0, 1},
		scale    = {1, 1, 1},
	}}
	provenance := cook.Cook_Model_Provenance {
		tool        = "BF_Foliage",
		tool_version = "0.1.0",
		part        = "trunk",
		seed        = 99,
		source_id_lo = 1234,
		source_id_hi = 5678,
	}
	meshes := [1]cook.Cook_Model_Mesh {{
		bmesh_source   = "tree.bmesh",
		slot           = 0,
		lod_count      = 1,
		bounds_min     = {0, 0, 0},
		bounds_max     = {1, 1, 1},
		material_index = cook.MATERIAL_INDEX_INVALID,
	}}
	ok, message := cook.cook_write_bmodel(
		path, "Tree", {0, 0, 0}, {1, 1, 1}, meshes[:], "", "", nodes[:], &provenance,
	)
	testing.expectf(t, ok, "write socket model: %s", message)
	if !ok do return
	meta := level_pcg_asset_meta_probe(path, context.allocator)
	defer level_pcg_asset_meta_free(&meta, context.allocator)
	testing.expect(t, meta.loaded)
	testing.expect(t, meta.has_provenance)
	testing.expect_value(t, meta.provenance_tool, "BF_Foliage")
	testing.expect_value(t, meta.provenance_part, "trunk")
	testing.expect_value(t, meta.source_species_lo, u64(1234))
	testing.expect_value(t, meta.source_species_hi, u64(5678))
	testing.expect(t, level_pcg_asset_meta_has_socket({meta}, 0, "branch_tip_42"))
	socket, found := level_pcg_asset_socket_find({meta}, 0, "branch_tip_42")
	testing.expect(t, found)
	if found do testing.expect_value(t, socket.position, [3]f32{1, 2, 3})

	// PCG never reads species presets: a .bspecies source produces no metadata.
	species_meta := level_pcg_asset_meta_probe("foliage/species/tree.bspecies", context.allocator)
	testing.expect(t, !species_meta.loaded)
}

@(test)
test_pcg_override_variant_slot_persists :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_NEXT_OBJECT_ID = 0
		LEVEL_AUTHORING_REVISION = 0
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	point_id := CoreEditor.Level_Object_ID(0xFACE)
	_ = level_pcg_generator_set_override(
		generator, point_id, {1, 2, 3}, quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1},
		context.allocator,
	)
	_ = level_pcg_generator_set_override_asset_slot(generator, point_id, 1, context.allocator)

	points := []LEVEL_PCG_POINT {{id = point_id, asset_slot = 0}}
	matched, conflicts := level_pcg_apply_overrides(generator, points)
	testing.expect_value(t, matched, 1)
	testing.expect_value(t, conflicts, 0)
	testing.expect_value(t, points[0].asset_slot, u32(1))
	testing.expect(t, .Overridden in points[0].flags)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join(
		{dir, fmt.tprintf("bf_pcg_slots_%v.blevel", time.tick_now())}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, level_file_save(path), "save override slots")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load override slots")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		loaded := &LEVEL_DOC_VALUE.generators[0]
		testing.expect_value(t, len(loaded.overrides), 1)
		if len(loaded.overrides) == 1 {
			testing.expect(t, loaded.overrides[0].has_asset_slot)
			testing.expect_value(t, loaded.overrides[0].asset_slot, u32(1))
		}
	}
}

@(test)
test_pcg_generator_asset_pipeline_uses_level_sockets :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_SOCKETS, target_socket = "leaf_anchor",
	)
	defer NG.Graph_Free_Storage(&graph)
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	graph_path := pcg_bounds_test_temp_path(t, "pipeline_sockets.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, os.write_entire_file(graph_path, transmute([]byte)text) == nil)

	socket := level_socket_default(
		CoreEditor.Level_Object_ID(900), CoreEditor.LEVEL_OBJECT_ID_INVALID, "leaf_anchor",
		{5, 0, -3}, context.allocator,
	)
	append(&LEVEL_DOC_VALUE.sockets, socket)

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	_ = level_pcg_generator_add_asset(record, Core.ASSET_INVALID, "models/tree.bmodel", 1, context.allocator)
	level_pcg_bounds_apply_default_box(record, {5, 0, -3})
	testing.expectf(t, level_pcg_evaluate_generator(record.id, false), "evaluate asset pipeline: %s", record.status_message)
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	preview_index := level_pcg_preview_find(record.id)
	testing.expect(t, preview_index >= 0)
	if preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect_value(t, len(preview.points), 1)
		if len(preview.points) == 1 {
			point := preview.points[0]
			testing.expect(t, abs(point.position.x - 5) < 1e-3 &&
				abs(point.position.z + 3) < 1e-3, "placement uses the level socket snapshot")
		}
	}
	first_hash := record.last_source_hash
	LEVEL_DOC_VALUE.sockets[0].position.x += 2
	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "re-evaluate moved socket")
	testing.expect(t, record.last_source_hash != first_hash, "socket move changes source hash")
}
