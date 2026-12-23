// Brush output: tessellate authored convex brushes (faces, planar UVs and
// materials) and emit cooked `.bmesh`/`.bmodel` plus convex collision hulls
// (`.bcol`) through the shared cook API.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:strings"

import Core "../../Core"
import formats "../../Shared/Asset_Formats"
import cook "../../Tools/asset_cook"

@(private)
LEVEL_BRUSH_BAKE_RESULT :: struct {
	ok:             bool,
	message:        string, // owned
	mesh_path:      string, // owned
	model_path:     string, // owned
	collider_path:  string, // owned
	vertex_count:   int,
	triangle_count: int,
	hull_count:     int,
}

@(private)
level_brush_bake_result_free :: proc(
	result: ^LEVEL_BRUSH_BAKE_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	if len(result.message) > 0 do delete(result.message, allocator)
	if len(result.mesh_path) > 0 do delete(result.mesh_path, allocator)
	if len(result.model_path) > 0 do delete(result.model_path, allocator)
	if len(result.collider_path) > 0 do delete(result.collider_path, allocator)
	result^ = {}
}

@(private)
LEVEL_BRUSH_COLLIDER :: struct {
	vertices: [][3]f32,
	planes:   []formats.BCOL_Plane,
}

@(private)
level_brush_colliders_free :: proc(
	colliders: ^[dynamic]LEVEL_BRUSH_COLLIDER,
	allocator := context.allocator,
) {
	if colliders == nil do return
	for &collider in colliders^ {
		if collider.vertices != nil do delete(collider.vertices, allocator)
		if collider.planes != nil do delete(collider.planes, allocator)
	}
	delete(colliders^)
	colliders^ = nil
}

// level_brush_stairs_boxes splits a Stairs brush into its step boxes. The
// caller owns the returned slice; the boxes own no heap data.
@(private)
level_brush_stairs_boxes :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> []LEVEL_BRUSH {
	if brush == nil || brush.kind != .Stairs do return nil
	steps := int(brush.param)
	if steps < 1 do steps = 1
	if steps > 64 do steps = 64
	run := max(brush.size.x, 0.01)
	rise := max(brush.size.y, 0.01)
	depth := max(brush.size.z, 0.01)
	boxes := make([]LEVEL_BRUSH, steps, allocator)
	for step in 0 ..< steps {
		step_width := run / f32(steps)
		step_height := rise * f32(step + 1) / f32(steps)
		local_center := [3]f32 {
			-run * 0.5 + step_width * (f32(step) + 0.5),
			-rise * 0.5 + step_height * 0.5,
			0,
		}
		offset := brush_quat_rotate(brush.rotation, local_center)
		boxes[step] = LEVEL_BRUSH {
			kind     = .Box,
			position = {
				brush.position[0] + offset[0],
				brush.position[1] + offset[1],
				brush.position[2] + offset[2],
			},
			rotation = brush.rotation,
			size     = {step_width, step_height, depth},
		}
	}
	return boxes
}

@(private)
level_brush_collider_build_one :: proc(
	collider: ^LEVEL_BRUSH_COLLIDER,
	brush: ^LEVEL_BRUSH,
	allocator: mem.Allocator,
) -> bool {
	topology, topo_error := level_brush_topology(brush, allocator)
	if topo_error != .None do return false
	defer level_brush_topology_free(&topology)
	world_planes, planes_ok := level_brush_world_planes(brush, allocator)
	if !planes_ok do return false
	defer delete(world_planes, allocator)
	brush_normalize_planes(world_planes)

	collider.vertices = make([][3]f32, len(topology.vertices), allocator)
	copy(collider.vertices, topology.vertices[:])
	collider.planes = make([]formats.BCOL_Plane, len(world_planes), allocator)
	for plane, i in world_planes {
		collider.planes[i] = formats.BCOL_Plane {
			normal = plane.normal,
			distance = plane.distance,
		}
	}
	return true
}

