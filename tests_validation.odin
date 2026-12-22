// Level validation tests: terrain/spline/generator/prefab checks and MapDB /
// asset DB reference checks. These mutate package-level document state and use
// fake MapDB/asset DB data, so they take the service-test mutex.
package BF_Editor_Level

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
VALIDATION_TEST_DESC :: struct {
	name:           string,
	source:         string,
	asset_id:       Core.Asset_ID,
	has_model:      bool,
	model_len:      u32,
	has_transform:  bool,
	transform:      Core.Map_DB_Transform,
	has_world:      bool,
	world_position: [3]f32,
}

@(private)
VALIDATION_TEST_MAPDB :: struct {
	descs:       [16]VALIDATION_TEST_DESC,
	entity_ids:  [16]u32,
	desc_count:  int,
	roots:       [8]u32,
	root_count:  int,
	children:      [16]u32,
	children_of:   u32,
	children_count: int,
}

@(private)
VALIDATION_TEST_MAPDB_VALUE: VALIDATION_TEST_MAPDB

@(private)
VALIDATION_TEST_MODEL: string = "validation-test-model"

@(private)
validation_test_get_entity :: proc(
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	state := &VALIDATION_TEST_MAPDB_VALUE
	for i in 0 ..< state.desc_count {
		if state.entity_ids[i] != entity_index do continue
		desc := state.descs[i]
		out^ = Core.Map_DB_Entity_Info {
			entity_index        = entity_index,
			name                = raw_data(desc.name),
			name_length         = u32(len(desc.name)),
			has_render_model    = desc.has_model,
			model               = desc.model_len > 0 ? raw_data(VALIDATION_TEST_MODEL) : nil,
			model_length        = desc.model_len,
			asset_id            = desc.asset_id,
			asset_source        = desc.source != "" ? raw_data(desc.source) : nil,
			asset_source_length = u32(len(desc.source)),
			has_transform       = desc.has_transform,
			transform           = desc.transform,
			has_world           = desc.has_world,
			world_position      = desc.world_position,
		}
		return Core.Map_DB_Service_Result{}
	}
	return Core.Map_DB_Service_Result{error = .Invalid_Argument}
}

@(private)
validation_test_roots :: proc(out: [^]u32, capacity: u32) -> u32 {
	state := &VALIDATION_TEST_MAPDB_VALUE
	n := min(u32(state.root_count), capacity)
	for i in 0 ..< n do out[i] = state.roots[i]
	return u32(state.root_count)
}

@(private)
validation_test_children :: proc(entity_index: u32, out: [^]u32, capacity: u32) -> u32 {
	state := &VALIDATION_TEST_MAPDB_VALUE
	if entity_index != state.children_of do return 0
	n := min(u32(state.children_count), capacity)
	for i in 0 ..< n do out[i] = state.children[i]
	return u32(state.children_count)
}

@(private)
validation_test_setup :: proc() -> (
	old_allocator: mem.Allocator,
	old_settings: ^Core.Project_Settings,
	old_mapdb: ^Core.Map_DB_Service_ABI,
) {
	old_allocator = EXT.allocator
	old_settings = EXT.settings
	old_mapdb = EXT.mapdb
	EXT.allocator = context.allocator
	EXT.settings = nil
	EXT.mapdb = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
	VALIDATION_TEST_MAPDB_VALUE = {}
	return
}

@(private)
validation_test_teardown :: proc(
	old_allocator: mem.Allocator,
	old_settings: ^Core.Project_Settings,
	old_mapdb: ^Core.Map_DB_Service_ABI,
) {
	level_doc_reset_layers()
	LEVEL_DOC_VALUE = {}
	EXT.allocator = old_allocator
	EXT.settings = old_settings
	EXT.mapdb = old_mapdb
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0
	VALIDATION_TEST_MAPDB_VALUE = {}
}

@(private)
validation_test_make_mapdb :: proc() -> Core.Map_DB_Service_ABI {
	return Core.Map_DB_Service_ABI {
		get_entity = validation_test_get_entity,
		roots      = validation_test_roots,
		children   = validation_test_children,
	}
}

