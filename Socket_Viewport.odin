// Socket viewport authoring: picking, transform gizmo and Unreal-style preview
// mesh rendering. Sockets keep their authored owner-local transform; the gizmo
// manipulates the composed world transform and writes the local result back.
package BF_Editor_Level

import "base:runtime"
import "core:strings"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"

@(private)
LEVEL_SOCKET_PICK_PIXELS :: f32(14)

@(private)
LEVEL_SOCKET_PREVIEW_VERT_CAP :: 150000

// === Viewport picking and selection ===

@(private)
level_socket_viewport_pick :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
) -> (id: CoreEditor.Level_Object_ID, ok: bool) {
	id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	best := LEVEL_SOCKET_PICK_PIXELS * LEVEL_SOCKET_PICK_PIXELS
	for &socket in LEVEL_DOC_VALUE.sockets {
		if !level_layer_object_visible(socket.id) do continue
		if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID &&
		   !level_layer_object_visible(socket.owner) {
			continue
		}
		position, position_ok := level_socket_world_position(&socket)
		if !position_ok do continue
		sx, sy, projected := level_brush_viewport_project(position, rect, pane)
		if !projected do continue
		dx := sx - x
		dy := sy - y
		dist_sq := dx * dx + dy * dy
		if dist_sq > best do continue
		best = dist_sq
		id = socket.id
		ok = true
	}
	return
}

@(private)
level_socket_viewport_select :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	level_brush_selection_clear()
	level_spline_selection_clear()
	level_pcg_selection_clear()
	level_prefab_selection_clear()
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	if !level_socket_selection_set(id) do return false
	LEVEL.socket_fields.combo_sig = ~u64(0)
	return true
}

// === Transform gizmo ===

@(private)
LEVEL_SOCKET_VIEW_STATE :: struct {
	gizmo_published:    bool,
	gizmo_dragging:     bool,
	gizmo_pivot:        [3]f32,
	gizmo_rotation:     quaternion128,
	gizmo_scale:        [3]f32,
	start_pivot:        [3]f32,
	start_rotation:     quaternion128,
	start_scale:        [3]f32,
	owner_inverse:      mth.Mat4,
	owner_inverse_ok:   bool,
	before:             LEVEL_SOCKET,
	before_valid:       bool,
}

@(private)
LEVEL_SOCKET_VIEW: LEVEL_SOCKET_VIEW_STATE

@(private)
level_socket_gizmo_pose :: proc() -> (
	pivot: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	ok: bool,
) {
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 do return {}, {}, {}, false
	socket := &LEVEL_DOC_VALUE.sockets[index]
	world, world_ok := level_socket_world_transform(socket)
	if !world_ok do return {}, {}, {}, false
	position, quat, world_scale := mth.mat4_decompose_trs(world)
	for axis in 0 ..< 3 {
		if abs(world_scale[axis]) <= 1e-4 do world_scale[axis] = 1
	}
	return position, level_brush_quat_normalize(quat), world_scale, true
}

@(private)
level_socket_gizmo_release :: proc() {
	ep := EXT.ep
	if LEVEL_SOCKET_VIEW.gizmo_published && ep != nil && ep.clear_gizmo_object != nil {
		ep.clear_gizmo_object(ep.instance)
	}
	LEVEL_SOCKET_VIEW.gizmo_published = false
	LEVEL_SOCKET_VIEW.gizmo_dragging = false
	if LEVEL_SOCKET_VIEW.before_valid {
		level_socket_free(&LEVEL_SOCKET_VIEW.before, EXT.allocator)
		LEVEL_SOCKET_VIEW.before = {}
		LEVEL_SOCKET_VIEW.before_valid = false
	}
}

