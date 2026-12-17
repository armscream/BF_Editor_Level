// PCG bounds authoring objects: shape + world transform, graph asset
// references/metadata, `.blevel` migration helpers, graph-change invalidation
// and drag/drop placement. Existing generator records are the same struct; the
// flat AABB fields remain as a world-space cache and as the legacy input path.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import EditorJob "../../Core/Editor_Job"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

LEVEL_PCG_BOUNDS_DEFAULT_HALF_X :: f32(8)
LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y :: f32(8)
LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z :: f32(8)

LEVEL_PCG_GRAPH_SCAN_INTERVAL_MS :: 500

@(private)
LEVEL_PCG_GRAPH_SCAN_AT: time.Tick

LEVEL_PCG_GRAPH_ASSET_INFO :: struct {
	ok:            bool,
	is_pcg:        bool,
	cycle:         bool,
	path:          string, // owned resolved/cleaned path
	source:        string, // owned project-relative source
	display_name:  string, // owned
	description:   string, // owned
	error:         string, // owned
	source_hash:   u64,
	version:       u32,
	node_count:    int,
	uses_splat_routing: bool,
	subgraphs:     [dynamic]string, // owned raw references
	dependencies:  [dynamic]string, // owned asset sources
	parameters:    [dynamic]formats.PCG_Graph_Parameter, // owned graph parameter definitions
}

@(private)
level_pcg_graph_asset_info_free :: proc(
	info: ^LEVEL_PCG_GRAPH_ASSET_INFO,
	allocator := context.allocator,
) {
	if info == nil do return
	if len(info.path) > 0 do delete(info.path, allocator)
	if len(info.source) > 0 do delete(info.source, allocator)
	if len(info.display_name) > 0 do delete(info.display_name, allocator)
	if len(info.description) > 0 do delete(info.description, allocator)
	if len(info.error) > 0 do delete(info.error, allocator)
	for value in info.subgraphs do delete(value, allocator)
	if info.subgraphs != nil do delete(info.subgraphs)
	for value in info.dependencies do delete(value, allocator)
	if info.dependencies != nil do delete(info.dependencies)
	level_pcg_parameter_defs_free(&info.parameters, allocator)
	info^ = {}
}

@(private)
level_pcg_bounds_identity_transform :: proc(position: [3]f32 = {}) -> Core.Map_DB_Transform {
	return Core.Map_DB_Transform {
		position = position,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
}

@(private)
level_pcg_bounds_scale_valid :: proc(scale: [3]f32) -> bool {
	return abs(scale.x) > 1e-5 && abs(scale.y) > 1e-5 && abs(scale.z) > 1e-5
}

@(private)
level_pcg_bounds_local_valid :: proc(bounds: mth.AABB) -> bool {
	return bounds.max.x > bounds.min.x && bounds.max.z > bounds.min.z &&
	       bounds.max.y >= bounds.min.y
}

@(private)
level_pcg_bounds_aabb_union :: proc(a, b: mth.AABB) -> mth.AABB {
	return mth.AABB {
		min = {min(a.min.x, b.min.x), min(a.min.y, b.min.y), min(a.min.z, b.min.z)},
		max = {max(a.max.x, b.max.x), max(a.max.y, b.max.y), max(a.max.z, b.max.z)},
	}
}

@(private)
level_pcg_bounds_uses_transform :: proc(record: ^LEVEL_PCG_GENERATOR) -> bool {
	if record == nil do return false
	if level_pcg_bounds_local_valid(record.local_bounds) do return true
	return record.shape != .Box
}

@(private)
level_pcg_bounds_transform_aabb :: proc(
	transform: Core.Map_DB_Transform,
	local: mth.AABB,
) -> mth.AABB {
	scale := transform.scale
	if !level_pcg_bounds_scale_valid(scale) do scale = {1, 1, 1}
	lo := [3]f32{1e30, 1e30, 1e30}
	hi := [3]f32{-1e30, -1e30, -1e30}
	for i in 0 ..< 8 {
		corner := [3]f32 {
			(i & 1) != 0 ? local.max.x : local.min.x,
			(i & 2) != 0 ? local.max.y : local.min.y,
			(i & 4) != 0 ? local.max.z : local.min.z,
		}
		offset := [3]f32{corner.x * scale.x, corner.y * scale.y, corner.z * scale.z}
		rotated := brush_quat_rotate(transform.rotation, offset)
		world := transform.position + rotated
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], world[axis])
			hi[axis] = max(hi[axis], world[axis])
		}
	}
	return mth.AABB{min = lo, max = hi}
}

