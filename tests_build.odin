// Level build tests: validation gating, brush/collision/nav cooking and the
// deterministic build manifest. Tests mutate the shared authoring document and
// use the service-test mutex.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import Core "../../Core"
import formats "../../Shared/Asset_Formats"

@(private)
BUILD_TEST_ENV :: struct {
	old_allocator: mem.Allocator,
	old_settings:  ^Core.Project_Settings,
	old_mapdb:     ^Core.Map_DB_Service_ABI,
	settings:      Core.Project_Settings,
	root:          string,
}

@(private)
build_test_begin :: proc(t: ^testing.T, env: ^BUILD_TEST_ENV) {
	env.old_allocator = EXT.allocator
	env.old_settings = EXT.settings
	env.old_mapdb = EXT.mapdb
	EXT.allocator = context.allocator
	EXT.mapdb = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_DOC_VALUE.path = "maps/demo.bmap"
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0

	temp, temp_error := os.temp_directory(context.allocator)
	if temp_error != nil do testing.fail_now(t, "no temp directory")
	defer delete(temp, context.allocator)
	name := fmt.aprintf("bf_level_build_%v", time.tick_now(), allocator = context.allocator)
	defer delete(name, context.allocator)
	root, join_error := filepath.join({temp, name}, context.allocator)
	if join_error != nil do testing.fail_now(t, "could not build temp path")
	if mkdir_error := os.make_directory_all(root); mkdir_error != nil {
		testing.fail_now(t, "could not create temp directory")
	}
	env.root = root
	env.settings = Core.Project_Settings {
		asset_root          = "import",
		asset_root_absolute = root,
	}
	EXT.settings = &env.settings
}

@(private)
build_test_end :: proc(env: ^BUILD_TEST_ENV) {
	level_doc_reset_layers()
	LEVEL_DOC_VALUE = {}
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0
	EXT.allocator = env.old_allocator
	EXT.settings = env.old_settings
	EXT.mapdb = env.old_mapdb
	if len(env.root) > 0 do _ = os.remove_all(env.root)
	delete(env.root, context.allocator)
	env^ = {}
}

@(test)
test_build_writes_brush_collision_nav_and_manifest :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	env: BUILD_TEST_ENV
	build_test_begin(t, cast(^BUILD_TEST_ENV)rawptr(&env))
	defer build_test_end(&env)

	terrain := &LEVEL_DOC_VALUE.terrain
	if !level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}) {
		testing.fail_now(t, "terrain reserve")
	}
	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 0.5, 1},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0, context.allocator,
	)
	testing.expect(t, brush_index >= 0, "brush added")

	result := level_build_document({}, context.allocator)
	defer level_build_result_free(&result, context.allocator)
	if !result.ok {
		testing.expectf(t, false, "build failed: %s", result.message)
		return
	}
	testing.expect_value(t, result.brush_count, 1)
	testing.expect(t, result.brush_triangle_count > 0, "brush triangles baked")
	testing.expect(t, result.collider_hull_count > 0, "collision hulls baked")
	testing.expect_value(t, result.nav_grid_width, 8)
	testing.expect_value(t, result.nav_grid_height, 8)
	testing.expect_value(t, result.artifact_count, 4)
	testing.expect(t, os.exists(result.brush_mesh_path), "bmesh written")
	testing.expect(t, os.exists(result.brush_model_path), "bmodel written")
	testing.expect(t, os.exists(result.collider_path), "bcol written")
	testing.expect(t, os.exists(result.nav_path), "bnav written")
	testing.expect(t, os.exists(result.manifest_path), "manifest written")

	expected_dir, dir_error := filepath.join(
		{env.root, "levels", "demo"}, context.temp_allocator,
	)
	if dir_error != nil do testing.fail_now(t, "could not build expected output dir")
	testing.expect_value(t, result.output_dir, expected_dir)

	nav, nav_ok := formats.bnav_read_file(result.nav_path, context.allocator)
	defer formats.bnav_destroy(&nav)
	testing.expect(t, nav_ok, "bnav parses")
	if nav_ok {
		testing.expect_value(t, nav.header.grid_width, u32(8))
		testing.expect_value(t, nav.header.grid_height, u32(8))
		testing.expect_value(t, len(nav.cells), 64)
		testing.expect(t, nav.header.walkable_count > 0, "some cells walkable")
		testing.expect(t, nav.header.walkable_count < 64, "obstacle blocks cells")
		// The box spans x/z [0.5, 1.5]; cell (2, 2) sits at its centre.
		testing.expect(t, !formats.bnav_cell_walkable(nav.cells[2 * 8 + 2]), "blocked cell")
		testing.expect(t, formats.bnav_cell_walkable(nav.cells[7 * 8 + 7]), "open cell")
	}

	manifest_data, manifest_error := os.read_entire_file(result.manifest_path, context.allocator)
	defer if manifest_error == nil do delete(manifest_data, context.allocator)
	testing.expect(t, manifest_error == nil, "manifest readable")
	if manifest_error == nil {
		container, parsed := formats.container_parse(
			manifest_data, LEVEL_BUILD_MANIFEST_MAGIC, context.temp_allocator,
		)
		defer formats.container_destroy(&container, context.temp_allocator)
		testing.expect(t, parsed, "manifest container parses")
		if parsed {
			header_bytes := formats.container_section(&container, LEVEL_BUILD_SECTION_HEADER)
			artifact_bytes := formats.container_section(&container, LEVEL_BUILD_SECTION_ARTIFACTS)
			string_bytes := formats.container_section(&container, LEVEL_BUILD_SECTION_STRINGS)
			header: LEVEL_BUILD_MANIFEST_HEADER
			testing.expect(t, formats.read_struct_at(header_bytes, &header), "manifest header")
			testing.expect_value(t, header.artifact_count, u32(4))
			testing.expect_value(t, header.brush_count, u32(1))
			testing.expect_value(t, header.nav_grid_width, u32(8))
			testing.expect_value(
				t, formats.string_at(string_bytes, header.level_name_offset), "demo",
			)
			testing.expect_value(
				t, len(artifact_bytes), 4 * size_of(LEVEL_BUILD_ARTIFACT_RECORD),
			)
			record: LEVEL_BUILD_ARTIFACT_RECORD
			if formats.read_struct_at(artifact_bytes, &record) {
				testing.expect_value(t, record.kind, u32(LEVEL_BUILD_ARTIFACT_KIND.Brush_Mesh))
				testing.expect_value(
					t, formats.string_at(string_bytes, record.path_offset), "brushes.bmesh",
				)
				testing.expect(t, record.byte_size > 0, "artifact size recorded")
			}
		}
	}
}

