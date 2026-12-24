// PartUV-style UV unwrapping for the UV inspector.
//
// Follows the geometric pipeline of "PartUV: Part-Based UV Unwrapping of 3D
// Meshes" (Wang et al., SIGGRAPH Asia 2025):
//   - split the selection into connected components/parts;
//   - build an agglomerative face-normal part tree and derive connected Normal
//     chart candidates for 1..N charts;
//   - keep the fewest charts whose LSCM flattening stays under the area stretch
//     distortion threshold without overlaps;
//   - optionally refine with the Merge heuristic: OBB six-way face labels,
//     connected components, then greedy merging along longest shared edges;
//   - recurse into the part tree when no candidate meets the threshold;
//   - flatten charts with least-squares conformal maps and pack all charts into
//     one [0,1] UV atlas.
//
// The editor stores planar affine UV mappings per face, so flattened chart UVs
// are converted back into each face's uv_u/uv_v/uv_offset parameters.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:slice"

@(private)
LEVEL_PARTUV_DISTORTION_THRESHOLD :: f32(1.25)

@(private)
LEVEL_PARTUV_NORMAL_CANDIDATES :: 10

@(private)
LEVEL_PARTUV_ATLAS_FILL :: f32(0.65)

@(private)
LEVEL_PARTUV_ATLAS_PADDING :: f32(0.01)

@(private)
LEVEL_PARTUV_FLATTEN_CAP :: 2000

@(private)
PARTUV_VERTEX_KEY :: struct {
	x, y, z: i32,
}

@(private)
PARTUV_EDGE_KEY :: struct {
	a, b: int,
}

@(private)
PARTUV_EDGE_USE :: struct {
	a, b:       int,
	face_a:     int,
	face_b:     int,
	count:      int,
	length:     f32,
}

@(private)
PARTUV_FACE :: struct {
	brush_face: int,
	first:      int,
	count:      int,
	normal:     [3]f32,
	centroid:   [3]f32,
	area:       f32,
}

@(private)
PARTUV_ADJ :: struct {
	other:         int,
	shared_length: f32,
}

@(private)
PARTUV_MESH :: struct {
	verts:      [dynamic][3]f32,
	face_loops: [dynamic]int,
	faces:      [dynamic]PARTUV_FACE,
	adj:        [dynamic][dynamic]PARTUV_ADJ,
}

@(private)
PARTUV_FLAT :: struct {
	vertex_ids: []int,
	uvs:        [][2]f32,
	min_uv:     [2]f32,
	max_uv:     [2]f32,
	distortion: f32,
	valid:      bool,
}

@(private)
PARTUV_CHART :: struct {
	faces: [dynamic]int,
	flat:  PARTUV_FLAT,
}

@(private)
PARTUV_CHART_SET :: struct {
	charts:     [dynamic]PARTUV_CHART,
	distortion: f32,
	valid:      bool,
}

@(private)
PARTUV_CONTEXT :: struct {
	mesh:       ^PARTUV_MESH,
	threshold:  f32,
	flat_calls: int,
	flat_cap:   int,
}

@(private)
PARTUV_TREE_NODE :: struct {
	left:       int,
	right:      int,
	face:       int,
	alive:      bool,
	normal:     [3]f32,
	normal_sum: [3]f32,
	faces:      [dynamic]int,
}

@(private)
PARTUV_LSCM_TERM :: struct {
	idx:   int,
	coeff: f32,
}

@(private)
PARTUV_LSCM_EQ :: struct {
	terms: [6]PARTUV_LSCM_TERM,
	count: int,
	rhs:   f32,
}

@(private)
PARTUV_COMPONENT :: struct {
	faces: [dynamic]int,
	alive: bool,
}

@(private)
PARTUV_COMP_KEY :: struct {
	a, b: int,
}

@(private)
PARTUV_PACK_ITEM :: struct {
	chart_index: int,
	w, h:        f32,
	x, y:        f32,
}

@(private)
PARTUV_TRI :: struct {
	a, b, c: [2]f32,
}

@(private)
partuv_dot3 :: proc(a, b: [3]f32) -> f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

@(private)
partuv_sub3 :: proc(a, b: [3]f32) -> [3]f32 {
	return {a[0] - b[0], a[1] - b[1], a[2] - b[2]}
}

@(private)
partuv_add3 :: proc(a, b: [3]f32) -> [3]f32 {
	return {a[0] + b[0], a[1] + b[1], a[2] + b[2]}
}

@(private)
partuv_scale3 :: proc(a: [3]f32, s: f32) -> [3]f32 {
	return {a[0] * s, a[1] * s, a[2] * s}
}

@(private)
partuv_len3 :: proc(a: [3]f32) -> f32 {
	return math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])
}

@(private)
partuv_norm3 :: proc(a: [3]f32) -> [3]f32 {
	length := partuv_len3(a)
	if length <= 1e-8 do return {0, 1, 0}
	return {a[0] / length, a[1] / length, a[2] / length}
}

@(private)
partuv_face_metrics :: proc(
	verts: [][3]f32,
	loop_ids: []int,
) -> (normal: [3]f32, centroid: [3]f32, area: f32) {
	n := len(loop_ids)
	if n < 3 do return {0, 1, 0}, {}, 0
	nx, ny, nz := f32(0), f32(0), f32(0)
	for i in 0 ..< n {
		p := verts[loop_ids[i]]
		q := verts[loop_ids[(i + 1) % n]]
		nx += (p[1] - q[1]) * (p[2] + q[2])
		ny += (p[2] - q[2]) * (p[0] + q[0])
		nz += (p[0] - q[0]) * (p[1] + q[1])
		centroid[0] += p[0]
		centroid[1] += p[1]
		centroid[2] += p[2]
	}
	inv := 1.0 / f32(n)
	centroid = {centroid[0] * inv, centroid[1] * inv, centroid[2] * inv}
	length := math.sqrt(nx * nx + ny * ny + nz * nz)
	if length <= 1e-8 do return {0, 1, 0}, centroid, 0
	normal = {nx / length, ny / length, nz / length}
	return normal, centroid, length * 0.5
}

@(private)
partuv_face_loop :: proc(mesh: ^PARTUV_MESH, face_index: int) -> []int {
	if mesh == nil || face_index < 0 || face_index >= len(mesh.faces) do return nil
	face := mesh.faces[face_index]
	if face.first < 0 || face.count < 3 ||
	   face.first + face.count > len(mesh.face_loops) {
		return nil
	}
	return mesh.face_loops[face.first:face.first + face.count]
}

