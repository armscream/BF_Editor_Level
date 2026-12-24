// Socket authoring data model. A socket is an editor-owned named frame attached
// to an authoring object (brush, spline, generator or prefab instance, or the
// world when owner is invalid). Connection rules are GUI-free so validation,
// tests and future PCG assembly share one compatibility check.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_SOCKET_OVERLAY_CAP :: 4096

LEVEL_SOCKET :: struct {
	id:               CoreEditor.Level_Object_ID,
	owner:            CoreEditor.Level_Object_ID, // authoring object id; invalid = world
	name:             string, // owned
	preview_mesh:     string, // owned .bmodel/.bmesh shown at the socket in the editor
	position:         [3]f32,
	rotation:         quaternion128,
	scale:            [3]f32,
	category:         string, // owned single category token
	tags:             string, // owned comma/semicolon/space separated tags
	accept_tags:      string, // owned accepted categories/tags; empty accepts any
	reject_tags:      string, // owned rejected categories/tags
	max_connections:  u32, // 0 = unlimited
	angle_limit_deg:  f32, // 0 = unlimited; forward axes must oppose within this angle
	scale_min:        f32, // <= 0 disables the lower bound
	scale_max:        f32, // <= 0 disables the upper bound
}

LEVEL_SOCKET_CONNECTION :: enum u8 {
	Ok,
	Same_Socket,
	Self_Owner,
	Connection_Limit,
	Rule_Rejected,
	Rule_Not_Accepted,
	Orientation_Limit,
	Scale_Limit,
}

LEVEL_SOCKET_RUNTIME :: struct {
	show_frames:    bool,
	overlay_active: bool,
}

LEVEL_SOCKET_STATE_VALUE: LEVEL_SOCKET_RUNTIME

@(private)
LEVEL_SOCKET_OVERLAY_VERTS: [LEVEL_SOCKET_OVERLAY_CAP]Core.Overlay_Line_Vertex

@(private)
level_socket_state_ensure :: proc() {
	if LEVEL_SOCKET_STATE_VALUE == {} {
		LEVEL_SOCKET_STATE_VALUE.show_frames = true
	}
}

level_socket_default :: proc(
	id: CoreEditor.Level_Object_ID,
	owner: CoreEditor.Level_Object_ID,
	name: string,
	position: [3]f32,
	allocator := context.allocator,
) -> LEVEL_SOCKET {
	out := LEVEL_SOCKET {
		id       = id,
		owner    = owner,
		position = position,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
		scale_min = 0.01,
		scale_max = 1000,
	}
	if len(name) > 0 do out.name = strings.clone(name, allocator)
	return out
}

@(private)
level_socket_free :: proc(socket: ^LEVEL_SOCKET, allocator := context.allocator) {
	if socket == nil do return
	if len(socket.name) > 0 do delete(socket.name, allocator)
	if len(socket.preview_mesh) > 0 do delete(socket.preview_mesh, allocator)
	if len(socket.category) > 0 do delete(socket.category, allocator)
	if len(socket.tags) > 0 do delete(socket.tags, allocator)
	if len(socket.accept_tags) > 0 do delete(socket.accept_tags, allocator)
	if len(socket.reject_tags) > 0 do delete(socket.reject_tags, allocator)
	socket^ = {}
}

@(private)
level_socket_clone :: proc(src: ^LEVEL_SOCKET, allocator := context.allocator) -> LEVEL_SOCKET {
	out := src^
	out.name = ""
	out.preview_mesh = ""
	out.category = ""
	out.tags = ""
	out.accept_tags = ""
	out.reject_tags = ""
	if len(src.name) > 0 do out.name = strings.clone(src.name, allocator)
	if len(src.preview_mesh) > 0 do out.preview_mesh = strings.clone(src.preview_mesh, allocator)
	if len(src.category) > 0 do out.category = strings.clone(src.category, allocator)
	if len(src.tags) > 0 do out.tags = strings.clone(src.tags, allocator)
	if len(src.accept_tags) > 0 do out.accept_tags = strings.clone(src.accept_tags, allocator)
	if len(src.reject_tags) > 0 do out.reject_tags = strings.clone(src.reject_tags, allocator)
	return out
}