// level_brush_colliders_build converts brushes into world-space convex hulls.
// Stairs decompose into one convex hull per step; mesh primitives use their
// local bounds as a convex approximation so baking still produces collision.
@(private)
level_brush_colliders_build :: proc(
	brushes: []LEVEL_BRUSH,
	allocator := context.allocator,
) -> (colliders: [dynamic]LEVEL_BRUSH_COLLIDER, ok: bool) {
	colliders = make([dynamic]LEVEL_BRUSH_COLLIDER, 0, len(brushes), allocator)

	for &brush in brushes {
		if brush.kind == .Stairs {
			boxes := level_brush_stairs_boxes(&brush, allocator)
			defer delete(boxes, allocator)
			for &box in boxes {
				collider: LEVEL_BRUSH_COLLIDER
				if !level_brush_collider_build_one(&collider, &box, allocator) {
					if collider.vertices != nil do delete(collider.vertices, allocator)
					if collider.planes != nil do delete(collider.planes, allocator)
					level_brush_colliders_free(&colliders, allocator)
					return nil, false
				}
				append(&colliders, collider)
			}
			continue
		}
		if level_brush_kind_is_mesh_primitive(brush.kind) {
			primitive, built := level_mesh_primitive_build(&brush, allocator)
			if !built {
				level_mesh_primitive_free(&primitive)
				level_brush_colliders_free(&colliders, allocator)
				return nil, false
			}
			size := [3]f32{
				max(primitive.bounds_max[0] - primitive.bounds_min[0], 0.01),
				max(primitive.bounds_max[1] - primitive.bounds_min[1], 0.01),
				max(primitive.bounds_max[2] - primitive.bounds_min[2], 0.01),
			}
			center := [3]f32{
				(primitive.bounds_min[0] + primitive.bounds_max[0]) * 0.5,
				(primitive.bounds_min[1] + primitive.bounds_max[1]) * 0.5,
				(primitive.bounds_min[2] + primitive.bounds_max[2]) * 0.5,
			}
			level_mesh_primitive_free(&primitive)
			box := LEVEL_BRUSH {
				kind     = .Box,
				position = level_brush_local_to_world(&brush, center),
				rotation = brush.rotation,
				size     = size,
			}
			collider: LEVEL_BRUSH_COLLIDER
			if !level_brush_collider_build_one(&collider, &box, allocator) {
				if collider.vertices != nil do delete(collider.vertices, allocator)
				if collider.planes != nil do delete(collider.planes, allocator)
				level_brush_colliders_free(&colliders, allocator)
				return nil, false
			}
			append(&colliders, collider)
			continue
		}
		if brush.kind == .Mesh {
			topology, topo_error := level_brush_topology(&brush, allocator)
			if topo_error != .None || len(topology.vertices) == 0 {
				level_brush_topology_free(&topology)
				level_brush_colliders_free(&colliders, allocator)
				return nil, false
			}
			lo := [3]f32{1e30, 1e30, 1e30}
			hi := [3]f32{-1e30, -1e30, -1e30}
			for vertex in topology.vertices {
				for axis in 0 ..< 3 {
					lo[axis] = min(lo[axis], vertex[axis])
					hi[axis] = max(hi[axis], vertex[axis])
				}
			}
			level_brush_topology_free(&topology)
			box := LEVEL_BRUSH {
				kind     = .Box,
				position = {
					(lo[0] + hi[0]) * 0.5,
					(lo[1] + hi[1]) * 0.5,
					(lo[2] + hi[2]) * 0.5,
				},
				rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
				size     = {
					max(hi[0] - lo[0], 0.01),
					max(hi[1] - lo[1], 0.01),
					max(hi[2] - lo[2], 0.01),
				},
			}
			collider: LEVEL_BRUSH_COLLIDER
			if !level_brush_collider_build_one(&collider, &box, allocator) {
				if collider.vertices != nil do delete(collider.vertices, allocator)
				if collider.planes != nil do delete(collider.planes, allocator)
				level_brush_colliders_free(&colliders, allocator)
				return nil, false
			}
			append(&colliders, collider)
			continue
		}
		collider: LEVEL_BRUSH_COLLIDER
		if !level_brush_collider_build_one(&collider, &brush, allocator) {
			if collider.vertices != nil do delete(collider.vertices, allocator)
			if collider.planes != nil do delete(collider.planes, allocator)
			level_brush_colliders_free(&colliders, allocator)
			return nil, false
		}
		append(&colliders, collider)
	}
	return colliders, len(colliders) > 0
}