@(private)
partuv_mesh_build :: proc(
	brush: ^LEVEL_BRUSH,
	face_indices: []int,
	allocator: mem.Allocator,
) -> (mesh: PARTUV_MESH, ok: bool) {
	if brush == nil || len(face_indices) == 0 do return mesh, false
	mesh.verts = make([dynamic][3]f32, 0, len(face_indices) * 4, allocator)
	mesh.face_loops = make([dynamic]int, 0, len(face_indices) * 4, allocator)
	mesh.faces = make([dynamic]PARTUV_FACE, 0, len(face_indices), allocator)
	mesh.adj = make([dynamic][dynamic]PARTUV_ADJ, 0, len(face_indices), allocator)

	vert_map := make(map[PARTUV_VERTEX_KEY]int, len(face_indices) * 4, allocator)
	for face_index in face_indices {
		if face_index < 0 || face_index >= len(brush.faces) do continue
		loop := brush_face_loop(brush, brush.faces[face_index])
		if len(loop) < 3 do continue
		first := len(mesh.face_loops)
		for point in loop {
			key := PARTUV_VERTEX_KEY {
				i32(math.round(point[0] * 4096)),
				i32(math.round(point[1] * 4096)),
				i32(math.round(point[2] * 4096)),
			}
			vid, exists := vert_map[key]
			if !exists {
				vid = len(mesh.verts)
				append(&mesh.verts, point)
				vert_map[key] = vid
			}
			append(&mesh.face_loops, vid)
		}
		count := len(loop)
		loop_ids := mesh.face_loops[first:first + count]
		normal, centroid, area := partuv_face_metrics(mesh.verts[:], loop_ids)
		append(&mesh.faces, PARTUV_FACE {
			brush_face = face_index,
			first      = first,
			count      = count,
			normal     = normal,
			centroid   = centroid,
			area       = area,
		})
		append(&mesh.adj, make([dynamic]PARTUV_ADJ, 0, 4, allocator))
	}
	if len(mesh.faces) == 0 do return mesh, false

	edge_map := make(map[PARTUV_EDGE_KEY]int, len(mesh.face_loops), allocator)
	edges := make([dynamic]PARTUV_EDGE_USE, 0, len(mesh.face_loops), allocator)
	for face, face_index in mesh.faces {
		loop := mesh.face_loops[face.first:face.first + face.count]
		for i in 0 ..< len(loop) {
			a := loop[i]
			b := loop[(i + 1) % len(loop)]
			if a == b do continue
			key := PARTUV_EDGE_KEY{min(a, b), max(a, b)}
			edge_index, exists := edge_map[key]
			if !exists {
				edge_index = len(edges)
				edge_map[key] = edge_index
				pa := mesh.verts[key.a]
				pb := mesh.verts[key.b]
				append(&edges, PARTUV_EDGE_USE {
					a      = key.a,
					b      = key.b,
					face_a = face_index,
					face_b = -1,
					count  = 1,
					length = partuv_len3(partuv_sub3(pa, pb)),
				})
			} else {
				edge := &edges[edge_index]
				edge.count += 1
				if edge.count == 2 do edge.face_b = face_index
			}
		}
	}
	for edge in edges {
		if edge.count != 2 do continue
		if edge.face_a < 0 || edge.face_b < 0 || edge.face_a == edge.face_b do continue
		append(&mesh.adj[edge.face_a], PARTUV_ADJ {
			other         = edge.face_b,
			shared_length = edge.length,
		})
		append(&mesh.adj[edge.face_b], PARTUV_ADJ {
			other         = edge.face_a,
			shared_length = edge.length,
		})
	}
	return mesh, true
}

@(private)
partuv_add_lscm_term :: proc(eq: ^PARTUV_LSCM_EQ, idx: int, coeff: f32) {
	if abs(coeff) <= 1e-9 || eq.count >= len(eq.terms) do return
	eq.terms[eq.count] = PARTUV_LSCM_TERM{idx, coeff}
	eq.count += 1
}

@(private)
partuv_lscm_apply :: proc(
	eqs: []PARTUV_LSCM_EQ,
	x: []f32,
	out: []f32,
) {
	for &v in out do v = 0
	for eq in eqs {
		sum := f32(0)
		for k in 0 ..< eq.count {
			term := eq.terms[k]
			sum += term.coeff * x[term.idx]
		}
		for k in 0 ..< eq.count {
			term := eq.terms[k]
			out[term.idx] += term.coeff * sum
		}
	}
}

@(private)
partuv_solve_lscm :: proc(
	eqs: []PARTUV_LSCM_EQ,
	n_unknown: int,
	allocator: mem.Allocator,
) -> (x: []f32, ok: bool) {
	if n_unknown <= 0 || len(eqs) == 0 do return nil, false
	x = make([]f32, n_unknown, allocator)
	b := make([]f32, n_unknown, allocator)
	r := make([]f32, n_unknown, allocator)
	p := make([]f32, n_unknown, allocator)
	z := make([]f32, n_unknown, allocator)
	ap := make([]f32, n_unknown, allocator)
	diag := make([]f32, n_unknown, allocator)

	for eq in eqs {
		for k in 0 ..< eq.count {
			term := eq.terms[k]
			b[term.idx] += term.coeff * eq.rhs
			diag[term.idx] += term.coeff * term.coeff
		}
	}
	bnorm := f32(0)
	for i in 0 ..< n_unknown {
		bnorm += b[i] * b[i]
		r[i] = b[i]
		if diag[i] > 1e-12 {
			z[i] = r[i] / diag[i]
		}
		p[i] = z[i]
	}
	bnorm = math.sqrt(bnorm)
	if bnorm <= 1e-12 do return nil, false
	rz := f32(0)
	for i in 0 ..< n_unknown do rz += r[i] * z[i]

	for _ in 0 ..< 500 {
		partuv_lscm_apply(eqs, p, ap)
		pap := f32(0)
		for i in 0 ..< n_unknown do pap += p[i] * ap[i]
		if abs(pap) <= 1e-20 do break
		alpha := rz / pap
		for i in 0 ..< n_unknown {
			x[i] += alpha * p[i]
			r[i] -= alpha * ap[i]
		}
		rnorm := f32(0)
		for i in 0 ..< n_unknown do rnorm += r[i] * r[i]
		rnorm = math.sqrt(rnorm)
		if rnorm <= bnorm * 1e-6 do break
		for i in 0 ..< n_unknown {
			if diag[i] > 1e-12 {
				z[i] = r[i] / diag[i]
			} else {
				z[i] = 0
			}
		}
		rz_new := f32(0)
		for i in 0 ..< n_unknown do rz_new += r[i] * z[i]
		if abs(rz) <= 1e-20 do break
		beta := rz_new / rz
		for i in 0 ..< n_unknown do p[i] = z[i] + beta * p[i]
		rz = rz_new
	}
	for value in x {
		if value != value || abs(value) > 1e30 do return nil, false
	}
	return x, true
}