@(private)
level_socket_clear :: proc(sockets: ^[dynamic]LEVEL_SOCKET, allocator := context.allocator) {
	if sockets == nil do return
	for &socket in sockets^ do level_socket_free(&socket, allocator)
	if sockets^ != nil do delete(sockets^)
	sockets^ = nil
}

@(private)
level_socket_index_by_id :: proc(
	sockets: ^[dynamic]LEVEL_SOCKET,
	id: CoreEditor.Level_Object_ID,
) -> int {
	if sockets == nil || id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &socket, i in sockets^ {
		if socket.id == id do return i
	}
	return -1
}

level_socket_find :: proc(id: CoreEditor.Level_Object_ID) -> ^LEVEL_SOCKET {
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, id)
	if index < 0 do return nil
	return &LEVEL_DOC_VALUE.sockets[index]
}

level_socket_count :: proc() -> int {
	return len(LEVEL_DOC_VALUE.sockets)
}

@(private)
level_socket_add_default :: proc(
	owner: CoreEditor.Level_Object_ID,
	name: string,
	position: [3]f32,
	allocator := EXT.allocator,
) -> int {
	sockets := &LEVEL_DOC_VALUE.sockets
	if sockets^ == nil do sockets^ = make([dynamic]LEVEL_SOCKET, 0, 4, allocator)
	id := level_id_next()
	append(sockets, level_socket_default(id, owner, name, position, allocator))
	level_touch_authoring()
	return len(sockets^) - 1
}

@(private)
level_socket_insert_copy :: proc(
	sockets: ^[dynamic]LEVEL_SOCKET,
	index: int,
	src: ^LEVEL_SOCKET,
	allocator := context.allocator,
) -> bool {
	if sockets == nil || src == nil || index < 0 do return false
	if sockets^ == nil do sockets^ = make([dynamic]LEVEL_SOCKET, 0, 4, allocator)
	insert_index := min(index, len(sockets^))
	append(sockets, LEVEL_SOCKET{})
	for i := len(sockets^) - 1; i > insert_index; i -= 1 {
		sockets^[i] = sockets^[i - 1]
	}
	sockets^[insert_index] = level_socket_clone(src, allocator)
	level_touch_authoring()
	return true
}

@(private)
level_socket_remove_at :: proc(
	sockets: ^[dynamic]LEVEL_SOCKET,
	index: int,
	allocator := context.allocator,
) -> bool {
	if sockets == nil || index < 0 || index >= len(sockets^) do return false
	level_socket_free(&sockets^[index], allocator)
	ordered_remove(sockets, index)
	level_touch_authoring()
	return true
}

@(private)
level_socket_replace_with_clone :: proc(
	id: CoreEditor.Level_Object_ID,
	source: ^LEVEL_SOCKET,
) -> bool {
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, id)
	if index < 0 do return false
	level_socket_free(&LEVEL_DOC_VALUE.sockets[index], EXT.allocator)
	LEVEL_DOC_VALUE.sockets[index] = level_socket_clone(source, EXT.allocator)
	level_touch_authoring()
	return true
}

@(private)
level_socket_signature :: proc() -> u64 {
	sig := u64(len(LEVEL_DOC_VALUE.sockets))
	for &socket in LEVEL_DOC_VALUE.sockets {
		sig = sig * 0x100_0000_01B3 ~ u64(socket.id)
		sig = sig * 0x100_0000_01B3 ~ u64(socket.owner)
	}
	return sig
}

@(private)
level_socket_selection_valid :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, id) >= 0 &&
		level_layer_object_selectable(id)
}

@(private)
level_socket_selection_clear :: proc() {
	CoreEditor.editor_selection_clear_primary(&LEVEL.selected_socket_id)
}

@(private)
level_socket_selection_set :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_set_primary(
		&LEVEL.selected_socket_id, id, level_socket_selection_valid,
	)
}

@(private)
level_socket_selection_prune :: proc() {
	CoreEditor.editor_selection_prune_primary(
		&LEVEL.selected_socket_id, level_socket_selection_valid,
	)
}

// level_socket_owner_exists reports whether `owner` names a live authoring
// object. The invalid id means a world socket and is always valid.
level_socket_owner_exists :: proc(owner: CoreEditor.Level_Object_ID) -> bool {
	if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID do return true
	if level_brush_index_by_id(owner) >= 0 do return true
	if level_spline_index_by_id(owner) >= 0 do return true
	if level_pcg_generator_index_by_id(owner) >= 0 do return true
	if level_prefab_instance_index_by_id(owner) >= 0 do return true
	return false
}

