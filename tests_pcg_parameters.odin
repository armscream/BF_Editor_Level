// PCG graph parameter tests: metadata definitions, override validation/clamping/
// reset, config binding during evaluation and evaluation diagnostics.
package BF_Editor_Level

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import CoreEditor "../../Core/Editor"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_param_test_find :: proc(
	defs: []formats.PCG_Graph_Parameter,
	name: string,
) -> ^formats.PCG_Graph_Parameter {
	for &def in defs {
		if strings.equal_fold(def.name, name) do return &def
	}
	return nil
}

@(private)
pcg_param_test_write_graph :: proc(path, spacing_value: string) -> bool {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(spacing_value))
	if !pcg_pipeline_test_wire(&graph, grid, "Points", output, "Points") do return false
	NG.Graph_Metadata_Set(&graph, "display_name", "Parameter Test")
	NG.Graph_Metadata_Set(&graph, "description", "Parameter binding test graph")
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing", "4")
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing.min", "1")
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing.max", "8")
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing.description", "Grid spacing in metres")
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	return os.write_entire_file(path, transmute([]byte)text) == nil
}

@(private)
pcg_param_test_point_count :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if index := level_pcg_preview_find(id); index >= 0 {
		return len(LEVEL_PCG_STATE_VALUE.previews[index].points)
	}
	return -1
}

@(test)
test_pcg_parameters_metadata_and_resolve :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	text := strings.concatenate([]string{
		"graph version=1 kind=\"PCG\"\n",
		"meta key=\"parameter:Spacing\" value=\"4\"\n",
		"meta key=\"parameter:Spacing.min\" value=\"1\"\n",
		"meta key=\"parameter:Spacing.max\" value=\"8\"\n",
		"meta key=\"parameter:Spacing.description\" value=\"Grid spacing in metres\"\n",
		"meta key=\"parameter:Keep Probability\" value=\"0.5\"\n",
	}, context.temp_allocator)
	meta := formats.pcg_graph_metadata_parse(text, context.allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.allocator)
	testing.expect_value(t, len(meta.parameters), 2)
	spacing := pcg_param_test_find(meta.parameters[:], "Spacing")
	testing.expect(t, spacing != nil, "Spacing parameter parsed")
	if spacing != nil {
		testing.expect(t, abs(spacing.default_value - 4) < 1e-5)
		testing.expect(t, spacing.have_min && abs(spacing.min_value - 1) < 1e-5)
		testing.expect(t, spacing.have_max && abs(spacing.max_value - 8) < 1e-5)
		testing.expect_value(t, spacing.description, "Grid spacing in metres")
	}
	chance := pcg_param_test_find(meta.parameters[:], "Keep Probability")
	testing.expect(t, chance != nil, "second parameter parsed")
	if chance != nil {
		testing.expect(t, abs(chance.default_value - 0.5) < 1e-5)
		testing.expect(t, !chance.have_min && !chance.have_max)
	}

	record := LEVEL_PCG_GENERATOR {
		graph_path = strings.clone("assets/graphs/pcg/test.bgraph", context.allocator),
	}
	defer level_pcg_generator_free(&record, context.allocator)
	testing.expect(t, level_pcg_bounds_parameter_set(&record, "Spacing", 0.25, context.allocator) >= 0)
	testing.expect(t, level_pcg_bounds_parameter_set(&record, "Ghost", 2, context.allocator) >= 0)

	resolved := level_pcg_parameters_resolve(meta.parameters[:], record.parameters[:], context.allocator)
	defer level_pcg_parameters_resolved_free(&resolved, context.allocator)
	testing.expect_value(t, len(resolved.entries), 2)
	if len(resolved.entries) == 2 {
		testing.expect_value(t, resolved.entries[0].name, "Spacing")
		testing.expect(t, abs(resolved.entries[0].value - 1) < 1e-5, "override clamped to minimum")
		testing.expect(t, resolved.entries[0].overridden)
		testing.expect(t, abs(resolved.entries[1].value - 0.5) < 1e-5, "default kept")
		testing.expect(t, !resolved.entries[1].overridden)
	}
	testing.expect_value(t, resolved.overridden_count, 1)
	testing.expect_value(t, resolved.clamped_count, 1)
	testing.expect_value(t, len(resolved.invalid), 1)
	if len(resolved.invalid) == 1 {
		testing.expect_value(t, resolved.invalid[0], "Ghost")
	}

	index, clamped, status := level_pcg_parameters_validate(meta.parameters[:], "Spacing", 12)
	testing.expect_value(t, index, 0)
	testing.expect(t, abs(clamped - 8) < 1e-5)
	testing.expect_value(t, status, LEVEL_PCG_PARAMETER_VALIDATION.Clamped)
	_, _, unknown := level_pcg_parameters_validate(meta.parameters[:], "Nope", 1)
	testing.expect_value(t, unknown, LEVEL_PCG_PARAMETER_VALIDATION.Unknown)
	_, _, invalid := level_pcg_parameters_validate(meta.parameters[:], "Spacing", transmute(f32)u32(0x7FC0_0000))
	testing.expect_value(t, invalid, LEVEL_PCG_PARAMETER_VALIDATION.Invalid_Value)

	before_hash := level_pcg_bounds_parameter_hash(&record)
	testing.expect(t, level_pcg_bounds_parameter_clear(&record, "Ghost", context.allocator))
	testing.expect_value(t, len(record.parameters), 1)
	testing.expect(t, level_pcg_bounds_parameter_hash(&record) != before_hash)
	testing.expect_value(t, level_pcg_bounds_parameters_reset(&record, context.allocator), 1)
	testing.expect_value(t, len(record.parameters), 0)
	testing.expect_value(t, level_pcg_bounds_parameters_reset(&record, context.allocator), 0)
}

