// BF_Editor_Level/Physics_Authoring.odin
//
// Authoring sidecar records for entity physics. `.blevel` owns the editable
// physics authoring source; Save bakes the live MapDB document (which carries
// the same records) into `.bmap`. Loading a sidecar applies its physics records
// back into the loaded MapDB document.
package BF_Editor_Level

import Core "../../Core"

LEVEL_FILE_SECTION_PHYSICS :: u32(27)
LEVEL_FILE_MAX_PHYSICS_ENTITIES :: u32(1 << 16)
LEVEL_FILE_MAX_PHYSICS_SHAPES :: u32(1 << 16)
LEVEL_FILE_MAX_PHYSICS_POINTS :: u32(1 << 20)

LEVEL_PHYSICS_ENTITY :: struct {
	entity_index: u32,
	physics:      Core.Map_DB_Physics,
	shapes:       []Core.Map_DB_Physics_Shape,
	points:       [][3]f32,
}

level_physics_entries_free :: proc(entries: ^[dynamic]LEVEL_PHYSICS_ENTITY, allocator := context.allocator) {
	if entries == nil do return
	for i in 0 ..< len(entries^) {
		entry := &entries^[i]
		Core.map_db_physics_shapes_destroy(entry.shapes, entry.points, allocator)
		entry^ = {}
	}
	delete(entries^)
	entries^ = nil
}

level_file_write_physics :: proc(w: ^LEVEL_WRITER, entries: []LEVEL_PHYSICS_ENTITY) {
	level_writer_u32(w, 1)
	level_writer_u32(w, u32(len(entries)))
	for entry in entries {
		level_writer_u32(w, entry.entity_index)
		level_writer_u8(w, entry.physics.body_type)
		level_writer_u8(w, entry.physics.flags)
		level_writer_u32(w, entry.physics.profile)
		level_writer_f32(w, entry.physics.gravity_scale)
		level_writer_f32(w, entry.physics.linear_damping)
		level_writer_f32(w, entry.physics.angular_damping)
		level_writer_f32(w, entry.physics.mass)
		level_writer_u32(w, u32(len(entry.shapes)))
		level_writer_u32(w, u32(len(entry.points)))
		for shape in entry.shapes {
			level_writer_u8(w, shape.type)
			for v in shape.local_position do level_writer_f32(w, v)
			for v in shape.local_rotation do level_writer_f32(w, v)
			for v in shape.local_scale do level_writer_f32(w, v)
			for v in shape.params do level_writer_f32(w, v)
			for v in shape.surface do level_writer_f32(w, v)
			for v in shape.filter do level_writer_u64(w, v)
			level_writer_u32(w, shape.flags)
			level_writer_u32(w, shape.point_offset)
			level_writer_u32(w, shape.point_count)
		}
		for point in entry.points {
			for v in point do level_writer_f32(w, v)
		}
	}
}

