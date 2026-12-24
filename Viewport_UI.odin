// Blender-style viewport controls: a top-left mode icon bar and a left-side
// sculpt tool column, both owned by an overlay panel clamped to the viewport.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import CoreUI "../../Core/UI"
import CoreEditor "../../Core/Editor"

@(private)
ICON_SIZE :: 20
@(private)
ICON_PIXELS :: ICON_SIZE * ICON_SIZE * 4
@(private)
ICON_PAD :: f32(6)
@(private)
ICON_BUTTON :: f32(24)
@(private)
ICON_GAP :: f32(2)
// Room reserved at the top of the viewport for the host's Godot-style
// "Perspective" projection pill so the mode bar starts below it.
@(private)
LEVEL_VIEWPORT_TOP_INSET :: f32(30)

@(private)
ICON_INK := [4]u8{228, 233, 242, 255}
@(private)
ICON_ACCENT := [4]u8{120, 190, 255, 255}

@(private)
LEVEL_ICON_OVERLAY_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	blank       = true,
	no_margin   = true,
	clip        = true,
}

@(private)
LEVEL_ICON_BUTTON_STYLE := CoreUI.UI_Widget_Style {
	has_anchors  = true,
	anchors      = {0, 0, 0, 0},
	has_box      = true,
	bg           = {0.08, 0.09, 0.11, 0.88},
	border       = {0.34, 0.37, 0.43, 0.95},
	border_width = 1,
	corner_radius = 2,
	no_margin    = true,
	text         = {align = 1, valign = 1},
}

@(private)
LEVEL_ICON_BUTTON_ACTIVE_STYLE := CoreUI.UI_Widget_Style {
	has_anchors  = true,
	anchors      = {0, 0, 0, 0},
	has_box      = true,
	bg           = {0.19, 0.42, 0.78, 0.95},
	border       = {0.62, 0.83, 1.0, 1.0},
	border_width = 1,
	corner_radius = 2,
	no_margin    = true,
	text         = {align = 1, valign = 1},
}

@(private)
LEVEL_ICON_IMAGE_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 1},
	blank       = true,
	no_margin   = true,
	square      = true,
}

// === Minimal pixel-icon painter ===

@(private)
icon_put :: proc(buf: ^[ICON_PIXELS]u8, x, y: int, colour: [4]u8) {
	if x < 0 || x >= ICON_SIZE || y < 0 || y >= ICON_SIZE do return
	at := (y * ICON_SIZE + x) * 4
	buf[at + 0] = colour[0]
	buf[at + 1] = colour[1]
	buf[at + 2] = colour[2]
	buf[at + 3] = colour[3]
}

@(private)
icon_clear :: proc(buf: ^[ICON_PIXELS]u8) {
	for &b in buf do b = 0
}

@(private)
icon_rect :: proc(buf: ^[ICON_PIXELS]u8, x0, y0, x1, y1: int, colour: [4]u8) {
	for y in max(y0, 0) ..< min(y1, ICON_SIZE) {
		for x in max(x0, 0) ..< min(x1, ICON_SIZE) {
			icon_put(buf, x, y, colour)
		}
	}
}

@(private)
icon_line :: proc(buf: ^[ICON_PIXELS]u8, x0, y0, x1, y1: int, colour: [4]u8, thickness := 2) {
	dx := abs(x1 - x0)
	dy := abs(y1 - y0)
	sx := x0 < x1 ? 1 : -1
	sy := y0 < y1 ? 1 : -1
	err := dx - dy
	x, y := x0, y0
	for {
		for oy in 0 ..< thickness {
			for ox in 0 ..< thickness {
				icon_put(buf, x + ox - thickness / 2, y + oy - thickness / 2, colour)
			}
		}
		if x == x1 && y == y1 do break
		e2 := err * 2
		if e2 > -dy {
			err -= dy
			x += sx
		}
		if e2 < dx {
			err += dx
			y += sy
		}
	}
}

@(private)
icon_rect_outline :: proc(buf: ^[ICON_PIXELS]u8, x0, y0, x1, y1: int, colour: [4]u8, thickness := 2) {
	icon_rect(buf, x0, y0, x1, y0 + thickness, colour)
	icon_rect(buf, x0, y1 - thickness, x1, y1, colour)
	icon_rect(buf, x0, y0, x0 + thickness, y1, colour)
	icon_rect(buf, x1 - thickness, y0, x1, y1, colour)
}