@(private)
LEVEL_BRUSH_MESH_GROUP :: struct {
	material: string, // owned
	records:  [dynamic]cook.Vertex_Record,
	indices:  [dynamic]u32,
}

@(private)
LEVEL_BRUSH_MESH :: struct {
	groups:         [dynamic]LEVEL_BRUSH_MESH_GROUP,
	bounds_min:     [3]f32,
	bounds_max:     [3]f32,
	vertex_count:   int,
	triangle_count: int,
}

@(private)
level_brush_mesh_free :: proc(mesh: ^LEVEL_BRUSH_MESH, allocator := context.allocator) {
	if mesh == nil do return
	for &group in mesh.groups {
		if len(group.material) > 0 do delete(group.material, allocator)
		delete(group.records)
		delete(group.indices)
	}
	delete(mesh.groups)
	mesh^ = {}
}

@(private)
level_brush_mesh_group_index :: proc(
	mesh: ^LEVEL_BRUSH_MESH,
	material: string,
	allocator: mem.Allocator,
) -> int {
	for &group, index in mesh.groups {
		if group.material == material do return index
	}
	append(&mesh.groups, LEVEL_BRUSH_MESH_GROUP {
		material = strings.clone(material, allocator),
		records  = make([dynamic]cook.Vertex_Record, 0, 16, allocator),
		indices  = make([dynamic]u32, 0, 32, allocator),
	})
	return len(mesh.groups) - 1
}

@(private)
level_brush_mesh_expand_bounds :: proc(mesh: ^LEVEL_BRUSH_MESH, world: [3]f32) {
	if mesh.vertex_count == 0 {
		mesh.bounds_min = world
		mesh.bounds_max = world
	} else {
		for axis in 0 ..< 3 {
			mesh.bounds_min[axis] = min(mesh.bounds_min[axis], world[axis])
			mesh.bounds_max[axis] = max(mesh.bounds_max[axis], world[axis])
		}
	}
}

@(private)
level_brush_match_face_record :: proc(
	brush: ^LEVEL_BRUSH,
	world_plane: LEVEL_PLANE,
) -> (face: LEVEL_BRUSH_FACE, found: bool) {
	for &candidate in brush.faces {
		plane, plane_ok := level_brush_face_world_plane(brush, candidate)
		if plane_ok && brush_plane_match(world_plane, plane) {
			return candidate, true
		}
	}
	return {}, false
}

