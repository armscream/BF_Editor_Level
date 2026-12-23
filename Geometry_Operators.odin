// Blender-style mesh operators (subdivide, loop cut) with a live adjustment
// popup. Both operators edit the single selected object in place as an explicit
// polygon mesh, so one primitive stays one hierarchy object and its sub-element
// selection keeps working after the edit.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

@(private)
LEVEL_GEOMETRY_OPERATOR_KIND :: enum u8 {
	None,
	Subdivide,
	Loop_Cut,
}

@(private)
LEVEL_OPERATOR_EDGE_REF :: struct {
	a, b: [3]f32, // local-space endpoints
}

@(private)
LEVEL_GEOMETRY_OPERATOR :: struct {
	active:      bool,
	kind:        LEVEL_GEOMETRY_OPERATOR_KIND,
	brush_id:    CoreEditor.Level_Object_ID,
	start_state: LEVEL_BRUSH_STATE,
	start_valid: bool,
	cuts:        int,
	slide:       f32,

	// Captured selection context from before the operator ran.
	target_face_ids: [dynamic]u32,
	target_edges:    [dynamic]LEVEL_OPERATOR_EDGE_REF,
	loop_edge_a:     [3]f32,
	loop_edge_b:     [3]f32,
	has_loop_edge:   bool,
	alt_loop_edge_a: [3]f32,
	alt_loop_edge_b: [3]f32,
	has_alt_loop_edge: bool,

	// Popup widgets (built lazily once the widget service exists).
	popup:          u64,
	title_label:    u64,
	cuts_row_box:   u64,
	slide_row_box:  u64,
	flip_row_box:   u64,
	cuts_row:       LEVEL_SLIDER,
	slide_row:      LEVEL_SLIDER,
	flip_button:    u64,
	apply_button:   u64,
	cancel_button:  u64,
	popup_rect:     [4]f32, // x, y, width, height
	popup_open:     bool,
	click_armed:    bool,
	last_readout:   int,
}

@(private)
LEVEL_OPERATOR: LEVEL_GEOMETRY_OPERATOR

@(private)
LEVEL_OPERATOR_PANEL_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	no_margin   = true,
	square      = true,
	variation   = "menu_panel",
}

@(private)
LEVEL_OPERATOR_BODY_STYLE := CoreUI.UI_Widget_Style {
	has_anchors    = true,
	anchors        = {0, 0, 1, 1},
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 4,
}

// === Shared mesh helpers ===

@(private)
level_operator_edge_key :: proc(a, b: int) -> u64 {
	lo, hi := a, b
	if lo > hi do lo, hi = hi, lo
	return (u64(u32(lo)) << 32) | u64(u32(hi))
}

@(private)
level_operator_same_point :: proc(a, b: [3]f32, eps2: f32) -> bool {
	dx := a[0] - b[0]
	dy := a[1] - b[1]
	dz := a[2] - b[2]
	return dx * dx + dy * dy + dz * dz <= eps2
}

@(private)
level_operator_find_edge :: proc(
	topology: ^BRUSH_TOPOLOGY,
	a_pos, b_pos: [3]f32,
) -> int {
	if topology == nil do return -1
	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON
	for edge, index in topology.edges {
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
			continue
		}
		pa := topology.vertices[edge[0]]
		pb := topology.vertices[edge[1]]
		if (level_operator_same_point(pa, a_pos, eps2) &&
		    level_operator_same_point(pb, b_pos, eps2)) ||
		   (level_operator_same_point(pa, b_pos, eps2) &&
		    level_operator_same_point(pb, a_pos, eps2)) {
			return index
		}
	}
	return -1
}

@(private)
level_operator_face_vertex_ids :: proc(topology: ^BRUSH_TOPOLOGY, face_index: int) -> []u32 {
	if topology == nil || face_index < 0 || face_index >= len(topology.faces) do return nil
	face := topology.faces[face_index]
	if face.first < 0 || face.count < 3 do return nil
	first := int(face.first)
	count := int(face.count)
	if first + count > len(topology.indices) do return nil
	return topology.indices[first:first + count]
}

@(private)
level_operator_take_face_id :: proc(
	template: LEVEL_BRUSH_FACE,
	next_id: ^u32,
	first: bool,
) -> u32 {
	if first && template.id != 0 do return template.id
	id := next_id^
	next_id^ += 1
	return id
}

@(private)
level_operator_emit_face :: proc(
	out_faces: ^[dynamic]LEVEL_BRUSH_FACE,
	out_verts: ^[dynamic][3]f32,
	template: LEVEL_BRUSH_FACE,
	id: u32,
	points: [][3]f32,
	allocator: mem.Allocator,
) {
	if len(points) < 3 do return
	out := template
	out.id = id
	out.first = u32(len(out_verts^))
	out.count = u32(len(points))
	out.material = ""
	if len(template.material) > 0 do out.material = strings.clone(template.material, allocator)
	append(out_verts, ..points)
	append(out_faces, out)
}

@(private)
level_operator_free_output :: proc(
	out_faces: ^[dynamic]LEVEL_BRUSH_FACE,
	out_verts: ^[dynamic][3]f32,
	allocator: mem.Allocator,
) {
	if out_faces != nil {
		for &face in out_faces^ {
			if len(face.material) > 0 do delete(face.material, allocator)
		}
		delete(out_faces^)
	}
	if out_verts != nil do delete(out_verts^)
}

@(private)
level_operator_next_face_id :: proc(brush: ^LEVEL_BRUSH) -> u32 {
	next := u32(1)
	for face in brush.faces {
		if face.id >= next do next = face.id + 1
	}
	return next
}

@(private)
level_operator_lerp :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
	return {
		a[0] + (b[0] - a[0]) * t,
		a[1] + (b[1] - a[1]) * t,
		a[2] + (b[2] - a[2]) * t,
	}
}

@(private)
level_operator_bary_point :: proc(
	p0, p1, p2: [3]f32,
	a, b, c, s: int,
) -> [3]f32 {
	inv := 1.0 / f32(s)
	return {
		(p0[0] * f32(a) + p1[0] * f32(b) + p2[0] * f32(c)) * inv,
		(p0[1] * f32(a) + p1[1] * f32(b) + p2[1] * f32(c)) * inv,
		(p0[2] * f32(a) + p1[2] * f32(b) + p2[2] * f32(c)) * inv,
	}
}

// === Subdivide ===