@(test)
test_validation_reports_terrain_and_spline_issues :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator, old_settings, old_mapdb := validation_test_setup()
	defer validation_test_teardown(old_allocator, old_settings, old_mapdb)

	terrain := &LEVEL_DOC_VALUE.terrain
	terrain.cells = 2
	terrain.cell_size = 0
	terrain.material_graph = strings.clone("/definitely/missing/terrain.bgraph", EXT.allocator)

	splines := make([dynamic]LEVEL_SPLINE, 0, 2, EXT.allocator)
	append(&splines, LEVEL_SPLINE {
		id = level_id_next(),
		label = strings.clone("Degenerate", EXT.allocator),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, EXT.allocator),
	})
	append(&splines[0].points, level_spline_default_point({0, 0, 0}))
	append(&splines[0].points, level_spline_default_point({0, 0, 0}))
	append(&splines, LEVEL_SPLINE {
		id = level_id_next(),
		label = strings.clone("Single", EXT.allocator),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 1, EXT.allocator),
	})
	append(&splines[1].points, level_spline_default_point({1, 0, 0}))
	LEVEL_DOC_VALUE.splines = splines

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)

	testing.expect(t, level_validation_has_code(&result, "terrain_cell_size"), "cell size issue")
	testing.expect(t, level_validation_has_code(&result, "terrain_dimensions"), "heightfield dimensions issue")
	testing.expect(t, level_validation_has_code(&result, "terrain_graph_missing"), "missing terrain graph issue")
	testing.expect(t, level_validation_has_code(&result, "spline_degenerate_segment"), "degenerate segment issue")
	testing.expect(t, level_validation_has_code(&result, "spline_too_few_points"), "too few points issue")
	testing.expect_value(t, result.error_count, 3)
	testing.expect(t, result.warning_count >= 2, "graph and degenerate segment warnings")
}

@(test)
test_validation_reports_generator_and_prefab_issues :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator, old_settings, old_mapdb := validation_test_setup()
	defer validation_test_teardown(old_allocator, old_settings, old_mapdb)
	Core.asset_db_init(&Core.GLOBAL_ASSET_DB, context.allocator)
	defer Core.asset_db_destroy(&Core.GLOBAL_ASSET_DB)

	VALIDATION_TEST_MAPDB_VALUE.desc_count = 1
	VALIDATION_TEST_MAPDB_VALUE.entity_ids[0] = 10
	VALIDATION_TEST_MAPDB_VALUE.descs[0] = VALIDATION_TEST_DESC{name = "Alive"}
	svc := validation_test_make_mapdb()
	EXT.mapdb = cast(^Core.Map_DB_Service_ABI)rawptr(&svc)

	generators := make([dynamic]LEVEL_PCG_GENERATOR, 0, 1, EXT.allocator)
	append(&generators, LEVEL_PCG_GENERATOR {
		id            = level_id_next(),
		name          = strings.clone("BadGen", EXT.allocator),
		graph_path    = strings.clone("/definitely/missing/pcg.bgraph", EXT.allocator),
		graph_version = 2,
		seed          = 1,
		output_policy = .Bake_Assets,
		input_refs    = make([dynamic]LEVEL_PCG_INPUT_REF, 0, 1, EXT.allocator),
		assets        = make([dynamic]LEVEL_PCG_ASSET, 0, 2, EXT.allocator),
		committed     = make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, 2, EXT.allocator),
		overrides     = make([dynamic]LEVEL_PCG_OVERRIDE, 0, 1, EXT.allocator),
	})
	append(&generators[0].input_refs, LEVEL_PCG_INPUT_REF {
		kind = .Spline,
		object_id = CoreEditor.Level_Object_ID(44),
	})
	append(&generators[0].assets, LEVEL_PCG_ASSET {
		asset_id = Core.ASSET_INVALID,
		source   = "",
		weight   = 1,
	})
	append(&generators[0].assets, LEVEL_PCG_ASSET {
		asset_id = Core.Asset_ID(999),
		source   = strings.clone("/definitely/missing/model.bmodel", EXT.allocator),
		weight   = 0,
	})
	append(&generators[0].committed, LEVEL_PCG_COMMITTED_ENTITY {
		stable_id    = level_id_next(),
		entity_index = 10,
	})
	append(&generators[0].committed, LEVEL_PCG_COMMITTED_ENTITY {
		stable_id    = CoreEditor.LEVEL_OBJECT_ID_INVALID,
		entity_index = 42,
	})
	append(&generators[0].overrides, LEVEL_PCG_OVERRIDE {
		stable_id = CoreEditor.Level_Object_ID(900),
		position  = {1, 2, 3},
		rotation  = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale     = {1, 1, 1},
	})
	LEVEL_DOC_VALUE.generators = generators

	prefabs := make([dynamic]LEVEL_PREFAB_INSTANCE, 0, 1, EXT.allocator)
	append(&prefabs, LEVEL_PREFAB_INSTANCE {
		id     = level_id_next(),
		name   = strings.clone("BadPrefab", EXT.allocator),
		source = strings.clone("/definitely/missing/prefab.bprefab", EXT.allocator),
		transform = Core.Map_DB_Transform {
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {0, 1, 1},
		},
		entities = make([dynamic]LEVEL_PREFAB_INSTANCE_ENTITY, 0, 2, EXT.allocator),
		overrides = make([dynamic]PREFAB_OVERRIDE, 0, 2, EXT.allocator),
	})
	append(&prefabs[0].overrides, PREFAB_OVERRIDE {
		node_id = 1,
		kind = .Bounds,
		has_bounds = true,
		bounds = mth.AABB{min = {2, 0, 0}, max = {-2, 1, 1}},
	})
	append(&prefabs[0].overrides, PREFAB_OVERRIDE {
		node_id = 2,
		kind = .Light,
		has_light = true,
		light = Core.Map_DB_Light{kind = .Point, color = {1, 1, 1}, intensity = -1, range = 4},
	})
	append(&prefabs[0].entities, LEVEL_PREFAB_INSTANCE_ENTITY {
		stable_id    = CoreEditor.LEVEL_OBJECT_ID_INVALID,
		entity_index = 77,
	})
	LEVEL_DOC_VALUE.prefabs = prefabs

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)

	testing.expect(t, level_validation_has_code(&result, "pcg_graph_missing"), "missing PCG graph")
	testing.expect(t, level_validation_has_code(&result, "pcg_graph_version"), "unsupported PCG graph version")
	testing.expect(t, level_validation_has_code(&result, "pcg_spline_input_missing"), "missing spline input")
	testing.expect(t, !level_validation_has_code(&result, "pcg_output_policy_unsupported"), "bake assets is supported")
	testing.expect(t, level_validation_has_code(&result, "pcg_committed_entity_stale"), "stale committed entity")
	testing.expect(t, level_validation_has_code(&result, "pcg_committed_id_invalid"), "invalid committed ID")
	testing.expect(t, level_validation_has_code(&result, "pcg_override_orphan"), "orphan override")
	testing.expect(t, level_validation_has_code(&result, "pcg_asset_source_empty"), "empty asset source")
	testing.expect(t, level_validation_has_code(&result, "pcg_asset_source_missing"), "missing asset source")
	testing.expect(t, level_validation_has_code(&result, "pcg_asset_weight"), "invalid asset weight")
	testing.expect(t, level_validation_has_code(&result, "pcg_asset_id_stale"), "stale asset ID")
	testing.expect(t, level_validation_has_code(&result, "prefab_source_missing"), "missing prefab source")
	testing.expect(t, level_validation_has_code(&result, "prefab_scale_zero"), "zero prefab scale")
	testing.expect(t, level_validation_has_code(&result, "prefab_entity_id_invalid"), "invalid prefab entity ID")
	testing.expect(t, level_validation_has_code(&result, "prefab_override_bounds_invalid"), "invalid prefab bounds override")
	testing.expect(t, level_validation_has_code(&result, "prefab_override_light_invalid"), "invalid prefab light override")
	testing.expect(t, level_validation_has_code(&result, "prefab_entity_stale"), "stale prefab entity")
	testing.expect(t, result.error_count >= 8, "errors counted")
}

