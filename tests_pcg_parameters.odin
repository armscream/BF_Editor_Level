// PCG graph parameter tests: metadata definitions, override validation/clamping/
// reset, config binding during evaluation and evaluation diagnostics.
package BF_Editor_Level

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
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

@(private)
pcg_param_test_report_has :: proc(
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	needle: string,
) -> bool {
	for issue in report.issues {
		if issue.severity == .Error && strings.contains(issue.message, needle) do return true
	}
	return false
}

@(private)
pcg_param_test_eval_exposed :: proc(
	t: ^testing.T,
	text: string,
	params: []LEVEL_PCG_PARAMETER_VALUE,
) -> (result: LEVEL_PCG_EVAL_RESULT, ok: bool) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	if !NG.Graph_Load_Into(&graph, text, false) {
		testing.fail_now(t, "parameter graph text did not load")
	}
	bind_result := LEVEL_PCG_EVAL_RESULT{}
	defer level_pcg_eval_result_free(&bind_result, context.allocator)
	if !level_pcg_parameters_bind_graph(&graph, params, &bind_result, context.allocator) do return {}, false
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(404),
		seed         = 2025,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		parameters   = params,
	}
	return level_pcg_evaluate_graph(&graph, input, context.allocator), true
}

@(test)
test_pcg_graph_parameter_authoring_metadata :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)

	defs := level_pcg_graph_parameters_read(&graph, context.allocator)
	testing.expect_value(t, len(defs), 0)
	level_pcg_parameter_defs_free(&defs, context.allocator)

	def := formats.PCG_Graph_Parameter {
		name          = "Spacing",
		description   = "Grid spacing in metres",
		default_value = 4,
		min_value     = 1,
		have_min      = true,
		max_value     = 8,
		have_max      = true,
	}
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "", def), LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	defs = level_pcg_graph_parameters_read(&graph, context.allocator)
	defer level_pcg_parameter_defs_free(&defs, context.allocator)
	testing.expect_value(t, len(defs), 1)
	if len(defs) == 1 {
		testing.expect_value(t, defs[0].name, "Spacing")
		testing.expect(t, abs(defs[0].default_value - 4) < 1e-5)
		testing.expect(t, defs[0].have_min && abs(defs[0].min_value - 1) < 1e-5)
		testing.expect(t, defs[0].have_max && abs(defs[0].max_value - 8) < 1e-5)
		testing.expect_value(t, defs[0].description, "Grid spacing in metres")
	}

	testing.expect(t, level_pcg_graph_parameter_name_valid("Keep Probability"))
	testing.expect(t, !level_pcg_graph_parameter_name_valid("Bad.Name"))
	testing.expect(t, !level_pcg_graph_parameter_name_valid("Bad$Name"))
	testing.expect(t, !level_pcg_graph_parameter_name_valid("   "))

	// Updating clears stale suffix metadata that the new definition omits.
	updated := formats.PCG_Graph_Parameter {
		name          = "Spacing",
		default_value = 6,
		max_value     = 10,
		have_max      = true,
	}
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "Spacing", updated),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	level_pcg_parameter_defs_free(&defs, context.allocator)
	defs = level_pcg_graph_parameters_read(&graph, context.allocator)
	testing.expect_value(t, len(defs), 1)
	if len(defs) == 1 {
		testing.expect(t, abs(defs[0].default_value - 6) < 1e-5)
		testing.expect(t, !defs[0].have_min)
		testing.expect(t, defs[0].have_max && abs(defs[0].max_value - 10) < 1e-5)
		testing.expect_value(t, defs[0].description, "")
	}
	_, has_min_key := NG.Graph_Metadata_Get(&graph, "parameter:Spacing.min")
	_, has_desc_key := NG.Graph_Metadata_Get(&graph, "parameter:Spacing.description")
	testing.expect(t, !has_min_key && !has_desc_key, "stale suffix keys are removed")

	// Failed edits leave the declaration untouched.
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "", formats.PCG_Graph_Parameter{name = "spacing"}),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Name_Conflict,
	)
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "Spacing", formats.PCG_Graph_Parameter{default_value = 1}),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Empty_Name,
	)
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(
			&graph, "Spacing",
			formats.PCG_Graph_Parameter{name = "Spacing", default_value = 1, have_min = true, min_value = 5, have_max = true, max_value = 2},
		),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Invalid_Range,
	)
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "Missing", formats.PCG_Graph_Parameter{name = "Other"}),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Not_Found,
	)
	level_pcg_parameter_defs_free(&defs, context.allocator)
	defs = level_pcg_graph_parameters_read(&graph, context.allocator)
	if len(defs) == 1 {
		testing.expect(t, abs(defs[0].default_value - 6) < 1e-5, "failed update kept the old default")
	}

	testing.expect_value(
		t, level_pcg_graph_parameter_replace(
			&graph, "", formats.PCG_Graph_Parameter{name = "Radius", default_value = 2},
		),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	level_pcg_parameter_defs_free(&defs, context.allocator)
	defs = level_pcg_graph_parameters_read(&graph, context.allocator)
	if len(defs) == 2 {
		testing.expect_value(t, defs[0].name, "Radius")
		testing.expect_value(t, defs[1].name, "Spacing")
	}
	summary := level_pcg_graph_parameters_summary(defs[:], context.temp_allocator)
	testing.expect(t, strings.contains(summary, "Parameters (2)"))
	testing.expect(t, strings.contains(summary, "Radius=2"))

	unique := level_pcg_graph_parameter_unique_name(&graph, "Spacing", context.allocator)
	testing.expect_value(t, unique, "Spacing 2")
	delete(unique, context.allocator)
	unique = level_pcg_graph_parameter_unique_name(&graph, "Bad.Name", context.allocator)
	testing.expect_value(t, unique, "Bad_Name")
	delete(unique, context.allocator)

	testing.expect(t, level_pcg_graph_parameter_remove(&graph, "Radius"))
	testing.expect(t, !level_pcg_graph_parameter_remove(&graph, "Radius"))
	_, radius_key := NG.Graph_Metadata_Get(&graph, "parameter:Radius")
	testing.expect(t, !radius_key, "removed parameter metadata is gone")

	// The authored metadata round-trips through the shared `.bgraph` parser.
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	meta := formats.pcg_graph_metadata_parse(text, context.allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.allocator)
	testing.expect_value(t, len(meta.parameters), 1)
	if len(meta.parameters) == 1 {
		spacing := pcg_param_test_find(meta.parameters[:], "Spacing")
		testing.expect(t, spacing != nil)
		if spacing != nil {
			testing.expect(t, abs(spacing.default_value - 6) < 1e-5)
			testing.expect(t, !spacing.have_min)
			testing.expect(t, spacing.have_max && abs(spacing.max_value - 10) < 1e-5)
		}
	}
}