@(private)
level_socket_owner_transform :: proc(owner: CoreEditor.Level_Object_ID) -> (mth.Mat4, bool) {
	if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return mth.MAT4_IDENTITY, true
	}
	if index := level_brush_index_by_id(owner); index >= 0 {
		brush := &LEVEL_DOC_VALUE.surface.brushes[index]
		return mth.mat4_from_trs(brush.position, brush.rotation, {1, 1, 1}), true
	}
	if index := level_spline_index_by_id(owner); index >= 0 {
		spline := &LEVEL_DOC_VALUE.splines[index]
		return mth.mat4_from_trs(spline.position, spline.rotation, {1, 1, 1}), true
	}
	if index := level_pcg_generator_index_by_id(owner); index >= 0 {
		generator := &LEVEL_DOC_VALUE.generators[index]
		position: [3]f32
		if generator.have_bounds || level_pcg_bounds_uses_transform(generator) {
			world := level_pcg_bounds_world_aabb(generator)
			extent := mth.vec3_sub(world.max, world.min)
			position = {
				world.min.x + extent[0] * 0.5,
				world.min.y + extent[1] * 0.5,
				world.min.z + extent[2] * 0.5,
			}
		}
		return mth.mat4_from_trs(position, quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}), true
	}
	if index := level_prefab_instance_index_by_id(owner); index >= 0 {
		transform := LEVEL_DOC_VALUE.prefabs[index].transform
		return mth.mat4_from_trs(transform.position, transform.rotation, transform.scale), true
	}
	return mth.MAT4_IDENTITY, false
}

// level_socket_brush_anchor returns the world-space point on a brush where a new
// socket attaches: the geometry centre projected onto the visible surface from
// the viewport camera when possible.
@(private)
level_socket_brush_anchor :: proc(brush: ^LEVEL_BRUSH) -> ([3]f32, bool) {
	if brush == nil do return {}, false
	center: [3]f32
	have_center := false
	topology, topo_error := level_brush_topology(brush, context.temp_allocator)
	if topo_error == .None {
		defer level_brush_topology_free(&topology)
		if len(topology.vertices) > 0 {
			lo := [3]f32{1e30, 1e30, 1e30}
			hi := [3]f32{-1e30, -1e30, -1e30}
			for vertex in topology.vertices {
				for axis in 0 ..< 3 {
					lo[axis] = min(lo[axis], vertex[axis])
					hi[axis] = max(hi[axis], vertex[axis])
				}
			}
			center = {(lo[0] + hi[0]) * 0.5, (lo[1] + hi[1]) * 0.5, (lo[2] + hi[2]) * 0.5}
			have_center = true
		}
	}
	if !have_center && level_brush_kind_is_mesh_primitive(brush.kind) {
		if lo, hi, bounds_ok := level_brush_mesh_primitive_world_bounds(
			brush, context.temp_allocator,
		); bounds_ok {
			center = {(lo[0] + hi[0]) * 0.5, (lo[1] + hi[1]) * 0.5, (lo[2] + hi[2]) * 0.5}
			have_center = true
		}
	}
	if !have_center {
		centroid: [3]f32
		centroid_count := 0
		for face in brush.faces {
			face_center, face_ok := level_brush_face_centroid(brush, face)
			if !face_ok do continue
			for axis in 0 ..< 3 do centroid[axis] += face_center[axis]
			centroid_count += 1
		}
		if centroid_count > 0 {
			scale := 1.0 / f32(centroid_count)
			center = {centroid[0] * scale, centroid[1] * scale, centroid[2] * scale}
			have_center = true
		}
	}
	if !have_center do center = brush.position

	if ep := EXT.ep; ep != nil && ep.get_camera_pose != nil {
		camera_position, camera_target: [3]f32
		if ep.get_camera_pose(ep.instance, &camera_position, &camera_target) {
			to_center := [3]f32 {
				center[0] - camera_position[0],
				center[1] - camera_position[1],
				center[2] - camera_position[2],
			}
			length := mth.vec3_len(to_center)
			if length > 1e-4 {
				direction := [3]f32 {
					to_center[0] / length,
					to_center[1] / length,
					to_center[2] / length,
				}
				if distance, hit_ok := level_brush_ray_intersect(
					brush, camera_position, direction, 0, context.temp_allocator,
				); hit_ok && distance > 0 {
					return {
						camera_position[0] + direction[0] * distance,
						camera_position[1] + direction[1] * distance,
						camera_position[2] + direction[2] * distance,
					}, true
				}
			}
		}
	}
	return center, true
}