@(test)
test_validation_assets_against_asset_db_and_mapdb :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator, old_settings, old_mapdb := validation_test_setup()
	defer validation_test_teardown(old_allocator, old_settings, old_mapdb)
	Core.asset_db_init(&Core.GLOBAL_ASSET_DB, context.allocator)
	defer Core.asset_db_destroy(&Core.GLOBAL_ASSET_DB)

	failed_id := Core.asset_intern(&Core.GLOBAL_ASSET_DB, .Model, "models/failed.bmodel")
	testing.expect(t, failed_id != Core.ASSET_INVALID, "asset intern succeeds")
	testing.expect(t, Core.asset_mark_failed(&Core.GLOBAL_ASSET_DB, failed_id, "bad mesh"), "asset fails")

	state := &VALIDATION_TEST_MAPDB_VALUE
	state.desc_count = 4
	state.entity_ids[0] = 1
	state.descs[0] = VALIDATION_TEST_DESC {
		name      = "Root",
		source    = "models/failed.bmodel",
		asset_id  = failed_id,
		has_model = true,
	}
	state.entity_ids[1] = 2
	state.descs[1] = VALIDATION_TEST_DESC {
		name     = "Stale",
		source   = "models/stale.bmodel",
		asset_id = Core.Asset_ID(999),
	}
	state.entity_ids[2] = 3
	state.descs[2] = VALIDATION_TEST_DESC {
		name     = "NoId",
		source   = "models/no_id.bmodel",
		asset_id = Core.ASSET_INVALID,
	}
	state.entity_ids[3] = 4
	state.descs[3] = VALIDATION_TEST_DESC {
		name      = "NoSource",
		has_model = true,
		model_len = 5,
	}
	state.root_count = 1
	state.roots[0] = 1
	state.children_of = 1
	state.children_count = 3
	state.children[0] = 2
	state.children[1] = 3
	state.children[2] = 4
	svc := validation_test_make_mapdb()
	EXT.mapdb = cast(^Core.Map_DB_Service_ABI)rawptr(&svc)

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)

	testing.expect(t, level_validation_has_code(&result, "mapdb_asset_failed"), "failed MapDB asset")
	testing.expect(t, level_validation_has_code(&result, "mapdb_asset_id_stale"), "stale MapDB asset ID")
	testing.expect(t, level_validation_has_code(&result, "mapdb_asset_id_missing"), "missing MapDB asset ID")
	testing.expect(t, level_validation_has_code(&result, "mapdb_asset_source_missing"), "render model without source")
	testing.expect_value(t, result.error_count, 1)
}