@(private)
level_pcg_bounds_shape_local_aabb :: proc(record: ^LEVEL_PCG_GENERATOR) -> mth.AABB {
	base := record.local_bounds
	if !level_pcg_bounds_local_valid(base) {
		base = mth.AABB{
			min = {-LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
			max = {LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
		}
	}
	center := [3]f32{
		(base.min.x + base.max.x) * 0.5,
		(base.min.y + base.max.y) * 0.5,
		(base.min.z + base.max.z) * 0.5,
	}
	extent := [3]f32{base.max.x - base.min.x, base.max.y - base.min.y, base.max.z - base.min.z}
	switch record.shape {
	case .Box:
		return base
	case .Sphere:
		radius := record.shape_params[0]
		if !(radius > 0) do radius = max(max(extent.x, extent.y), extent.z) * 0.5
		return mth.AABB{
			min = {center.x - radius, center.y - radius, center.z - radius},
			max = {center.x + radius, center.y + radius, center.z + radius},
		}
	case .Capsule:
		radius := record.shape_params[0]
		if !(radius > 0) do radius = max(extent.x, extent.z) * 0.5
		half_height := record.shape_params[1]
		if !(half_height > 0) do half_height = max(extent.y * 0.5 - radius, radius)
		return mth.AABB{
			min = {center.x - radius, center.y - half_height, center.z - radius},
			max = {center.x + radius, center.y + half_height, center.z + radius},
		}
	case .Spline:
		return base
	case .Terrain_Region:
		return base
	}
	return base
}

@(private)
level_pcg_bounds_spline_aabb :: proc(
	record: ^LEVEL_PCG_GENERATOR,
) -> (bounds: mth.AABB, ok: bool) {
	spline_id := level_pcg_generator_input_spline_id(record)
	if spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return {}, false
	index := level_spline_index_by_id(spline_id)
	if index < 0 do return {}, false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if len(spline.points) == 0 do return {}, false
	first := level_spline_point_world(spline, spline.points[0])
	lo := first
	hi := first
	for point in spline.points {
		world := level_spline_point_world(spline, point)
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], world[axis])
			hi[axis] = max(hi[axis], world[axis])
		}
	}
	width := record.shape_params[0]
	if !(width > 0) do width = 2
	height := record.shape_params[1]
	if !(height > 0) do height = 4
	return mth.AABB{
		min = {lo.x - width, lo.y - height, lo.z - width},
		max = {hi.x + width, hi.y + height, hi.z + width},
	}, true
}

@(private)
level_pcg_bounds_terrain_aabb :: proc(
	record: ^LEVEL_PCG_GENERATOR,
) -> (bounds: mth.AABB, ok: bool) {
	terrain := &LEVEL_DOC_VALUE.terrain
	if region_id := level_pcg_generator_input_terrain_region_id(record); region_id != 0 {
		if selected := level_terrain_region_by_id(region_id); selected != nil {
			terrain = selected
		}
	}
	if terrain.cells == 0 || !(terrain.cell_size > 0) do return {}, false
	span := f32(terrain.cells) * terrain.cell_size
	margin := max(record.shape_params[2], 0)
	if margin * 2 >= span do margin = span * 0.5 - 0.001
	bounds = mth.AABB{
		min = {terrain.origin.x + margin, terrain.origin.y, terrain.origin.z + margin},
		max = {terrain.origin.x + span - margin, terrain.origin.y, terrain.origin.z + span - margin},
	}
	if len(terrain.heights) > 0 {
		lo := terrain.heights[0]
		hi := terrain.heights[0]
		for h in terrain.heights {
			lo = min(lo, h)
			hi = max(hi, h)
		}
		bounds.min.y = lo
		bounds.max.y = hi
	}
	return bounds, true
}

// level_pcg_bounds_world_aabb computes the current world AABB from the shape
// and transform, falling back to the cached bounds for legacy records.
level_pcg_bounds_world_aabb :: proc(record: ^LEVEL_PCG_GENERATOR) -> mth.AABB {
	if record == nil do return {}
	if !level_pcg_bounds_uses_transform(record) do return record.bounds
	switch record.shape {
	case .Spline:
		if bounds, ok := level_pcg_bounds_spline_aabb(record); ok do return bounds
	case .Terrain_Region:
		if bounds, ok := level_pcg_bounds_terrain_aabb(record); ok do return bounds
	case .Box, .Sphere, .Capsule:
	}
	local := level_pcg_bounds_shape_local_aabb(record)
	return level_pcg_bounds_transform_aabb(record.transform, local)
}

// level_pcg_generator_sync_bounds refreshes the cached world AABB for transform
// authored bounds. Legacy records that only set `bounds` keep their direct AABB.
@(private)
level_pcg_generator_sync_bounds :: proc(record: ^LEVEL_PCG_GENERATOR) {
	if record == nil do return
	if !level_pcg_bounds_uses_transform(record) do return
	bounds := level_pcg_bounds_world_aabb(record)
	if !level_pcg_bounds_local_valid(bounds) do return
	record.bounds = bounds
	record.have_bounds = true
}

// level_pcg_bounds_adjust_shape_handle edits the dedicated shape handle for an
// axis: box extents, sphere radius, capsule radius/half-height, spline
// width/height or terrain-region inset margin. Returns true when a handle
// changed.
level_pcg_bounds_adjust_shape_handle :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	axis: int,
	delta: f32,
) -> bool {
	if record == nil || axis < 0 || axis > 2 do return false
	switch record.shape {
	case .Box:
		if !level_pcg_bounds_local_valid(record.local_bounds) {
			level_pcg_bounds_set_shape(record, .Box)
		}
		old := record.local_bounds.max[axis]
		record.local_bounds.max[axis] = max(old + delta, record.local_bounds.min[axis] + 0.01)
		if old == record.local_bounds.max[axis] do return false
	case .Sphere:
		old := record.shape_params[0]
		record.shape_params[0] = max(old + delta, 0.01)
		if old == record.shape_params[0] do return false
	case .Capsule:
		index := min(axis, 1)
		old := record.shape_params[index]
		record.shape_params[index] = max(old + delta, index == 0 ? f32(0.01) : f32(0.01))
		if old == record.shape_params[index] do return false
	case .Spline:
		index := min(axis, 1)
		old := record.shape_params[index]
		record.shape_params[index] = max(old + delta, 0.01)
		if old == record.shape_params[index] do return false
	case .Terrain_Region:
		if axis != 0 do return false
		old := record.shape_params[2]
		record.shape_params[2] = max(old + delta, 0)
		if old == record.shape_params[2] do return false
	}
	level_pcg_generator_sync_bounds(record)
	level_touch_authoring()
	return true
}