@(private)
icon_circle :: proc(buf: ^[ICON_PIXELS]u8, cx, cy, radius: int, colour: [4]u8, ring := false) {
	inner := radius - 2
	for y in cy - radius ..= cy + radius {
		for x in cx - radius ..= cx + radius {
			dx := x - cx
			dy := y - cy
			d2 := dx * dx + dy * dy
			if d2 > radius * radius do continue
			if ring && d2 <= inner * inner do continue
			icon_put(buf, x, y, colour)
		}
	}
}

@(private)
icon_triangle :: proc(buf: ^[ICON_PIXELS]u8, ax, ay, bx, by, cx, cy: int, colour: [4]u8) {
	min_x := min(ax, min(bx, cx))
	max_x := max(ax, max(bx, cx))
	min_y := min(ay, min(by, cy))
	max_y := max(ay, max(by, cy))
	edge :: proc(a, b, c: [2]int) -> int {
		return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
	}
	area := edge({ax, ay}, {bx, by}, {cx, cy})
	if area == 0 do return
	for y in max(min_y, 0) ..= min(max_y, ICON_SIZE - 1) {
		for x in max(min_x, 0) ..= min(max_x, ICON_SIZE - 1) {
			p := [2]int{x, y}
			w0 := edge({bx, by}, {cx, cy}, p)
			w1 := edge({cx, cy}, {ax, ay}, p)
			w2 := edge({ax, ay}, {bx, by}, p)
			inside := area > 0 ? (w0 >= 0 && w1 >= 0 && w2 >= 0) : (w0 <= 0 && w1 <= 0 && w2 <= 0)
			if inside do icon_put(buf, x, y, colour)
		}
	}
}

// === Icon painters ===

@(private) icon_mode_select :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_triangle(buf, 4, 2, 4, 17, 9, 12, ICON_INK)
	icon_line(buf, 9, 12, 14, 16, ICON_INK, 2)
}

@(private) icon_mode_terrain :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_triangle(buf, 1, 17, 7, 7, 13, 17, ICON_INK)
	icon_triangle(buf, 8, 17, 14, 8, 19, 17, ICON_INK)
}

@(private) icon_mode_sculpt :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 4, 16, 13, 7, ICON_INK, 3)
	icon_circle(buf, 15, 5, 3, ICON_ACCENT)
}

@(private) icon_mode_splat :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 12, 5, ICON_INK)
	icon_triangle(buf, 10, 2, 6, 11, 14, 11, ICON_INK)
}

@(private) icon_mode_geometry :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect_outline(buf, 4, 6, 16, 17, ICON_INK, 2)
	icon_line(buf, 4, 6, 10, 2, ICON_INK, 2)
	icon_line(buf, 10, 2, 16, 6, ICON_INK, 2)
	icon_line(buf, 10, 2, 10, 12, ICON_ACCENT, 1)
}

@(private) icon_mode_socket :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 10, 6, ICON_INK, true)
	icon_rect(buf, 9, 9, 12, 12, ICON_ACCENT)
	icon_line(buf, 10, 2, 10, 5, ICON_ACCENT, 1)
	icon_line(buf, 10, 15, 10, 18, ICON_ACCENT, 1)
	icon_line(buf, 2, 10, 5, 10, ICON_ACCENT, 1)
	icon_line(buf, 15, 10, 18, 10, ICON_ACCENT, 1)
}

@(private) icon_mode_uv :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect_outline(buf, 3, 3, 18, 18, ICON_INK, 1)
	icon_line(buf, 10, 4, 10, 17, ICON_ACCENT, 1)
	icon_line(buf, 4, 10, 17, 10, ICON_ACCENT, 1)
	icon_line(buf, 3, 13, 18, 13, ICON_INK, 1)
}

@(private) icon_brush_mode_object :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 10, 2, 17, 6, ICON_INK, 1)
	icon_line(buf, 17, 6, 17, 14, ICON_INK, 1)
	icon_line(buf, 17, 14, 10, 18, ICON_INK, 1)
	icon_line(buf, 10, 18, 3, 14, ICON_INK, 1)
	icon_line(buf, 3, 14, 3, 6, ICON_INK, 1)
	icon_line(buf, 3, 6, 10, 2, ICON_INK, 1)
	icon_line(buf, 3, 6, 10, 10, ICON_ACCENT, 1)
	icon_line(buf, 10, 10, 17, 6, ICON_ACCENT, 1)
	icon_line(buf, 10, 10, 10, 18, ICON_ACCENT, 1)
}

