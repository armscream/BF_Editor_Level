// The editor-only Level Authoring Service: terrain sampling and revision
// reporting. These drive the vtable procs directly, so they need no service
// registry or GUI.
package BF_Editor_Level

import "core:sync"
import "core:testing"

// The service tests mutate package-level document state, so they must not run
// concurrently with each other.
@(private)
TEST_SERVICE_MUTEX: sync.Mutex

@(private)
test_level_service_free :: proc() {
	level_terrain_free(&LEVEL_DOC_VALUE.terrain, context.allocator)
	level_surface_clear(&LEVEL_DOC_VALUE.surface, context.allocator)
	LEVEL_DOC_VALUE = {}
	LEVEL_SERVICE_STATE_VALUE = {}
	LEVEL_AUTHORING_REVISION = 0
}

@(test)
test_level_service_refuses_when_closed :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	LEVEL_DOC_VALUE = {}
	LEVEL_SERVICE_STATE_VALUE = {active = true}
	defer test_level_service_free()

	height: f32
	normal: [3]f32
	weights: [4]f32
	instance := rawptr(&LEVEL_SERVICE_STATE_VALUE)
	testing.expect(t, !level_service_terrain_height_at(instance, 0, 0, &height))
	testing.expect(t, !level_service_terrain_normal_at(instance, 0, 0, &normal))
	testing.expect(t, !level_service_terrain_splat_at(instance, 0.5, 0.5, &weights))

	LEVEL_SERVICE_STATE_VALUE.active = false
	testing.expect(t, !level_service_terrain_height_at(instance, 0, 0, &height))
}

@(test)
test_level_service_samples_terrain :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	LEVEL_DOC_VALUE = {}
	LEVEL_SERVICE_STATE_VALUE = {active = true}
	LEVEL_AUTHORING_REVISION = 0
	defer test_level_service_free()

	LEVEL_DOC_VALUE.open = true
	testing.expect(
		t,
		level_terrain_reserve(&LEVEL_DOC_VALUE.terrain, 4, 2.0, 8.0, {10, 3, 20}),
		"reserve",
	)
	instance := rawptr(&LEVEL_SERVICE_STATE_VALUE)

	// The grid is flat at origin.y and starts with layer 0 covering everything.
	height: f32
	testing.expect(t, level_service_terrain_height_at(instance, 10, 20, &height))
	testing.expectf(t, abs(height - 3) < 1e-4, "height at origin, got %v", height)

	normal: [3]f32
	testing.expect(t, level_service_terrain_normal_at(instance, 10, 20, &normal))
	testing.expect(t, abs(normal[1] - 1) < 1e-4, "flat normal points up")

	weights: [4]f32
	testing.expect(t, level_service_terrain_splat_at(instance, 0.5, 0.5, &weights))
	testing.expect_value(t, weights, [4]f32{1, 0, 0, 0})

	// Out-of-range samples are refused rather than clamped silently.
	testing.expect(t, !level_service_terrain_height_at(instance, 1000, 1000, &height))
	testing.expect(t, !level_service_terrain_normal_at(instance, 1000, 1000, &normal))
}

@(test)
test_level_service_revision_moves_on_edits :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	LEVEL_DOC_VALUE = {}
	LEVEL_SERVICE_STATE_VALUE = {active = true}
	LEVEL_AUTHORING_REVISION = 0
	defer test_level_service_free()

	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_terrain_reserve(&LEVEL_DOC_VALUE.terrain, 4, 2.0, 8.0, {0, 0, 0}))
	instance := rawptr(&LEVEL_SERVICE_STATE_VALUE)

	before := level_service_revision(instance)
	testing.expect(t, level_terrain_set(&LEVEL_DOC_VALUE.terrain, 0, 0, 8))
	after := level_service_revision(instance)
	testing.expect(t, after > before, "a height edit moves the authoring revision")

	before = after
	testing.expect(t, level_splat_fill(&LEVEL_DOC_VALUE.terrain.splat, 2))
	after = level_service_revision(instance)
	testing.expect(t, after > before, "a splat edit moves the authoring revision")
}
