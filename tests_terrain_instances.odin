// Pins the editor's multi-mesh publish: each authored region is pushed to its own
// renderer terrain instance (region 0 -> instance 0) and instances beyond the
// region count are cleared.

package BF_Editor_Level

import "core:sync"
import "core:testing"
import Core "../../Core"

@(private)
TEST_TERRAIN_INSTANCE_ACTIVE: [Core.TERRAIN_MAX_INSTANCES]bool

@(private)
test_terrain_instance_set_at :: proc(index: u32, desc: ^Core.Terrain_Mesh_Desc) -> bool {
	if index >= u32(Core.TERRAIN_MAX_INSTANCES) do return false
	TEST_TERRAIN_INSTANCE_ACTIVE[index] = true
	return true
}

@(private)
test_terrain_instance_clear_at :: proc(index: u32) {
	if index >= u32(Core.TERRAIN_MAX_INSTANCES) do return
	TEST_TERRAIN_INSTANCE_ACTIVE[index] = false
}

@(private)
test_terrain_instance_clear_all :: proc() {
	TEST_TERRAIN_INSTANCE_ACTIVE = {}
}

@(test)
level_sync_publishes_one_instance_per_region :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	LEVEL_DOC_VALUE = {}
	defer test_regions_cleanup()
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator
	defer {
		LEVEL.mesh_active = false
		LEVEL.mesh_signature = 0
		LEVEL.mesh_version = 0
	}

	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_terrain_reserve(&LEVEL_DOC_VALUE.terrain, 8, 1.0, 8.0, {0, 0, 0}))
	testing.expect(t, level_terrain_region_add() != 0, "second region")

	renderer: Core.Renderer_Service_ABI
	renderer.terrain_mesh_set_at = test_terrain_instance_set_at
	renderer.terrain_mesh_clear_at = test_terrain_instance_clear_at
	renderer.terrain_mesh_clear = test_terrain_instance_clear_all
	TEST_TERRAIN_INSTANCE_ACTIVE = {}

	LEVEL.mesh_active = false
	LEVEL.mesh_signature = 0
	level_sync_terrain_mesh(&renderer, true)

	testing.expect(t, TEST_TERRAIN_INSTANCE_ACTIVE[0], "region 0 -> instance 0")
	testing.expect(t, TEST_TERRAIN_INSTANCE_ACTIVE[1], "region 1 -> instance 1")
	testing.expect(t, !TEST_TERRAIN_INSTANCE_ACTIVE[2], "no instance beyond the regions")
	testing.expect(t, LEVEL.mesh_active, "document marked active")

	// Removing a region clears its instance on the next publish.
	testing.expect(t, level_terrain_region_remove(0), "remove active region")
	LEVEL.mesh_signature = 0
	level_sync_terrain_mesh(&renderer, true)
	testing.expect(t, TEST_TERRAIN_INSTANCE_ACTIVE[0], "remaining region still published")
	testing.expect(t, !TEST_TERRAIN_INSTANCE_ACTIVE[1], "removed region's instance cleared")

	// Disabling the overlay clears every instance.
	level_sync_terrain_mesh(&renderer, false)
	testing.expect(t, !TEST_TERRAIN_INSTANCE_ACTIVE[0], "all instances cleared")
	testing.expect(t, !LEVEL.mesh_active, "document marked inactive")
}