// level_socket_owner_anchor_world returns the world-space point a new socket
// should attach to: the owner's authored mesh when available, else its
// placement.
@(private)
level_socket_owner_anchor_world :: proc(owner: CoreEditor.Level_Object_ID) -> ([3]f32, bool) {
	if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID do return {}, false
	if index := level_brush_index_by_id(owner); index >= 0 {
		return level_socket_brush_anchor(&LEVEL_DOC_VALUE.surface.brushes[index])
	}
	if index := level_spline_index_by_id(owner); index >= 0 {
		spline := &LEVEL_DOC_VALUE.splines[index]
		if len(spline.points) > 0 {
			return level_spline_sample_at(spline, 0.5).position, true
		}
		return spline.position, true
	}
	if index := level_pcg_generator_index_by_id(owner); index >= 0 {
		generator := &LEVEL_DOC_VALUE.generators[index]
		if generator.have_bounds || level_pcg_bounds_uses_transform(generator) {
			world := level_pcg_bounds_world_aabb(generator)
			if level_pcg_bounds_local_valid(world) {
				return {
					(world.min.x + world.max.x) * 0.5,
					(world.min.y + world.max.y) * 0.5,
					(world.min.z + world.max.z) * 0.5,
				}, true
			}
		}
		return generator.transform.position, true
	}
	if index := level_prefab_instance_index_by_id(owner); index >= 0 {
		return LEVEL_DOC_VALUE.prefabs[index].transform.position, true
	}
	return {}, false
}

// level_socket_attach_position returns the owner-local position for a newly
// added socket: the owner's mesh anchor converted out of world space. World
// sockets and owners that fail to resolve land in front of the viewport camera.
@(private)
level_socket_attach_position :: proc(owner: CoreEditor.Level_Object_ID) -> [3]f32 {
	world_point: [3]f32
	anchor_ok := false
	if owner != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		world_point, anchor_ok = level_socket_owner_anchor_world(owner)
	}
	if !anchor_ok {
		if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID {
			return level_viewport_placement_position()
		}
		world_point = level_viewport_placement_position()
	}
	if owner == CoreEditor.LEVEL_OBJECT_ID_INVALID do return world_point
	owner_world, owner_ok := level_socket_owner_transform(owner)
	if !owner_ok do return world_point
	inverse, inverse_ok := mth.mat4_inverse(owner_world)
	if !inverse_ok do return world_point
	return mth.mat4_transform_point(inverse, world_point)
}

// level_socket_world_transform composes the socket's local transform with its
// owner's world transform. World/unowned sockets use the local transform.
level_socket_world_transform :: proc(socket: ^LEVEL_SOCKET) -> (world: mth.Mat4, ok: bool) {
	if socket == nil do return mth.MAT4_IDENTITY, false
	owner_world, owner_ok := level_socket_owner_transform(socket.owner)
	if !owner_ok do return mth.MAT4_IDENTITY, false
	local := mth.mat4_from_trs(socket.position, socket.rotation, socket.scale)
	return mth.mat4_mul(owner_world, local), true
}

level_socket_world_position :: proc(socket: ^LEVEL_SOCKET) -> ([3]f32, bool) {
	world, ok := level_socket_world_transform(socket)
	if !ok do return {}, false
	return {world[12], world[13], world[14]}, true
}