@(private)
level_brush_mesh_add_convex :: proc(
	mesh: ^LEVEL_BRUSH_MESH,
	brush: ^LEVEL_BRUSH,
	default_material: string,
	allocator: mem.Allocator,
) -> bool {
	topology, topo_error := level_brush_topology(brush, allocator)
	if topo_error != .None do return false
	defer level_brush_topology_free(&topology)
	world_planes, planes_ok := level_brush_world_planes(brush, allocator)
	if !planes_ok do return false
	defer delete(world_planes, allocator)
	brush_normalize_planes(world_planes)

	for face in topology.faces {
		if face.count < 3 do continue
		world_plane := world_planes[face.plane_index]
		record, have_record := level_brush_match_face_record(brush, world_plane)
		material := default_material
		if have_record && len(record.material) > 0 do material = record.material
		if len(material) == 0 do material = "default"
		group_index := level_brush_mesh_group_index(mesh, material, allocator)
		group := &mesh.groups[group_index]

		local_normal := brush_quat_inverse_rotate(brush.rotation, world_plane.normal)
		fallback_u, fallback_v := brush_plane_basis(local_normal)
		tangent_local := fallback_u
		if have_record do tangent_local = record.uv_u
		tangent_axis := brush_quat_rotate(brush.rotation, tangent_local)
		tangent_len := math.sqrt(brush_dot3(tangent_axis, tangent_axis))
		if tangent_len > 1e-6 {
			tangent_axis = {
				tangent_axis[0] / tangent_len,
				tangent_axis[1] / tangent_len,
				tangent_axis[2] / tangent_len,
			}
		} else {
			tangent_axis = brush_quat_rotate(brush.rotation, fallback_u)
		}
		tangent := [4]f32{tangent_axis[0], tangent_axis[1], tangent_axis[2], 1}

		base := u32(len(group.records))
		for k in 0 ..< face.count {
			vertex_index := topology.indices[face.first + k]
			world := topology.vertices[vertex_index]
			relative := [3]f32 {
				world[0] - brush.position[0],
				world[1] - brush.position[1],
				world[2] - brush.position[2],
			}
			local := brush_quat_inverse_rotate(brush.rotation, relative)
			uv: [2]f32
			if have_record {
				uv = level_brush_face_uv(record, local)
			} else {
				uv = {
					brush_dot3(local, fallback_u),
					brush_dot3(local, fallback_v),
				}
			}
			append(&group.records, cook.Vertex_Record {
				position = world,
				normal   = world_plane.normal,
				uv       = uv,
				tangent  = tangent,
			})
			level_brush_mesh_expand_bounds(mesh, world)
			mesh.vertex_count += 1
		}
		for i in 1 ..< face.count - 1 {
			append(&group.indices, base)
			append(&group.indices, base + u32(i))
			append(&group.indices, base + u32(i + 1))
			mesh.triangle_count += 1
		}
	}
	return true
}

@(private)
level_brush_mesh_add_mesh_primitive :: proc(
	mesh: ^LEVEL_BRUSH_MESH,
	brush: ^LEVEL_BRUSH,
	default_material: string,
	allocator: mem.Allocator,
) -> bool {
	primitive, built := level_mesh_primitive_build(brush, allocator)
	if !built {
		level_mesh_primitive_free(&primitive)
		return false
	}
	defer level_mesh_primitive_free(&primitive)
	material := len(brush.texture) > 0 ? brush.texture : default_material
	if len(material) == 0 do material = "default"
	group_index := level_brush_mesh_group_index(mesh, material, allocator)
	group := &mesh.groups[group_index]
	base := u32(len(group.records))
	for i in 0 ..< len(primitive.positions) {
		world := level_brush_local_to_world(brush, primitive.positions[i])
		normal := brush_quat_rotate(brush.rotation, primitive.normals[i])
		normal_length := math.sqrt(brush_dot3(normal, normal))
		if normal_length > 1e-6 {
			normal = {normal[0] / normal_length, normal[1] / normal_length, normal[2] / normal_length}
		}
		tangent_axis, _ := brush_plane_basis(normal)
		append(&group.records, cook.Vertex_Record {
			position = world,
			normal   = normal,
			uv       = primitive.uvs[i],
			tangent  = {tangent_axis[0], tangent_axis[1], tangent_axis[2], 1},
		})
		level_brush_mesh_expand_bounds(mesh, world)
		mesh.vertex_count += 1
	}
	for index in primitive.indices do append(&group.indices, base + index)
	mesh.triangle_count += len(primitive.indices) / 3
	return true
}

