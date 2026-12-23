// Viewport selection tools: Single click, Box (fully contained), Marquee
// (rectangle intersect) and Loop (freehand lasso). Drags draw a screen shape
// and release selects brushes or sub-elements.
package BF_Editor_Level

import "base:runtime"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

@(private)
LEVEL_BRUSH_MARQUEE_THRESHOLD :: f32(4)

@(private)
LEVEL_BRUSH_LASSO_MAX_POINTS :: 256

@(private)
LEVEL_BRUSH_LASSO_MIN_STEP :: f32(3)

@(private)
level_geometry_marquee_rect :: proc() -> [4]f32 {
	a := LEVEL.brush_marquee_start
	b := LEVEL.brush_marquee_current
	return {min(a[0], b[0]), min(a[1], b[1]), abs(b[0] - a[0]), abs(b[1] - a[1])}
}

@(private)
level_geometry_marquee_cancel :: proc() {
	LEVEL.brush_marquee_pending = false
	LEVEL.brush_marquee_active = false
	LEVEL.brush_lasso_count = 0
	if LEVEL.brush_marquee_widget != 0 do level_set_visible(LEVEL.brush_marquee_widget, false)
}

@(private)
level_geometry_lasso_record :: proc(x, y: f32) {
	if LEVEL.select_method != .Loop do return
	count := LEVEL.brush_lasso_count
	if count > 0 {
		last := LEVEL.brush_lasso_points[count - 1]
		dx := x - last[0]
		dy := y - last[1]
		if dx * dx + dy * dy < LEVEL_BRUSH_LASSO_MIN_STEP * LEVEL_BRUSH_LASSO_MIN_STEP {
			return
		}
	}
	if count >= LEVEL_BRUSH_LASSO_MAX_POINTS do return
	LEVEL.brush_lasso_points[count] = {x, y}
	LEVEL.brush_lasso_count = count + 1
}

@(private)
level_geometry_marquee_begin :: proc(rect: [4]f32, pane: int, x, y: f32, mods: u32) {
	level_geometry_marquee_cancel()
	LEVEL.brush_marquee_pending = true
	LEVEL.brush_marquee_start = {x, y}
	LEVEL.brush_marquee_current = {x, y}
	LEVEL.brush_marquee_pane = pane
	LEVEL.brush_marquee_rect = rect
	LEVEL.brush_marquee_additive = (mods & (CoreUI.UI_MOD_SHIFT | CoreUI.UI_MOD_CTRL)) != 0
	LEVEL.brush_marquee_toggle = (mods & CoreUI.UI_MOD_CTRL) != 0
	LEVEL.brush_marquee_subtract = (mods & CoreUI.UI_MOD_ALT) != 0
	LEVEL.brush_lasso_count = 0
	level_geometry_lasso_record(x, y)
}

// level_geometry_selection_clear_click clears the active aspect's selection on
// an unmodified click that missed every element.
@(private)
level_geometry_selection_clear_click :: proc() {
	switch LEVEL.brush_select_mode {
	case .Object, .Pivot:
		level_brush_selection_clear()
		if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
			ep.clear_selection(ep.instance)
		}
	case .Vertex, .Edge, .Face:
		level_brush_elements_clear_active()
	}
}

@(private)
level_geometry_marquee_click :: proc() {
	if LEVEL.brush_marquee_additive || LEVEL.brush_marquee_toggle || LEVEL.brush_marquee_subtract {
		return
	}
	level_geometry_selection_clear_click()
}

// level_geometry_press_miss handles a viewport press that hit no brush. Object
// mode with Single selection falls through to host entity picking; drag tools
// start a selection shape and Single clears the active selection.
@(private)
level_geometry_press_miss :: proc(
	rect: [4]f32,
	pane: int,
	x, y: f32,
	mods: u32,
) -> bool {
	if !level_brush_press_owns_miss() {
		if len(LEVEL.selected_brush_ids) > 0 {
			level_brush_selection_clear()
			level_brush_gizmo_release()
		}
		return false
	}
	if level_brush_select_method_drags() {
		level_geometry_marquee_begin(rect, pane, x, y, mods)
	} else if (mods & (CoreUI.UI_MOD_SHIFT | CoreUI.UI_MOD_CTRL | CoreUI.UI_MOD_ALT)) == 0 {
		level_geometry_selection_clear_click()
	}
	return true
}