level_file_read_physics :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (entries: [dynamic]LEVEL_PHYSICS_ENTITY, ok: bool) {
	version, version_ok := level_reader_u32(r)
	if !version_ok || version != 1 do return nil, false
	entity_count, count_ok := level_reader_u32(r)
	if !count_ok || entity_count > LEVEL_FILE_MAX_PHYSICS_ENTITIES do return nil, false
	entries = make([dynamic]LEVEL_PHYSICS_ENTITY, 0, int(entity_count), allocator)
	success := false
	defer if !success do level_physics_entries_free(&entries, allocator)

	for _ in 0 ..< int(entity_count) {
		entity_index, index_ok := level_reader_u32(r)
		body_type, body_ok := level_reader_u8(r)
		flags, flags_ok := level_reader_u8(r)
		profile, profile_ok := level_reader_u32(r)
		gravity, gravity_ok := level_reader_f32(r)
		linear, linear_ok := level_reader_f32(r)
		angular, angular_ok := level_reader_f32(r)
		mass, mass_ok := level_reader_f32(r)
		shape_count, shape_ok := level_reader_u32(r)
		point_count, point_ok := level_reader_u32(r)
		if !index_ok || !body_ok || !flags_ok || !profile_ok || !gravity_ok ||
		   !linear_ok || !angular_ok || !mass_ok || !shape_ok || !point_ok {
			return nil, false
		}
		if body_type > 2 || shape_count > LEVEL_FILE_MAX_PHYSICS_SHAPES ||
		   point_count > LEVEL_FILE_MAX_PHYSICS_POINTS {
			return nil, false
		}
		entry := LEVEL_PHYSICS_ENTITY {
			entity_index = entity_index,
			physics = Core.Map_DB_Physics{
				body_type       = body_type,
				flags           = flags,
				profile         = profile,
				gravity_scale   = gravity,
				linear_damping  = linear,
				angular_damping = angular,
				mass            = mass,
				shape_count     = u16(shape_count),
				shape_offset    = 0,
			},
		}
		if shape_count > 0 do entry.shapes = make([]Core.Map_DB_Physics_Shape, int(shape_count), allocator)
		if point_count > 0 do entry.points = make([][3]f32, int(point_count), allocator)
		for si in 0 ..< int(shape_count) {
			s: Core.Map_DB_Physics_Shape
			type_value, type_ok := level_reader_u8(r)
			if !type_ok {
				Core.map_db_physics_shapes_destroy(entry.shapes, entry.points, allocator)
				return nil, false
			}
			s.type = type_value
			valid := true
			for &v in s.local_position {
				value, value_ok := level_reader_f32(r)
				if !value_ok do valid = false
				v = value
			}
			for &v in s.local_rotation {
				value, value_ok := level_reader_f32(r)
				if !value_ok do valid = false
				v = value
			}
			for &v in s.local_scale {
				value, value_ok := level_reader_f32(r)
				if !value_ok do valid = false
				v = value
			}
			for &v in s.params {
				value, value_ok := level_reader_f32(r)
				if !value_ok do valid = false
				v = value
			}
			for &v in s.surface {
				value, value_ok := level_reader_f32(r)
				if !value_ok do valid = false
				v = value
			}
			for &v in s.filter {
				value, value_ok := level_reader_u64(r)
				if !value_ok do valid = false
				v = value
			}
			flags_value, flags_value_ok := level_reader_u32(r)
			point_offset_value, point_offset_ok := level_reader_u32(r)
			point_count_value, point_count_value_ok := level_reader_u32(r)
			if !valid || !flags_value_ok || !point_offset_ok || !point_count_value_ok {
				Core.map_db_physics_shapes_destroy(entry.shapes, entry.points, allocator)
				return nil, false
			}
			s.flags = flags_value
			s.point_offset = point_offset_value
			s.point_count = point_count_value
			entry.shapes[si] = s
		}
		for pi in 0 ..< int(point_count) {
			p: [3]f32
			point_valid := true
			for &v in p {
				value, value_ok := level_reader_f32(r)
				if !value_ok do point_valid = false
				v = value
			}
			if !point_valid {
				Core.map_db_physics_shapes_destroy(entry.shapes, entry.points, allocator)
				return nil, false
			}
			entry.points[pi] = p
		}
		for s in entry.shapes {
			po := int(s.point_offset)
			pc := int(s.point_count)
			if pc < 0 || po < 0 || po + pc > int(point_count) {
				Core.map_db_physics_shapes_destroy(entry.shapes, entry.points, allocator)
				return nil, false
			}
		}
		append(&entries, entry)
	}
	success = true
	return entries, true
}

level_physics_collect_mapdb :: proc(allocator := context.allocator) -> [dynamic]LEVEL_PHYSICS_ENTITY {
	out := make([dynamic]LEVEL_PHYSICS_ENTITY, 0, 8, allocator)
	svc := EXT.mapdb
	if svc == nil || svc.has_map == nil || !svc.has_map() do return out
	if svc.roots == nil || svc.get_entity == nil do return out

	stack := make([dynamic]u32, 0, 64, allocator)
	defer delete(stack)
	children_buf := make([dynamic]u32, 0, 32, allocator)
	defer delete(children_buf)

	root_count := svc.roots(nil, 0)
	if root_count > 0 {
		if root_count > LEVEL_FILE_MAX_PHYSICS_ENTITIES do root_count = LEVEL_FILE_MAX_PHYSICS_ENTITIES
		roots := make([]u32, int(root_count), allocator)
		defer delete(roots, allocator)
		n := svc.roots(raw_data(roots), u32(len(roots)))
		for i in 0 ..< min(int(n), len(roots)) do append(&stack, roots[i])
	}

	for len(stack) > 0 {
		entity_index := pop(&stack)
		info: Core.Map_DB_Entity_Info
		if svc.get_entity(entity_index, &info).error == .None && info.has_physics {
			shapes, points := Core.map_db_physics_shapes_clone(&info, allocator)
			header := info.physics
			header.shape_offset = 0
			header.shape_count = u16(len(shapes))
			append(&out, LEVEL_PHYSICS_ENTITY {
				entity_index = entity_index,
				physics      = header,
				shapes       = shapes,
				points       = points,
			})
		}
		if svc.children == nil do continue
		child_count := svc.children(entity_index, nil, 0)
		if child_count == 0 do continue
		if child_count > LEVEL_FILE_MAX_PHYSICS_ENTITIES do continue
		resize(&children_buf, int(child_count))
		n := svc.children(entity_index, raw_data(children_buf), u32(len(children_buf)))
		for i in 0 ..< min(int(n), len(children_buf)) do append(&stack, children_buf[i])
	}
	return out
}

level_physics_apply_mapdb :: proc(entries: []LEVEL_PHYSICS_ENTITY) {
	svc := EXT.mapdb
	if svc == nil || svc.set_entity_physics == nil do return
	for entry in entries {
		shapes_ptr: [^]Core.Map_DB_Physics_Shape
		if len(entry.shapes) > 0 do shapes_ptr = raw_data(entry.shapes)
		points_ptr: [^][3]f32
		if len(entry.points) > 0 do points_ptr = raw_data(entry.points)
		_ = svc.set_entity_physics(
			entry.entity_index,
			entry.physics,
			shapes_ptr,
			u32(len(entry.shapes)),
			points_ptr,
			u32(len(entry.points)),
		)
	}
}