@(private)
partuv_planar_project :: proc(
	mesh: ^PARTUV_MESH,
	chart_faces: []int,
	vertex_ids: []int,
	uvs: [][2]f32,
) {
	normal_sum := [3]f32{}
	for face_index in chart_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		face := mesh.faces[face_index]
		normal_sum = partuv_add3(normal_sum, partuv_scale3(face.normal, max(face.area, 1e-6)))
	}
	normal := partuv_norm3(normal_sum)
	u, v := brush_plane_basis(normal)
	for vid, i in vertex_ids {
		point := mesh.verts[vid]
		uvs[i] = {partuv_dot3(point, u), partuv_dot3(point, v)}
	}
}

@(private)
partuv_chart_signed_area :: proc(uvs: [][2]f32, loop: []int) -> f32 {
	n := len(loop)
	if n < 3 do return 0
	area := f32(0)
	for i in 0 ..< n {
		a := uvs[loop[i]]
		b := uvs[loop[(i + 1) % n]]
		area += a[0] * b[1] - b[0] * a[1]
	}
	return area * 0.5
}

@(private)
partuv_tri_overlap :: proc(a, b: PARTUV_TRI) -> bool {
	eps := f32(1e-6)
	axes := [6][2]f32{}
	edges := [6][2][2]f32{
		{a.a, a.b}, {a.b, a.c}, {a.c, a.a},
		{b.a, b.b}, {b.b, b.c}, {b.c, b.a},
	}
	for i in 0 ..< 6 {
		edge := edges[i]
		dx := edge[1][0] - edge[0][0]
		dy := edge[1][1] - edge[0][1]
		axes[i] = {-dy, dx}
	}
	for axis in axes {
		if abs(axis[0]) <= 1e-12 && abs(axis[1]) <= 1e-12 do continue
		min_a, max_a := f32(1e30), f32(-1e30)
		min_b, max_b := f32(1e30), f32(-1e30)
		for p in ([3][2]f32{a.a, a.b, a.c}) {
			value := p[0] * axis[0] + p[1] * axis[1]
			min_a = min(min_a, value)
			max_a = max(max_a, value)
		}
		for p in ([3][2]f32{b.a, b.b, b.c}) {
			value := p[0] * axis[0] + p[1] * axis[1]
			min_b = min(min_b, value)
			max_b = max(max_b, value)
		}
		if max_a <= min_b + eps || max_b <= min_a + eps do return false
	}
	return true
}

@(private)
partuv_flat_has_overlap :: proc(tris: []PARTUV_TRI) -> bool {
	if len(tris) < 2 do return false
	for i in 0 ..< len(tris) {
		a := tris[i]
		min_ax := min(a.a[0], min(a.b[0], a.c[0]))
		max_ax := max(a.a[0], max(a.b[0], a.c[0]))
		min_ay := min(a.a[1], min(a.b[1], a.c[1]))
		max_ay := max(a.a[1], max(a.b[1], a.c[1]))
		for j in i + 1 ..< len(tris) {
			b := tris[j]
			min_bx := min(b.a[0], min(b.b[0], b.c[0]))
			max_bx := max(b.a[0], max(b.b[0], b.c[0]))
			if max_ax <= min_bx || max_bx <= min_ax do continue
			min_by := min(b.a[1], min(b.b[1], b.c[1]))
			max_by := max(b.a[1], max(b.b[1], b.c[1]))
			if max_ay <= min_by || max_by <= min_ay do continue
			if partuv_tri_overlap(a, b) do return true
		}
	}
	return false
}

@(private)
partuv_flat_finalize :: proc(
	mesh: ^PARTUV_MESH,
	chart_faces: []int,
	vertex_ids: []int,
	uvs: [][2]f32,
	allocator: mem.Allocator,
) -> (flat: PARTUV_FLAT) {
	flat.vertex_ids = vertex_ids
	flat.uvs = uvs
	flat.min_uv = {1e30, 1e30}
	flat.max_uv = {-1e30, -1e30}
	if mesh == nil || len(chart_faces) == 0 || len(vertex_ids) == 0 do return flat

	global_to_uv := make([]int, len(mesh.verts), allocator)
	for &v in global_to_uv do v = -1
	for vid, i in vertex_ids do global_to_uv[vid] = i

	total_signed := f32(0)
	for face_index in chart_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do return flat
		face := mesh.faces[face_index]
		loop := mesh.face_loops[face.first:face.first + face.count]
		local_loop := make([]int, len(loop), allocator)
		for vid, k in loop {
			local := global_to_uv[vid]
			if local < 0 do return flat
			local_loop[k] = local
		}
		total_signed += partuv_chart_signed_area(uvs, local_loop)
	}
	if total_signed < 0 {
		for &uv in uvs do uv[1] = -uv[1]
	}

	ratios := make([]f32, len(chart_faces), allocator)
	total_ratio := f32(0)
	for face_index, fi in chart_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do return flat
		face := mesh.faces[face_index]
		if face.area <= 1e-8 do return flat
		loop := mesh.face_loops[face.first:face.first + face.count]
		local_loop := make([]int, len(loop), allocator)
		for vid, k in loop do local_loop[k] = global_to_uv[vid]
		signed_area := partuv_chart_signed_area(uvs, local_loop)
		if signed_area <= 1e-10 do return flat
		ratio := signed_area / face.area
		if ratio <= 1e-8 do return flat
		ratios[fi] = ratio
		total_ratio += ratio
	}
	mean_ratio := total_ratio / f32(len(chart_faces))
	if !(mean_ratio > 1e-8) do return flat
	distortion := f32(0)
	for ratio in ratios {
		stretch := ratio / mean_ratio
		inv_stretch := 1.0 / stretch
		distortion += max(stretch, inv_stretch)
	}
	flat.distortion = distortion / f32(len(chart_faces))

		tris := make([dynamic]PARTUV_TRI, 0, len(chart_faces) * 2, allocator)
	for p in uvs {
		flat.min_uv[0] = min(flat.min_uv[0], p[0])
		flat.min_uv[1] = min(flat.min_uv[1], p[1])
		flat.max_uv[0] = max(flat.max_uv[0], p[0])
		flat.max_uv[1] = max(flat.max_uv[1], p[1])
	}
	if flat.min_uv[0] > flat.max_uv[0] do return flat
	for face_index in chart_faces {
		face := mesh.faces[face_index]
		loop := mesh.face_loops[face.first:face.first + face.count]
		local_loop := make([]int, len(loop), allocator)
		for vid, k in loop do local_loop[k] = global_to_uv[vid]
		for k in 1 ..< len(local_loop) - 1 {
			a := uvs[local_loop[0]]
			b := uvs[local_loop[k]]
			c := uvs[local_loop[k + 1]]
			area := abs((b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1])) * 0.5
			if area > 1e-12 {
				append(&tris, PARTUV_TRI{a, b, c})
			}
		}
	}
	if partuv_flat_has_overlap(tris[:]) do return flat
	flat.valid = true
	return flat
}