level_pcg_bounds_handle_text :: proc(record: ^LEVEL_PCG_GENERATOR, allocator := context.temp_allocator) -> string {
	if record == nil do return ""
	switch record.shape {
	case .Box:
		return fmt.aprintf(
			"size %.2f x %.2f x %.2f",
			record.local_bounds.max.x - record.local_bounds.min.x,
			record.local_bounds.max.y - record.local_bounds.min.y,
			record.local_bounds.max.z - record.local_bounds.min.z,
			allocator = allocator,
		)
	case .Sphere:
		return fmt.aprintf("radius %.2f", record.shape_params[0], allocator = allocator)
	case .Capsule:
		return fmt.aprintf(
			"radius %.2f half-height %.2f", record.shape_params[0], record.shape_params[1],
			allocator = allocator,
		)
	case .Spline:
		return fmt.aprintf(
			"width %.2f height %.2f", record.shape_params[0], record.shape_params[1],
			allocator = allocator,
		)
	case .Terrain_Region:
		region_id := level_pcg_generator_input_terrain_region_id(record)
		return fmt.aprintf(
			"region %v inset %.2f", region_id != 0 ? region_id : u64(0), record.shape_params[2],
			allocator = allocator,
		)
	}
	return ""
}

level_pcg_bounds_shape_name :: proc(shape: LEVEL_PCG_BOUNDS_SHAPE) -> string {
	switch shape {
	case .Box:            return "Box"
	case .Sphere:         return "Sphere"
	case .Capsule:        return "Capsule"
	case .Spline:         return "Spline"
	case .Terrain_Region: return "Terrain Region"
	}
	return "Box"
}