// level_operator_apply_subdivide rebuilds the mesh in place. Selected faces
// receive a cuts x cuts grid per edge; selected edges are split alone; with no
// selection the whole mesh is subdivided. Adjacent faces gain the new boundary
// vertices so the mesh stays conforming.
@(private)
level_operator_apply_subdivide :: proc(
	brush: ^LEVEL_BRUSH,
	ctx: ^LEVEL_GEOMETRY_OPERATOR,
	cuts: int,
	allocator: mem.Allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if cuts < 1 || cuts > 16 do return .Degenerate, false
	if !level_brush_ensure_mesh(brush, allocator) do return .Unsupported_Kind, false

	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	face_count := len(brush.faces)
	if len(topology.faces) != face_count do return .Degenerate, false

	target_face := make([]bool, face_count, allocator)
	defer delete(target_face, allocator)
	split_edges := make(map[u64]bool, 64, allocator)
	defer delete(split_edges)

	has_face_targets := false
	if len(ctx.target_face_ids) > 0 {
		for id in ctx.target_face_ids {
			index := level_brush_face_index_by_id(brush, id)
			if index >= 0 && index < face_count {
				target_face[index] = true
				has_face_targets = true
			}
		}
	}
	if has_face_targets {
		for fi in 0 ..< face_count {
			if !target_face[fi] do continue
			ids := level_operator_face_vertex_ids(&topology, fi)
			if ids == nil do return .Degenerate, false
			for k in 0 ..< len(ids) {
				a := int(ids[k])
				b := int(ids[(k + 1) % len(ids)])
				split_edges[level_operator_edge_key(a, b)] = true
			}
		}
	} else if len(ctx.target_edges) > 0 {
		for ref in ctx.target_edges {
			edge_index := level_operator_find_edge(&topology, ref.a, ref.b)
			if edge_index < 0 do continue
			edge := topology.edges[edge_index]
			split_edges[level_operator_edge_key(int(edge[0]), int(edge[1]))] = true
		}
		if len(split_edges) == 0 do return .Invalid_Edge, false
	} else {
		for fi in 0 ..< face_count {
			target_face[fi] = true
			ids := level_operator_face_vertex_ids(&topology, fi)
			if ids == nil do return .Degenerate, false
			for k in 0 ..< len(ids) {
				a := int(ids[k])
				b := int(ids[(k + 1) % len(ids)])
				split_edges[level_operator_edge_key(a, b)] = true
			}
		}
	}
	if len(split_edges) == 0 do return .Invalid_Edge, false

	split_points := make(map[u64][] [3]f32, len(split_edges), allocator)
	defer {
		for _, pts in split_points {
			if pts != nil do delete(pts, allocator)
		}
		delete(split_points)
	}
	for key in split_edges {
		lo := int(key >> 32)
		hi := int(key & 0xFFFF_FFFF)
		if lo < 0 || hi < 0 || lo >= len(topology.vertices) || hi >= len(topology.vertices) {
			continue
		}
		p0 := topology.vertices[lo]
		p1 := topology.vertices[hi]
		pts := make([][3]f32, cuts, allocator)
		for k in 0 ..< cuts {
			t := f32(k + 1) / f32(cuts + 1)
			pts[k] = level_operator_lerp(p0, p1, t)
		}
		split_points[key] = pts
	}

	out_faces := make([dynamic]LEVEL_BRUSH_FACE, 0, face_count * (cuts + 1) * (cuts + 1), allocator)
	out_verts := make([dynamic][3]f32, 0, len(brush.face_vertices) * (cuts + 1) * (cuts + 1), allocator)
	success := false
	defer if !success do level_operator_free_output(&out_faces, &out_verts, allocator)

	next_face_id := level_operator_next_face_id(brush)

	for fi in 0 ..< face_count {
		template := brush.faces[fi]
		ids := level_operator_face_vertex_ids(&topology, fi)
		if ids == nil do return .Degenerate, false
		m := len(ids)

		if !target_face[fi] {
			loop_points := make([dynamic][3]f32, 0, m + cuts * m, context.temp_allocator)
			for k in 0 ..< m {
				u := int(ids[k])
				v := int(ids[(k + 1) % m])
				append(&loop_points, topology.vertices[u])
				key := level_operator_edge_key(u, v)
				if pts, found := split_points[key]; found {
					if u < v {
						for p in pts do append(&loop_points, p)
					} else {
						for i := len(pts) - 1; i >= 0; i -= 1 do append(&loop_points, pts[i])
					}
				}
			}
			id := level_operator_take_face_id(template, &next_face_id, true)
			level_operator_emit_face(&out_faces, &out_verts, template, id, loop_points[:], allocator)
			continue
		}

		if m == 4 {
			p0 := topology.vertices[ids[0]]
			p1 := topology.vertices[ids[1]]
			p2 := topology.vertices[ids[2]]
			p3 := topology.vertices[ids[3]]
			g := cuts + 2
			grid := make([][3]f32, g * g, context.temp_allocator)
			inv := 1.0 / f32(g - 1)
			for j in 0 ..< g {
				v := f32(j) * inv
				for i in 0 ..< g {
					u := f32(i) * inv
					w00 := (1 - u) * (1 - v)
					w10 := u * (1 - v)
					w11 := u * v
					w01 := (1 - u) * v
					grid[j * g + i] = {
						p0[0] * w00 + p1[0] * w10 + p2[0] * w11 + p3[0] * w01,
						p0[1] * w00 + p1[1] * w10 + p2[1] * w11 + p3[1] * w01,
						p0[2] * w00 + p1[2] * w10 + p2[2] * w11 + p3[2] * w01,
					}
				}
			}
			child := 0
			for j in 0 ..< cuts + 1 {
				for i in 0 ..< cuts + 1 {
					pts := [4][3]f32 {
						grid[j * g + i],
						grid[j * g + i + 1],
						grid[(j + 1) * g + i + 1],
						grid[(j + 1) * g + i],
					}
					id := level_operator_take_face_id(template, &next_face_id, child == 0)
					child += 1
					level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
				}
			}
			continue
		}

		if m == 3 {
			p0 := topology.vertices[ids[0]]
			p1 := topology.vertices[ids[1]]
			p2 := topology.vertices[ids[2]]
			s := cuts + 1
			child := 0
			for a in 1 ..= s {
				for b in 0 ..= s - a {
					c := s - a - b
					pts := [3][3]f32 {
						level_operator_bary_point(p0, p1, p2, a, b, c, s),
						level_operator_bary_point(p0, p1, p2, a - 1, b + 1, c, s),
						level_operator_bary_point(p0, p1, p2, a - 1, b, c + 1, s),
					}
					id := level_operator_take_face_id(template, &next_face_id, child == 0)
					child += 1
					level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
				}
			}
			for b in 1 ..= s {
				for c in 1 ..= s - b {
					a := s - b - c
					pts := [3][3]f32 {
						level_operator_bary_point(p0, p1, p2, a, b, c, s),
						level_operator_bary_point(p0, p1, p2, a + 1, b - 1, c, s),
						level_operator_bary_point(p0, p1, p2, a + 1, b, c - 1, s),
					}
					id := level_operator_take_face_id(template, &next_face_id, child == 0)
					child += 1
					level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
				}
			}
			continue
		}

		// General n-gon: subdivided boundary with concentric inner rings and a
		// centre fan, keeping the original perimeter vertices shared.
		boundary := make([dynamic][3]f32, 0, m * (cuts + 1), context.temp_allocator)
		for k in 0 ..< m {
			u := int(ids[k])
			v := int(ids[(k + 1) % m])
			append(&boundary, topology.vertices[u])
			key := level_operator_edge_key(u, v)
			if pts, found := split_points[key]; found {
				if u < v {
					for p in pts do append(&boundary, p)
				} else {
					for i := len(pts) - 1; i >= 0; i -= 1 do append(&boundary, pts[i])
				}
			}
		}
		centroid: [3]f32
		for p in boundary {
			for axis in 0 ..< 3 do centroid[axis] += p[axis]
		}
		for axis in 0 ..< 3 do centroid[axis] /= f32(len(boundary))
		ring_point :: proc(centroid, p: [3]f32, ring, cuts: int) -> [3]f32 {
			scale := f32(cuts + 1 - ring) / f32(cuts + 1)
			return {
				centroid[0] + (p[0] - centroid[0]) * scale,
				centroid[1] + (p[1] - centroid[1]) * scale,
				centroid[2] + (p[2] - centroid[2]) * scale,
			}
		}
		count_boundary := len(boundary)
		child := 0
		for ring in 0 ..< cuts {
			for i in 0 ..< count_boundary {
				next_i := (i + 1) % count_boundary
				pts := [4][3]f32 {
					ring_point(centroid, boundary[i], ring, cuts),
					ring_point(centroid, boundary[next_i], ring, cuts),
					ring_point(centroid, boundary[next_i], ring + 1, cuts),
					ring_point(centroid, boundary[i], ring + 1, cuts),
				}
				id := level_operator_take_face_id(template, &next_face_id, child == 0)
				child += 1
				level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
			}
		}
		for i in 0 ..< count_boundary {
			next_i := (i + 1) % count_boundary
			pts := [3][3]f32 {
				ring_point(centroid, boundary[i], cuts, cuts),
				ring_point(centroid, boundary[next_i], cuts, cuts),
				centroid,
			}
			id := level_operator_take_face_id(template, &next_face_id, child == 0)
			child += 1
			level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
		}
	}

	if len(out_faces) == 0 do return .Degenerate, false
	success = true
	level_brush_faces_free(brush, allocator)
	brush.faces = make([]LEVEL_BRUSH_FACE, len(out_faces), allocator)
	copy(brush.faces, out_faces[:])
	brush.face_vertices = make([][3]f32, len(out_verts), allocator)
	copy(brush.face_vertices, out_verts[:])
	delete(out_faces)
	delete(out_verts)
	return .None, true
}