// === Screen-space selection primitives ===

@(private)
level_geometry_point_in_rect :: proc(p: [2]f32, r: [4]f32) -> bool {
	return p[0] >= r[0] && p[0] <= r[0] + r[2] && p[1] >= r[1] && p[1] <= r[1] + r[3]
}

@(private)
level_geometry_orient2 :: proc(a, b, c: [2]f32) -> f32 {
	return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
}

@(private)
level_geometry_point_on_segment :: proc(p, a, b: [2]f32) -> bool {
	return p[0] >= min(a[0], b[0]) - 1e-5 && p[0] <= max(a[0], b[0]) + 1e-5 &&
	       p[1] >= min(a[1], b[1]) - 1e-5 && p[1] <= max(a[1], b[1]) + 1e-5
}

@(private)
level_geometry_segments_intersect :: proc(a, b, c, d: [2]f32) -> bool {
	o1 := level_geometry_orient2(a, b, c)
	o2 := level_geometry_orient2(a, b, d)
	o3 := level_geometry_orient2(c, d, a)
	o4 := level_geometry_orient2(c, d, b)
	if ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) &&
	   ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0)) {
		return true
	}
	if abs(o1) <= 1e-5 && level_geometry_point_on_segment(c, a, b) do return true
	if abs(o2) <= 1e-5 && level_geometry_point_on_segment(d, a, b) do return true
	if abs(o3) <= 1e-5 && level_geometry_point_on_segment(a, c, d) do return true
	if abs(o4) <= 1e-5 && level_geometry_point_on_segment(b, c, d) do return true
	return false
}

@(private)
level_geometry_segment_intersects_rect :: proc(a, b: [2]f32, r: [4]f32) -> bool {
	if level_geometry_point_in_rect(a, r) || level_geometry_point_in_rect(b, r) do return true
	corners := [4][2]f32 {
		{r[0], r[1]},
		{r[0] + r[2], r[1]},
		{r[0] + r[2], r[1] + r[3]},
		{r[0], r[1] + r[3]},
	}
	for i in 0 ..< 4 {
		if level_geometry_segments_intersect(a, b, corners[i], corners[(i + 1) % 4]) {
			return true
		}
	}
	return false
}

@(private)
level_geometry_point_in_lasso :: proc(p: [2]f32) -> bool {
	count := LEVEL.brush_lasso_count
	if count < 3 do return false
	inside := false
	prev := LEVEL.brush_lasso_points[count - 1]
	for i in 0 ..< count {
		cur := LEVEL.brush_lasso_points[i]
		if (cur[1] > p[1]) != (prev[1] > p[1]) {
			x := cur[0] + (p[1] - cur[1]) / (prev[1] - cur[1]) * (prev[0] - cur[0])
			if p[0] < x do inside = !inside
		}
		prev = cur
	}
	return inside
}

@(private)
level_geometry_segment_intersects_lasso :: proc(a, b: [2]f32) -> bool {
	count := LEVEL.brush_lasso_count
	if count < 2 do return false
	if level_geometry_point_in_lasso(a) || level_geometry_point_in_lasso(b) do return true
	if count < 3 do return false
	prev := LEVEL.brush_lasso_points[count - 1]
	for i in 0 ..< count {
		cur := LEVEL.brush_lasso_points[i]
		if level_geometry_segments_intersect(a, b, prev, cur) do return true
		prev = cur
	}
	return false
}

@(private)
level_geometry_point_hits :: proc(p: [2]f32, rect: [4]f32, method: LEVEL_BRUSH_SELECT_METHOD) -> bool {
	switch method {
	case .Box, .Marquee: return level_geometry_point_in_rect(p, rect)
	case .Loop: return level_geometry_point_in_lasso(p)
	case .Single:
	}
	return false
}