@(private)
level_socket_gizmo_begin :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 do return
	socket := &LEVEL_DOC_VALUE.sockets[index]
	LEVEL_SOCKET_VIEW.gizmo_dragging = true
	if LEVEL_SOCKET_VIEW.before_valid {
		level_socket_free(&LEVEL_SOCKET_VIEW.before, EXT.allocator)
	}
	LEVEL_SOCKET_VIEW.before = level_socket_clone(socket, EXT.allocator)
	LEVEL_SOCKET_VIEW.before_valid = true
	LEVEL_SOCKET_VIEW.start_pivot = LEVEL_SOCKET_VIEW.gizmo_pivot
	LEVEL_SOCKET_VIEW.start_rotation = LEVEL_SOCKET_VIEW.gizmo_rotation
	LEVEL_SOCKET_VIEW.start_scale = LEVEL_SOCKET_VIEW.gizmo_scale
	for axis in 0 ..< 3 {
		if abs(LEVEL_SOCKET_VIEW.start_scale[axis]) <= 1e-4 do LEVEL_SOCKET_VIEW.start_scale[axis] = 1
	}
	LEVEL_SOCKET_VIEW.owner_inverse = mth.MAT4_IDENTITY
	LEVEL_SOCKET_VIEW.owner_inverse_ok = false
	if owner_world, owner_ok := level_socket_owner_transform(socket.owner); owner_ok {
		if inverse, inv_ok := mth.mat4_inverse(owner_world); inv_ok {
			LEVEL_SOCKET_VIEW.owner_inverse = inverse
			LEVEL_SOCKET_VIEW.owner_inverse_ok = true
		}
	}
}

@(private)
level_socket_gizmo_update :: proc "c" (user: rawptr, state: ^CoreUI.UI_Gizmo3D_State) {
	context = runtime.default_context()
	_ = user
	if state == nil || !LEVEL_SOCKET_VIEW.before_valid do return
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL_SOCKET_VIEW.before.id)
	if index < 0 do return
	socket := &LEVEL_DOC_VALUE.sockets[index]

	delta: [3]f32
	for axis in 0 ..< 3 {
		delta[axis] = state.position[axis] - LEVEL_SOCKET_VIEW.start_pivot[axis]
	}
	rotation_delta := level_brush_quat_normalize(
		mth.quat_mul(state.rotation, mth.quat_conjugate(LEVEL_SOCKET_VIEW.start_rotation)),
	)
	factor: [3]f32
	for axis in 0 ..< 3 {
		base := LEVEL_SOCKET_VIEW.start_scale[axis]
		if abs(base) <= 1e-4 do base = 1
		f := state.scale[axis] / base
		if !(f > 0) || f != f do f = 1
		if abs(f - 1) < 1e-6 do f = 1
		factor[axis] = max(f, 1e-4)
	}
	world_position := [3]f32 {
		LEVEL_SOCKET_VIEW.start_pivot[0] + delta[0],
		LEVEL_SOCKET_VIEW.start_pivot[1] + delta[1],
		LEVEL_SOCKET_VIEW.start_pivot[2] + delta[2],
	}
	world_rotation := level_brush_quat_normalize(
		mth.quat_mul(rotation_delta, LEVEL_SOCKET_VIEW.start_rotation),
	)
	world_scale := [3]f32 {
		LEVEL_SOCKET_VIEW.start_scale[0] * factor[0],
		LEVEL_SOCKET_VIEW.start_scale[1] * factor[1],
		LEVEL_SOCKET_VIEW.start_scale[2] * factor[2],
	}
	world := mth.mat4_from_trs(world_position, world_rotation, world_scale)
	local := world
	if LEVEL_SOCKET_VIEW.owner_inverse_ok {
		local = mth.mat4_mul(LEVEL_SOCKET_VIEW.owner_inverse, world)
	}
	position, quat, scale := mth.mat4_decompose_trs(local)
	socket.position = position
	socket.rotation = level_brush_quat_normalize(quat)
	socket.scale = scale
	level_touch_authoring()
}

@(private)
level_socket_gizmo_end :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL_SOCKET_VIEW.gizmo_dragging = false
	if !LEVEL_SOCKET_VIEW.before_valid do return
	before := LEVEL_SOCKET_VIEW.before
	LEVEL_SOCKET_VIEW.before = {}
	LEVEL_SOCKET_VIEW.before_valid = false
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, before.id)
	if index < 0 {
		level_socket_free(&before, EXT.allocator)
		return
	}
	after := level_socket_clone(&LEVEL_DOC_VALUE.sockets[index], EXT.allocator)
	if level_socket_fields_equal(&before, &after) {
		level_socket_free(&before, EXT.allocator)
		level_socket_free(&after, EXT.allocator)
		return
	}
	_ = level_undo_push_socket_edit(before, after, "Transform socket")
}