@(private)
partuv_flatten_chart :: proc(
	mesh: ^PARTUV_MESH,
	chart_faces: []int,
	ctx: ^PARTUV_CONTEXT,
	allocator: mem.Allocator,
) -> (flat: PARTUV_FLAT) {
	if mesh == nil || len(chart_faces) == 0 do return flat
	if ctx != nil {
		if ctx.flat_calls >= ctx.flat_cap do return flat
		ctx.flat_calls += 1
	}
	local_of_global := make([]int, len(mesh.verts), allocator)
	for &v in local_of_global do v = -1
	vertex_ids := make([dynamic]int, 0, len(chart_faces) * 4, allocator)
	for face_index in chart_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do return flat
		loop := partuv_face_loop(mesh, face_index)
		if len(loop) < 3 do return flat
		for vid in loop {
			if local_of_global[vid] >= 0 do continue
			local_of_global[vid] = len(vertex_ids)
			append(&vertex_ids, vid)
		}
	}
	n := len(vertex_ids)
	if n < 3 do return flat
	vids := make([]int, n, allocator)
	copy(vids, vertex_ids[:])
	uvs := make([][2]f32, n, allocator)

	// Pick a spread pair of vertices for the LSCM similarity constraints.
	pin_a := 0
	best := f32(-1)
	for i in 0 ..< n {
		d := partuv_len3(partuv_sub3(mesh.verts[vids[i]], mesh.verts[vids[0]]))
		if d > best {
			best = d
			pin_a = i
		}
	}
	pin_b := pin_a
	best = -1
	for i in 0 ..< n {
		if i == pin_a do continue
		d := partuv_len3(partuv_sub3(mesh.verts[vids[i]], mesh.verts[vids[pin_a]]))
		if d > best {
			best = d
			pin_b = i
		}
	}
	if pin_b == pin_a || best <= 1e-6 {
		partuv_planar_project(mesh, chart_faces, vids, uvs)
		flat = partuv_flat_finalize(mesh, chart_faces, vids, uvs, allocator)
		return flat
	}
	pin_a_uv := [2]f32{0, 0}
	pin_b_uv := [2]f32{best, 0}

	unknown_of_local := make([]int, n, allocator)
	for &v in unknown_of_local do v = -1
	unknown_count := 0
	for i in 0 ..< n {
		if i == pin_a || i == pin_b do continue
		unknown_of_local[i] = unknown_count
		unknown_count += 1
	}
	n_unknown := unknown_count * 2
	eqs := make([dynamic]PARTUV_LSCM_EQ, 0, len(chart_faces) * 4, allocator)

	for face_index in chart_faces {
		face := mesh.faces[face_index]
		loop := mesh.face_loops[face.first:face.first + face.count]
		for k in 1 ..< len(loop) - 1 {
			ga := loop[0]
			gb := loop[k]
			gc := loop[k + 1]
			pa := mesh.verts[ga]
			pb := mesh.verts[gb]
			pc := mesh.verts[gc]
			e1 := partuv_sub3(pb, pa)
			len1 := partuv_len3(e1)
			if len1 <= 1e-8 do continue
			x_axis := partuv_scale3(e1, 1.0 / len1)
			e2 := partuv_sub3(pc, pa)
			proj := partuv_dot3(e2, x_axis)
			y_vec := partuv_sub3(e2, partuv_scale3(x_axis, proj))
			y_len := partuv_len3(y_vec)
			if y_len <= 1e-8 do continue
			area2 := len1 * y_len
			area := area2 * 0.5
			weight := math.sqrt(area)
			inv_area2 := 1.0 / area2
			x1 := len1
			x2 := proj
			y2 := y_len
			gx := [3]f32{-y2 * inv_area2, y2 * inv_area2, 0}
			gy := [3]f32{(x2 - x1) * inv_area2, -x2 * inv_area2, x1 * inv_area2}
			local_ids := [3]int{
				local_of_global[ga],
				local_of_global[gb],
				local_of_global[gc],
			}
			for residual in 0 ..< 2 {
				eq := PARTUV_LSCM_EQ{}
				for j in 0 ..< 3 {
					lid := local_ids[j]
					cu := weight * (residual == 0 ? gx[j] : gy[j])
					cv := weight * (residual == 0 ? -gy[j] : gx[j])
					if lid == pin_a {
						eq.rhs -= cu * pin_a_uv[0] + cv * pin_a_uv[1]
					} else if lid == pin_b {
						eq.rhs -= cu * pin_b_uv[0] + cv * pin_b_uv[1]
					} else {
						unk := unknown_of_local[lid]
						partuv_add_lscm_term(&eq, unk * 2, cu)
						partuv_add_lscm_term(&eq, unk * 2 + 1, cv)
					}
				}
				if eq.count > 0 do append(&eqs, eq)
			}
		}
	}

	solved, solve_ok := partuv_solve_lscm(eqs[:], n_unknown, allocator)
	if !solve_ok {
		partuv_planar_project(mesh, chart_faces, vids, uvs)
		flat = partuv_flat_finalize(mesh, chart_faces, vids, uvs, allocator)
		return flat
	}
	for i in 0 ..< n {
		if i == pin_a {
			uvs[i] = pin_a_uv
		} else if i == pin_b {
			uvs[i] = pin_b_uv
		} else {
			unk := unknown_of_local[i]
			if unk < 0 || unk * 2 + 1 >= len(solved) do return flat
			uvs[i] = {solved[unk * 2], solved[unk * 2 + 1]}
		}
	}
	flat = partuv_flat_finalize(mesh, chart_faces, vids, uvs, allocator)
	return flat
}