// === Loop cut ===

@(private)
level_operator_oriented_edge_points :: proc(
	p0, p1, direction: [3]f32,
	cuts: int,
	slide: f32,
	out: ^[dynamic][3]f32,
) {
	clear(out)
	append(out, p0)
	spacing := 1.0 / f32(cuts + 1)
	offset := clamp(slide, -1, 1) * (spacing * 0.98)
	align := brush_dot3([3]f32{p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2]}, direction) >= 0
	if align {
		for i in 1 ..= cuts {
			t := spacing * f32(i) + offset
			append(out, level_operator_lerp(p0, p1, t))
		}
	} else {
		for i := cuts; i >= 1; i -= 1 {
			t := spacing * f32(i) + offset
			append(out, level_operator_lerp(p0, p1, 1 - t))
		}
	}
	append(out, p1)
}

// level_operator_apply_loop_cut inserts `cuts` edge loops across the quad ring
// containing the captured start edge. The new loop edges are appended to
// `new_pairs` as local-space endpoint pairs so the caller can select them.
@(private)
level_operator_apply_loop_cut :: proc(
	brush: ^LEVEL_BRUSH,
	ctx: ^LEVEL_GEOMETRY_OPERATOR,
	cuts: int,
	slide: f32,
	new_pairs: ^[dynamic]LEVEL_OPERATOR_EDGE_REF,
	allocator: mem.Allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if cuts < 1 || cuts > 16 do return .Degenerate, false
	if !ctx.has_loop_edge do return .Invalid_Edge, false
	if !level_brush_ensure_mesh(brush, allocator) do return .Unsupported_Kind, false

	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	face_count := len(brush.faces)
	if len(topology.faces) != face_count do return .Degenerate, false

	start_edge_index := level_operator_find_edge(&topology, ctx.loop_edge_a, ctx.loop_edge_b)
	if start_edge_index < 0 do return .Invalid_Edge, false
	start_edge := topology.edges[start_edge_index]
	if int(start_edge[0]) >= len(topology.vertices) || int(start_edge[1]) >= len(topology.vertices) {
		return .Invalid_Edge, false
	}
	su := int(start_edge[0])
	sv := int(start_edge[1])
	dir_vec := [3]f32 {
		topology.vertices[sv][0] - topology.vertices[su][0],
		topology.vertices[sv][1] - topology.vertices[su][1],
		topology.vertices[sv][2] - topology.vertices[su][2],
	}
	dir_len := math.sqrt(brush_dot3(dir_vec, dir_vec))
	if !(dir_len > 1e-6) do return .Degenerate, false
	direction := [3]f32{dir_vec[0] / dir_len, dir_vec[1] / dir_len, dir_vec[2] / dir_len}

	ring_edge := make(map[u64]bool, 64, allocator)
	defer delete(ring_edge)
	ring_face := make([]bool, face_count, allocator)
	defer delete(ring_face, allocator)
	visited := make(map[u64]bool, 64, allocator)
	defer delete(visited)
	queue := make([dynamic][2]int, 0, 16, allocator)
	defer delete(queue)

	start_key := level_operator_edge_key(su, sv)
	ring_edge[start_key] = true
	visited[start_key] = true
	append(&queue, [2]int{su, sv})

	for qi := 0; qi < len(queue); qi += 1 {
		current := queue[qi]
		for fi in 0 ..< face_count {
			if ring_face[fi] do continue
			face := topology.faces[fi]
			if face.count != 4 do continue
			ids := level_operator_face_vertex_ids(&topology, fi)
			if ids == nil || len(ids) != 4 do continue
			edge_at := -1
			for k in 0 ..< 4 {
				a := int(ids[k])
				b := int(ids[(k + 1) % 4])
				if (a == current[0] && b == current[1]) || (a == current[1] && b == current[0]) {
					edge_at = k
					break
				}
			}
			if edge_at < 0 do continue
			oa := int(ids[(edge_at + 2) % 4])
			ob := int(ids[(edge_at + 3) % 4])
			opposite_key := level_operator_edge_key(oa, ob)
			ring_face[fi] = true
			ring_edge[opposite_key] = true
			if !visited[opposite_key] {
				visited[opposite_key] = true
				append(&queue, [2]int{oa, ob})
			}
		}
	}

	ring_count := 0
	for value in ring_face do if value do ring_count += 1
	if ring_count == 0 do return .Invalid_Edge, false

	out_faces := make([dynamic]LEVEL_BRUSH_FACE, 0, face_count * (cuts + 1), allocator)
	out_verts := make([dynamic][3]f32, 0, len(brush.face_vertices) * (cuts + 1), allocator)
	success := false
	defer if !success do level_operator_free_output(&out_faces, &out_verts, allocator)

	next_face_id := level_operator_next_face_id(brush)
	clear(new_pairs)

	for fi in 0 ..< face_count {
		template := brush.faces[fi]
		ids := level_operator_face_vertex_ids(&topology, fi)
		if ids == nil do return .Degenerate, false
		m := len(ids)

		if ring_face[fi] {
			if m != 4 do return .Degenerate, false
			edge_at := -1
			for k in 0 ..< 4 {
				a := int(ids[k])
				b := int(ids[(k + 1) % 4])
				c := int(ids[(k + 2) % 4])
				d := int(ids[(k + 3) % 4])
				if ring_edge[level_operator_edge_key(a, b)] &&
				   ring_edge[level_operator_edge_key(c, d)] {
					edge_at = k
					break
				}
			}
			if edge_at < 0 do return .Invalid_Edge, false

			q0 := topology.vertices[ids[(edge_at + 0) % 4]]
			q1 := topology.vertices[ids[(edge_at + 1) % 4]]
			q2 := topology.vertices[ids[(edge_at + 2) % 4]]
			q3 := topology.vertices[ids[(edge_at + 3) % 4]]
			p_points := make([dynamic][3]f32, 0, cuts + 2, context.temp_allocator)
			q_points := make([dynamic][3]f32, 0, cuts + 2, context.temp_allocator)
			level_operator_oriented_edge_points(q0, q1, direction, cuts, slide, &p_points)
			level_operator_oriented_edge_points(q3, q2, direction, cuts, slide, &q_points)

			for i in 1 ..= cuts {
				append(new_pairs, LEVEL_OPERATOR_EDGE_REF{a = p_points[i], b = q_points[i]})
			}
			for j in 0 ..= cuts {
				pts := [4][3]f32 {
					p_points[j],
					p_points[j + 1],
					q_points[j + 1],
					q_points[j],
				}
				id := level_operator_take_face_id(template, &next_face_id, j == 0)
				level_operator_emit_face(&out_faces, &out_verts, template, id, pts[:], allocator)
			}
			continue
		}

		loop_points := make([dynamic][3]f32, 0, m + cuts * m, context.temp_allocator)
		for k in 0 ..< m {
			u := int(ids[k])
			v := int(ids[(k + 1) % m])
			append(&loop_points, topology.vertices[u])
			if ring_edge[level_operator_edge_key(u, v)] {
				tmp := make([dynamic][3]f32, 0, cuts + 2, context.temp_allocator)
				level_operator_oriented_edge_points(
					topology.vertices[u], topology.vertices[v], direction, cuts, slide, &tmp,
				)
				for i in 1 ..= cuts do append(&loop_points, tmp[i])
			}
		}
		id := level_operator_take_face_id(template, &next_face_id, true)
		level_operator_emit_face(&out_faces, &out_verts, template, id, loop_points[:], allocator)
	}

	if len(out_faces) == 0 do return .Degenerate, false
	success = true
	level_brush_faces_free(brush, allocator)
	brush.faces = make([]LEVEL_BRUSH_FACE, len(out_faces), allocator)
	copy(brush.faces, out_faces[:])
	brush.face_vertices = make([][3]f32, len(out_verts), allocator)
	copy(brush.face_vertices, out_verts[:])
	delete(out_faces)
	delete(out_verts)
	return .None, true
}