@(private)
level_pcg_bounds_set_shape :: proc(record: ^LEVEL_PCG_GENERATOR, shape: LEVEL_PCG_BOUNDS_SHAPE) {
	if record == nil do return
	record.shape = shape
	if !level_pcg_bounds_local_valid(record.local_bounds) {
		record.local_bounds = mth.AABB{
			min = {-LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
			max = {LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
		}
	}
	if !level_pcg_bounds_scale_valid(record.transform.scale) {
		record.transform = level_pcg_bounds_identity_transform(record.transform.position)
	}
	switch shape {
	case .Sphere:
		if !(record.shape_params[0] > 0) do record.shape_params[0] = 8
	case .Capsule:
		if !(record.shape_params[0] > 0) do record.shape_params[0] = 4
		if !(record.shape_params[1] > 0) do record.shape_params[1] = 8
	case .Spline:
		if !(record.shape_params[0] > 0) do record.shape_params[0] = 2
		if !(record.shape_params[1] > 0) do record.shape_params[1] = 4
	case .Box, .Terrain_Region:
	}
	level_pcg_generator_sync_bounds(record)
}

@(private)
level_pcg_bounds_set_world_box :: proc(record: ^LEVEL_PCG_GENERATOR, world: mth.AABB) {
	if record == nil do return
	center := [3]f32{
		(world.min.x + world.max.x) * 0.5,
		(world.min.y + world.max.y) * 0.5,
		(world.min.z + world.max.z) * 0.5,
	}
	half := [3]f32{
		(world.max.x - world.min.x) * 0.5,
		(world.max.y - world.min.y) * 0.5,
		(world.max.z - world.min.z) * 0.5,
	}
	record.shape = .Box
	record.local_bounds = mth.AABB{
		min = {-half.x, -half.y, -half.z},
		max = {half.x, half.y, half.z},
	}
	record.transform = level_pcg_bounds_identity_transform(center)
	record.bounds = world
	record.have_bounds = level_pcg_bounds_local_valid(world)
}

@(private)
level_pcg_bounds_apply_default_box :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	position: [3]f32,
) {
	if record == nil do return
	record.shape = .Box
	record.shape_params = {}
	record.local_bounds = mth.AABB{
		min = {-LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, -LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
		max = {LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
	}
	// `position` is the ground/drop point; the box centre sits half its height up.
	record.transform = level_pcg_bounds_identity_transform(
		{position.x, position.y + LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, position.z},
	)
	record.preview_flags = {.Bounds, .Spacing, .Applied}
	level_pcg_generator_sync_bounds(record)
}

// level_pcg_generator_migrate_legacy upgrades a flat generator record loaded
// from an older `.blevel` (or a record that never had transform metadata).
@(private)
level_pcg_generator_migrate_legacy :: proc(record: ^LEVEL_PCG_GENERATOR) {
	if record == nil do return
	if record.graph_asset.type == .Unknown do record.graph_asset.type = .PCG_Graph
	if record.preview_flags == {} do record.preview_flags = {.Bounds, .Spacing, .Applied}
	if !level_pcg_bounds_scale_valid(record.transform.scale) {
		record.transform = level_pcg_bounds_identity_transform(record.transform.position)
	}
	if level_pcg_bounds_local_valid(record.local_bounds) do return
	if !record.have_bounds || !level_pcg_bounds_local_valid(record.bounds) do return
	world := record.bounds
	record.shape = .Box
	record.local_bounds = mth.AABB{
		min = {(world.min.x - world.max.x) * 0.5, (world.min.y - world.max.y) * 0.5, (world.min.z - world.max.z) * 0.5},
		max = {(world.max.x - world.min.x) * 0.5, (world.max.y - world.min.y) * 0.5, (world.max.z - world.min.z) * 0.5},
	}
	record.transform = level_pcg_bounds_identity_transform({
		(world.min.x + world.max.x) * 0.5,
		(world.min.y + world.max.y) * 0.5,
		(world.min.z + world.max.z) * 0.5,
	})
	level_pcg_generator_sync_bounds(record)
}

@(private)
level_pcg_bounds_parameters_equal :: proc(a, b: ^LEVEL_PCG_GENERATOR) -> bool {
	if a == nil || b == nil do return a == b
	if len(a.parameters) != len(b.parameters) do return false
	for parameter, i in a.parameters {
		other := b.parameters[i]
		if !strings.equal_fold(parameter.name, other.name) do return false
		if abs(parameter.value - other.value) > 1e-5 do return false
	}
	return true
}

@(private)
level_pcg_bounds_record_equal :: proc(a, b: ^LEVEL_PCG_GENERATOR) -> bool {
	if a == nil || b == nil do return a == b
	if a.shape != b.shape do return false
	if !level_pcg_bounds_equal(a.bounds, b.bounds) do return false
	if !level_pcg_bounds_equal(a.local_bounds, b.local_bounds) do return false
	if a.shape_params != b.shape_params do return false
	return level_pcg_transform_equal(
		a.transform.position, a.transform.rotation, a.transform.scale,
		b.transform.position, b.transform.rotation, b.transform.scale,
	)
}

@(private)
level_pcg_bounds_contains_point :: proc(record: ^LEVEL_PCG_GENERATOR, point: [3]f32) -> bool {
	if record == nil do return false
	bounds := level_pcg_bounds_uses_transform(record) ? level_pcg_bounds_world_aabb(record) : record.bounds
	if !level_pcg_bounds_local_valid(bounds) do return false
	return point.x >= bounds.min.x && point.x <= bounds.max.x &&
	       point.y >= bounds.min.y && point.y <= bounds.max.y &&
	       point.z >= bounds.min.z && point.z <= bounds.max.z
}

@(private)
level_pcg_bounds_gizmo_update :: proc(
	start: ^LEVEL_PCG_GENERATOR,
	start_pivot, delta: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
) -> (changed: bool) {
	if start == nil do return false
	if !level_pcg_bounds_uses_transform(start) {
		old_bounds := start.bounds
		start.bounds = level_pcg_generator_bounds_transform(
			old_bounds, start_pivot, delta, rotation, scale,
		)
		return !level_pcg_bounds_equal(old_bounds, start.bounds)
	}
	start_pos := start.transform.position
	offset := start_pos - start_pivot
	scaled := [3]f32{offset.x * scale.x, offset.y * scale.y, offset.z * scale.z}
	rotated := brush_quat_rotate(rotation, scaled)
	position := start_pivot + rotated + delta
	start_rotation := level_brush_quat_normalize(start.transform.rotation)
	new_rotation := level_brush_quat_normalize(mth.quat_mul(rotation, start_rotation))
	start_scale := start.transform.scale
	if !level_pcg_bounds_scale_valid(start_scale) do start_scale = {1, 1, 1}
	new_scale := [3]f32{start_scale.x * scale.x, start_scale.y * scale.y, start_scale.z * scale.z}
	old_transform := start.transform
	start.transform.position = position
	start.transform.rotation = new_rotation
	start.transform.scale = new_scale
	level_pcg_generator_sync_bounds(start)
	return old_transform.position != start.transform.position ||
	       old_transform.rotation != start.transform.rotation ||
	       old_transform.scale != start.transform.scale
}

@(private)
level_pcg_bounds_parameter_set :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	name: string,
	value: f32,
	allocator := context.allocator,
) -> int {
	if record == nil || len(name) == 0 do return -1
	if record.parameters == nil {
		record.parameters = make([dynamic]LEVEL_PCG_PARAMETER_VALUE, 0, 4, allocator)
	}
	for &parameter, i in record.parameters {
		if strings.equal_fold(parameter.name, name) {
			parameter.value = value
			level_touch_authoring()
			return i
		}
	}
	append(&record.parameters, LEVEL_PCG_PARAMETER_VALUE{
		name  = strings.clone(name, allocator),
		value = value,
	})
	level_touch_authoring()
	return len(record.parameters) - 1
}

@(private)
level_pcg_bounds_parameter_hash :: proc(record: ^LEVEL_PCG_GENERATOR) -> u64 {
	h := u64(0)
	for parameter in record.parameters {
		for c in parameter.name {
			h = level_pcg_hash_combine(h, u64(c))
		}
		h = level_pcg_hash_combine(h, u64(transmute(u32)parameter.value))
	}
	for asset in record.assets {
		for c in asset.source {
			h = level_pcg_hash_combine(h, u64(c))
		}
		for c in asset.tags {
			h = level_pcg_hash_combine(h, u64(c))
		}
		h = level_pcg_hash_combine(h, u64(transmute(u32)asset.weight))
	}
	// Socket authoring changes invalidate socket-anchored placements.
	for &socket in LEVEL_DOC_VALUE.sockets {
		h = level_pcg_hash_combine(h, u64(socket.id))
		h = level_pcg_hash_combine(h, u64(socket.id >> 64))
		for c in socket.name do h = level_pcg_hash_combine(h, u64(c))
		for axis in 0 ..< 3 {
			h = level_pcg_hash_combine(h, u64(transmute(u32)socket.position[axis]))
			h = level_pcg_hash_combine(h, u64(transmute(u32)socket.scale[axis]))
		}
		h = level_pcg_hash_combine(h, u64(transmute(u32)socket.rotation.x))
		h = level_pcg_hash_combine(h, u64(transmute(u32)socket.rotation.y))
		h = level_pcg_hash_combine(h, u64(transmute(u32)socket.rotation.z))
		h = level_pcg_hash_combine(h, u64(transmute(u32)socket.rotation.w))
	}
	return h
}

// Graph asset resolution and metadata ------------------------------------------------

@(private)
level_pcg_graph_ref_asset_type :: proc(ref: string) -> Core.Asset_Type {
	lower := strings.to_lower(ref, context.temp_allocator)
	switch {
	case strings.has_suffix(lower, ".bmodel"): return .Model
	case strings.has_suffix(lower, ".bmesh"), strings.has_suffix(lower, ".bskm"): return .Mesh
	case strings.has_suffix(lower, ".btex"): return .Texture
	case strings.has_suffix(lower, ".bmat"): return .Material
	case strings.has_suffix(lower, ".bgraph"): return .PCG_Graph
	}
	return .Unknown
}

@(private)
level_pcg_graph_asset_source :: proc(
	graph_path: string,
	allocator := context.allocator,
) -> string {
	if len(graph_path) == 0 do return ""
	if root, ok := level_project_root(allocator); ok {
		if rel, err := filepath.rel(root, graph_path, allocator); err == nil {
			if len(rel) > 0 && !strings.has_prefix(rel, "..") && !filepath.is_abs(rel) {
				delete(root, allocator)
				return rel
			}
			delete(rel, allocator)
		}
		delete(root, allocator)
	}
	if !filepath.is_abs(graph_path) {
		return Core.asset_source_normalize(graph_path, allocator)
	}
	return ""
}

@(private)
level_pcg_graph_resolve_ref :: proc(
	base_graph_path: string,
	ref: string,
	allocator := context.allocator,
) -> string {
	if len(ref) == 0 do return ""
	if filepath.is_abs(ref) {
		if os.exists(ref) do return strings.clone(ref, allocator)
		return ""
	}
	base_path := level_pcg_resolve_graph_path(base_graph_path, context.temp_allocator)
	if len(base_path) > 0 {
		if joined, err := filepath.join({filepath.dir(base_path), ref}, allocator);
		   err == nil && os.exists(joined) {
			return joined
		}
	}
	joined := level_pcg_resolve_graph_path(ref, allocator)
	if len(joined) > 0 {
		if os.exists(joined) do return joined
		delete(joined, allocator)
	}
	return ""
}

@(private)
level_pcg_graph_push_unique_string :: proc(list: ^[dynamic]string, value: string, allocator: mem.Allocator) {
	if len(value) == 0 do return
	for existing in list^ {
		if strings.equal_fold(existing, value) do return
	}
	if list^ == nil do list^ = make([dynamic]string, 0, 4, allocator)
	append(list, strings.clone(value, allocator))
}

@(private)
level_pcg_graph_set_info_error :: proc(info: ^LEVEL_PCG_GRAPH_ASSET_INFO, message: string, allocator: mem.Allocator) {
	if len(info.error) > 0 do delete(info.error, allocator)
	info.error = strings.clone(message, allocator)
}

@(private)
level_pcg_graph_info_resolve_recursive :: proc(
	graph_path: string,
	visited: ^map[string]bool,
	allocator: mem.Allocator,
) -> LEVEL_PCG_GRAPH_ASSET_INFO {
	info: LEVEL_PCG_GRAPH_ASSET_INFO
	resolved := level_pcg_resolve_graph_path(graph_path, allocator)
	if len(resolved) == 0 {
		level_pcg_graph_set_info_error(&info, "PCG graph path is empty", allocator)
		return info
	}
	info.path = resolved
	if source := level_pcg_graph_asset_source(resolved, allocator); len(source) > 0 {
		info.source = source
	}
	if visited != nil && visited[resolved] {
		info.cycle = true
		level_pcg_graph_set_info_error(&info, fmt.tprintf("Subgraph cycle detected at %s", graph_path), allocator)
		return info
	}
	if visited != nil do visited[resolved] = true
	defer if visited != nil do delete_key(visited, resolved)

	data, read_err := os.read_entire_file(resolved, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		level_pcg_graph_set_info_error(&info, fmt.tprintf("Could not read %s", resolved), allocator)
		return info
	}
	defer delete(data, allocator)
	info.uses_splat_routing = level_pcg_graph_text_uses_splat_routing(string(data))
	meta := formats.pcg_graph_metadata_parse(string(data), allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, allocator)
	info.is_pcg = meta.is_pcg
	info.ok = true
	info.source_hash = meta.source_hash
	info.version = meta.version
	info.node_count = meta.node_count
	if len(meta.display_name) > 0 {
		info.display_name = strings.clone(meta.display_name, allocator)
	} else {
		info.display_name = strings.clone(filepath.stem(graph_path), allocator)
	}
	if len(meta.description) > 0 {
		info.description = strings.clone(meta.description, allocator)
	}
	for parameter in meta.parameters {
		append(&info.parameters, level_pcg_parameter_def_clone(parameter, allocator))
	}
	if !meta.is_pcg {
		level_pcg_graph_set_info_error(&info, fmt.tprintf("%s is not a PCG graph asset", resolved), allocator)
		info.ok = false
	}
	for ref in meta.dependencies {
		level_pcg_graph_push_unique_string(&info.dependencies, ref, allocator)
		if dep_path := level_pcg_graph_resolve_ref(graph_path, ref, allocator); len(dep_path) > 0 {
			if dep_data, dep_err := os.read_entire_file(dep_path, allocator); dep_err == nil {
				dep_hash := level_pcg_hash_bytes(0x5043_4744_4550_0001, dep_data)
				info.source_hash = level_pcg_hash_combine(info.source_hash, dep_hash)
				delete(dep_data, allocator)
			}
			delete(dep_path, allocator)
		}
	}
	for ref in meta.subgraphs {
		level_pcg_graph_push_unique_string(&info.subgraphs, ref, allocator)
		child_path := level_pcg_graph_resolve_ref(graph_path, ref, allocator)
		if len(child_path) == 0 {
			level_pcg_graph_set_info_error(&info, fmt.tprintf("Missing subgraph %s", ref), allocator)
			info.ok = false
			continue
		}
		child := level_pcg_graph_info_resolve_recursive(child_path, visited, allocator)
		delete(child_path, allocator)
		info.source_hash = level_pcg_hash_combine(info.source_hash, child.source_hash)
		if child.uses_splat_routing do info.uses_splat_routing = true
		if child.cycle do info.cycle = true
		if !child.ok && len(info.error) == 0 {
			info.error = strings.clone(child.error, allocator)
		}
		if !child.ok do info.ok = false
		for dep in child.dependencies {
			level_pcg_graph_push_unique_string(&info.dependencies, dep, allocator)
		}
		for sub in child.subgraphs {
			level_pcg_graph_push_unique_string(&info.subgraphs, sub, allocator)
		}
		level_pcg_graph_asset_info_free(&child, allocator)
	}
	return info
}

@(private)
level_pcg_graph_asset_info_resolve :: proc(
	graph_path: string,
	allocator := context.allocator,
) -> LEVEL_PCG_GRAPH_ASSET_INFO {
	visited := make(map[string]bool)
	defer delete(visited)
	return level_pcg_graph_info_resolve_recursive(graph_path, &visited, allocator)
}

// level_pcg_graph_asset_register interns the graph and its declared subgraphs /
// dependencies into the Core asset DB and updates the record's persistent
// Asset_Ref. It is safe when the asset DB is not initialized.
@(private)
level_pcg_graph_asset_register :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	info: ^LEVEL_PCG_GRAPH_ASSET_INFO,
) {
	if record == nil do return
	record.graph_asset.type = .PCG_Graph
	if info == nil do return
	if info.version > 0 do record.graph_version = info.version
	db := Core.engine_asset_db()
	if !Core.asset_db_is_valid(db) || len(info.source) == 0 do return
	id := Core.asset_intern(db, .PCG_Graph, info.source)
	if id == Core.ASSET_INVALID do return
	record.graph_asset = Core.Asset_Ref{id = id, type = .PCG_Graph}
	_ = Core.asset_set_source_info(db, id, info.source_hash, info.version)

	refs := make([dynamic]Core.Asset_ID, 0, len(info.subgraphs) + len(info.dependencies))
	defer delete(refs)
	for ref in info.subgraphs {
		resolved := level_pcg_graph_resolve_ref(record.graph_path, ref, context.temp_allocator)
		if len(resolved) == 0 do continue
		source := level_pcg_graph_asset_source(resolved, context.temp_allocator)
		if len(source) == 0 do continue
		child_id := Core.asset_intern(db, .PCG_Graph, source)
		if child_id == Core.ASSET_INVALID do continue
		duplicate := false
		for existing in refs do if existing == child_id do duplicate = true
		if !duplicate do append(&refs, child_id)
	}
	for ref in info.dependencies {
		source := level_pcg_graph_asset_source(ref, context.temp_allocator)
		if len(source) == 0 do source = ref
		asset_type := level_pcg_graph_ref_asset_type(ref)
		if asset_type == .Unknown do continue
		child_id := Core.asset_intern(db, asset_type, source)
		if child_id == Core.ASSET_INVALID do continue
		duplicate := false
		for existing in refs do if existing == child_id do duplicate = true
		if !duplicate do append(&refs, child_id)
	}
	_ = Core.asset_set_refs(db, id, refs[:])
}

@(private)
level_pcg_graph_asset_sync :: proc(record: ^LEVEL_PCG_GENERATOR) -> LEVEL_PCG_GRAPH_ASSET_INFO {
	if record == nil do return {}
	info := level_pcg_graph_asset_info_resolve(record.graph_path, EXT.allocator)
	level_pcg_graph_asset_register(record, &info)
	return info
}

@(private)
level_pcg_generator_set_graph_source :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	source: string,
	allocator := context.allocator,
) {
	if record == nil do return
	level_string_own(&record.graph_path, source, allocator)
	info := level_pcg_graph_asset_sync(record)
	level_pcg_graph_asset_info_free(&info, EXT.allocator)
	level_pcg_graph_cache_clear(record.id)
	record.last_graph_hash = 0
	level_touch_authoring()
}