@(private) icon_brush_mode_pivot :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 10, 6, ICON_INK, true)
	icon_rect(buf, 9, 9, 12, 12, ICON_ACCENT)
	icon_line(buf, 10, 1, 10, 4, ICON_ACCENT, 1)
	icon_line(buf, 10, 16, 10, 19, ICON_ACCENT, 1)
	icon_line(buf, 1, 10, 4, 10, ICON_ACCENT, 1)
	icon_line(buf, 16, 10, 19, 10, ICON_ACCENT, 1)
}

@(private) icon_brush_mode_vertex :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect_outline(buf, 4, 4, 17, 17, ICON_INK, 1)
	icon_rect(buf, 3, 3, 7, 7, ICON_ACCENT)
	icon_rect(buf, 14, 3, 18, 7, ICON_INK)
	icon_rect(buf, 3, 14, 7, 18, ICON_INK)
	icon_rect(buf, 14, 14, 18, 18, ICON_INK)
}

@(private) icon_brush_mode_edge :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect_outline(buf, 4, 4, 17, 17, ICON_INK, 1)
	icon_line(buf, 4, 4, 16, 4, ICON_ACCENT, 3)
	icon_rect(buf, 2, 2, 5, 5, ICON_INK)
	icon_rect(buf, 15, 2, 18, 5, ICON_INK)
}

@(private) icon_brush_mode_face :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect(buf, 4, 4, 17, 17, ICON_INK)
	icon_rect(buf, 6, 6, 15, 15, ICON_ACCENT)
}

@(private) icon_tool_raise :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 10, 16, 10, 5, ICON_INK, 2)
	icon_line(buf, 10, 5, 6, 9, ICON_INK, 2)
	icon_line(buf, 10, 5, 14, 9, ICON_INK, 2)
	icon_rect(buf, 3, 17, 17, 19, ICON_ACCENT)
}

@(private) icon_tool_lower :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 10, 3, 10, 14, ICON_INK, 2)
	icon_line(buf, 10, 14, 6, 10, ICON_INK, 2)
	icon_line(buf, 10, 14, 14, 10, ICON_INK, 2)
	icon_rect(buf, 3, 17, 17, 19, ICON_ACCENT)
}

@(private) icon_tool_draw_sharp :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_triangle(buf, 10, 2, 5, 17, 15, 17, ICON_INK)
	icon_line(buf, 10, 5, 10, 14, ICON_ACCENT, 1)
}

@(private) icon_tool_clay :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 11, 6, ICON_INK)
	icon_rect(buf, 3, 15, 17, 18, ICON_ACCENT)
}

@(private) icon_tool_clay_strips :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect(buf, 3, 4, 17, 7, ICON_INK)
	icon_rect(buf, 3, 9, 17, 12, ICON_INK)
	icon_rect(buf, 3, 14, 17, 17, ICON_INK)
}

@(private) icon_tool_layer :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect(buf, 4, 4, 16, 8, ICON_INK)
	icon_rect(buf, 3, 11, 17, 16, ICON_ACCENT)
}

@(private) icon_tool_inflate :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 10, 7, ICON_INK, true)
	icon_line(buf, 10, 6, 10, 14, ICON_INK, 2)
	icon_line(buf, 6, 10, 14, 10, ICON_INK, 2)
}

@(private) icon_tool_crease :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 3, 5, 10, 16, ICON_INK, 2)
	icon_line(buf, 17, 5, 10, 16, ICON_INK, 2)
	icon_circle(buf, 10, 16, 1, ICON_ACCENT)
}

@(private) icon_tool_smooth :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 2, 11, 5, 6, ICON_INK, 2)
	icon_line(buf, 5, 6, 8, 14, ICON_INK, 2)
	icon_line(buf, 8, 14, 12, 6, ICON_INK, 2)
	icon_line(buf, 12, 6, 15, 13, ICON_INK, 2)
	icon_line(buf, 15, 13, 18, 9, ICON_INK, 2)
}

@(private) icon_tool_flatten :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_rect(buf, 3, 12, 17, 15, ICON_INK)
	icon_line(buf, 10, 3, 10, 10, ICON_ACCENT, 2)
	icon_line(buf, 10, 3, 7, 6, ICON_ACCENT, 1)
	icon_line(buf, 10, 3, 13, 6, ICON_ACCENT, 1)
}