// === Selection context capture ===

@(private)
level_operator_capture_subdivide_context :: proc(
	brush: ^LEVEL_BRUSH,
	ctx: ^LEVEL_GEOMETRY_OPERATOR,
) {
	clear(&ctx.target_face_ids)
	clear(&ctx.target_edges)
	mode := LEVEL.brush_select_mode
	if mode == .Face {
		for id in LEVEL.brush_elem_faces {
			if level_brush_face_index_by_id(brush, id) >= 0 do append(&ctx.target_face_ids, id)
		}
		if len(ctx.target_face_ids) == 0 {
			id := LEVEL.brush_face_fields.face_id
			if id != 0 && level_brush_face_index_by_id(brush, id) >= 0 {
				append(&ctx.target_face_ids, id)
			}
		}
		return
	}
	if mode != .Edge && mode != .Vertex do return
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return

	if mode == .Edge {
		for edge_index in LEVEL.brush_elem_edges {
			if edge_index < 0 || edge_index >= len(topology.edges) do continue
			edge := topology.edges[edge_index]
			if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
				continue
			}
			append(&ctx.target_edges, LEVEL_OPERATOR_EDGE_REF {
				a = topology.vertices[edge[0]],
				b = topology.vertices[edge[1]],
			})
		}
		if len(ctx.target_edges) == 0 {
			edge_index := int(LEVEL.brush_edit_fields.edge_last)
			if edge_index >= 0 && edge_index < len(topology.edges) {
				edge := topology.edges[edge_index]
				if int(edge[0]) < len(topology.vertices) && int(edge[1]) < len(topology.vertices) {
					append(&ctx.target_edges, LEVEL_OPERATOR_EDGE_REF {
						a = topology.vertices[edge[0]],
						b = topology.vertices[edge[1]],
					})
				}
			}
		}
		return
	}

	// Vertex mode: split edges whose two endpoints are both selected.
	selected := make([]bool, len(topology.vertices), context.temp_allocator)
	any := false
	for vertex_index in LEVEL.brush_elem_vertices {
		if vertex_index >= 0 && vertex_index < len(selected) {
			selected[vertex_index] = true
			any = true
		}
	}
	if !any do return
	for edge in topology.edges {
		a := int(edge[0])
		b := int(edge[1])
		if a < len(selected) && b < len(selected) && selected[a] && selected[b] {
			append(&ctx.target_edges, LEVEL_OPERATOR_EDGE_REF {
				a = topology.vertices[a],
				b = topology.vertices[b],
			})
		}
	}
}