@(test)
test_pcg_parameters_bind_and_evaluate :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	graph_path := pcg_bounds_test_temp_path(t, "params.bgraph")
	missing_path := pcg_bounds_test_temp_path(t, "params_missing.bgraph")
	defer {
		delete(graph_path, context.allocator)
		delete(missing_path, context.allocator)
		_ = os.remove(graph_path)
		_ = os.remove(missing_path)
	}
	testing.expect(t, pcg_param_test_write_graph(graph_path, "$Spacing"), "write parameter graph")
	testing.expect(t, pcg_param_test_write_graph(missing_path, "$Missing"), "write missing ref graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	level_pcg_bounds_apply_default_box(record, {})
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)

	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "default evaluation")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	default_points := pcg_param_test_point_count(record.id)
	default_hash := record.last_source_hash
	testing.expect(t, default_points > 0, "default evaluation produced points")

	cache_index := level_pcg_graph_cache_refresh(record)
	testing.expect(t, cache_index >= 0, "graph metadata cached")
	if cache_index >= 0 {
		cache := &LEVEL_PCG_STATE_VALUE.graph_cache[cache_index]
		testing.expect(t, cache.ok)
		testing.expect_value(t, cache.display_name, "Parameter Test")
		testing.expect_value(t, len(cache.parameters), 1)
		testing.expect_value(t, cache.description, "Parameter binding test graph")
		if len(cache.parameters) == 1 {
			testing.expect_value(t, cache.parameters[0].description, "Grid spacing in metres")
		}
	}

	testing.expect(t, level_pcg_bounds_parameter_set(record, "Spacing", 1, context.allocator) >= 0)
	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "override evaluation")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	override_points := pcg_param_test_point_count(record.id)
	testing.expect(t, override_points > default_points, "override changed grid density")
	testing.expect(t, record.last_source_hash != default_hash, "override changed source hash")

	testing.expect(t, level_pcg_bounds_parameter_set(record, "Spacing", 0.25, context.allocator) >= 0)
	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "clamped evaluation")
	testing.expect_value(t, pcg_param_test_point_count(record.id), override_points)
	cache_index = level_pcg_graph_cache_refresh(record)
	if cache_index >= 0 {
		defs := LEVEL_PCG_STATE_VALUE.graph_cache[cache_index].parameters[:]
		resolved := level_pcg_parameters_resolve(defs, record.parameters[:], context.allocator)
		defer level_pcg_parameters_resolved_free(&resolved, context.allocator)
		testing.expect_value(t, resolved.clamped_count, 1)
		testing.expect(t, len(resolved.entries) == 1 && abs(resolved.entries[0].value - 1) < 1e-5)
	}

	// Unknown overrides stay flagged but do not break evaluation.
	testing.expect(t, level_pcg_bounds_parameter_set(record, "Ghost", 2, context.allocator) >= 0)
	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "evaluation ignores unknown override")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	cache_index = level_pcg_graph_cache_refresh(record)
	if cache_index >= 0 {
		defs := LEVEL_PCG_STATE_VALUE.graph_cache[cache_index].parameters[:]
		resolved := level_pcg_parameters_resolve(defs, record.parameters[:], context.allocator)
		defer level_pcg_parameters_resolved_free(&resolved, context.allocator)
		testing.expect_value(t, len(resolved.invalid), 1)
	}

	testing.expect_value(t, level_pcg_bounds_parameters_reset(record, context.allocator), 2)
	testing.expect(t, level_pcg_evaluate_generator(record.id, false), "reset evaluation")
	testing.expect_value(t, pcg_param_test_point_count(record.id), default_points)
	testing.expect_value(t, record.last_source_hash, default_hash)

	// An unresolved "$Name" reference is a diagnostic, not a silent fallback.
	level_pcg_generator_set_graph_source(record, missing_path, context.allocator)
	testing.expect(t, !level_pcg_evaluate_generator(record.id, false), "missing parameter reference fails")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Error)
	testing.expect(
		t,
		strings.contains(record.status_message, "Unknown graph parameter"),
		"diagnostic names the missing parameter",
	)
}