// level_socket_snap_adjust aligns the nearest moved brush vertex with a visible
// socket world position within `radius`, skipping sockets owned by the selection.
level_socket_snap_adjust :: proc(
	surface: ^LEVEL_SURFACE,
	selected_ids: []CoreEditor.Level_Object_ID,
	radius: f32,
	allocator := context.allocator,
) -> (adjust: [3]f32, socket_id: CoreEditor.Level_Object_ID, ok: bool) {
	if surface == nil || len(selected_ids) == 0 || !(radius > 0) do return {}, 0, false

	moved := make([dynamic][3]f32, 0, 32, allocator)
	defer delete(moved)
	for &brush in surface.brushes {
		if brush.hidden || !level_layer_object_visible(brush.id) do continue
		if !level_brush_id_selected(selected_ids, brush.id) do continue
		topology, topology_error := level_brush_topology(&brush, allocator)
		if topology_error != .None {
			level_brush_topology_free(&topology)
			continue
		}
		for vertex in topology.vertices do append(&moved, vertex)
		level_brush_topology_free(&topology)
	}
	if len(moved) == 0 do return {}, 0, false

	best := radius * radius
	for &socket in LEVEL_DOC_VALUE.sockets {
		if !level_layer_object_visible(socket.id) do continue
		if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			if level_brush_id_selected(selected_ids, socket.owner) do continue
			if !level_layer_object_visible(socket.owner) do continue
		}
		position, position_ok := level_socket_world_position(&socket)
		if !position_ok do continue
		for vertex in moved {
			dx := position[0] - vertex[0]
			dy := position[1] - vertex[1]
			dz := position[2] - vertex[2]
			dist_sq := dx * dx + dy * dy + dz * dz
			if dist_sq > best do continue
			best = dist_sq
			adjust = {dx, dy, dz}
			socket_id = socket.id
			ok = true
		}
	}
	return
}

// level_socket_snap_point_adjust aligns one world point with the nearest visible
// socket position within radius, skipping sockets owned by excluded objects.
@(private)
level_socket_id_in_list :: proc(
	ids: []CoreEditor.Level_Object_ID,
	id: CoreEditor.Level_Object_ID,
) -> bool {
	for candidate in ids {
		if candidate == id do return true
	}
	return false
}

level_socket_snap_point_adjust :: proc(
	point: [3]f32,
	exclude_owners: []CoreEditor.Level_Object_ID,
	radius: f32,
) -> (adjust: [3]f32, socket_id: CoreEditor.Level_Object_ID, ok: bool) {
	if !(radius > 0) do return {}, 0, false
	best := radius * radius
	for &socket in LEVEL_DOC_VALUE.sockets {
		if !level_layer_object_visible(socket.id) do continue
		if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			if level_socket_id_in_list(exclude_owners, socket.owner) do continue
			if !level_layer_object_visible(socket.owner) do continue
		}
		position, position_ok := level_socket_world_position(&socket)
		if !position_ok do continue
		dx := position[0] - point[0]
		dy := position[1] - point[1]
		dz := position[2] - point[2]
		dist_sq := dx * dx + dy * dy + dz * dz
		if dist_sq > best do continue
		best = dist_sq
		adjust = {dx, dy, dz}
		socket_id = socket.id
		ok = true
	}
	return
}

// level_socket_world_axis returns the socket's normalized local X/Y/Z axis
// (axis 0/1/2) transformed into world space.
level_socket_world_axis :: proc(socket: ^LEVEL_SOCKET, axis: int) -> ([3]f32, bool) {
	world, ok := level_socket_world_transform(socket)
	if !ok || axis < 0 || axis > 2 do return {}, false
	offset := axis * 4
	vec := mth.vec3_norm({world[offset], world[offset + 1], world[offset + 2]})
	return vec, true
}