@(private)
level_operator_project_dist :: proc(
	brush: ^LEVEL_BRUSH,
	a_local, b_local: [3]f32,
	rect: [4]f32,
	pane: int,
	px, py: f32,
) -> (dist_sq: f32, ok: bool) {
	a_world := level_brush_local_to_world(brush, a_local)
	b_world := level_brush_local_to_world(brush, b_local)
	ax, ay, a_ok := level_brush_viewport_project(a_world, rect, pane)
	bx, by, b_ok := level_brush_viewport_project(b_world, rect, pane)
	if !a_ok || !b_ok do return 0, false
	_, d2 := level_brush_point_segment_dist_sq(px, py, ax, ay, bx, by)
	return d2, true
}

@(private)
LEVEL_OPERATOR_LOOP_CANDIDATE :: struct {
	a, b:    [3]f32,
	dir:     [3]f32,
	dist_sq: f32,
}

@(private)
level_operator_edge_direction :: proc(a, b: [3]f32) -> (dir: [3]f32, ok: bool) {
	d := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
	length := math.sqrt(brush_dot3(d, d))
	if length <= 1e-8 do return {}, false
	return {d[0] / length, d[1] / length, d[2] / length}, true
}

@(private)
level_operator_edge_has_quad :: proc(topology: ^BRUSH_TOPOLOGY, edge_index: int) -> bool {
	if topology == nil || edge_index < 0 || edge_index >= len(topology.edges) do return false
	edge := topology.edges[edge_index]
	if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
		return false
	}
	for face in topology.faces {
		if face.count != 4 do continue
		first := int(face.first)
		if first < 0 || first + 4 > len(topology.indices) do continue
		has_a, has_b := false, false
		for k in 0 ..< 4 {
			index := topology.indices[first + k]
			if index == edge[0] do has_a = true
			if index == edge[1] do has_b = true
		}
		if has_a && has_b do return true
	}
	return false
}

@(private)
level_operator_loop_candidate_append :: proc(
	candidates: ^[dynamic]LEVEL_OPERATOR_LOOP_CANDIDATE,
	brush: ^LEVEL_BRUSH,
	topology: ^BRUSH_TOPOLOGY,
	a, b: [3]f32,
	has_pointer: bool,
	rect: [4]f32,
	pane: int,
	px, py: f32,
) {
	edge_index := level_operator_find_edge(topology, a, b)
	if edge_index < 0 || !level_operator_edge_has_quad(topology, edge_index) do return
	dir, dir_ok := level_operator_edge_direction(a, b)
	if !dir_ok do return
	dist_sq := f32(0)
	if has_pointer {
		d2, d_ok := level_operator_project_dist(brush, a, b, rect, pane, px, py)
		if !d_ok do return
		dist_sq = d2
	}
	append(candidates, LEVEL_OPERATOR_LOOP_CANDIDATE{a = a, b = b, dir = dir, dist_sq = dist_sq})
}

@(private)
level_operator_capture_loop_cut_context :: proc(
	brush: ^LEVEL_BRUSH,
	ctx: ^LEVEL_GEOMETRY_OPERATOR,
) -> bool {
	ctx.has_loop_edge = false
	ctx.has_alt_loop_edge = false
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return false

	has_pointer := false
	rect: [4]f32
	pane := 0
	px := f32(0)
	py := f32(0)
	if LEVEL.geometry_context_has_pointer {
		px = LEVEL.geometry_context_pointer[0]
		py = LEVEL.geometry_context_pointer[1]
		if r, p, ok := level_viewport_rect_for_point(px, py); ok {
			rect = r
			pane = p
			has_pointer = true
		}
	}

	mode := LEVEL.brush_select_mode
	candidates := make([dynamic]LEVEL_OPERATOR_LOOP_CANDIDATE, 0, 16, context.temp_allocator)
	if mode == .Edge {
		for edge_index in LEVEL.brush_elem_edges {
			if edge_index < 0 || edge_index >= len(topology.edges) do continue
			edge := topology.edges[edge_index]
			if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
				continue
			}
			level_operator_loop_candidate_append(
				&candidates, brush, &topology,
				topology.vertices[edge[0]], topology.vertices[edge[1]],
				has_pointer, rect, pane, px, py,
			)
		}
		if len(LEVEL.brush_elem_edges) == 0 {
			last := int(LEVEL.brush_edit_fields.edge_last)
			if last >= 0 && last < len(topology.edges) {
				edge := topology.edges[last]
				if int(edge[0]) < len(topology.vertices) && int(edge[1]) < len(topology.vertices) {
					level_operator_loop_candidate_append(
						&candidates, brush, &topology,
						topology.vertices[edge[0]], topology.vertices[edge[1]],
						has_pointer, rect, pane, px, py,
					)
				}
			}
		}
	} else if mode == .Face {
		face_ids := make([dynamic]u32, 0, len(LEVEL.brush_elem_faces) + 1, context.temp_allocator)
		for id in LEVEL.brush_elem_faces do append(&face_ids, id)
		if len(face_ids) == 0 {
			id := LEVEL.brush_face_fields.face_id
			if id != 0 do append(&face_ids, id)
		}
		for id in face_ids {
			face_index := level_brush_face_index_by_id(brush, id)
			if face_index < 0 || face_index >= len(topology.faces) do continue
			ids := level_operator_face_vertex_ids(&topology, face_index)
			if ids == nil do continue
			for k in 0 ..< len(ids) {
				u := int(ids[k])
				v := int(ids[(k + 1) % len(ids)])
				if u >= len(topology.vertices) || v >= len(topology.vertices) do continue
				level_operator_loop_candidate_append(
					&candidates, brush, &topology,
					topology.vertices[u], topology.vertices[v],
					has_pointer, rect, pane, px, py,
				)
			}
		}
	}
	if len(candidates) == 0 do return false

	primary := 0
	if has_pointer {
		for candidate, i in candidates {
			if candidate.dist_sq < candidates[primary].dist_sq do primary = i
		}
	}
	ctx.loop_edge_a = candidates[primary].a
	ctx.loop_edge_b = candidates[primary].b
	ctx.has_loop_edge = true

	if mode == .Face {
		alt := -1
		for candidate, i in candidates {
			if i == primary do continue
			if abs(brush_dot3(candidates[primary].dir, candidate.dir)) > 0.95 do continue
			if alt < 0 || (has_pointer && candidate.dist_sq < candidates[alt].dist_sq) {
				alt = i
			}
		}
		if alt >= 0 {
			ctx.alt_loop_edge_a = candidates[alt].a
			ctx.alt_loop_edge_b = candidates[alt].b
			ctx.has_alt_loop_edge = true
		}
	}
	return true
}