@(private)
level_geometry_segment_hits :: proc(
	a, b: [2]f32,
	rect: [4]f32,
	method: LEVEL_BRUSH_SELECT_METHOD,
) -> bool {
	switch method {
	case .Box:
		return level_geometry_point_in_rect(a, rect) && level_geometry_point_in_rect(b, rect)
	case .Marquee:
		return level_geometry_segment_intersects_rect(a, b, rect)
	case .Loop:
		return level_geometry_segment_intersects_lasso(a, b)
	case .Single:
	}
	return false
}

@(private)
level_geometry_face_matches :: proc(
	brush: ^LEVEL_BRUSH,
	face: LEVEL_BRUSH_FACE,
	view_rect: [4]f32,
	pane: int,
	rect: [4]f32,
	method: LEVEL_BRUSH_SELECT_METHOD,
) -> bool {
	loop := brush_face_loop(brush, face)
	if len(loop) < 3 do return false
	points := make([dynamic][2]f32, 0, len(loop), context.temp_allocator)
	projected := make([dynamic]bool, 0, len(loop), context.temp_allocator)
	for local in loop {
		world := level_brush_local_to_world(brush, local)
		sx, sy, ok := level_brush_viewport_project(world, view_rect, pane)
		append(&points, [2]f32{sx, sy})
		append(&projected, ok)
	}
	switch method {
	case .Box:
		for point, i in points {
			if !projected[i] || !level_geometry_point_in_rect(point, rect) do return false
		}
		return true
	case .Marquee:
		for point, i in points {
			if !projected[i] do continue
			if level_geometry_point_in_rect(point, rect) do return true
		}
		for i in 0 ..< len(points) {
			j := (i + 1) % len(points)
			if !projected[i] || !projected[j] do continue
			if level_geometry_segment_intersects_rect(points[i], points[j], rect) do return true
		}
	case .Loop:
		for point, i in points {
			if !projected[i] do continue
			if level_geometry_point_in_lasso(point) do return true
		}
		for i in 0 ..< len(points) {
			j := (i + 1) % len(points)
			if !projected[i] || !projected[j] do continue
			if level_geometry_segment_intersects_lasso(points[i], points[j]) do return true
		}
	case .Single:
		return false
	}
	centroid, centroid_ok := level_brush_face_centroid(brush, face)
	if centroid_ok {
		sx, sy, ok := level_brush_viewport_project(centroid, view_rect, pane)
		if ok {
			p := [2]f32{sx, sy}
			if method == .Marquee do return level_geometry_point_in_rect(p, rect)
			if method == .Loop do return level_geometry_point_in_lasso(p)
		}
	}
	return false
}

