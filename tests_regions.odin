// Multiple authored terrain regions in one document: add/switch/remove, the
// composite render height field, persistence and service sampling. These mutate
// package-level document state, so they share the service-test mutex.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"

@(private)
test_regions_cleanup :: proc() {
	level_terrain_free(&LEVEL_DOC_VALUE.terrain, context.allocator)
	for &region in LEVEL_DOC_VALUE.other_terrains {
		level_terrain_free(&region, context.allocator)
	}
	delete(LEVEL_DOC_VALUE.other_terrains)
	level_doc_composite_clear(context.allocator)
	level_surface_clear(&LEVEL_DOC_VALUE.surface, context.allocator)
	LEVEL_DOC_VALUE = {}
	LEVEL_SERVICE_STATE_VALUE = {}
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0
}

@(test)
terrain_regions_add_switch_remove :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	LEVEL_DOC_VALUE.open = true
	active := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(active, 8, 1.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_set(active, 8, 8, 5))

	region_id := level_terrain_region_add()
	testing.expect(t, region_id != 0, "new region id")
	testing.expect_value(t, level_terrain_region_count(), 2)

	// The new region is active, placed one cell past the old span.
	active = level_terrain_active()
	testing.expect_value(t, active.region_id, region_id)
	testing.expect(t, abs(active.origin.x - 9) < 1e-4, "adjacent origin")

	old := level_terrain_region_at(1)
	testing.expect(t, old != nil)
	if old != nil {
		testing.expect_value(t, old.region_id, u64(0))
		testing.expect_value(t, old.heights[8 * 9 + 8], f32(5))
	}

	// Cycling returns to the original region.
	testing.expect(t, level_terrain_region_next())
	testing.expect_value(t, level_terrain_active().region_id, u64(0))

	// Removing the active region promotes the other one.
	testing.expect(t, level_terrain_region_remove(0))
	testing.expect_value(t, level_terrain_region_count(), 1)
	testing.expect_value(t, level_terrain_active().region_id, region_id)
	testing.expect(t, !level_terrain_region_remove(0), "the last region cannot be removed")
}

@(test)
terrain_regions_composite_matches_sources :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	LEVEL_DOC_VALUE.open = true
	active := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(active, 4, 1.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_set(active, 4, 4, 1.5))

	testing.expect(t, level_terrain_region_add() != 0, "add")
	// The new region starts flat at y=0; raise its origin corner.
	active = level_terrain_active()
	testing.expect(t, level_terrain_set(active, 0, 0, 2.5))

	composite := level_terrain_composite_build()
	testing.expect(t, composite != nil, "composite")
	if composite != nil {
		testing.expect_value(t, composite.cells, u32(9))
		testing.expect_value(t, composite.cell_size, f32(1))
		testing.expect(t, abs(composite.origin.x) < 1e-4 && abs(composite.origin.z) < 1e-4)
		width := int(composite.cells) + 1
		testing.expect_value(t, composite.heights[4 * width + 4], f32(1.5))
		testing.expect_value(t, composite.heights[5], f32(2.5))
	}

	// A different cell size is resampled onto the composite grid instead of being
	// dropped.
	active.cell_size = 2
	resampled := level_terrain_composite_build()
	testing.expect(t, resampled != nil, "resampled composite")
	if resampled != nil {
		testing.expect_value(t, resampled.cell_size, f32(1))
		// The new region's (0,0) sample sits at world x=5, now composite cell 5.
		testing.expect(t, abs(resampled.heights[5] - 2.5) < 1e-4)
	}
}

@(test)
terrain_regions_persist_and_sample :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	LEVEL_DOC_VALUE.open = true
	LEVEL_SERVICE_STATE_VALUE = {active = true}
	LEVEL_AUTHORING_REVISION = 0

	active := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(active, 4, 2.0, 8.0, {10, 3, 20}), "reserve")
	testing.expect(t, level_terrain_set(active, 0, 0, 9))
	testing.expect(t, level_splat_fill(&active.splat, 2))

	testing.expect(t, level_terrain_region_add() != 0, "add")
	active = level_terrain_active()
	testing.expect(t, level_terrain_set(active, 0, 0, 7))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join(
		{dir, "bf_editor_level_regions_test.blevel"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")
	testing.expect_value(t, level_terrain_region_count(), 2)

	// The added region was active at save time, so it is the active one again.
	testing.expect(t, abs(level_terrain_active().origin.x - 20) < 1e-4)
	testing.expect(t, abs(level_terrain_active().heights[0] - 7) < 1e-4)

	old := level_terrain_region_at(1)
	testing.expect(t, old != nil)
	if old != nil {
		testing.expect(t, abs(old.origin.x - 10) < 1e-4)
		testing.expect(t, abs(old.heights[0] - 9) < 1e-4)
		testing.expect_value(t, level_splat_sample(&old.splat, 0.5, 0.5), [4]f32{0, 0, 1, 0})
	}

	// The service samples both regions by world position.
	instance := rawptr(&LEVEL_SERVICE_STATE_VALUE)
	height: f32
	testing.expect(t, level_service_terrain_height_at(instance, 10, 20, &height))
	testing.expect(t, abs(height - 9) < 1e-4, "old region height")
	testing.expect(t, level_service_terrain_height_at(instance, 20, 20, &height))
	testing.expect(t, abs(height - 7) < 1e-4, "new region height")

	normal: [3]f32
	testing.expect(t, level_service_terrain_normal_at(instance, 24, 20, &normal))
	testing.expect(t, abs(normal[1] - 1) < 1e-4, "flat normal in the new region")
}