@(private)
level_brush_mesh_add_explicit :: proc(
	mesh: ^LEVEL_BRUSH_MESH,
	brush: ^LEVEL_BRUSH,
	default_material: string,
	allocator: mem.Allocator,
) -> bool {
	if len(brush.faces) == 0 do return false
	for face in brush.faces {
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 do continue
		plane, plane_ok := brush_face_local_plane(brush, face)
		if !plane_ok do return false
		material := len(face.material) > 0 ? face.material : brush.texture
		if len(material) == 0 do material = default_material
		if len(material) == 0 do material = "default"
		group_index := level_brush_mesh_group_index(mesh, material, allocator)
		group := &mesh.groups[group_index]

		normal := brush_quat_rotate(brush.rotation, plane.normal)
		normal_len := math.sqrt(brush_dot3(normal, normal))
		if normal_len > 1e-6 {
			normal = {normal[0] / normal_len, normal[1] / normal_len, normal[2] / normal_len}
		} else {
			normal = {0, 1, 0}
		}
		tangent_local := face.uv_u
		if brush_dot3(tangent_local, tangent_local) <= 1e-8 {
			tangent_local, _ = brush_plane_basis(plane.normal)
		}
		tangent_axis := brush_quat_rotate(brush.rotation, tangent_local)
		tangent_len := math.sqrt(brush_dot3(tangent_axis, tangent_axis))
		if tangent_len > 1e-6 {
			tangent_axis = {
				tangent_axis[0] / tangent_len,
				tangent_axis[1] / tangent_len,
				tangent_axis[2] / tangent_len,
			}
		}
		tangent := [4]f32{tangent_axis[0], tangent_axis[1], tangent_axis[2], 1}

		base := u32(len(group.records))
		for local in loop {
			world := level_brush_local_to_world(brush, local)
			append(&group.records, cook.Vertex_Record {
				position = world,
				normal   = normal,
				uv       = level_brush_face_uv(face, local),
				tangent  = tangent,
			})
			level_brush_mesh_expand_bounds(mesh, world)
			mesh.vertex_count += 1
		}
		for i in 1 ..< len(loop) - 1 {
			append(&group.indices, base)
			append(&group.indices, base + u32(i))
			append(&group.indices, base + u32(i + 1))
			mesh.triangle_count += 1
		}
	}
	return true
}

@(private)
level_brush_mesh_build :: proc(
	brushes: []LEVEL_BRUSH,
	allocator := context.allocator,
) -> (mesh: LEVEL_BRUSH_MESH, ok: bool) {
	mesh.groups = make([dynamic]LEVEL_BRUSH_MESH_GROUP, 0, 4, allocator)

	for &brush in brushes {
		if brush.kind == .Stairs {
			boxes := level_brush_stairs_boxes(&brush, allocator)
			defer delete(boxes, allocator)
			for &box in boxes {
				if !level_brush_mesh_add_convex(&mesh, &box, brush.texture, allocator) {
					level_brush_mesh_free(&mesh, allocator)
					return {}, false
				}
			}
			continue
		}
		if brush.kind == .Mesh {
			if !level_brush_mesh_add_explicit(&mesh, &brush, brush.texture, allocator) {
				level_brush_mesh_free(&mesh, allocator)
				return {}, false
			}
			continue
		}
		if level_brush_kind_is_mesh_primitive(brush.kind) {
			if !level_brush_mesh_add_mesh_primitive(&mesh, &brush, brush.texture, allocator) {
				level_brush_mesh_free(&mesh, allocator)
				return {}, false
			}
			continue
		}
		if !level_brush_mesh_add_convex(&mesh, &brush, brush.texture, allocator) {
			level_brush_mesh_free(&mesh, allocator)
			return {}, false
		}
	}
	if mesh.vertex_count == 0 {
		level_brush_mesh_free(&mesh, allocator)
		return {}, false
	}
	return mesh, true
}

@(private)
level_brush_bake_set_error :: proc(result: ^LEVEL_BRUSH_BAKE_RESULT, message: string, allocator: mem.Allocator) {
	result.ok = false
	if len(result.message) > 0 do delete(result.message, allocator)
	result.message = strings.clone(message, allocator)
}