@(private)
level_geometry_marquee_apply :: proc() {
	rect := level_geometry_marquee_rect()
	pane := LEVEL.brush_marquee_pane
	view_rect := LEVEL.brush_marquee_rect
	additive := LEVEL.brush_marquee_additive
	toggle := LEVEL.brush_marquee_toggle
	subtract := LEVEL.brush_marquee_subtract
	method := LEVEL.select_method
	if method == .Single do return

	mode := LEVEL.brush_select_mode
	if mode == .Object || mode == .Pivot {
		if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
			ep.clear_selection(ep.instance)
		}
		matches := make([dynamic]CoreEditor.Level_Object_ID, 0, 8, context.temp_allocator)
		for &brush in LEVEL_DOC_VALUE.surface.brushes {
			if brush.hidden || !level_layer_object_visible(brush.id) do continue
			if !level_brush_selection_valid(brush.id) do continue
			screen := make([dynamic][2]f32, 0, 16, context.temp_allocator)
			projected := make([dynamic]bool, 0, 16, context.temp_allocator)
			lo := [2]f32{1e30, 1e30}
			hi := [2]f32{-1e30, -1e30}
			any := false
			topology, topo_error := level_brush_local_topology(&brush, context.temp_allocator)
			defer if topo_error == .None do level_brush_topology_free(&topology)
			has_topology := topo_error == .None && len(topology.vertices) > 0
			if has_topology {
				for vertex in topology.vertices {
					world := level_brush_local_to_world(&brush, vertex)
					sx, sy, projected_ok := level_brush_viewport_project(world, view_rect, pane)
					append(&screen, [2]f32{sx, sy})
					append(&projected, projected_ok)
					if !projected_ok do continue
					lo[0] = min(lo[0], sx)
					lo[1] = min(lo[1], sy)
					hi[0] = max(hi[0], sx)
					hi[1] = max(hi[1], sy)
					any = true
				}
			} else {
				half := brush.size * 0.5
				for i in 0 ..< 8 {
					local := [3]f32 {
						(i & 1) != 0 ? half.x : -half.x,
						(i & 2) != 0 ? half.y : -half.y,
						(i & 4) != 0 ? half.z : -half.z,
					}
					world := level_brush_local_to_world(&brush, local)
					sx, sy, projected_ok := level_brush_viewport_project(world, view_rect, pane)
					append(&screen, [2]f32{sx, sy})
					append(&projected, projected_ok)
					if !projected_ok do continue
					lo[0] = min(lo[0], sx)
					lo[1] = min(lo[1], sy)
					hi[0] = max(hi[0], sx)
					hi[1] = max(hi[1], sy)
					any = true
				}
			}
			if !any do continue
			matched := false
			switch method {
			case .Box:
				matched = lo[0] >= rect[0] && lo[1] >= rect[1] &&
					hi[0] <= rect[0] + rect[2] && hi[1] <= rect[1] + rect[3]
			case .Marquee:
				matched = lo[0] <= rect[0] + rect[2] && hi[0] >= rect[0] &&
					lo[1] <= rect[1] + rect[3] && hi[1] >= rect[1]
			case .Loop:
				for point, i in screen {
					if !projected[i] do continue
					if level_geometry_point_in_lasso(point) {
						matched = true
						break
					}
				}
				if !matched {
					if has_topology {
						for edge in topology.edges {
							if int(edge[0]) >= len(screen) || int(edge[1]) >= len(screen) {
								continue
							}
							if !projected[edge[0]] || !projected[edge[1]] do continue
							if level_geometry_segment_intersects_lasso(
								screen[edge[0]], screen[edge[1]],
							) {
								matched = true
								break
							}
						}
					} else {
						for i in 0 ..< 8 {
							if !projected[i] do continue
							for axis in 0 ..< 3 {
								j := i ~ (1 << uint(axis))
								if j <= i || j >= 8 || !projected[j] do continue
								if level_geometry_segment_intersects_lasso(
									screen[i], screen[j],
								) {
									matched = true
									break
								}
							}
							if matched do break
						}
					}
				}
			case .Single:
			}
			if matched do append(&matches, brush.id)
		}
		if subtract {
			for id in matches {
				if level_brush_selection_has(id) {
					_ = level_brush_selection_toggle(id)
				}
			}
			return
		}
		if toggle {
			for id in matches do _ = level_brush_selection_toggle(id)
			return
		}
		if additive {
			for id in matches do _ = level_brush_selection_add(id)
			return
		}
		level_brush_selection_clear()
		for id in matches do _ = level_brush_selection_add(id)
		return
	}

	// Sub-element marquee operates on the active single brush.
	if len(LEVEL.selected_brush_ids) != 1 do return
	brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if brush_index < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	if !level_brush_kind_is_editable(brush.kind) do return
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return

	screen := make([dynamic][2]f32, 0, len(topology.vertices), context.temp_allocator)
	projected := make([dynamic]bool, 0, len(topology.vertices), context.temp_allocator)
	for vertex in topology.vertices {
		world := level_brush_local_to_world(brush, vertex)
		sx, sy, ok := level_brush_viewport_project(world, view_rect, pane)
		append(&screen, [2]f32{sx, sy})
		append(&projected, ok)
	}

	if mode == .Vertex {
		matches := make([dynamic]int, 0, len(topology.vertices), context.temp_allocator)
		for i in 0 ..< len(topology.vertices) {
			if !projected[i] do continue
			if level_geometry_point_hits(screen[i], rect, method) do append(&matches, i)
		}
		if subtract {
			for i in matches {
				if level_brush_elements_has_vertex(i) do _ = level_brush_elements_toggle_vertex(i)
			}
		} else if toggle {
			for i in matches do _ = level_brush_elements_toggle_vertex(i)
		} else if additive {
			for i in matches do level_brush_elements_add_vertex(i)
		} else {
			clear(&LEVEL.brush_elem_vertices)
			for i in matches do level_brush_elements_add_vertex(i)
			if len(LEVEL.brush_elem_vertices) == 0 do LEVEL.brush_edit_fields.vertex_last = -1
		}
		return
	}
	if mode == .Edge {
		matches := make([dynamic]int, 0, len(topology.edges), context.temp_allocator)
		for edge, i in topology.edges {
			if int(edge[0]) >= len(screen) || int(edge[1]) >= len(screen) do continue
			if !projected[edge[0]] || !projected[edge[1]] do continue
			if level_geometry_segment_hits(screen[edge[0]], screen[edge[1]], rect, method) {
				append(&matches, i)
			}
		}
		if subtract {
			for i in matches {
				if level_brush_elements_has_edge(i) do _ = level_brush_elements_toggle_edge(i)
			}
		} else if toggle {
			for i in matches do _ = level_brush_elements_toggle_edge(i)
		} else if additive {
			for i in matches do level_brush_elements_add_edge(i)
		} else {
			clear(&LEVEL.brush_elem_edges)
			for i in matches do level_brush_elements_add_edge(i)
			if len(LEVEL.brush_elem_edges) == 0 do LEVEL.brush_edit_fields.edge_last = -1
		}
		return
	}
	if mode == .Face {
		matches := make([dynamic]u32, 0, len(brush.faces), context.temp_allocator)
		for face in brush.faces {
			if level_geometry_face_matches(brush, face, view_rect, pane, rect, method) {
				append(&matches, face.id)
			}
		}
		if subtract {
			for id in matches {
				if level_brush_elements_has_face(id) do _ = level_brush_elements_toggle_face(id)
			}
		} else if toggle {
			for id in matches do _ = level_brush_elements_toggle_face(id)
		} else if additive {
			for id in matches do level_brush_elements_add_face(id)
		} else {
			clear(&LEVEL.brush_elem_faces)
			for id in matches do level_brush_elements_add_face(id)
			if len(LEVEL.brush_elem_faces) == 0 do LEVEL.brush_face_fields.face_id = 0
		}
		return
	}
}