@(test)
test_validation_clean_document_is_ok :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator, old_settings, old_mapdb := validation_test_setup()
	defer validation_test_teardown(old_allocator, old_settings, old_mapdb)

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 2, 1.0, 8.0, {0, 0, 0}))
	splines := make([dynamic]LEVEL_SPLINE, 0, 1, EXT.allocator)
	append(&splines, LEVEL_SPLINE {
		id = level_id_next(),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, EXT.allocator),
	})
	p0 := level_spline_default_point({0, 0, 0})
	p0.out_tangent = {1, 0, 0}
	p1 := level_spline_default_point({2, 0, 0})
	p1.in_tangent = {-1, 0, 0}
	append(&splines[0].points, p0, p1)
	LEVEL_DOC_VALUE.splines = splines

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)
	testing.expect_value(t, len(result.issues), 0)
	testing.expect_value(t, result.error_count, 0)
	testing.expect_value(t, result.warning_count, 0)
}

@(test)
test_validation_reports_spline_branch_issues :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator, old_settings, old_mapdb := validation_test_setup()
	defer validation_test_teardown(old_allocator, old_settings, old_mapdb)

	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 0}, EXT.allocator)
	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 10}, EXT.allocator)
	a_id := LEVEL_DOC_VALUE.splines[0].id
	b_id := LEVEL_DOC_VALUE.splines[1].id
	_, added := level_spline_branch_add(
		&LEVEL_DOC_VALUE.spline_branches,
		LEVEL_DOC_VALUE.splines[:],
		a_id, 2, b_id, 2, EXT.allocator,
	)
	testing.expect(t, added, "valid branch")
	branch_id := LEVEL_DOC_VALUE.spline_branches[0].id
	// Separate the welded endpoints so the gap warning is exercised.
	LEVEL_DOC_VALUE.splines[0].points[2].position.x += 5
	append(&LEVEL_DOC_VALUE.spline_branches, LEVEL_SPLINE_BRANCH {
		id = branch_id,
		from_spline = a_id, from_point = 2, to_spline = b_id, to_point = 2,
	})
	append(&LEVEL_DOC_VALUE.spline_branches, LEVEL_SPLINE_BRANCH {
		id = level_id_next(),
		from_spline = a_id, from_point = 2, to_spline = b_id, to_point = 2,
	})
	append(&LEVEL_DOC_VALUE.spline_branches, LEVEL_SPLINE_BRANCH {
		id = level_id_next(),
		from_spline = 9999, from_point = 0, to_spline = b_id, to_point = 0,
	})
	append(&LEVEL_DOC_VALUE.spline_branches, LEVEL_SPLINE_BRANCH {
		id = level_id_next(),
		from_spline = a_id, from_point = 99, to_spline = b_id, to_point = 0,
	})
	append(&LEVEL_DOC_VALUE.spline_branches, LEVEL_SPLINE_BRANCH {
		id = level_id_next(),
		from_spline = a_id, from_point = 1, to_spline = a_id, to_point = 1,
	})

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)
	testing.expect(t, level_validation_has_code(&result, "spline_branch_invalid_id"), "duplicate branch ID")
	testing.expect(t, level_validation_has_code(&result, "spline_branch_duplicate"), "duplicate branch link")
	testing.expect(t, level_validation_has_code(&result, "spline_branch_missing_spline"), "missing owner spline")
	testing.expect(t, level_validation_has_code(&result, "spline_branch_point_out_of_range"), "point range")
	testing.expect(t, level_validation_has_code(&result, "spline_branch_self"), "self branch")
	testing.expect(t, level_validation_has_code(&result, "spline_branch_endpoint_gap"), "unwelded endpoints")
}