// Bounds placement and duplication ------------------------------------------------

@(private)
level_pcg_bounds_place_from_graph :: proc(
	graph_source: string,
	position: [3]f32,
	allow_async := true,
) -> bool {
	if len(graph_source) == 0 do return false
	if !level_doc_open() do return false
	info := level_pcg_graph_asset_info_resolve(graph_source, EXT.allocator)
	defer level_pcg_graph_asset_info_free(&info, EXT.allocator)
	if !info.ok || !info.is_pcg {
		message := len(info.error) > 0 ? info.error : "not a PCG graph asset"
		level_log(fmt.tprintf("pcg: %s\n", message), reveal = true)
		return false
	}

	// Dropping a graph onto an existing selected bounds swaps its graph.
	if len(LEVEL.selected_generator_ids) == 1 && LEVEL.selected_generator_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id); index >= 0 {
			record := &LEVEL_DOC_VALUE.generators[index]
			if level_pcg_bounds_contains_point(record, position) {
				before := level_pcg_generator_clone(record, EXT.allocator)
				level_pcg_generator_set_graph_source(record, graph_source, EXT.allocator)
				after := level_pcg_generator_clone(record, EXT.allocator)
				if level_undo_push_pcg_edit(before, after, "Assign PCG graph") {
					_ = level_pcg_evaluate_generator(record.id, allow_async)
					level_log(fmt.tprintf("pcg: assigned graph %s\n", filepath.base(graph_source)), reveal = true)
					return true
				}
			}
		}
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, EXT.allocator)
	if index < 0 do return false
	record := &LEVEL_DOC_VALUE.generators[index]
	level_string_own(&record.name, filepath.stem(graph_source), EXT.allocator)
	level_pcg_bounds_apply_default_box(record, position)
	level_pcg_generator_set_graph_source(record, graph_source, EXT.allocator)
	level_pcg_generator_set_spline_input(record, CoreEditor.LEVEL_OBJECT_ID_INVALID)
	level_pcg_selection_set(record.id)
	_ = level_undo_push_pcg_add(index)
	_ = level_pcg_evaluate_generator(record.id, allow_async)
	level_log(fmt.tprintf("pcg: placed bounds #%v from %s\n", u64(record.id), filepath.base(graph_source)), reveal = true)
	return true
}