@(private) icon_tool_scrape :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 4, 14, 16, 5, ICON_INK, 3)
	icon_rect(buf, 3, 16, 17, 18, ICON_ACCENT)
}

@(private) icon_tool_fill :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 3, 7, 7, 16, ICON_INK, 2)
	icon_line(buf, 17, 7, 13, 16, ICON_INK, 2)
	icon_line(buf, 7, 16, 13, 16, ICON_INK, 2)
	icon_line(buf, 10, 2, 10, 12, ICON_ACCENT, 2)
	icon_line(buf, 10, 12, 7, 9, ICON_ACCENT, 1)
	icon_line(buf, 10, 12, 13, 9, ICON_ACCENT, 1)
}

@(private) icon_tool_pinch :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 2, 10, 8, 10, ICON_INK, 2)
	icon_line(buf, 8, 10, 5, 7, ICON_INK, 2)
	icon_line(buf, 8, 10, 5, 13, ICON_INK, 2)
	icon_line(buf, 18, 10, 12, 10, ICON_INK, 2)
	icon_line(buf, 12, 10, 15, 7, ICON_INK, 2)
	icon_line(buf, 12, 10, 15, 13, ICON_INK, 2)
	icon_line(buf, 10, 4, 10, 16, ICON_ACCENT, 1)
}

@(private) icon_tool_stamp :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_circle(buf, 10, 10, 6, ICON_INK, true)
	icon_circle(buf, 10, 10, 2, ICON_ACCENT)
}

@(private) icon_tool_squash :: proc(buf: ^[ICON_PIXELS]u8) {
	icon_line(buf, 10, 2, 10, 13, ICON_INK, 2)
	icon_line(buf, 10, 13, 6, 9, ICON_INK, 2)
	icon_line(buf, 10, 13, 14, 9, ICON_INK, 2)
	icon_rect(buf, 3, 16, 17, 19, ICON_ACCENT)
	icon_line(buf, 3, 16, 5, 13, ICON_ACCENT, 1)
	icon_line(buf, 17, 16, 15, 13, ICON_ACCENT, 1)
}

@(private)
level_icon_texture :: proc(painter: proc(buf: ^[ICON_PIXELS]u8)) -> u32 {
	buf: [ICON_PIXELS]u8
	icon_clear(&buf)
	painter(&buf)
	return level_create_texture(buf[:], ICON_SIZE, ICON_SIZE)
}

@(private)
level_socket_icon_texture :: proc() -> u32 {
	if LEVEL.socket_icon_texture == CoreUI.UI_ICON_NONE {
		LEVEL.socket_icon_texture = level_icon_texture(icon_mode_socket)
	}
	return LEVEL.socket_icon_texture
}

@(private)
level_mode_icon_painter :: proc(mode: LEVEL_MODE) -> proc(buf: ^[ICON_PIXELS]u8) {
	switch mode {
	case .Object:   return icon_mode_select
	case .Terrain:  return icon_mode_terrain
	case .Sculpt:   return icon_mode_sculpt
	case .Splat:    return icon_mode_splat
	case .Geometry: return icon_mode_geometry
	case .Socket:   return icon_mode_socket
	case .UV:       return icon_mode_uv
	}
	return icon_mode_select
}

@(private)
level_brush_mode_icon_painter :: proc(mode: LEVEL_BRUSH_SELECT_MODE) -> proc(buf: ^[ICON_PIXELS]u8) {
	switch mode {
	case .Object: return icon_brush_mode_object
	case .Pivot:  return icon_brush_mode_pivot
	case .Vertex: return icon_brush_mode_vertex
	case .Edge:   return icon_brush_mode_edge
	case .Face:   return icon_brush_mode_face
	}
	return icon_brush_mode_object
}

@(private)
level_tool_icon_painter :: proc(tool: LEVEL_SCULPT_TOOL) -> proc(buf: ^[ICON_PIXELS]u8) {
	switch tool {
	case .Raise:      return icon_tool_raise
	case .Lower:      return icon_tool_lower
	case .DrawSharp:  return icon_tool_draw_sharp
	case .Clay:       return icon_tool_clay
	case .ClayStrips: return icon_tool_clay_strips
	case .Layer:      return icon_tool_layer
	case .Inflate:    return icon_tool_inflate
	case .Crease:     return icon_tool_crease
	case .Smooth:     return icon_tool_smooth
	case .Flatten:    return icon_tool_flatten
	case .Scrape:     return icon_tool_scrape
	case .Fill:       return icon_tool_fill
	case .Pinch:      return icon_tool_pinch
	case .Stamp:      return icon_tool_stamp
	case .Squash:     return icon_tool_squash
	}
	return icon_tool_raise
}