@(test)
test_pcg_graph_parameter_expose_and_evaluate :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", output, "Points"))
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(4)))

	// A conflicting declaration must not rebind the config.
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "", formats.PCG_Graph_Parameter{name = "Taken", default_value = 1}),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	def := formats.PCG_Graph_Parameter {
		name          = "Taken",
		description   = "Grid spacing in metres",
		default_value = 4,
		min_value     = 1,
		have_min      = true,
		max_value     = 8,
		have_max      = true,
	}
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Spacing", def),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Name_Conflict,
	)
	value, found := NG.Graph_Get_Config_Value(&graph, grid, "Spacing")
	if scalar, is_scalar := value.(f32); testing.expect(t, found && is_scalar) {
		testing.expect(t, abs(scalar - 4) < 1e-5, "failed expose leaves the constant in place")
	}
	testing.expect(t, level_pcg_graph_parameter_remove(&graph, "Taken"))

	def.name = "Grid Spacing"
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Spacing", def),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	value, found = NG.Graph_Get_Config_Value(&graph, grid, "Spacing")
	if bound_text, is_text := value.(string); testing.expect(t, found && is_text) {
		testing.expect_value(t, bound_text, "${Grid Spacing}")
	}
	report := level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	level_pcg_graph_validation_free(&report, context.allocator)

	text := NG.Graph_Save(&graph, false)
	defer delete(text)
	default_result, ok := pcg_param_test_eval_exposed(
		t, text, []LEVEL_PCG_PARAMETER_VALUE{{name = "Grid Spacing", value = 4}},
	)
	defer level_pcg_eval_result_free(&default_result, context.allocator)
	testing.expect(t, ok && default_result.ok, "exposed parameter default evaluates")
	default_points := len(default_result.points)
	testing.expect(t, default_points > 0)
	override_result, override_ok := pcg_param_test_eval_exposed(
		t, text, []LEVEL_PCG_PARAMETER_VALUE{{name = "Grid Spacing", value = 1}},
	)
	defer level_pcg_eval_result_free(&override_result, context.allocator)
	testing.expect(t, override_ok && override_result.ok, "exposed parameter override evaluates")
	testing.expect(
		t, len(override_result.points) > default_points,
		"override changes the bound Terrain Grid config",
	)

	// Renaming rewrites the config reference to the new canonical name.
	renamed := def
	renamed.name = "Spacing"
	testing.expect_value(
		t, level_pcg_graph_parameter_replace(&graph, "Grid Spacing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Ok,
	)
	value, found = NG.Graph_Get_Config_Value(&graph, grid, "Spacing")
	if renamed_text, is_text := value.(string); testing.expect(t, found && is_text) {
		testing.expect_value(t, renamed_text, "$Spacing")
	}
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect_value(t, report.error_count, 0)
	level_pcg_graph_validation_free(&report, context.allocator)

	// Deleting the declaration leaves the reference visible to validation.
	testing.expect(t, level_pcg_graph_parameter_remove(&graph, "Spacing"))
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_param_test_report_has(&report, "Unknown graph parameter: Spacing"))
	level_pcg_graph_validation_free(&report, context.allocator)

	// Expose rejects non-scalar, already-bound and read-only config values.
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value("plain"))
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Spacing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Unsupported_Config,
	)
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value("$Spacing"))
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Spacing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Config_Bound,
	)
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(4)))
	if node := NG.Node_Graph_Node_Of(&graph, grid); node != nil {
		for &entry in node.config {
			if entry.key == "Spacing" {
				entry.read_only = true
				break
			}
		}
	}
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Spacing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Read_Only_Config,
	)
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, grid, "Missing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Missing_Config,
	)
	testing.expect_value(
		t, level_pcg_graph_parameter_expose(&graph, NG.Graph_Node_ID{index = 9999}, "Spacing", renamed),
		LEVEL_PCG_PARAMETER_EDIT_ERROR.Missing_Node,
	)

	// Invalid declarations are reported by graph validation.
	bad_graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&bad_graph)
	bad_grid := NG.Graph_Add_Typed_Node(&bad_graph, "Terrain Grid", {0, 0})
	bad_output := NG.Graph_Add_Typed_Node(&bad_graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_pipeline_test_wire(&bad_graph, bad_grid, "Points", bad_output, "Points"))
	NG.Graph_Metadata_Set(&bad_graph, "parameter:Bad$Name", "1")
	NG.Graph_Metadata_Set(&bad_graph, "parameter:Radius", "4")
	NG.Graph_Metadata_Set(&bad_graph, "parameter:Radius.min", "10")
	NG.Graph_Metadata_Set(&bad_graph, "parameter:Radius.max", "2")
	NG.Graph_Metadata_Set(&bad_graph, "parameter:", "1")
	bad_report := level_pcg_graph_validate(&bad_graph, context.allocator)
	defer level_pcg_graph_validation_free(&bad_report, context.allocator)
	testing.expect(t, pcg_param_test_report_has(&bad_report, "invalid name"))
	testing.expect(t, pcg_param_test_report_has(&bad_report, "Max below Min"))
	testing.expect(t, pcg_param_test_report_has(&bad_report, "empty name"))
}