// === Operator lifecycle ===

@(private)
level_operator_apply_current :: proc() -> (ok: bool) {
	ctx := &LEVEL_OPERATOR
	if !ctx.active || !ctx.start_valid do return false
	brush_index := level_brush_index_by_id(ctx.brush_id)
	if brush_index < 0 do return false
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	// Always rebuild from the captured pre-edit state so slider previews are
	// deterministic and never accumulate.
	level_brush_state_apply(brush, ctx.start_state, EXT.allocator)

	error: LEVEL_BRUSH_EDIT_ERROR
	case_ok := false
	switch ctx.kind {
	case .Subdivide:
		error, case_ok = level_operator_apply_subdivide(brush, ctx, ctx.cuts, EXT.allocator)
		if case_ok {
			level_brush_elements_clear()
			LEVEL.brush_elem_brush_id = brush.id
			LEVEL.brush_edit_fields.brush_id = brush.id
		}
	case .Loop_Cut:
		new_pairs := make([dynamic]LEVEL_OPERATOR_EDGE_REF, 0, 16, EXT.allocator)
		defer delete(new_pairs)
		error, case_ok = level_operator_apply_loop_cut(
			brush, ctx, ctx.cuts, ctx.slide, &new_pairs, EXT.allocator,
		)
		if case_ok {
			level_brush_elements_clear()
			LEVEL.brush_elem_brush_id = brush.id
			LEVEL.brush_edit_fields.brush_id = brush.id
			LEVEL.brush_select_mode = .Edge
			LEVEL.brush_mode_button_last = -1
			level_viewport_controls_refresh()
			topology, topo_error := level_brush_local_topology(brush, EXT.allocator)
			if topo_error == .None {
				for pair in new_pairs {
					edge_index := level_operator_find_edge(&topology, pair.a, pair.b)
					if edge_index >= 0 do level_brush_elements_add_edge(edge_index)
				}
				level_brush_topology_free(&topology)
			}
		}
	case .None:
	}

	if !case_ok {
		level_brush_state_apply(brush, ctx.start_state, EXT.allocator)
		level_log(
			fmt.tprintf(
				"geometry: %s failed: %s\n",
				ctx.kind == .Subdivide ? "subdivide" : "loop cut",
				level_brush_edit_error_text(error),
			),
			true,
		)
		return false
	}
	level_touch_authoring()
	LEVEL.geometry_status_key = -1
	LEVEL.brush_face_fields.face_sig = ~u64(0)
	return true
}

@(private)
level_operator_update_readout :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.cuts_row.readout != 0 {
		level_set_text(ctx.cuts_row.readout, fmt.tprintf("%d", ctx.cuts))
	}
	if ctx.slide_row.readout != 0 {
		level_set_text(ctx.slide_row.readout, fmt.tprintf("%.2f", ctx.slide))
	}
}

@(private)
level_operator_position_popup :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.popup == 0 do return
	width := f32(220)
	height := f32(110)
	if ctx.kind == .Loop_Cut {
		height = ctx.has_alt_loop_edge ? f32(162) : f32(138)
	}
	rect, rect_ok := level_viewport_rect()
	if !rect_ok do rect = {0, 0, 1280, 720}
	anchor: [2]f32
	if LEVEL.geometry_context_has_pointer {
		anchor = LEVEL.geometry_context_pointer
	} else {
		anchor = {rect[0] + rect[2] * 0.5 - width * 0.5, rect[1] + rect[3] * 0.5 - height * 0.5}
	}
	x := clamp(anchor[0] + 12, rect[0] + 8, max(rect[0] + rect[2] - width - 8, rect[0] + 8))
	y := clamp(anchor[1] + 12, rect[1] + 8, max(rect[1] + rect[3] - height - 8, rect[1] + 8))
	ctx.popup_rect = {x, y, width, height}
	level_set_offsets(ctx.popup, {x, y, x + width, y + height})
}

@(private)
level_operator_show_popup :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.popup == 0 do level_geometry_operator_popup_build()
	if ctx.popup == 0 do return
	if ctx.title_label != 0 {
		level_set_text(
			ctx.title_label,
			ctx.kind == .Loop_Cut ? "Loop Cut" : "Subdivide",
		)
	}
	if ctx.cuts_row.slider != 0 do level_set_slider(ctx.cuts_row.slider, f32(ctx.cuts))
	if ctx.slide_row.slider != 0 do level_set_slider(ctx.slide_row.slider, ctx.slide)
	if ctx.slide_row_box != 0 do level_set_visible(ctx.slide_row_box, ctx.kind == .Loop_Cut)
	if ctx.flip_row_box != 0 {
		level_set_visible(ctx.flip_row_box, ctx.kind == .Loop_Cut && ctx.has_alt_loop_edge)
	}
	level_operator_update_readout()
	level_operator_position_popup()
	level_popup_panel_open(ctx.popup)
	ctx.popup_open = true
	ctx.click_armed = false
	ctx.last_readout = ctx.cuts
}