@(private)
partuv_chart_set_add :: proc(
	set: ^PARTUV_CHART_SET,
	faces: []int,
	allocator: mem.Allocator,
) {
	chart := PARTUV_CHART{}
	chart.faces = make([dynamic]int, 0, len(faces), allocator)
	for face in faces do append(&chart.faces, face)
	append(&set.charts, chart)
}

@(private)
partuv_chart_set_evaluate :: proc(
	set: ^PARTUV_CHART_SET,
	ctx: ^PARTUV_CONTEXT,
	allocator: mem.Allocator,
) -> (distortion: f32, ok: bool) {
	if len(set.charts) == 0 do return 0, false
	max_dist := f32(0)
	for &chart in set.charts {
		if len(chart.faces) == 0 do return 0, false
		chart.flat = partuv_flatten_chart(ctx.mesh, chart.faces[:], ctx, allocator)
		if !chart.flat.valid do return 0, false
		max_dist = max(max_dist, chart.flat.distortion)
	}
	set.distortion = max_dist
	set.valid = true
	return max_dist, true
}

@(private)
partuv_chart_set_validate_existing :: proc(set: ^PARTUV_CHART_SET) -> (distortion: f32, ok: bool) {
	if len(set.charts) == 0 do return 0, false
	max_dist := f32(0)
	for chart in set.charts {
		if !chart.flat.valid do return 0, false
		max_dist = max(max_dist, chart.flat.distortion)
	}
	set.distortion = max_dist
	set.valid = true
	return max_dist, true
}

@(private)
partuv_capture_candidate :: proc(
	nodes: []PARTUV_TREE_NODE,
	allocator: mem.Allocator,
) -> PARTUV_CHART_SET {
	set := PARTUV_CHART_SET{}
	for node in nodes {
		if !node.alive do continue
		partuv_chart_set_add(&set, node.faces[:], allocator)
	}
	return set
}

@(private)
partuv_agglomerate :: proc(
	ctx: ^PARTUV_CONTEXT,
	part_faces: []int,
	allocator: mem.Allocator,
) -> (
	nodes: [dynamic]PARTUV_TREE_NODE,
	candidates: [dynamic]PARTUV_CHART_SET,
	root: int,
) {
	mesh := ctx.mesh
	nodes = make([dynamic]PARTUV_TREE_NODE, 0, len(part_faces) * 2 + 1, allocator)
	candidates = make([dynamic]PARTUV_CHART_SET, 0, LEVEL_PARTUV_NORMAL_CANDIDATES, allocator)
	root = -1
	cluster_of := make([]int, len(mesh.faces), allocator)
	for &v in cluster_of do v = -1
	in_part := make([]bool, len(mesh.faces), allocator)

	active_count := 0
	for face_index in part_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		if in_part[face_index] do continue
		in_part[face_index] = true
		face := mesh.faces[face_index]
		node_index := len(nodes)
		faces := make([dynamic]int, 0, 4, allocator)
		append(&faces, face_index)
		append(&nodes, PARTUV_TREE_NODE {
			left       = -1,
			right      = -1,
			face       = face_index,
			alive      = true,
			normal     = face.normal,
			normal_sum = partuv_scale3(face.normal, max(face.area, 1e-6)),
			faces      = faces,
		})
		cluster_of[face_index] = node_index
		active_count += 1
	}
	if active_count == 0 do return nodes, candidates, root

	if active_count <= LEVEL_PARTUV_NORMAL_CANDIDATES {
		append(&candidates, partuv_capture_candidate(nodes[:], allocator))
	}

	for active_count > 1 {
		best_sim := f32(-1e30)
		best_a, best_b := -1, -1
		for face_index in part_faces {
			if face_index < 0 || face_index >= len(mesh.faces) do continue
			if !in_part[face_index] do continue
			ca := cluster_of[face_index]
			if ca < 0 || !nodes[ca].alive do continue
			for adj in mesh.adj[face_index] {
				other := adj.other
				if other < 0 || other >= len(mesh.faces) || !in_part[other] do continue
				cb := cluster_of[other]
				if cb < 0 || cb == ca || !nodes[cb].alive do continue
				sim := partuv_dot3(nodes[ca].normal, nodes[cb].normal)
				if sim > best_sim {
					best_sim = sim
					best_a = ca
					best_b = cb
				}
			}
		}
		if best_a < 0 || best_b < 0 do break
		merged_faces := make([dynamic]int, 0, len(nodes[best_a].faces) + len(nodes[best_b].faces), allocator)
		for face in nodes[best_a].faces do append(&merged_faces, face)
		for face in nodes[best_b].faces do append(&merged_faces, face)
		new_index := len(nodes)
		normal_sum := partuv_add3(nodes[best_a].normal_sum, nodes[best_b].normal_sum)
		append(&nodes, PARTUV_TREE_NODE {
			left       = best_a,
			right      = best_b,
			face       = -1,
			alive      = true,
			normal     = partuv_norm3(normal_sum),
			normal_sum = normal_sum,
			faces      = merged_faces,
		})
		nodes[best_a].alive = false
		nodes[best_b].alive = false
		for face in nodes[new_index].faces do cluster_of[face] = new_index
		active_count -= 1
		if active_count <= LEVEL_PARTUV_NORMAL_CANDIDATES {
			append(&candidates, partuv_capture_candidate(nodes[:], allocator))
		}
	}
	for i in 0 ..< len(nodes) {
		if nodes[i].alive {
			root = i
		}
	}
	return nodes, candidates, root
}

@(private)
partuv_sym3_eigen :: proc(mat: [3][3]f32) -> (vectors: [3][3]f32, values: [3]f32, ok: bool) {
	a := mat
	v := [3][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}
	for _ in 0 ..< 32 {
		best := f32(0)
		p, q := 0, 1
		for i in 0 ..< 3 {
			for j in i + 1 ..< 3 {
				if abs(a[i][j]) > best {
					best = abs(a[i][j])
					p, q = i, j
				}
			}
		}
		if best <= 1e-12 do break
		app := a[p][p]
		aqq := a[q][q]
		apq := a[p][q]
		tau := (aqq - app) / (2 * apq)
		t := tau >= 0 ? 1.0 / (tau + math.sqrt(1 + tau * tau)) : -1.0 / (-tau + math.sqrt(1 + tau * tau))
		c := 1.0 / math.sqrt(1 + t * t)
		s := t * c
		a[p][p] = app - t * apq
		a[q][q] = aqq + t * apq
		a[p][q] = 0
		a[q][p] = 0
		for i in 0 ..< 3 {
			if i != p && i != q {
				aip := a[i][p]
				aiq := a[i][q]
				a[i][p] = c * aip - s * aiq
				a[p][i] = a[i][p]
				a[i][q] = s * aip + c * aiq
				a[q][i] = a[i][q]
			}
		}
		for i in 0 ..< 3 {
			vip := v[i][p]
			viq := v[i][q]
			v[i][p] = c * vip - s * viq
			v[i][q] = s * vip + c * viq
		}
	}
	for i in 0 ..< 3 do values[i] = a[i][i]
	vectors = v
	ok = true
	return
}