@(private)
level_mode_button_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	mode := LEVEL_MODE(uintptr(user))
	if int(mode) >= LEVEL_MODE_COUNT do return
	_ = level_mode_activate(mode)
}

@(private)
level_brush_select_mode_set :: proc(mode: LEVEL_BRUSH_SELECT_MODE) {
	if mode == LEVEL.brush_select_mode do return
	level_brush_handle_cancel()
	level_brush_viewport_release()
	level_geometry_marquee_cancel()
	level_brush_elements_clear()
	LEVEL.brush_select_mode = mode
	LEVEL.brush_face_fields.face_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.brush_face_fields.face_id = 0
	LEVEL.brush_face_fields.face_last = -1
	level_viewport_controls_refresh()
}

@(private)
level_select_method_set :: proc(method: LEVEL_BRUSH_SELECT_METHOD) {
	if method == LEVEL.select_method do return
	level_geometry_marquee_cancel()
	LEVEL.select_method = method
	level_viewport_controls_refresh()
}

@(private)
level_select_method_menu_item :: proc(index: int) -> CoreUI.UI_Menu_Item {
	label := LEVEL_BRUSH_SELECT_METHOD_LABELS[index]
	flags: u32
	if LEVEL_BRUSH_SELECT_METHOD(index) == LEVEL.select_method {
		flags |= CoreUI.UI_MENU_ITEM_CHECKED
	}
	return CoreUI.UI_Menu_Item {
		text     = cast([^]u8)raw_data(label),
		text_len = u32(len(label)),
		flags    = flags,
		icon     = CoreUI.UI_ICON_NONE,
	}
}

@(private)
level_select_method_context_build :: proc() {
	if LEVEL.select_method_context != 0 do return
	ep := EXT.ep
	if ep == nil || ep.root == nil || EXT.widgets == nil || EXT.ui_ctx == nil do return
	root := ep.root(ep.instance)
	if root == 0 do return
	LEVEL.select_method_context = level_context_menu(
		root, "level.viewport.select_method.context", &LEVEL_GEOMETRY_CONTEXT_STYLE,
		level_select_method_context_selected, nil,
	)
}

@(private)
level_select_method_context_open :: proc() {
	if LEVEL.select_method_context == 0 do return
	items: [LEVEL_BRUSH_SELECT_METHOD_COUNT]CoreUI.UI_Menu_Item
	for i in 0 ..< LEVEL_BRUSH_SELECT_METHOD_COUNT {
		items[i] = level_select_method_menu_item(i)
	}
	level_context_menu_set_items(LEVEL.select_method_context, items[:])
	x := LEVEL.select_method_rect[0]
	y := LEVEL.select_method_rect[3]
	level_context_menu_open(LEVEL.select_method_context, x, y)
}

@(private)
level_select_method_button_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built do return
	if LEVEL.select_method_context != 0 &&
	   level_context_menu_is_open(LEVEL.select_method_context) {
		level_context_menu_close(LEVEL.select_method_context)
		return
	}
	level_select_method_context_open()
}

@(private)
level_select_method_context_selected :: proc "c" (user: rawptr, widget: u64, index: i32) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built || index < 0 || index >= LEVEL_BRUSH_SELECT_METHOD_COUNT do return
	level_select_method_set(LEVEL_BRUSH_SELECT_METHOD(index))
}

@(private)
level_brush_mode_button_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	index := int(uintptr(user))
	if index < 0 || index >= LEVEL_BRUSH_SELECT_MODE_COUNT do return
	level_brush_select_mode_set(LEVEL_BRUSH_SELECT_MODE(index))
}

@(private)
level_sculpt_tool_button_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	index := int(uintptr(user))
	if index < 0 || index >= LEVEL_SCULPT_TOOL_COUNT do return
	LEVEL.sculpt_tool_active = LEVEL_SCULPT_TOOL(index)
	level_viewport_controls_refresh()
	level_select_sculpt_inspector()
}