@(private)
level_operator_close_popup :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.popup != 0 && level_popup_panel_is_open(ctx.popup) {
		level_popup_panel_close(ctx.popup)
	}
	ctx.popup_open = false
}

@(private)
level_operator_clear_context :: proc() {
	ctx := &LEVEL_OPERATOR
	clear(&ctx.target_face_ids)
	clear(&ctx.target_edges)
	ctx.has_loop_edge = false
	ctx.has_alt_loop_edge = false
	ctx.kind = .None
	ctx.active = false
}

// level_geometry_operator_finish commits or cancels the open operator.
@(private)
level_geometry_operator_finish :: proc(commit: bool) {
	ctx := &LEVEL_OPERATOR
	if !ctx.active {
		level_operator_close_popup()
		return
	}
	brush_index := level_brush_index_by_id(ctx.brush_id)
	brush: ^LEVEL_BRUSH
	if brush_index >= 0 do brush = &LEVEL_DOC_VALUE.surface.brushes[brush_index]

	if ctx.start_valid {
		if commit && brush != nil {
			after := level_brush_state_capture(brush, EXT.allocator)
			if !level_brush_state_equal(ctx.start_state, after) {
				before_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
				after_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
				before_slice[0] = ctx.start_state
				after_slice[0] = after
				ctx.start_valid = false
				ctx.start_state = {}
				level_touch_authoring()
				_ = level_undo_push_brush_group(
					before_slice, after_slice,
					ctx.kind == .Loop_Cut ? "Loop cut mesh" : "Subdivide mesh",
				)
				level_log(
					fmt.tprintf(
						"geometry: %s committed\n",
						ctx.kind == .Loop_Cut ? "loop cut" : "subdivide",
					),
					true,
				)
			} else {
				level_brush_state_free(&after, EXT.allocator)
				level_brush_state_free(&ctx.start_state, EXT.allocator)
				ctx.start_valid = false
				ctx.start_state = {}
			}
		} else if brush != nil {
			level_brush_state_apply(brush, ctx.start_state, EXT.allocator)
			level_brush_state_free(&ctx.start_state, EXT.allocator)
			ctx.start_valid = false
			ctx.start_state = {}
			level_brush_elements_clear()
			level_touch_authoring()
			LEVEL.geometry_status_key = -1
			LEVEL.brush_face_fields.face_sig = ~u64(0)
		} else {
			level_brush_state_free(&ctx.start_state, EXT.allocator)
			ctx.start_valid = false
			ctx.start_state = {}
		}
	}
	level_operator_close_popup()
	level_operator_clear_context()
}

// level_geometry_operator_cancel reverts an in-progress operator (Escape).
@(private)
level_geometry_operator_cancel :: proc() {
	if !LEVEL_OPERATOR.active do return
	level_geometry_operator_finish(false)
}

// level_geometry_operator_shutdown drops operator state without touching the
// document, for extension teardown.
@(private)
level_geometry_operator_shutdown :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.start_valid {
		level_brush_state_free(&ctx.start_state, EXT.allocator)
		ctx.start_valid = false
		ctx.start_state = {}
	}
	delete(ctx.target_face_ids)
	ctx.target_face_ids = nil
	delete(ctx.target_edges)
	ctx.target_edges = nil
	ctx.popup = 0
	ctx.title_label = 0
	ctx.cuts_row_box = 0
	ctx.slide_row_box = 0
	ctx.flip_row_box = 0
	ctx.cuts_row = {}
	ctx.slide_row = {}
	ctx.flip_button = 0
	ctx.apply_button = 0
	ctx.cancel_button = 0
	ctx.popup_rect = {}
	ctx.popup_open = false
	ctx = {}
}

@(private)
level_geometry_operator_is_open :: proc() -> bool {
	return LEVEL_OPERATOR.active && LEVEL_OPERATOR.popup_open
}

@(private)
level_geometry_operator_pointer_blocked :: proc(x, y: f32) -> bool {
	ctx := &LEVEL_OPERATOR
	if !ctx.active || !ctx.popup_open do return false
	rect := ctx.popup_rect
	return x >= rect[0] && y >= rect[1] && x <= rect[0] + rect[2] && y <= rect[1] + rect[3]
}

// level_geometry_operator_begin starts a subdivide or loop cut and opens the
// live adjustment popup. Returns false and logs when the selection cannot
// provide context for the operator.
@(private)
level_geometry_operator_begin :: proc(kind: LEVEL_GEOMETRY_OPERATOR_KIND) -> bool {
	if kind == .None do return false
	if LEVEL_OPERATOR.active do level_geometry_operator_finish(true)

	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("geometry: select one object first\n", true)
		return false
	}
	if !level_brush_kind_is_editable(brush.kind) {
		level_log("geometry: this object type cannot be edited\n", true)
		return false
	}
	level_brush_edit_finish()
	// Re-resolve after finishing any inline field edit.
	brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if brush_index < 0 do return false
	brush = &LEVEL_DOC_VALUE.surface.brushes[brush_index]

	ctx := &LEVEL_OPERATOR
	ctx.active = true
	ctx.kind = kind
	ctx.brush_id = brush.id
	ctx.start_state = level_brush_state_capture(brush, EXT.allocator)
	ctx.start_valid = true
	ctx.cuts = 1
	ctx.slide = 0
	level_operator_clear_selection_arrays_only(ctx)

	switch kind {
	case .Subdivide:
		level_operator_capture_subdivide_context(brush, ctx)
	case .Loop_Cut:
		if !level_operator_capture_loop_cut_context(brush, ctx) {
			level_log("geometry: select an edge or face in quad geometry to loop cut\n", true)
			level_brush_state_free(&ctx.start_state, EXT.allocator)
			ctx.start_valid = false
			ctx.start_state = {}
			level_operator_clear_context()
			return false
		}
	case .None:
	}

	if !level_operator_apply_current() {
		level_brush_state_free(&ctx.start_state, EXT.allocator)
		ctx.start_valid = false
		ctx.start_state = {}
		level_operator_clear_context()
		return false
	}
	level_operator_show_popup()
	return true
}