@(private)
partuv_obb_axes :: proc(
	mesh: ^PARTUV_MESH,
	part_faces: []int,
	allocator: mem.Allocator,
) -> (axes: [3][3]f32, ok: bool) {
	seen := make([]bool, len(mesh.verts), allocator)
	centroid := [3]f32{}
	count := 0
	for face_index in part_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		face := mesh.faces[face_index]
		loop := mesh.face_loops[face.first:face.first + face.count]
		for vid in loop {
			if seen[vid] do continue
			seen[vid] = true
			centroid = partuv_add3(centroid, mesh.verts[vid])
			count += 1
		}
	}
	if count < 4 do return axes, false
	centroid = partuv_scale3(centroid, 1.0 / f32(count))
	xx, xy, xz, yy, yz, zz := f32(0), f32(0), f32(0), f32(0), f32(0), f32(0)
	for used, vid in seen {
		if !used do continue
		d := partuv_sub3(mesh.verts[vid], centroid)
		xx += d[0] * d[0]
		xy += d[0] * d[1]
		xz += d[0] * d[2]
		yy += d[1] * d[1]
		yz += d[1] * d[2]
		zz += d[2] * d[2]
	}
	cov := [3][3]f32{
		{xx, xy, xz},
		{xy, yy, yz},
		{xz, yz, zz},
	}
	vecs, _, eigen_ok := partuv_sym3_eigen(cov)
	if !eigen_ok do return axes, false
	for i in 0 ..< 3 {
		axes[i] = partuv_norm3({vecs[0][i], vecs[1][i], vecs[2][i]})
	}
	return axes, true
}

@(private)
partuv_pair_key :: proc(a, b: int) -> PARTUV_COMP_KEY {
	if a < b do return PARTUV_COMP_KEY{a, b}
	return PARTUV_COMP_KEY{b, a}
}

@(private)
partuv_component_weight :: proc(
	mesh: ^PARTUV_MESH,
	part_faces: []int,
	comp_of: []int,
	allocator: mem.Allocator,
) -> map[PARTUV_COMP_KEY]f32 {
	weights := make(map[PARTUV_COMP_KEY]f32, len(part_faces) * 4, allocator)
	for face_index in part_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		ca := comp_of[face_index]
		if ca < 0 do continue
		for adj in mesh.adj[face_index] {
			other := adj.other
			if other <= face_index || other < 0 || other >= len(mesh.faces) do continue
			cb := comp_of[other]
			if cb < 0 || cb == ca do continue
			key := partuv_pair_key(ca, cb)
			weight := weights[key]
			weights[key] = weight + adj.shared_length
		}
	}
	return weights
}

@(private)
partuv_merge_candidate :: proc(
	ctx: ^PARTUV_CONTEXT,
	part_faces: []int,
	allocator: mem.Allocator,
) -> (set: PARTUV_CHART_SET, ok: bool) {
	mesh := ctx.mesh
	if len(part_faces) <= 1 do return set, false
	axes, axes_ok := partuv_obb_axes(mesh, part_faces, allocator)
	if !axes_ok do return set, false

	label_of := make([]int, len(mesh.faces), allocator)
	for &v in label_of do v = -1
	in_part := make([]bool, len(mesh.faces), allocator)
	for face_index in part_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		in_part[face_index] = true
		face := mesh.faces[face_index]
		best_dot := f32(-1e30)
		best_label := 0
		for axis_i in 0 ..< 3 {
			for sign_index in 0 ..< 2 {
				sign := sign_index == 0 ? f32(1) : f32(-1)
				dir := partuv_scale3(axes[axis_i], sign)
				score := partuv_dot3(face.normal, dir)
				if score > best_dot {
					best_dot = score
					best_label = axis_i * 2 + sign_index
				}
			}
		}
		label_of[face_index] = best_label
	}

	components := make([dynamic]PARTUV_COMPONENT, 0, len(part_faces), allocator)
	comp_of := make([]int, len(mesh.faces), allocator)
	for &v in comp_of do v = -1
	queue := make([dynamic]int, 0, len(part_faces), allocator)
	for face_index in part_faces {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		if comp_of[face_index] >= 0 do continue
		comp_index := len(components)
		comp_faces := make([dynamic]int, 0, 8, allocator)
		append(&components, PARTUV_COMPONENT{faces = comp_faces, alive = true})
		clear(&queue)
		append(&queue, face_index)
		comp_of[face_index] = comp_index
		head := 0
		for head < len(queue) {
			current := queue[head]
			head += 1
			append(&components[comp_index].faces, current)
			for adj in mesh.adj[current] {
				other := adj.other
				if other < 0 || other >= len(mesh.faces) || !in_part[other] do continue
				if comp_of[other] >= 0 || label_of[other] != label_of[current] do continue
				comp_of[other] = comp_index
				append(&queue, other)
			}
		}
	}

	for {
		if ctx.flat_calls >= ctx.flat_cap do break
		weights := partuv_component_weight(mesh, part_faces, comp_of, allocator)
		active := make([dynamic]int, 0, len(components), allocator)
		for comp, i in components {
			if comp.alive do append(&active, i)
		}
		// Sort active components by face count ascending (insertion sort).
		for i in 1 ..< len(active) {
			j := i
			for j > 0 && len(components[active[j]].faces) < len(components[active[j - 1]].faces) {
				active[j], active[j - 1] = active[j - 1], active[j]
				j -= 1
			}
		}

		merged := false
		for comp_index in active {
			if !components[comp_index].alive do continue
			neighbors := make([dynamic]int, 0, 8, allocator)
			neighbor_weights := make([dynamic]f32, 0, 8, allocator)
			for key, weight in weights {
				other := -1
				if key.a == comp_index do other = key.b
				else if key.b == comp_index do other = key.a
				if other < 0 || other >= len(components) || !components[other].alive do continue
				append(&neighbors, other)
				append(&neighbor_weights, weight)
			}
			for i in 1 ..< len(neighbors) {
				j := i
				for j > 0 && neighbor_weights[j] > neighbor_weights[j - 1] {
					neighbors[j], neighbors[j - 1] = neighbors[j - 1], neighbors[j]
					neighbor_weights[j], neighbor_weights[j - 1] = neighbor_weights[j - 1], neighbor_weights[j]
					j -= 1
				}
			}
			for neighbor in neighbors {
				combined_faces := make([dynamic]int, 0,
					len(components[comp_index].faces) + len(components[neighbor].faces), allocator)
				for face in components[comp_index].faces do append(&combined_faces, face)
				for face in components[neighbor].faces do append(&combined_faces, face)
				flat := partuv_flatten_chart(mesh, combined_faces[:], ctx, allocator)
				if !flat.valid || flat.distortion > ctx.threshold do continue
				for face in components[neighbor].faces {
					append(&components[comp_index].faces, face)
					comp_of[face] = comp_index
				}
				components[neighbor].alive = false
				merged = true
				break
			}
			if merged do break
		}
		if !merged do break
	}

	for comp in components {
		if !comp.alive do continue
		partuv_chart_set_add(&set, comp.faces[:], allocator)
	}
	dist, eval_ok := partuv_chart_set_evaluate(&set, ctx, allocator)
	if !eval_ok do return set, false
	return set, dist <= ctx.threshold
}