@(test)
test_build_is_deterministic_and_skips_hidden_brushes :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	env: BUILD_TEST_ENV
	build_test_begin(t, cast(^BUILD_TEST_ENV)rawptr(&env))
	defer build_test_end(&env)

	terrain := &LEVEL_DOC_VALUE.terrain
	if !level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}) {
		testing.fail_now(t, "terrain reserve")
	}
	visible_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 0.5, 1},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0, context.allocator,
	)
	hidden_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {3, 0.5, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0, context.allocator,
	)
	testing.expect(t, visible_index >= 0 && hidden_index >= 0, "brushes added")
	LEVEL_DOC_VALUE.surface.brushes[hidden_index].hidden = true

	first := level_build_document({}, context.allocator)
	if !first.ok {
		message := strings.clone(first.message, context.temp_allocator)
		level_build_result_free(&first, context.allocator)
		testing.expectf(t, false, "first build failed: %s", message)
		return
	}
	testing.expect_value(t, first.brush_count, 1)
	first_manifest, first_manifest_error := os.read_entire_file(
		first.manifest_path, context.allocator,
	)
	defer if first_manifest_error == nil do delete(first_manifest, context.allocator)
	first_nav, first_nav_error := os.read_entire_file(first.nav_path, context.allocator)
	defer if first_nav_error == nil do delete(first_nav, context.allocator)
	level_build_result_free(&first, context.allocator)
	if first_manifest_error != nil || first_nav_error != nil {
		testing.fail_now(t, "first build outputs were not readable")
	}

	second := level_build_document({}, context.allocator)
	defer level_build_result_free(&second, context.allocator)
	if !second.ok {
		testing.expectf(t, false, "second build failed: %s", second.message)
		return
	}
	second_manifest, second_manifest_error := os.read_entire_file(
		second.manifest_path, context.allocator,
	)
	defer if second_manifest_error == nil do delete(second_manifest, context.allocator)
	second_nav, second_nav_error := os.read_entire_file(second.nav_path, context.allocator)
	defer if second_nav_error == nil do delete(second_nav, context.allocator)
	if second_manifest_error != nil || second_nav_error != nil {
		testing.fail_now(t, "second build outputs were not readable")
	}
	testing.expect_value(t, string(second_manifest), string(first_manifest))
	testing.expect_value(t, string(second_nav), string(first_nav))
}

@(test)
test_build_rejects_validation_errors :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	env: BUILD_TEST_ENV
	build_test_begin(t, cast(^BUILD_TEST_ENV)rawptr(&env))
	defer build_test_end(&env)

	terrain := &LEVEL_DOC_VALUE.terrain
	if !level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}) {
		testing.fail_now(t, "terrain reserve")
	}
	// Break the sample-layer dimensions the validation pass checks.
	terrain.cells = 5

	result := level_build_document({}, context.allocator)
	defer level_build_result_free(&result, context.allocator)
	testing.expect(t, !result.ok, "build refuses validation errors")
	testing.expect_value(t, result.validation_errors, 1)
	testing.expect(t, len(result.output_dir) == 0, "no output dir on failure")
}

@(test)
test_nav_bake_slope_limit_and_missing_terrain :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	if !level_terrain_reserve(&terrain, 4, 1.0, 8.0, {0, 0, 0}) {
		testing.fail_now(t, "terrain reserve")
	}
	for z in 0 ..= 4 {
		for x in 0 ..= 4 {
			_ = level_terrain_set(&terrain, u32(x), u32(z), f32(x) * 2.0)
		}
	}

	header, cells, nav_error := level_nav_bake(&terrain, nil, context.allocator)
	defer if cells != nil do delete(cells, context.allocator)
	testing.expect_value(t, len(nav_error), 0)
	testing.expect(t, cells != nil, "sloped terrain still bakes a grid")
	if cells != nil {
		testing.expect_value(t, header.walkable_count, u32(0))
		testing.expect_value(t, header.grid_width, u32(8))
	}

	missing_header, missing_cells, missing_error := level_nav_bake(nil, nil, context.allocator)
	testing.expect_value(t, len(missing_error), 0)
	testing.expect(t, missing_cells == nil, "missing terrain skips nav")
	testing.expect_value(t, missing_header.cell_count, 0)
}