@(private)
level_pcg_offset_generator_copy :: proc(copy: ^LEVEL_PCG_GENERATOR, suffix: string, offset_x: f32) {
	if copy == nil do return
	if len(suffix) > 0 && len(copy.name) > 0 {
		level_string_own(&copy.name, fmt.tprintf("%s%s", copy.name, suffix), EXT.allocator)
	}
	if level_pcg_bounds_uses_transform(copy) {
		copy.transform.position.x += offset_x
		level_pcg_generator_sync_bounds(copy)
	} else if copy.have_bounds {
		copy.bounds.min.x += offset_x
		copy.bounds.max.x += offset_x
	}
}

@(private)
level_pcg_duplicate_selected_generator :: proc() -> int {
	if !level_doc_open() do return -1
	level_pcg_selection_prune()
	source_indices := make([dynamic]int, 0, 4, EXT.allocator)
	defer delete(source_indices)
	for generator, index in LEVEL_DOC_VALUE.generators {
		if level_pcg_generator_is_selected(generator.id) do append(&source_indices, index)
	}
	if len(source_indices) == 0 do return -1
	clones := make([dynamic]LEVEL_PCG_GENERATOR, 0, len(source_indices), EXT.allocator)
	defer {
		for &copy in clones do level_pcg_generator_free(&copy, EXT.allocator)
		delete(clones)
	}
	new_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(source_indices), EXT.allocator)
	defer delete(new_ids)
	for source_index in source_indices {
		source := &LEVEL_DOC_VALUE.generators[source_index]
		copy := level_pcg_generator_clone(source, EXT.allocator)
		copy.id = level_id_next()
		copy.seed = source.seed + 1
		level_pcg_offset_generator_copy(&copy, " Copy", 2)
		append(&clones, copy)
		append(&new_ids, copy.id)
	}
	entries := make([]LEVEL_UNDO_PCG_ENTRY, len(source_indices), EXT.allocator)
	first_insert := -1
	inserted := 0
	for &copy, i in clones {
		insert_index := source_indices[i] + i + 1
		if !level_pcg_generator_insert_copy(
			&LEVEL_DOC_VALUE.generators, insert_index, &copy, EXT.allocator,
		) {
			continue
		}
		if first_insert < 0 do first_insert = insert_index
		entries[inserted] = LEVEL_UNDO_PCG_ENTRY {
			index     = insert_index,
			generator = level_pcg_generator_clone(&LEVEL_DOC_VALUE.generators[insert_index], EXT.allocator),
		}
		inserted += 1
	}
	if inserted == 0 {
		delete(entries, EXT.allocator)
		return -1
	}
	if inserted != len(entries) do entries = entries[:inserted]
	level_pcg_selection_clear()
	for id in new_ids do _ = level_pcg_selection_add(id)
	_ = level_undo_push_pcg_add_many(entries)
	return first_insert
}