@(private)
partuv_make_single_face_set :: proc(
	mesh: ^PARTUV_MESH,
	face_indices: []int,
	ctx: ^PARTUV_CONTEXT,
	allocator: mem.Allocator,
) -> PARTUV_CHART_SET {
	set := PARTUV_CHART_SET{}
	for face_index in face_indices {
		if face_index < 0 || face_index >= len(mesh.faces) do continue
		single := make([]int, 1, allocator)
		single[0] = face_index
		partuv_chart_set_add(&set, single, allocator)
	}
	partuv_chart_set_evaluate(&set, ctx, allocator)
	return set
}

@(private)
partuv_search_part :: proc(
	ctx: ^PARTUV_CONTEXT,
	part_faces: []int,
	depth: int,
	allocator: mem.Allocator,
) -> PARTUV_CHART_SET {
	if len(part_faces) == 0 do return PARTUV_CHART_SET{}
	if len(part_faces) == 1 {
		set := PARTUV_CHART_SET{}
		single := make([]int, 1, allocator)
		single[0] = part_faces[0]
		partuv_chart_set_add(&set, single, allocator)
		partuv_chart_set_evaluate(&set, ctx, allocator)
		return set
	}
	if depth > 16 || ctx.flat_calls >= ctx.flat_cap {
		return partuv_make_single_face_set(ctx.mesh, part_faces, ctx, allocator)
	}

	nodes, candidates, root := partuv_agglomerate(ctx, part_faces, allocator)
	best_found := false
	best_set := PARTUV_CHART_SET{}
	best_count := max(int)
	best_dist := f32(1e30)
	for &candidate in candidates {
		dist, eval_ok := partuv_chart_set_evaluate(&candidate, ctx, allocator)
		if !eval_ok || dist > ctx.threshold do continue
		count := len(candidate.charts)
		if !best_found || count < best_count || (count == best_count && dist < best_dist) {
			best_found = true
			best_count = count
			best_dist = dist
			best_set = candidate
		}
	}

	if best_found {
		merge_set, merge_ok := partuv_merge_candidate(ctx, part_faces, allocator)
		if merge_ok && merge_set.valid && merge_set.distortion <= ctx.threshold {
			merge_count := len(merge_set.charts)
			if merge_count < best_count ||
			   (merge_count == best_count && merge_set.distortion < best_dist) {
				best_set = merge_set
				best_dist = merge_set.distortion
			}
		}
		best_set.distortion = best_dist
		best_set.valid = true
		return best_set
	}

	if root >= 0 && nodes[root].left >= 0 && nodes[root].right >= 0 {
		left_faces := nodes[nodes[root].left].faces[:]
		right_faces := nodes[nodes[root].right].faces[:]
		left_set := partuv_search_part(ctx, left_faces, depth + 1, allocator)
		right_set := partuv_search_part(ctx, right_faces, depth + 1, allocator)
		combined := PARTUV_CHART_SET{}
		for chart in left_set.charts do append(&combined.charts, chart)
		for chart in right_set.charts do append(&combined.charts, chart)
		if _, combined_ok := partuv_chart_set_validate_existing(&combined); combined_ok {
			return combined
		}
	}
	return partuv_make_single_face_set(ctx.mesh, part_faces, ctx, allocator)
}

@(private)
partuv_pack_charts :: proc(
	set: ^PARTUV_CHART_SET,
	allocator: mem.Allocator,
) -> bool {
	if len(set.charts) == 0 do return false
	items := make([dynamic]PARTUV_PACK_ITEM, 0, len(set.charts), allocator)
	total_area := f32(0)
	for &chart, chart_index in set.charts {
		if !chart.flat.valid do return false
		w := chart.flat.max_uv[0] - chart.flat.min_uv[0]
		h := chart.flat.max_uv[1] - chart.flat.min_uv[1]
		if !(w > 1e-6) || !(h > 1e-6) do return false
		total_area += w * h
		append(&items, PARTUV_PACK_ITEM {
			chart_index = chart_index,
			w           = w,
			h           = h,
		})
	}
	if !(total_area > 1e-8) do return false
	scale0 := math.sqrt(LEVEL_PARTUV_ATLAS_FILL / total_area)
	for &item in items {
		item.w *= scale0
		item.h *= scale0
	}
	slice.sort_by(items[:], proc(a, b: PARTUV_PACK_ITEM) -> bool {
		if a.h != b.h do return a.h > b.h
		return a.w > b.w
	})

	pad := LEVEL_PARTUV_ATLAS_PADDING
	limit := 1.0 - pad
	cursor_x := pad
	shelf_y := pad
	shelf_h := f32(0)
	used_w := pad
	used_h := pad
	for &item in items {
		if cursor_x > pad && cursor_x + item.w > limit {
			shelf_y += shelf_h + pad
			cursor_x = pad
			shelf_h = 0
		}
		item.x = cursor_x
		item.y = shelf_y
		cursor_x += item.w + pad
		shelf_h = max(shelf_h, item.h)
		used_w = max(used_w, item.x + item.w)
		used_h = max(used_h, item.y + item.h)
	}
	if !(used_w > 0) || !(used_h > 0) do return false
	final_scale := min(1.0 / used_w, 1.0 / used_h)
	total_scale := scale0 * final_scale

	for item in items {
		chart := &set.charts[item.chart_index]
		old_min := chart.flat.min_uv
		old_max := chart.flat.max_uv
		offset := [2]f32{item.x * final_scale, item.y * final_scale}
		for &uv in chart.flat.uvs {
			rel := [2]f32{uv[0] - old_min[0], uv[1] - old_min[1]}
			uv[0] = rel[0] * total_scale + offset[0]
			uv[1] = rel[1] * total_scale + offset[1]
			uv[0] = clamp(uv[0], 0, 1)
			uv[1] = clamp(uv[1], 0, 1)
		}
		chart.flat.min_uv = offset
		chart.flat.max_uv = {
			offset[0] + (old_max[0] - old_min[0]) * total_scale,
			offset[1] + (old_max[1] - old_min[1]) * total_scale,
		}
	}
	return true
}