@(private)
level_socket_gizmo_begin_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_socket_gizmo_begin(user)
}

@(private)
level_socket_gizmo_update_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	state: ^CoreUI.UI_Gizmo3D_State,
) {
	_ = pane
	level_socket_gizmo_update(user, state)
}

@(private)
level_socket_gizmo_end_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_socket_gizmo_end(user)
}

@(private)
level_sync_socket_gizmo :: proc() {
	level_socket_selection_prune()
	ep := EXT.ep
	if ep == nil do return
	index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id)
	if index < 0 {
		if LEVEL_SOCKET_VIEW.gizmo_published || LEVEL_SOCKET_VIEW.gizmo_dragging {
			level_socket_gizmo_release()
		}
		return
	}
	if LEVEL_SOCKET_VIEW.gizmo_dragging do return
	pivot, rotation, scale, ok := level_socket_gizmo_pose()
	if !ok {
		if LEVEL_SOCKET_VIEW.gizmo_published || LEVEL_SOCKET_VIEW.gizmo_dragging {
			level_socket_gizmo_release()
		}
		return
	}
	state := CoreUI.UI_Gizmo3D_State {
		position = pivot,
		rotation = rotation,
		scale    = scale,
	}
	if !level_publish_gizmo(
		state,
		level_socket_gizmo_begin, level_socket_gizmo_update, level_socket_gizmo_end,
		level_socket_gizmo_begin_pane, level_socket_gizmo_update_pane, level_socket_gizmo_end_pane,
	) {
		return
	}
	LEVEL_SOCKET_VIEW.gizmo_published = true
	LEVEL_SOCKET_VIEW.gizmo_pivot = pivot
	LEVEL_SOCKET_VIEW.gizmo_rotation = rotation
	LEVEL_SOCKET_VIEW.gizmo_scale = scale
}

// === Preview mesh rendering ===

@(private)
LEVEL_SOCKET_PREVIEW_ENTRY :: struct {
	path:      string, // owned
	positions: [dynamic][3]f32,
	indices:   [dynamic]u32,
	valid:     bool,
}

@(private)
LEVEL_SOCKET_PREVIEW_STATE :: struct {
	entries:     [dynamic]LEVEL_SOCKET_PREVIEW_ENTRY,
	verts:       [dynamic]Core.Overlay_Line_Vertex,
	mesh_active: bool,
}

@(private)
LEVEL_SOCKET_PREVIEW: LEVEL_SOCKET_PREVIEW_STATE

@(private)
level_socket_preview_clear :: proc() {
	if LEVEL_SOCKET_PREVIEW.mesh_active {
		if r := EXT.renderer; r != nil && r.overlay_layer_mesh_clear != nil {
			r.overlay_layer_mesh_clear(4)
		}
	}
	LEVEL_SOCKET_PREVIEW.mesh_active = false
	for &entry in LEVEL_SOCKET_PREVIEW.entries {
		if len(entry.path) > 0 do delete(entry.path, EXT.allocator)
		delete(entry.positions)
		delete(entry.indices)
	}
	delete(LEVEL_SOCKET_PREVIEW.entries)
	LEVEL_SOCKET_PREVIEW.entries = nil
	delete(LEVEL_SOCKET_PREVIEW.verts)
	LEVEL_SOCKET_PREVIEW.verts = nil
}

@(private)
level_socket_preview_entry :: proc(path: string) -> ^LEVEL_SOCKET_PREVIEW_ENTRY {
	for &entry in LEVEL_SOCKET_PREVIEW.entries {
		if entry.path == path do return &entry
	}
	entry := LEVEL_SOCKET_PREVIEW_ENTRY {
		path = strings.clone(path, EXT.allocator),
	}
	resolved, resolved_ok := level_custom_mesh_source_resolve(path, context.temp_allocator)
	if resolved_ok {
		root, root_ok := level_pcg_bake_root(context.temp_allocator)
		decode_root := ""
		if root_ok do decode_root = root
		decoded := pcg_bake_decode_source(decode_root, resolved, context.temp_allocator)
		defer pcg_bake_source_free(&decoded, context.temp_allocator)
		if decoded.ok {
			for &group in decoded.groups {
				base := u32(len(entry.positions))
				for record in group.records do append(&entry.positions, record.position)
				for index in group.indices do append(&entry.indices, base + index)
			}
		}
	}
	entry.valid = len(entry.positions) > 0 && len(entry.indices) >= 3
	append(&LEVEL_SOCKET_PREVIEW.entries, entry)
	return &LEVEL_SOCKET_PREVIEW.entries[len(LEVEL_SOCKET_PREVIEW.entries) - 1]
}