@(private)
level_socket_tokens_foreach :: proc(
	text: string,
	user: rawptr,
	visit: proc(user: rawptr, token: string) -> bool,
) -> bool {
	start := -1
	for i := 0; i <= len(text); i += 1 {
		delimiter := i == len(text)
		if !delimiter {
			c := text[i]
			delimiter = c == ',' || c == ';' || c == ' ' || c == '\t' || c == '\r' || c == '\n'
		}
		if delimiter {
			if start >= 0 {
				token := strings.trim_space(text[start:i])
				if len(token) > 0 && !visit(user, token) do return false
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	return true
}

@(private)
LEVEL_SOCKET_TOKEN_MATCH :: struct {
	token: string,
	found: bool,
}

@(private)
level_socket_token_matches_rule :: proc(user: rawptr, token: string) -> bool {
	ctx := cast(^LEVEL_SOCKET_TOKEN_MATCH)user
	if strings.equal_fold(token, ctx.token) {
		ctx.found = true
		return false
	}
	return true
}

@(private)
level_socket_rule_has_token :: proc(rule, token: string) -> bool {
	ctx := LEVEL_SOCKET_TOKEN_MATCH{token = token}
	_ = level_socket_tokens_foreach(rule, &ctx, level_socket_token_matches_rule)
	return ctx.found
}

@(private)
LEVEL_SOCKET_RULE_CHECK :: struct {
	rule:  string,
	match: bool,
}

@(private)
level_socket_rule_check_token :: proc(user: rawptr, token: string) -> bool {
	ctx := cast(^LEVEL_SOCKET_RULE_CHECK)user
	if len(token) > 0 && level_socket_rule_has_token(ctx.rule, token) {
		ctx.match = true
		return false
	}
	return true
}

// level_socket_rule_matches reports whether `rule` names the other socket's
// category or any of its tags.
@(private)
level_socket_rule_matches :: proc(rule: string, other: ^LEVEL_SOCKET) -> bool {
	if len(rule) == 0 || other == nil do return false
	ctx := LEVEL_SOCKET_RULE_CHECK{rule = rule}
	if len(other.category) > 0 && level_socket_rule_has_token(rule, other.category) {
		return true
	}
	_ = level_socket_tokens_foreach(other.tags, &ctx, level_socket_rule_check_token)
	return ctx.match
}

level_socket_self_valid :: proc(socket: ^LEVEL_SOCKET) -> bool {
	if socket == nil do return false
	for axis in 0 ..< 3 {
		s := socket.scale[axis]
		if s != s || abs(s) <= 1e-6 do return false
		if socket.scale_min > 0 && s < socket.scale_min do return false
		if socket.scale_max > 0 && s > socket.scale_max do return false
	}
	if socket.angle_limit_deg != socket.angle_limit_deg || socket.angle_limit_deg < 0 {
		return false
	}
	return true
}

// level_socket_connection_check evaluates compatibility and connection limits.
// count_a/count_b are the caller's current connection counts for the limits.
level_socket_connection_check :: proc(
	a, b: ^LEVEL_SOCKET,
	count_a := u32(0),
	count_b := u32(0),
) -> LEVEL_SOCKET_CONNECTION {
	if a == nil || b == nil do return .Rule_Not_Accepted
	if a.id == b.id do return .Same_Socket
	if a.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID && a.owner == b.owner do return .Self_Owner
	if a.max_connections > 0 && count_a >= a.max_connections do return .Connection_Limit
	if b.max_connections > 0 && count_b >= b.max_connections do return .Connection_Limit
	if level_socket_rule_matches(a.reject_tags, b) ||
	   level_socket_rule_matches(b.reject_tags, a) {
		return .Rule_Rejected
	}
	if len(a.accept_tags) > 0 && !level_socket_rule_matches(a.accept_tags, b) {
		return .Rule_Not_Accepted
	}
	if len(b.accept_tags) > 0 && !level_socket_rule_matches(b.accept_tags, a) {
		return .Rule_Not_Accepted
	}
	if !level_socket_self_valid(a) || !level_socket_self_valid(b) do return .Scale_Limit

	limit := a.angle_limit_deg
	if limit <= 0 {
		limit = b.angle_limit_deg
	} else if b.angle_limit_deg > 0 && b.angle_limit_deg < limit {
		limit = b.angle_limit_deg
	}
	if limit > 0 {
		axis_a, ok_a := level_socket_world_axis(a, 2)
		axis_b, ok_b := level_socket_world_axis(b, 2)
		if ok_a && ok_b {
			dot := clamp(-(axis_a[0] * axis_b[0] + axis_a[1] * axis_b[1] + axis_a[2] * axis_b[2]), -1, 1)
			angle := f32(math.acos(f64(dot))) * 180 / f32(math.PI)
			if angle > limit do return .Orientation_Limit
		}
	}
	return .Ok
}

level_socket_connection_reason :: proc(result: LEVEL_SOCKET_CONNECTION) -> string {
	switch result {
	case .Ok:                return "compatible"
	case .Same_Socket:       return "cannot connect a socket to itself"
	case .Self_Owner:        return "cannot connect two sockets on the same owner"
	case .Connection_Limit:  return "connection limit reached"
	case .Rule_Rejected:     return "rejected by socket connection rules"
	case .Rule_Not_Accepted: return "category/tags not accepted by socket rules"
	case .Orientation_Limit: return "forward axes exceed the socket angle limit"
	case .Scale_Limit:       return "socket scale is outside the allowed range"
	}
	return "incompatible"
}

@(private)
level_socket_overlay_line :: proc(a, b: [3]f32, color: [4]f32, count: ^int) {
	if count^ + 2 > LEVEL_SOCKET_OVERLAY_CAP do return
	LEVEL_SOCKET_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = a, color = color}
	count^ += 1
	LEVEL_SOCKET_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = b, color = color}
	count^ += 1
}

@(private)
level_socket_world_axes :: proc(socket: ^LEVEL_SOCKET) -> (origin, x, y, z: [3]f32, ok: bool) {
	world, world_ok := level_socket_world_transform(socket)
	if !world_ok do return {}, {}, {}, {}, false
	origin = {world[12], world[13], world[14]}
	x = mth.vec3_norm({world[0], world[1], world[2]})
	y = mth.vec3_norm({world[4], world[5], world[6]})
	z = mth.vec3_norm({world[8], world[9], world[10]})
	return origin, x, y, z, true
}

@(private)
level_socket_clear_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	if LEVEL_SOCKET_STATE_VALUE.overlay_active && renderer.overlay_layer_lines_clear != nil {
		renderer.overlay_layer_lines_clear(4)
		LEVEL_SOCKET_STATE_VALUE.overlay_active = false
	}
	if LEVEL_SOCKET_PREVIEW.mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(4)
		LEVEL_SOCKET_PREVIEW.mesh_active = false
	}
}