@(private)
partuv_face_set_uv :: proc(
	brush: ^LEVEL_BRUSH,
	face_index: int,
	desired: [][2]f32,
) -> bool {
	if brush == nil || face_index < 0 || face_index >= len(brush.faces) do return false
	face := &brush.faces[face_index]
	loop := brush_face_loop(brush, face^)
	if len(loop) < 3 || len(desired) != len(loop) do return false
	plane, plane_ok := brush_face_local_plane(brush, face^)
	if !plane_ok do return false
	normal := partuv_norm3(plane.normal)
	u, v := brush_plane_basis(normal)
	n := len(loop)
	mean_a, mean_b := f32(0), f32(0)
	mean_u, mean_v := f32(0), f32(0)
	for i in 0 ..< n {
		a := brush_dot3(u, loop[i])
		b := brush_dot3(v, loop[i])
		mean_a += a
		mean_b += b
		mean_u += desired[i][0]
		mean_v += desired[i][1]
	}
	inv := 1.0 / f32(n)
	mean_a *= inv
	mean_b *= inv
	mean_u *= inv
	mean_v *= inv
	saa, sab, sbb := f32(0), f32(0), f32(0)
	sau, sbu, sav, sbv := f32(0), f32(0), f32(0), f32(0)
	for i in 0 ..< n {
		a := brush_dot3(u, loop[i]) - mean_a
		b := brush_dot3(v, loop[i]) - mean_b
		du := desired[i][0] - mean_u
		dv := desired[i][1] - mean_v
		saa += a * a
		sab += a * b
		sbb += b * b
		sau += a * du
		sbu += b * du
		sav += a * dv
		sbv += b * dv
	}
	det := saa * sbb - sab * sab
	if abs(det) <= 1e-12 do return false
	m00 := (sbb * sau - sab * sbu) / det
	m01 := (-sab * sau + saa * sbu) / det
	m10 := (sbb * sav - sab * sbv) / det
	m11 := (-sab * sav + saa * sbv) / det
	t := [2]f32{
		mean_u - (m00 * mean_a + m01 * mean_b),
		mean_v - (m10 * mean_a + m11 * mean_b),
	}
	face.uv_u = {
		m00 * u[0] + m01 * v[0],
		m00 * u[1] + m01 * v[1],
		m00 * u[2] + m01 * v[2],
	}
	face.uv_v = {
		m10 * u[0] + m11 * v[0],
		m10 * u[1] + m11 * v[1],
		m10 * u[2] + m11 * v[2],
	}
	face.uv_scale = {1, 1}
	face.uv_rotation = 0
	face.uv_offset = t
	return true
}

@(private)
partuv_apply_to_brush :: proc(
	brush: ^LEVEL_BRUSH,
	mesh: ^PARTUV_MESH,
	set: ^PARTUV_CHART_SET,
	allocator: mem.Allocator,
) -> bool {
	changed := false
	for &chart in set.charts {
		if len(chart.flat.vertex_ids) == 0 do continue
		global_to_flat := make([]int, len(mesh.verts), allocator)
		for &v in global_to_flat do v = -1
		for vid, i in chart.flat.vertex_ids do global_to_flat[vid] = i
		for face_index in chart.faces {
			if face_index < 0 || face_index >= len(mesh.faces) do continue
			face := mesh.faces[face_index]
			loop := mesh.face_loops[face.first:face.first + face.count]
			desired := make([][2]f32, len(loop), allocator)
			valid := true
			for vid, k in loop {
				local := global_to_flat[vid]
				if local < 0 {
					valid = false
					break
				}
				desired[k] = chart.flat.uvs[local]
			}
			if !valid do continue
			if partuv_face_set_uv(brush, face.brush_face, desired) do changed = true
		}
	}
	return changed
}

@(private)
level_uv_partuv_unwrap :: proc(
	brush: ^LEVEL_BRUSH,
	face_indices: []int,
	allocator: mem.Allocator,
) -> (changed: bool, chart_count: int) {
	if brush == nil || len(face_indices) == 0 do return false, 0
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return false, 0
	defer virtual.arena_destroy(&arena)
	arena_alloc := virtual.arena_allocator(&arena)

	mesh, built := partuv_mesh_build(brush, face_indices, arena_alloc)
	if !built do return false, 0
	ctx := PARTUV_CONTEXT {
		mesh      = &mesh,
		threshold = LEVEL_PARTUV_DISTORTION_THRESHOLD,
		flat_cap  = LEVEL_PARTUV_FLATTEN_CAP,
	}

	visited := make([]bool, len(mesh.faces), arena_alloc)
	parts := make([dynamic][dynamic]int, 0, 8, arena_alloc)
	queue := make([dynamic]int, 0, len(mesh.faces), arena_alloc)
	for face_index in 0 ..< len(mesh.faces) {
		if visited[face_index] do continue
		part := make([dynamic]int, 0, 16, arena_alloc)
		append(&parts, part)
		part_index := len(parts) - 1
		clear(&queue)
		append(&queue, face_index)
		visited[face_index] = true
		head := 0
		for head < len(queue) {
			current := queue[head]
			head += 1
			append(&parts[part_index], current)
			for adj in mesh.adj[current] {
				other := adj.other
				if other < 0 || other >= len(mesh.faces) || visited[other] do continue
				visited[other] = true
				append(&queue, other)
			}
		}
	}

	final_set := PARTUV_CHART_SET{}
	for part in parts {
		part_set := partuv_search_part(&ctx, part[:], 0, arena_alloc)
		for chart in part_set.charts do append(&final_set.charts, chart)
	}
	if len(final_set.charts) == 0 do return false, 0
	if _, ok := partuv_chart_set_validate_existing(&final_set); !ok do return false, 0
	if !partuv_pack_charts(&final_set, arena_alloc) do return false, 0
	changed = partuv_apply_to_brush(brush, &mesh, &final_set, arena_alloc)
	return changed, len(final_set.charts)
}
