// Multiple authored terrain regions in one document: add/switch/remove,
// persistence and service sampling. These mutate package-level document state, so
// they share the service-test mutex.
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
	testing.expect(t, level_terrain_region_rename(0, "North"))

	testing.expect(t, level_terrain_region_add() != 0, "add")
	active = level_terrain_active()
	testing.expect(t, level_terrain_set(active, 0, 0, 7))
	testing.expect(t, level_terrain_region_rename(0, "South"))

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
	testing.expect_value(t, level_terrain_active().name, "South")

	old := level_terrain_region_at(1)
	testing.expect(t, old != nil)
	if old != nil {
		testing.expect(t, abs(old.origin.x - 10) < 1e-4)
		testing.expect(t, abs(old.heights[0] - 9) < 1e-4)
		testing.expect_value(t, level_splat_sample(&old.splat, 0.5, 0.5), [4]f32{0, 0, 1, 0})
		testing.expect_value(t, old.name, "North")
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

@(test)
terrain_region_duplicate_rename_and_delete :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	LEVEL_DOC_VALUE.open = true
	active := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(active, 4, 2.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_set(active, 0, 0, 7))
	testing.expect(t, level_splat_fill(&active.splat, 2))
	testing.expect(t, level_terrain_region_rename(0, "Alpha"))

	new_id := level_terrain_region_duplicate(0)
	testing.expect(t, new_id != 0, "duplicate creates a region")
	testing.expect_value(t, level_terrain_region_count(), 2)
	copy_region := level_terrain_active()
	testing.expect_value(t, copy_region.region_id, new_id)
	testing.expect_value(t, copy_region.name, "Alpha Copy")
	testing.expect(t, abs(copy_region.origin.x - 10) < 1e-4, "copy sits beside the source")
	testing.expect(t, abs(copy_region.heights[0] - 7) < 1e-4, "copy keeps heights")
	testing.expect_value(t, level_splat_sample(&copy_region.splat, 0.5, 0.5), [4]f32{0, 0, 1, 0})
	// The copy owns its own buffers.
	copy_region.heights[0] = 1
	testing.expect(t, abs(level_terrain_region_at(1).heights[0] - 7) < 1e-4)

	// Deleting the active region promotes the original; deleting the last clears it.
	testing.expect(t, level_terrain_delete_active())
	testing.expect_value(t, level_terrain_region_count(), 1)
	testing.expect_value(t, level_terrain_active().name, "Alpha")
	testing.expect(t, level_terrain_delete_active())
	testing.expect_value(t, level_terrain_active().cells, u32(0))
	testing.expect(t, !level_terrain_delete_active())
}

@(test)
terrain_region_resize_resamples_heights_and_splat :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	LEVEL_DOC_VALUE.open = true
	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_splat_fill(&terrain.splat, 1))
	// A planar surface resamples exactly under bilinear filtering.
	stride := int(terrain.cells + 1)
	for z in 0 ..< stride {
		for x in 0 ..< stride {
			value := f32(x) * 2 + f32(z) * 3
			terrain.base[z * stride + x] = value
			terrain.heights[z * stride + x] = value
		}
	}

	testing.expect(t, level_terrain_region_resize(0, 8, 1.0, 12.0))
	testing.expect_value(t, terrain.cells, u32(8))
	testing.expect_value(t, terrain.height_scale, f32(12))
	// The world centre stays fixed: old centre (2,2) becomes new origin (-2,-2).
	testing.expect(t, abs(terrain.origin.x + 2) < 1e-4 && abs(terrain.origin.z + 2) < 1e-4)
	if h, ok := level_terrain_height_at(terrain, 2, 2); ok {
		testing.expect(t, abs(h - 10) < 1e-4, "planar height survives resize")
	} else {
		testing.fail_now(t, "new grid should contain the old centre")
	}
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.5, 0.5), u8(1))
	testing.expect(t, !level_terrain_region_resize(0, 0, 1.0, 12.0), "zero cells is rejected")
}