// level_sockets_sync_overlay draws authored socket frames on overlay line layer 4
// and optional preview meshes on mesh layer 4.
@(private)
level_sockets_sync_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	level_socket_state_ensure()
	if len(LEVEL_DOC_VALUE.sockets) == 0 {
		level_socket_clear_overlay(renderer)
		return
	}
	if !LEVEL_SOCKET_STATE_VALUE.show_frames || renderer.overlay_layer_lines_set == nil {
		if LEVEL_SOCKET_STATE_VALUE.overlay_active && renderer.overlay_layer_lines_clear != nil {
			renderer.overlay_layer_lines_clear(4)
			LEVEL_SOCKET_STATE_VALUE.overlay_active = false
		}
	} else {
		count := 0
		for &socket in LEVEL_DOC_VALUE.sockets {
			if !level_layer_object_visible(socket.id) do continue
			origin, x, y, z, ok := level_socket_world_axes(&socket)
			if !ok do continue
			selected := socket.id == LEVEL.selected_socket_id
			length := f32(0.4) * (selected ? 1.35 : 1.0)
			level_socket_overlay_line(origin, origin + x * length, {1.8, 0.3, 0.3, 1}, &count)
			level_socket_overlay_line(origin, origin + y * length, {0.35, 1.6, 0.35, 1}, &count)
			level_socket_overlay_line(origin, origin + z * length, {0.35, 0.65, 1.9, 1}, &count)
			half := f32(0.06)
			level_socket_overlay_line(origin - x * half, origin + x * half, {2.2, 1.6, 0.35, 1}, &count)
			level_socket_overlay_line(origin - y * half, origin + y * half, {2.2, 1.6, 0.35, 1}, &count)
			level_socket_overlay_line(origin - z * half, origin + z * half, {2.2, 1.6, 0.35, 1}, &count)
		}
		if count > 0 {
			if renderer.overlay_layer_lines_set(4, &LEVEL_SOCKET_OVERLAY_VERTS[0], u32(count)) {
				LEVEL_SOCKET_STATE_VALUE.overlay_active = true
			}
		} else if LEVEL_SOCKET_STATE_VALUE.overlay_active &&
		          renderer.overlay_layer_lines_clear != nil {
			renderer.overlay_layer_lines_clear(4)
			LEVEL_SOCKET_STATE_VALUE.overlay_active = false
		}
	}
	level_socket_preview_sync(renderer)
}

level_socket_label :: proc(socket: ^LEVEL_SOCKET, allocator := context.temp_allocator) -> string {
	if socket == nil do return ""
	if len(socket.name) > 0 do return strings.clone(socket.name, allocator)
	return fmt.aprintf("Socket #%v", u64(socket.id), allocator = allocator)
}
