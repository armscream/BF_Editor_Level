// `.blevel` round-trip: path derivation, terrain/splat/brush persistence and
// stable-ID restoration. These mutate package-level document state, so they use
// the service-test mutex.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import Core "../../Core"

@(test)
test_blevel_path_derivation :: proc(t: ^testing.T) {
	path, ok := level_blevel_path("levels/demo.bmap", context.allocator)
	testing.expect(t, ok, "a .bmap path derives a sidecar")
	if ok {
		defer delete(path, context.allocator)
		testing.expect_value(t, filepath.ext(path), ".blevel")
		testing.expect_value(t, filepath.stem(path), "demo")
	}

	_, empty_ok := level_blevel_path("", context.allocator)
	testing.expect(t, !empty_ok, "an empty path has no sidecar")
}

@(test)
test_blevel_roundtrip_terrain_splat_brush :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2.0, 8.0, {10, 3, 20}))
	testing.expect(t, level_terrain_set(terrain, 0, 0, 9))
	testing.expect(t, level_splat_fill(&terrain.splat, 2))

	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 2, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 4, 6}, 7, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	brush_id := LEVEL_DOC_VALUE.surface.brushes[brush_index].id
	testing.expect(t, brush_id != Core.LEVEL_OBJECT_ID_INVALID)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_blevel_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")

	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.cells, u32(4))
	testing.expect(t, abs(LEVEL_DOC_VALUE.terrain.cell_size - 2) < 1e-4)
	testing.expect(t, abs(LEVEL_DOC_VALUE.terrain.origin.y - 3) < 1e-4)
	if height, ok := level_terrain_height_at(&LEVEL_DOC_VALUE.terrain, 10, 20); ok {
		testing.expect(t, abs(height - 9) < 1e-4, "the raised corner round-trips")
	} else {
		testing.fail_now(t, "loaded terrain should sample its origin")
	}
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	if len(LEVEL_DOC_VALUE.surface.brushes) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.surface.brushes[0].id, brush_id)
		testing.expect_value(t, LEVEL_DOC_VALUE.surface.brushes[0].param, u32(7))
	}
	if LEVEL_DOC_VALUE.terrain.splat.texels != nil {
		weights := level_splat_sample(&LEVEL_DOC_VALUE.terrain.splat, 0.5, 0.5)
		testing.expect_value(t, weights, [4]f32{0, 0, 1, 0})
	} else {
		testing.fail_now(t, "splat should round-trip")
	}

	// The persisted counter must not hand out an id that was already used.
	next := level_id_next()
	testing.expect(t, next > brush_id, "the next id follows the loaded counter")
}

@(test)
test_blevel_load_for_bmap_restores_sidecar :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2.0, 8.0, {10, 3, 20}))
	testing.expect(t, level_terrain_set(terrain, 0, 0, 9))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	bmap_path, join_err := filepath.join(
		{dir, "bf_editor_level_bmap_test.bmap"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer delete(bmap_path, context.allocator)
	sidecar, sidecar_ok := level_blevel_path(bmap_path, context.allocator)
	if !sidecar_ok do testing.fail_now(t, "could not derive the sidecar path")
	defer {
		delete(sidecar, context.allocator)
		_ = os.remove(sidecar)
	}

	testing.expect(t, level_file_save(sidecar), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load_for_bmap(bmap_path, context.allocator), "load")
	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.cells, u32(4))
	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.origin.y, f32(3))
}

@(test)
test_blevel_save_tracks_document_path :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	testing.expect(t, level_terrain_reserve(&LEVEL_DOC_VALUE.terrain, 4, 2.0, 8.0, {0, 0, 0}))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	bmap_path, join_err := filepath.join(
		{dir, "bf_editor_level_path_test.bmap"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer delete(bmap_path, context.allocator)
	sidecar, sidecar_ok := level_blevel_path(bmap_path, context.allocator)
	if !sidecar_ok do testing.fail_now(t, "could not derive the sidecar path")
	defer {
		delete(sidecar, context.allocator)
		_ = os.remove(sidecar)
	}

	testing.expect(t, level_io_save(nil, raw_data(bmap_path), u32(len(bmap_path))))
	testing.expect(t, strings.equal_fold(LEVEL_DOC_VALUE.path, bmap_path), "save follows the map path")
	testing.expect(t, os.exists(sidecar), "save wrote the sidecar")
}