@(private)
level_geometry_marquee_step :: proc() {
	if !LEVEL.brush_marquee_pending && !LEVEL.brush_marquee_active do return
	if !level_brush_selection_available() {
		level_geometry_marquee_cancel()
		return
	}
	ptr := level_pointer()
	if !ptr.known {
		level_geometry_marquee_cancel()
		return
	}
	level_geometry_lasso_record(ptr.x, ptr.y)
	if LEVEL.brush_marquee_active {
		LEVEL.brush_marquee_current = {ptr.x, ptr.y}
		if ptr.released || !ptr.down {
			level_geometry_marquee_apply()
			level_geometry_marquee_cancel()
			return
		}
		if LEVEL.brush_marquee_widget != 0 {
			level_set_offsets(LEVEL.brush_marquee_widget, level_geometry_marquee_rect())
			level_set_visible(LEVEL.brush_marquee_widget, true)
		}
		return
	}
	if !ptr.down && !ptr.pressed {
		LEVEL.brush_marquee_pending = false
		level_geometry_marquee_click()
		LEVEL.brush_lasso_count = 0
		return
	}
	dx := ptr.x - LEVEL.brush_marquee_start[0]
	dy := ptr.y - LEVEL.brush_marquee_start[1]
	if dx * dx + dy * dy >= LEVEL_BRUSH_MARQUEE_THRESHOLD * LEVEL_BRUSH_MARQUEE_THRESHOLD {
		LEVEL.brush_marquee_pending = false
		LEVEL.brush_marquee_active = true
		LEVEL.brush_marquee_current = {ptr.x, ptr.y}
		if LEVEL.brush_marquee_widget != 0 {
			level_set_offsets(LEVEL.brush_marquee_widget, level_geometry_marquee_rect())
			level_set_visible(LEVEL.brush_marquee_widget, true)
		}
	}
}