// level_brush_bake converts the brushes to a cooked static mesh/model and a
// convex collision hull file. All paths are deterministic and caller-chosen;
// `mesh_source` is the asset-root-relative source recorded in the `.bmodel`.
@(private)
level_brush_bake :: proc(
	brushes: []LEVEL_BRUSH,
	mesh_path, model_path, collider_path: string,
	model_name, mesh_source: string,
	allocator := context.allocator,
) -> LEVEL_BRUSH_BAKE_RESULT {
	result: LEVEL_BRUSH_BAKE_RESULT
	old_allocator := context.allocator
	context.allocator = allocator
	defer context.allocator = old_allocator
	if len(brushes) == 0 {
		level_brush_bake_set_error(&result, "no primitives selected", allocator)
		return result
	}
	if len(mesh_path) == 0 || len(model_path) == 0 || len(collider_path) == 0 {
		level_brush_bake_set_error(&result, "mesh, model and collider paths are required", allocator)
		return result
	}

	mesh, mesh_ok := level_brush_mesh_build(brushes, allocator)
	if !mesh_ok {
		level_brush_bake_set_error(&result, "primitive geometry is empty or invalid", allocator)
		return result
	}
	defer level_brush_mesh_free(&mesh, allocator)

	colliders, colliders_ok := level_brush_colliders_build(brushes, allocator)
	if !colliders_ok {
		level_brush_bake_set_error(&result, "primitive collision conversion failed", allocator)
		return result
	}
	defer level_brush_colliders_free(&colliders, allocator)

	cook_hulls := make([]cook.Cook_Convex_Hull, len(colliders), allocator)
	defer delete(cook_hulls, allocator)
	for &collider, i in colliders {
		cook_hulls[i] = cook.Cook_Convex_Hull {
			vertices = collider.vertices,
			planes   = collider.planes,
		}
	}
	if write := cook.cook_write_bcol(collider_path, cook_hulls[:]); !write.ok {
		level_brush_bake_set_error(&result, write.message, allocator)
		return result
	}

	group_count := len(mesh.groups)
	submeshes := make([]cook.Cook_Submesh, group_count, allocator)
	defer delete(submeshes, allocator)
	model_meshes := make([]cook.Cook_Model_Mesh, group_count, allocator)
	defer delete(model_meshes, allocator)
	lod_slots := make([][1][]u32, group_count, allocator)
	defer delete(lod_slots, allocator)
	lod_errors := make([][1]f32, group_count, allocator)
	defer delete(lod_errors, allocator)
	for &group, i in mesh.groups {
		bounds := cook.compute_mesh_bounds_records(group.records[:])
		lod_slots[i][0] = group.indices[:]
		lod_errors[i][0] = 0
		submeshes[i] = cook.Cook_Submesh {
			records       = group.records[:],
			lod_indices   = lod_slots[i][:],
			lod_errors    = lod_errors[i][:],
			bounds        = bounds,
			material_name = group.material,
		}
		model_meshes[i] = cook.Cook_Model_Mesh {
			bmesh_source    = mesh_source,
			material_source = "",
			slot            = u32(i),
			lod_count       = 1,
			bounds_min      = bounds.pos_min,
			bounds_max      = bounds.pos_max,
			skin            = false,
			material_index  = cook.MATERIAL_INDEX_INVALID,
		}
	}

	ap_local: Core.Asset_Pipeline_Settings
	ap: ^Core.Asset_Pipeline_Settings
	if live := Core.asset_pipeline_settings_get(); live != nil && live.schema_version != 0 {
		ap = live
	} else {
		ap_local = Core.DEFAULT_ASSET_PIPELINE_SETTINGS
		ap = &ap_local
	}
	if write := cook.cook_write_bmesh(mesh_path, submeshes, ap, false); !write.ok {
		level_brush_bake_set_error(&result, write.message, allocator)
		return result
	}
	model_name_effective := len(model_name) > 0 ? model_name : "brushes"
	if model_ok, model_msg := cook.cook_write_bmodel(
		model_path,
		model_name_effective,
		mesh.bounds_min,
		mesh.bounds_max,
		model_meshes,
		"",
		"",
		nil,
	); !model_ok {
		level_brush_bake_set_error(&result, model_msg, allocator)
		return result
	}

	result.ok = true
	result.vertex_count = mesh.vertex_count
	result.triangle_count = mesh.triangle_count
	result.hull_count = len(colliders)
	result.message = strings.clone("ok", allocator)
	result.mesh_path = strings.clone(mesh_path, allocator)
	result.model_path = strings.clone(model_path, allocator)
	result.collider_path = strings.clone(collider_path, allocator)
	return result
}