@(private)
level_stateless_icon_button :: proc(
	parent: u64, name, tip: string, texture: u32,
	callback: CoreUI.UI_Widget_Pressed, user: rawptr,
) -> u64 {
	btn := level_button(parent, name, "", &LEVEL_ICON_BUTTON_STYLE, callback, user)
	if btn == 0 do return 0
	if texture != CoreUI.UI_ICON_NONE {
		img := level_make_texture_rect(
			btn, fmt.tprintf("%s.icon", name),
			{2, 2, -2, -2}, &LEVEL_ICON_IMAGE_STYLE, texture,
		)
		level_set_mouse_filter(img, .Ignore)
	}
	level_tip(btn, tip)
	return btn
}

@(private)
level_viewport_controls_build :: proc() {
	if LEVEL.viewport_overlay_ready do return
	ep := EXT.ep
	w := level_widgets()
	if ep == nil || ep.root == nil || w == nil do return
	root := ep.root(ep.instance)
	if root == 0 do return

	overlay := level_panel(root, "level.viewport.controls", {0, 0, 0, 0}, &LEVEL_ICON_OVERLAY_STYLE)
	if overlay == 0 do return
	// The overlay spans the viewport only to position its buttons; let clicks
	// through to the scene and to the editor's own viewport controls.
	level_set_mouse_filter(overlay, .Ignore)
	LEVEL.viewport_overlay = overlay

	marquee_style := CoreUI.UI_Widget_Style {
		has_anchors = true,
		anchors     = {0, 0, 0, 0},
		blank       = true,
		no_margin   = true,
		square      = true,
		z_index     = 50,
	}
	LEVEL.brush_marquee_widget = level_color_rect(
		root, "level.viewport.marquee", {0, 0, 0, 0}, &marquee_style,
		{0.35, 0.65, 1.0, 0.18},
	)
	if LEVEL.brush_marquee_widget != 0 {
		level_set_mouse_filter(LEVEL.brush_marquee_widget, .Ignore)
		level_set_visible(LEVEL.brush_marquee_widget, false)
	}

	// Mode icons across the top-left of the viewport.
	for i in 0 ..< LEVEL_MODE_COUNT {
		mode := LEVEL_MODE(i)
		tex := level_icon_texture(level_mode_icon_painter(mode))
		LEVEL.mode_icon_textures[i] = tex
		name := fmt.tprintf("level.viewport.mode.%d", i)
		desc := LEVEL_MODES.modes[i]
		tip := fmt.tprintf("%s mode (shortcut %d)", desc.label, i + 1)
		btn := level_stateless_icon_button(
			overlay, name, tip, tex, level_mode_button_pressed, rawptr(uintptr(mode)),
		)
		LEVEL.mode_buttons[i] = btn
	}

	// Edit-mode icons (Object/Pivot/Vertex/Edge/Face) form a second row under
	// the mode bar while selection authoring is active.
	for i in 0 ..< LEVEL_BRUSH_SELECT_MODE_COUNT {
		mode := LEVEL_BRUSH_SELECT_MODE(i)
		tex := level_icon_texture(level_brush_mode_icon_painter(mode))
		LEVEL.brush_mode_icon_textures[i] = tex
		name := fmt.tprintf("level.viewport.brush_mode.%d", i)
		tip := fmt.tprintf("%s edit mode", LEVEL_BRUSH_SELECT_MODE_LABELS[i])
		btn := level_stateless_icon_button(
			overlay, name, tip, tex, level_brush_mode_button_pressed, rawptr(uintptr(mode)),
		)
		LEVEL.brush_mode_buttons[i] = btn
		level_set_visible(btn, false)
	}
	LEVEL.select_method_button = level_button(
		overlay, "level.viewport.select_method", "Select: Single",
		&LEVEL_ICON_BUTTON_STYLE, level_select_method_button_pressed, nil,
	)
	level_tip(
		LEVEL.select_method_button,
		"Selection tool (Single, Box, Marquee, Loop). Shift adds, Ctrl toggles, Alt subtracts.",
	)

	// Sculpt tool icons descend the left edge below the mode bar.
	for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
		tool := LEVEL_SCULPT_TOOL(i)
		tex := level_icon_texture(level_tool_icon_painter(tool))
		LEVEL.sculpt_icon_textures[i] = tex
		name := fmt.tprintf("level.viewport.sculpt.tool.%d", i)
		tip := fmt.tprintf("%s sculpt brush", LEVEL_SCULPT_TOOL_NAMES[i])
		btn := level_stateless_icon_button(
			overlay, name, tip, tex, level_sculpt_tool_button_pressed, rawptr(uintptr(tool)),
		)
		LEVEL.sculpt_tool_buttons[i] = btn
		level_set_visible(btn, false)
	}

	level_set_visible(overlay, false)
	LEVEL.viewport_overlay_ready = true
	LEVEL.mode_button_last = LEVEL_MODE(255)
	LEVEL.sculpt_button_last = LEVEL_SCULPT_TOOL(255)
	LEVEL.select_method_button_last = -1
	LEVEL.brush_mode_button_last = -1
	level_geometry_context_build()
	level_select_method_context_build()
	level_geometry_operator_popup_build()
	level_viewport_controls_refresh()
}