// level_pcg_copy_selected_generators snapshots the multi-selection into the
// runtime clipboard for paste/duplicate across bounds.
level_pcg_copy_selected_generators :: proc() -> int {
	if !level_doc_open() do return 0
	level_pcg_selection_prune()
	level_pcg_state_ensure()
	level_pcg_clipboard_clear()
	clipboard := &LEVEL_PCG_STATE_VALUE.clipboard
	for &generator in LEVEL_DOC_VALUE.generators {
		if !level_pcg_generator_is_selected(generator.id) do continue
		if len(clipboard.entries) >= LEVEL_PCG_MAX_CLIPBOARD do break
		append(&clipboard.entries, level_pcg_generator_clone(&generator, EXT.allocator))
	}
	clipboard.valid = len(clipboard.entries) > 0
	clipboard.paste_count = 0
	return len(clipboard.entries)
}

level_pcg_clipboard_count :: proc() -> int {
	if !LEVEL_PCG_STATE_VALUE.clipboard.valid do return 0
	return len(LEVEL_PCG_STATE_VALUE.clipboard.entries)
}

level_pcg_paste_clipboard_generators :: proc() -> int {
	if !level_doc_open() do return 0
	level_pcg_state_ensure()
	clipboard := &LEVEL_PCG_STATE_VALUE.clipboard
	if !clipboard.valid || len(clipboard.entries) == 0 do return 0
	level_pcg_selection_prune()
	LEVEL_PCG_STATE_VALUE.clipboard.paste_count += 1
	offset := f32(2 * LEVEL_PCG_STATE_VALUE.clipboard.paste_count)
	base_index := len(LEVEL_DOC_VALUE.generators)
	clones := make([dynamic]LEVEL_PCG_GENERATOR, 0, len(clipboard.entries), EXT.allocator)
	defer {
		for &copy in clones do level_pcg_generator_free(&copy, EXT.allocator)
		delete(clones)
	}
	new_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(clipboard.entries), EXT.allocator)
	defer delete(new_ids)
	for &source in clipboard.entries {
		copy := level_pcg_generator_clone(&source, EXT.allocator)
		copy.id = level_id_next()
		level_pcg_offset_generator_copy(&copy, " Copy", offset)
		append(&clones, copy)
		append(&new_ids, copy.id)
	}
	entries := make([]LEVEL_UNDO_PCG_ENTRY, len(clones), EXT.allocator)
	inserted := 0
	for &copy, i in clones {
		insert_index := base_index + i
		if !level_pcg_generator_insert_copy(
			&LEVEL_DOC_VALUE.generators, insert_index, &copy, EXT.allocator,
		) {
			continue
		}
		entries[inserted] = LEVEL_UNDO_PCG_ENTRY {
			index     = insert_index,
			generator = level_pcg_generator_clone(&LEVEL_DOC_VALUE.generators[insert_index], EXT.allocator),
		}
		inserted += 1
	}
	if inserted == 0 {
		delete(entries, EXT.allocator)
		return 0
	}
	if inserted != len(entries) do entries = entries[:inserted]
	level_pcg_selection_clear()
	for id in new_ids do _ = level_pcg_selection_add(id)
	_ = level_undo_push_pcg_add_many(entries)
	return inserted
}

