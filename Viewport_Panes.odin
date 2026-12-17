// Per-pane viewport routing for the level extension. Pane indices match the
// host's viewport_count/viewport_info; pane view-projection comes from the v28
// extension point so overlays, picking and authoring rays agree with the pane
// camera rather than the focused ECS camera.
package BF_Editor_Level

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
LEVEL_VIEWPORT_PANE_CAP :: 16

@(private)
level_pane_index_at_rects :: proc(rects: [][4]f32, x, y: f32) -> int {
	for rect, i in rects {
		if x < rect[0] || x > rect[0] + rect[2] || y < rect[1] || y > rect[1] + rect[3] {
			continue
		}
		return i
	}
	return -1
}

// level_viewport_pane_at returns the pane under a window point, or -1 when the
// host predates per-pane extension routing.
@(private)
level_viewport_pane_at :: proc(x, y: f32) -> int {
	ep := EXT.ep
	if ep == nil || ep.api_version < 28 || ep.viewport_count == nil || ep.viewport_info == nil {
		return -1
	}
	count := min(int(ep.viewport_count(ep.instance)), LEVEL_VIEWPORT_PANE_CAP)
	rects: [LEVEL_VIEWPORT_PANE_CAP][4]f32
	valid := 0
	for i in 0 ..< count {
		info: CoreEditor.Editor_Viewport_Info
		if !ep.viewport_info(ep.instance, u32(i), &info) || !info.visible do break
		rects[valid] = info.rect
		valid += 1
	}
	return level_pane_index_at_rects(rects[:valid], x, y)
}

// level_viewport_rect_for_point resolves the pane rect under a point, falling
// back to the focused viewport rect on older hosts.
@(private)
level_viewport_rect_for_point :: proc(x, y: f32) -> (rect: [4]f32, pane: int, ok: bool) {
	ep := EXT.ep
	pane = level_viewport_pane_at(x, y)
	if pane >= 0 && ep != nil && ep.viewport_info != nil {
		info: CoreEditor.Editor_Viewport_Info
		if ep.viewport_info(ep.instance, u32(pane), &info) &&
		   info.rect[2] > 1 && info.rect[3] > 1 {
			return info.rect, pane, true
		}
	}
	fallback, has_rect := level_viewport_rect()
	if !has_rect do return {}, -1, false
	return fallback, -1, true
}

// level_viewport_view_proj returns the camera matrices for pane `index`. A
// negative index uses the focused pane/legacy renderer camera.
@(private)
level_viewport_view_proj :: proc(index: int) -> (vp: [16]f32, position: [3]f32, ok: bool) {
	ep := EXT.ep
	if index >= 0 && ep != nil && ep.api_version >= 28 && ep.viewport_view_proj != nil {
		if ep.viewport_view_proj(ep.instance, u32(index), &vp, &position) {
			return vp, position, true
		}
		return {}, {}, false
	}
	renderer := EXT.renderer
	if renderer == nil || renderer.active_camera_view_proj == nil do return {}, {}, false
	if !renderer.active_camera_view_proj(&vp, &position) do return {}, {}, false
	return vp, position, true
}

// level_view_proj_ray unprojects a window point relative to `cell` through a
// view-projection matrix. Kept pure so tests can verify pane ray routing.
@(private)
level_view_proj_ray :: proc(
	vp: [16]f32,
	x, y: f32,
	cell: [4]f32,
) -> (origin, direction: [3]f32, ok: bool) {
	inverse, invertible := mth.mat4_inverse(vp)
	if !invertible do return {}, {}, false
	ndc := level_viewport_ndc(x, y, cell)
	near := mth.mat4_unproject_point(inverse, {ndc[0], ndc[1], 0, 1})
	far := mth.mat4_unproject_point(inverse, {ndc[0], ndc[1], 1, 1})
	origin = near
	direction = {far[0] - near[0], far[1] - near[1], far[2] - near[2]}
	return origin, direction, true
}

@(private)
level_viewport_pointer_ray :: proc(
	x, y: f32,
	cell: [4]f32,
	pane: int,
) -> (origin, direction: [3]f32, ok: bool) {
	vp, _, vp_ok := level_viewport_view_proj(pane)
	if !vp_ok do return {}, {}, false
	return level_view_proj_ray(vp, x, y, cell)
}