@(private)
level_viewport_controls_refresh :: proc() {
	if !LEVEL.viewport_overlay_ready do return
	active_mode := LEVEL_MODES.active
	if active_mode != LEVEL.mode_button_last {
		LEVEL.mode_button_last = active_mode
		for i in 0 ..< LEVEL_MODE_COUNT {
			btn := LEVEL.mode_buttons[i]
			if btn == 0 do continue
			on := LEVEL_MODE(i) == active_mode
			style := on ? &LEVEL_ICON_BUTTON_ACTIVE_STYLE : &LEVEL_ICON_BUTTON_STYLE
			level_set_style(btn, style)
			level_set_enabled(btn, level_mode_implemented(LEVEL_MODE(i)))
		}
		sculpt_on := active_mode == .Sculpt
		for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
			btn := LEVEL.sculpt_tool_buttons[i]
			if btn == 0 do continue
			level_set_visible(btn, sculpt_on)
			level_set_enabled(btn, sculpt_on)
		}
		geometry_on := level_brush_selection_available()
		if !geometry_on do level_geometry_context_close()
		for i in 0 ..< LEVEL_BRUSH_SELECT_MODE_COUNT {
			btn := LEVEL.brush_mode_buttons[i]
			if btn == 0 do continue
			level_set_visible(btn, geometry_on)
			level_set_enabled(btn, geometry_on)
		}
		LEVEL.sculpt_button_last = LEVEL_SCULPT_TOOL(255)
		LEVEL.brush_mode_button_last = -1
	}
	mode_index := i32(LEVEL.brush_select_mode)
	if mode_index != LEVEL.brush_mode_button_last {
		LEVEL.brush_mode_button_last = mode_index
		for i in 0 ..< LEVEL_BRUSH_SELECT_MODE_COUNT {
			btn := LEVEL.brush_mode_buttons[i]
			if btn == 0 do continue
			on := i32(i) == mode_index
			style := on ? &LEVEL_ICON_BUTTON_ACTIVE_STYLE : &LEVEL_ICON_BUTTON_STYLE
			level_set_style(btn, style)
		}
	}
	method_index := i32(LEVEL.select_method)
	if method_index != LEVEL.select_method_button_last {
		LEVEL.select_method_button_last = method_index
		if LEVEL.select_method_button != 0 {
			index := clamp(int(method_index), 0, LEVEL_BRUSH_SELECT_METHOD_COUNT - 1)
			level_set_text(
				LEVEL.select_method_button,
				fmt.tprintf("Select: %s", LEVEL_BRUSH_SELECT_METHOD_LABELS[index]),
			)
		}
	}
	tool := LEVEL.sculpt_tool_active
	if tool != LEVEL.sculpt_button_last {
		LEVEL.sculpt_button_last = tool
		for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
			btn := LEVEL.sculpt_tool_buttons[i]
			if btn == 0 do continue
			on := LEVEL_SCULPT_TOOL(i) == tool
			style := on ? &LEVEL_ICON_BUTTON_ACTIVE_STYLE : &LEVEL_ICON_BUTTON_STYLE
			level_set_style(btn, style)
		}
	}
}