@(private)
level_socket_preview_cross :: proc(a, b: [3]f32) -> [3]f32 {
	return {
		a[1] * b[2] - a[2] * b[1],
		a[2] * b[0] - a[0] * b[2],
		a[0] * b[1] - a[1] * b[0],
	}
}

@(private)
level_socket_preview_sync :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	clear(&LEVEL_SOCKET_PREVIEW.verts)
	if renderer.overlay_layer_mesh_set == nil {
		if LEVEL_SOCKET_PREVIEW.mesh_active && renderer.overlay_layer_mesh_clear != nil {
			renderer.overlay_layer_mesh_clear(4)
			LEVEL_SOCKET_PREVIEW.mesh_active = false
		}
		return
	}
	in_socket_mode := LEVEL_MODES.active == .Socket
	for &socket in LEVEL_DOC_VALUE.sockets {
		if len(LEVEL_SOCKET_PREVIEW.verts) + 3 > LEVEL_SOCKET_PREVIEW_VERT_CAP do break
		if len(socket.preview_mesh) == 0 do continue
		if !in_socket_mode && LEVEL.selected_socket_id != socket.id do continue
		if !level_layer_object_visible(socket.id) do continue
		if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID &&
		   !level_layer_object_visible(socket.owner) {
			continue
		}
		world, world_ok := level_socket_world_transform(&socket)
		if !world_ok do continue
		entry := level_socket_preview_entry(socket.preview_mesh)
		if entry == nil || !entry.valid do continue
		for i := 0; i + 2 < len(entry.indices); i += 3 {
			if len(LEVEL_SOCKET_PREVIEW.verts) + 3 > LEVEL_SOCKET_PREVIEW_VERT_CAP do break
			i0 := int(entry.indices[i])
			i1 := int(entry.indices[i + 1])
			i2 := int(entry.indices[i + 2])
			if i0 >= len(entry.positions) || i1 >= len(entry.positions) ||
			   i2 >= len(entry.positions) {
				continue
			}
			p0 := mth.mat4_transform_point(world, entry.positions[i0])
			p1 := mth.mat4_transform_point(world, entry.positions[i1])
			p2 := mth.mat4_transform_point(world, entry.positions[i2])
			e1 := [3]f32{p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2]}
			e2 := [3]f32{p2[0] - p0[0], p2[1] - p0[1], p2[2] - p0[2]}
			normal := level_socket_preview_cross(e1, e2)
			length := mth.vec3_len(normal)
			shade := f32(0.6)
			if length > 1e-8 {
				normal = {normal[0] / length, normal[1] / length, normal[2] / length}
				light := f32(0.45)
				diff := abs(normal[0] * light + normal[1] * 0.8 + normal[2] * 0.4)
				shade = 0.4 + 0.6 * diff
			}
			color := [4]f32{0.32 * shade, 0.6 * shade, 0.95 * shade, 1}
			append(
				&LEVEL_SOCKET_PREVIEW.verts,
				Core.Overlay_Line_Vertex{position = p0, color = color},
				Core.Overlay_Line_Vertex{position = p1, color = color},
				Core.Overlay_Line_Vertex{position = p2, color = color},
			)
		}
	}
	if len(LEVEL_SOCKET_PREVIEW.verts) > 0 {
		if renderer.overlay_layer_mesh_set(
			4, raw_data(LEVEL_SOCKET_PREVIEW.verts), u32(len(LEVEL_SOCKET_PREVIEW.verts)),
		) {
			LEVEL_SOCKET_PREVIEW.mesh_active = true
		}
	} else if LEVEL_SOCKET_PREVIEW.mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(4)
		LEVEL_SOCKET_PREVIEW.mesh_active = false
	}
}