@(private)
level_operator_clear_selection_arrays_only :: proc(ctx: ^LEVEL_GEOMETRY_OPERATOR) {
	clear(&ctx.target_face_ids)
	clear(&ctx.target_edges)
	ctx.has_loop_edge = false
	ctx.has_alt_loop_edge = false
}

// level_geometry_operator_step polls the popup sliders for live updates and
// confirms the operation when the user clicks outside the popup.
@(private)
level_geometry_operator_step :: proc() {
	ctx := &LEVEL_OPERATOR
	if !ctx.active do return
	if ctx.brush_id == CoreEditor.LEVEL_OBJECT_ID_INVALID || level_brush_index_by_id(ctx.brush_id) < 0 {
		level_geometry_operator_shutdown()
		return
	}
	if !ctx.popup_open do return

	ptr := level_pointer()
	if !ctx.click_armed {
		if !ptr.down && !ptr.pressed {
			ctx.click_armed = true
		}
	} else if ptr.known && ptr.pressed &&
	          !level_geometry_operator_pointer_blocked(ptr.x, ptr.y) {
		level_geometry_operator_finish(true)
		return
	}

	cuts := ctx.cuts
	slide := ctx.slide
	changed := false
	if ctx.cuts_row.slider != 0 {
		value := int(math.round(level_get_slider(ctx.cuts_row.slider)))
		value = clamp(value, 1, 16)
		if value != ctx.cuts {
			cuts = value
			changed = true
		}
	}
	if ctx.kind == .Loop_Cut && ctx.slide_row.slider != 0 {
		value := clamp(level_get_slider(ctx.slide_row.slider), -1, 1)
		if abs(value - ctx.slide) > 1e-5 {
			slide = value
			changed = true
		}
	}
	if changed {
		ctx.cuts = cuts
		ctx.slide = slide
		if level_operator_apply_current() {
			level_operator_update_readout()
		}
	} else if ctx.last_readout != ctx.cuts {
		ctx.last_readout = ctx.cuts
		level_operator_update_readout()
	}
}

// === Popup callbacks and build ===

@(private)
level_geometry_operator_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	level_geometry_operator_finish(true)
}

@(private)
level_geometry_operator_cancel_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	level_geometry_operator_finish(false)
}

@(private)
level_geometry_operator_flip_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	ctx := &LEVEL_OPERATOR
	if !ctx.active || ctx.kind != .Loop_Cut || !ctx.has_alt_loop_edge do return
	ctx.loop_edge_a, ctx.alt_loop_edge_a = ctx.alt_loop_edge_a, ctx.loop_edge_a
	ctx.loop_edge_b, ctx.alt_loop_edge_b = ctx.alt_loop_edge_b, ctx.loop_edge_b
	_ = level_operator_apply_current()
}

@(private)
level_geometry_operator_popup_build :: proc() {
	ctx := &LEVEL_OPERATOR
	if ctx.popup != 0 do return
	ep := EXT.ep
	if ep == nil || ep.root == nil || EXT.widgets == nil || EXT.ui_ctx == nil do return
	root := ep.root(ep.instance)
	if root == 0 do return
	ctx.popup = level_popup_panel(root, "level.geometry.operator", {0, 0, 0, 0}, &LEVEL_OPERATOR_PANEL_STYLE)
	if ctx.popup == 0 do return
	body := level_vbox(ctx.popup, "level.geometry.operator.body", &LEVEL_OPERATOR_BODY_STYLE)
	if body == 0 do return
	level_set_offsets(body, {8, 8, -8, -8})
	ctx.title_label = level_label(
		body, "level.geometry.operator.title", "Subdivide", &LEVEL_LABEL_STYLE,
	)

	ctx.cuts_row_box = level_hbox(body, "level.geometry.operator.cuts.row", &LEVEL_TIGHT_ROW_STYLE)
	level_label(ctx.cuts_row_box, "level.geometry.operator.cuts.label", "Cuts", &LEVEL_TIGHT_LABEL_STYLE)
	cuts_opts := CoreUI.UI_Slider_Opts{min = 1, max = 16, value = 1, step = 1}
	ctx.cuts_row.slider = level_slider(
		ctx.cuts_row_box, "level.geometry.operator.cuts", &LEVEL_TIGHT_CONTROL_STYLE, &cuts_opts,
	)
	ctx.cuts_row.readout = level_label(
		ctx.cuts_row_box, "level.geometry.operator.cuts.value", "1", &LEVEL_TIGHT_READOUT_STYLE,
	)

	ctx.slide_row_box = level_hbox(
		body, "level.geometry.operator.slide.row", &LEVEL_TIGHT_ROW_STYLE,
	)
	level_label(ctx.slide_row_box, "level.geometry.operator.slide.label", "Slide", &LEVEL_TIGHT_LABEL_STYLE)
	slide_opts := CoreUI.UI_Slider_Opts{min = -1, max = 1, value = 0, step = 0.01}
	ctx.slide_row.slider = level_slider(
		ctx.slide_row_box, "level.geometry.operator.slide", &LEVEL_TIGHT_CONTROL_STYLE, &slide_opts,
	)
	ctx.slide_row.readout = level_label(
		ctx.slide_row_box, "level.geometry.operator.slide.value", "0.00", &LEVEL_TIGHT_READOUT_STYLE,
	)

	ctx.flip_row_box = level_hbox(
		body, "level.geometry.operator.flip.row", &LEVEL_TIGHT_ROW_STYLE,
	)
	level_label(
		ctx.flip_row_box, "level.geometry.operator.flip.label", "Direction", &LEVEL_TIGHT_LABEL_STYLE,
	)
	ctx.flip_button = level_button(
		ctx.flip_row_box, "level.geometry.operator.flip", "Swap Axis", &LEVEL_ROW_BUTTON_STYLE,
		level_geometry_operator_flip_pressed,
	)

	buttons := level_hbox(body, "level.geometry.operator.buttons", &LEVEL_ROW_STYLE)
	ctx.apply_button = level_button(
		buttons, "level.geometry.operator.apply", "Apply", &LEVEL_ROW_BUTTON_STYLE,
		level_geometry_operator_apply_pressed,
	)
	ctx.cancel_button = level_button(
		buttons, "level.geometry.operator.cancel", "Cancel", &LEVEL_ROW_BUTTON_STYLE,
		level_geometry_operator_cancel_pressed,
	)
	level_set_visible(ctx.slide_row_box, false)
	level_set_visible(ctx.flip_row_box, false)
}