@(private)
level_viewport_controls_step :: proc() {
	if !LEVEL.viewport_overlay_ready do return
	overlay := LEVEL.viewport_overlay
	LEVEL.mode_bar_rect = {}
	LEVEL.sculpt_bar_rect = {}
	LEVEL.brush_bar_rect = {}
	LEVEL.select_method_rect = {}
	rect, ok := level_viewport_rect()
	if !ok || !level_viewport_shown() {
		if LEVEL.viewport_overlay_shown {
			LEVEL.viewport_overlay_shown = false
			level_set_visible(overlay, false)
		}
		return
	}
	if !LEVEL.viewport_overlay_shown {
		LEVEL.viewport_overlay_shown = true
		level_set_visible(overlay, true)
	}
	level_set_offsets(overlay, {rect[0], rect[1], rect[0] + rect[2], rect[1] + rect[3]})
	level_viewport_controls_refresh()

	x0 := ICON_PAD
	y0 := ICON_PAD + LEVEL_VIEWPORT_TOP_INSET
	for i in 0 ..< LEVEL_MODE_COUNT {
		btn := LEVEL.mode_buttons[i]
		if btn == 0 do continue
		x := x0 + f32(i) * (ICON_BUTTON + ICON_GAP)
		level_set_offsets(btn, {x, y0, x + ICON_BUTTON, y0 + ICON_BUTTON})
	}
	LEVEL.mode_bar_rect = {
		rect[0] + x0,
		rect[1] + y0,
		rect[0] + x0 + f32(LEVEL_MODE_COUNT) * (ICON_BUTTON + ICON_GAP) - ICON_GAP,
		rect[1] + y0 + ICON_BUTTON,
	}
	if LEVEL_MODES.active == .Sculpt {
		top := y0 + ICON_BUTTON + ICON_PAD
		for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
			btn := LEVEL.sculpt_tool_buttons[i]
			if btn == 0 do continue
			y := top + f32(i) * (ICON_BUTTON + ICON_GAP)
			level_set_offsets(btn, {x0, y, x0 + ICON_BUTTON, y + ICON_BUTTON})
		}
		LEVEL.sculpt_bar_rect = {
			rect[0] + x0,
			rect[1] + top,
			rect[0] + x0 + ICON_BUTTON,
			rect[1] + top + f32(LEVEL_SCULPT_TOOL_COUNT) * (ICON_BUTTON + ICON_GAP) - ICON_GAP,
		}
	}
	if level_brush_selection_available() {
		top := y0 + ICON_BUTTON + ICON_GAP
		for i in 0 ..< LEVEL_BRUSH_SELECT_MODE_COUNT {
			btn := LEVEL.brush_mode_buttons[i]
			if btn == 0 do continue
			x := x0 + f32(i) * (ICON_BUTTON + ICON_GAP)
			level_set_offsets(btn, {x, top, x + ICON_BUTTON, top + ICON_BUTTON})
		}
		LEVEL.brush_bar_rect = {
			rect[0] + x0,
			rect[1] + top,
			rect[0] + x0 + f32(LEVEL_BRUSH_SELECT_MODE_COUNT) * (ICON_BUTTON + ICON_GAP) - ICON_GAP,
			rect[1] + top + ICON_BUTTON,
		}
	}
	select_x := x0 + f32(LEVEL_MODE_COUNT) * (ICON_BUTTON + ICON_GAP) + ICON_GAP
	select_w := f32(104)
	if LEVEL.select_method_button != 0 {
		level_set_offsets(
			LEVEL.select_method_button,
			{select_x, y0, select_x + select_w, y0 + ICON_BUTTON},
		)
	}
	LEVEL.select_method_rect = {
		rect[0] + select_x,
		rect[1] + y0,
		rect[0] + select_x + select_w,
		rect[1] + y0 + ICON_BUTTON,
	}
}

@(private)
level_pointer_over_controls :: proc(x, y: f32) -> bool {
	if !LEVEL.viewport_overlay_shown do return false
	if level_geometry_operator_pointer_blocked(x, y) do return true
for r in ([4][4]f32{LEVEL.mode_bar_rect, LEVEL.sculpt_bar_rect, LEVEL.brush_bar_rect, LEVEL.select_method_rect}) {
		if r[2] <= r[0] || r[3] <= r[1] do continue
		if x >= r[0] - ICON_GAP && x <= r[2] + ICON_GAP &&
		   y >= r[1] - ICON_GAP && y <= r[3] + ICON_GAP {
			return true
		}
	}
	return false
}

// level_select_sculpt_inspector brings the Inspector's Sculpt page forward when
// Sculpt mode starts so the brush ranges are visible without opening a panel.
@(private)
level_select_sculpt_inspector :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 26 || ep.select_tool_tab == nil do return
	_ = ep.select_tool_tab(
		ep.instance,
		CoreEditor.editor_string("inspector"),
		CoreEditor.editor_string("level_sculpt"),
	)
}