// Graph change invalidation -------------------------------------------------------

// level_pcg_refresh_graph_changes re-evaluates every bounds whose graph asset
// (or referenced subgraph) source hash changed since its last evaluation.
@(private)
level_pcg_refresh_graph_changes :: proc(allow_async := true) -> int {
	if !level_doc_open() do return 0
	level_pcg_state_ensure()
	hashes := make(map[string]u64)
	defer delete(hashes)
	refreshed := 0
	for i in 0 ..< len(LEVEL_DOC_VALUE.generators) {
		record := &LEVEL_DOC_VALUE.generators[i]
		if record.last_status == .Pending do continue
		if record.last_graph_hash == 0 && record.last_status != .Ok do continue
		if job := level_pcg_job_find(record.id); job != nil &&
		   EditorJob.editor_job_running(&job.job) {
			continue
		}
		hash, cached := hashes[record.graph_path]
		if !cached {
			info := level_pcg_graph_asset_info_resolve(record.graph_path, EXT.allocator)
			if info.ok && info.is_pcg do hash = info.source_hash
			level_pcg_graph_asset_info_free(&info, EXT.allocator)
			hashes[record.graph_path] = hash
		}
		if hash == 0 || hash == record.last_graph_hash do continue
		if level_pcg_evaluate_generator(record.id, allow_async) do refreshed += 1
	}
	return refreshed
}

@(private)
level_pcg_graph_scan_step :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if LEVEL_PCG_GRAPH_SCAN_AT == {} {
		LEVEL_PCG_GRAPH_SCAN_AT = time.tick_now()
		return
	}
	now := time.tick_now()
	if time.duration_milliseconds(time.tick_diff(LEVEL_PCG_GRAPH_SCAN_AT, now)) <
	   LEVEL_PCG_GRAPH_SCAN_INTERVAL_MS {
		return
	}
	LEVEL_PCG_GRAPH_SCAN_AT = now
	_ = level_pcg_refresh_graph_changes(true)
}

@(private)
level_pcg_graph_mark_edited :: proc(path: string) {
	if len(path) == 0 do return
	_ = path
	_ = level_pcg_refresh_graph_changes(true)
}
