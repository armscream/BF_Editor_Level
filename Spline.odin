// Cubic Bezier splines for the level authoring extension. The kernel is
// UI-independent: control points and tangents are local to the spline transform
// when `space` is Local, sampling returns world-space frames and distances, and
// every helper is deterministic for a given point set.
package BF_Editor_Level

import "core:math"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_SPLINE_SAMPLE_SEGMENTS :: 16
LEVEL_SPLINE_EPSILON :: f32(1e-6)

@(private)
LEVEL_SPLINE_TANGENT_MODE :: enum u8 {
	Free,
	Aligned,
	Mirrored,
}

@(private)
LEVEL_SPLINE_SPACE :: enum u8 {
	World,
	Local,
}

@(private)
LEVEL_SPLINE_POINT :: struct {
	position:     [3]f32,
	in_tangent:   [3]f32,
	out_tangent:  [3]f32,
	tangent_mode: LEVEL_SPLINE_TANGENT_MODE,
	width:        f32,
	roll:         f32, // radians
}

@(private)
LEVEL_SPLINE :: struct {
	id:       CoreEditor.Level_Object_ID,
	label:    string, // owned; empty derives a label from the id
	closed:   bool,
	space:    LEVEL_SPLINE_SPACE,
	position: [3]f32, // local transform origin when space is Local
	rotation: quaternion128, // local transform rotation when space is Local
	parent:   CoreEditor.Level_Object_ID, // optional authoring parent
	tags:     string, // owned optional attributes
	points:   [dynamic]LEVEL_SPLINE_POINT,
}

// LEVEL_SPLINE_BRANCH links a control point on one spline to a control point on
// another spline. Linked anchors are welded in world space and form connected
// spline networks; branch records are persisted in `.blevel` section 22.
@(private)
LEVEL_SPLINE_BRANCH :: struct {
	id:          CoreEditor.Level_Object_ID,
	from_spline: CoreEditor.Level_Object_ID,
	from_point:  int,
	to_spline:   CoreEditor.Level_Object_ID,
	to_point:    int,
}

@(private)
LEVEL_SPLINE_NETWORK_ANCHOR :: struct {
	spline_id: CoreEditor.Level_Object_ID,
	point:     int,
}


@(private)
level_spline_default_point :: proc(position: [3]f32) -> LEVEL_SPLINE_POINT {
	return LEVEL_SPLINE_POINT {
		position = position,
		width    = 1,
	}
}

@(private)
level_spline_free :: proc(spline: ^LEVEL_SPLINE, allocator := context.allocator) {
	if spline == nil do return
	if spline.points != nil do delete(spline.points)
	spline.points = nil
	if len(spline.label) > 0 do delete(spline.label, allocator)
	spline.label = ""
	if len(spline.tags) > 0 do delete(spline.tags, allocator)
	spline.tags = ""
}

@(private)
level_spline_clone :: proc(src: ^LEVEL_SPLINE, allocator := context.allocator) -> LEVEL_SPLINE {
	out := src^
	out.label = ""
	out.tags = ""
	out.points = nil
	if len(src.label) > 0 do out.label = strings.clone(src.label, allocator)
	if len(src.tags) > 0 do out.tags = strings.clone(src.tags, allocator)
	if len(src.points) > 0 {
		out.points = make([dynamic]LEVEL_SPLINE_POINT, 0, len(src.points), allocator)
		for point in src.points do append(&out.points, point)
	}
	return out
}

@(private)
level_spline_clear :: proc(splines: ^[dynamic]LEVEL_SPLINE, allocator := context.allocator) {
	if splines == nil do return
	for &spline in splines^ do level_spline_free(&spline, allocator)
	if splines^ != nil do delete(splines^)
	splines^ = nil
}

@(private)
level_spline_branches_clear :: proc(branches: ^[dynamic]LEVEL_SPLINE_BRANCH) {
	if branches == nil do return
	if branches^ != nil do delete(branches^)
	branches^ = nil
}

@(private)
level_spline_branch_clone_list :: proc(
	src: []LEVEL_SPLINE_BRANCH,
	allocator := context.allocator,
) -> []LEVEL_SPLINE_BRANCH {
	if len(src) == 0 do return nil
	out := make([]LEVEL_SPLINE_BRANCH, len(src), allocator)
	for branch, index in src do out[index] = branch
	return out
}

@(private)
level_spline_branch_free_list :: proc(
	list: []LEVEL_SPLINE_BRANCH,
	allocator := context.allocator,
) {
	if list != nil do delete(list, allocator)
}

@(private)
level_spline_add_default :: proc(
	splines: ^[dynamic]LEVEL_SPLINE,
	position: [3]f32,
	allocator := context.allocator,
) -> int {
	if splines^ == nil do splines^ = make([dynamic]LEVEL_SPLINE, 0, 4, allocator)
	points := make([dynamic]LEVEL_SPLINE_POINT, 0, 3, allocator)
	p0 := level_spline_default_point(position + {-3, 0, 0})
	p0.in_tangent = {-2, 0, 0}
	p0.out_tangent = {2, 0, 0}
	p0.tangent_mode = .Aligned
	p1 := level_spline_default_point(position + {0, 1.5, 0})
	p1.in_tangent = {-2, 0, 0}
	p1.out_tangent = {2, 0, 0}
	p1.tangent_mode = .Aligned
	p2 := level_spline_default_point(position + {3, 0, 0})
	p2.in_tangent = {-2, 0, 0}
	p2.out_tangent = {2, 0, 0}
	p2.tangent_mode = .Aligned
	append(&points, p0, p1, p2)
	append(&splines^, LEVEL_SPLINE {
		id = level_id_next(),
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = points,
	})
	level_touch_authoring()
	return len(splines^) - 1
}

@(private)
level_spline_index_by_id :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &spline, index in LEVEL_DOC_VALUE.splines {
		if spline.id == id do return index
	}
	return -1
}

@(private)
level_spline_list_index_by_id :: proc(splines: []LEVEL_SPLINE, id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &spline, index in splines {
		if spline.id == id do return index
	}
	return -1
}

@(private)
level_spline_branch_anchor_valid :: proc(
	splines: []LEVEL_SPLINE,
	spline_id: CoreEditor.Level_Object_ID,
	point: int,
) -> bool {
	index := level_spline_list_index_by_id(splines, spline_id)
	if index < 0 do return false
	return point >= 0 && point < len(splines[index].points)
}

@(private)
level_spline_branch_valid :: proc(splines: []LEVEL_SPLINE, branch: LEVEL_SPLINE_BRANCH) -> bool {
	if !level_spline_branch_anchor_valid(splines, branch.from_spline, branch.from_point) do return false
	if !level_spline_branch_anchor_valid(splines, branch.to_spline, branch.to_point) do return false
	return branch.from_spline != branch.to_spline || branch.from_point != branch.to_point
}

@(private)
level_spline_branch_duplicate :: proc(
	branches: []LEVEL_SPLINE_BRANCH,
	from_spline: CoreEditor.Level_Object_ID,
	from_point: int,
	to_spline: CoreEditor.Level_Object_ID,
	to_point: int,
) -> bool {
	for branch in branches {
		same := branch.from_spline == from_spline && branch.from_point == from_point &&
		        branch.to_spline == to_spline && branch.to_point == to_point
		reverse := branch.from_spline == to_spline && branch.from_point == to_point &&
		           branch.to_spline == from_spline && branch.to_point == from_point
		if same || reverse do return true
	}
	return false
}

// level_spline_branch_duplicate_id reports whether another branch already uses
// `id`; branch IDs are stable authoring object IDs.
@(private)
level_spline_branch_duplicate_id :: proc(
	branches: []LEVEL_SPLINE_BRANCH,
	id: CoreEditor.Level_Object_ID,
	skip_index := -1,
) -> bool {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return true
	for branch, index in branches {
		if index == skip_index do continue
		if branch.id == id do return true
	}
	return false
}

@(private)
level_spline_branch_weld :: proc(splines: []LEVEL_SPLINE, branch: LEVEL_SPLINE_BRANCH) -> bool {
	from_index := level_spline_list_index_by_id(splines, branch.from_spline)
	to_index := level_spline_list_index_by_id(splines, branch.to_spline)
	if from_index < 0 || to_index < 0 do return false
	from := &splines[from_index]
	to := &splines[to_index]
	if branch.from_point < 0 || branch.from_point >= len(from.points) do return false
	if branch.to_point < 0 || branch.to_point >= len(to.points) do return false
	world := level_spline_point_world(from, from.points[branch.from_point])
	to.points[branch.to_point].position = level_spline_position_to_space(to, world)
	level_touch_authoring()
	return true
}

@(private)
level_spline_branch_add :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	splines: []LEVEL_SPLINE,
	from_spline: CoreEditor.Level_Object_ID,
	from_point: int,
	to_spline: CoreEditor.Level_Object_ID,
	to_point: int,
	allocator := context.allocator,
) -> (index: int, ok: bool) {
	if branches == nil do return -1, false
	if !level_spline_branch_anchor_valid(splines, from_spline, from_point) do return -1, false
	if !level_spline_branch_anchor_valid(splines, to_spline, to_point) do return -1, false
	if from_spline == to_spline && from_point == to_point do return -1, false
	if level_spline_branch_duplicate(branches^[:], from_spline, from_point, to_spline, to_point) {
		return -1, false
	}
	if branches^ == nil {
		branches^ = make([dynamic]LEVEL_SPLINE_BRANCH, 0, 4, allocator)
	}
	branch := LEVEL_SPLINE_BRANCH {
		id          = level_id_next(),
		from_spline = from_spline,
		from_point  = from_point,
		to_spline   = to_spline,
		to_point    = to_point,
	}
	append(branches, branch)
	level_spline_branch_weld(splines, branch)
	level_touch_authoring()
	return len(branches^) - 1, true
}

@(private)
level_spline_branch_remove_at :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	index: int,
) -> bool {
	if branches == nil || index < 0 || index >= len(branches^) do return false
	ordered_remove(branches, index)
	level_touch_authoring()
	return true
}

@(private)
level_spline_branch_incident_count :: proc(
	branches: []LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
	point: int,
) -> int {
	count := 0
	for branch in branches {
		if (branch.from_spline == spline_id && branch.from_point == point) ||
		   (branch.to_spline == spline_id && branch.to_point == point) {
			count += 1
		}
	}
	return count
}

@(private)
level_spline_branch_remove_incident :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
	point: int,
) -> int {
	if branches == nil do return 0
	removed := 0
	for i := len(branches^) - 1; i >= 0; i -= 1 {
		branch := branches^[i]
		if (branch.from_spline == spline_id && branch.from_point == point) ||
		   (branch.to_spline == spline_id && branch.to_point == point) {
			ordered_remove(branches, i)
			removed += 1
		}
	}
	if removed > 0 do level_touch_authoring()
	return removed
}

@(private)
level_spline_branch_remove_for_spline :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
) -> int {
	if branches == nil do return 0
	removed := 0
	for i := len(branches^) - 1; i >= 0; i -= 1 {
		branch := branches^[i]
		if branch.from_spline == spline_id || branch.to_spline == spline_id {
			ordered_remove(branches, i)
			removed += 1
		}
	}
	if removed > 0 do level_touch_authoring()
	return removed
}

// level_spline_branch_collect_network walks every branch reachable from one
// anchor and includes every point of each connected spline. The returned list
// starts with the start anchor.
@(private)
level_spline_branch_collect_network :: proc(
	splines: []LEVEL_SPLINE,
	branches: []LEVEL_SPLINE_BRANCH,
	start_spline: CoreEditor.Level_Object_ID,
	start_point: int,
	allocator := context.allocator,
) -> [dynamic]LEVEL_SPLINE_NETWORK_ANCHOR {
	out := make([dynamic]LEVEL_SPLINE_NETWORK_ANCHOR, 0, 4, allocator)
	append(&out, LEVEL_SPLINE_NETWORK_ANCHOR{spline_id = start_spline, point = start_point})
	expanded: [dynamic]CoreEditor.Level_Object_ID
	defer delete(expanded)
	for head := 0; head < len(out); head += 1 {
		anchor := out[head]
		seen_spline := false
		for id in expanded {
			if id == anchor.spline_id {
				seen_spline = true
				break
			}
		}
		if !seen_spline {
			append(&expanded, anchor.spline_id)
			if spline_index := level_spline_list_index_by_id(splines, anchor.spline_id); spline_index >= 0 {
				for _, point_index in splines[spline_index].points {
					seen := false
					for existing in out {
						if existing.spline_id == anchor.spline_id && existing.point == point_index {
							seen = true
							break
						}
					}
					if !seen {
						append(&out, LEVEL_SPLINE_NETWORK_ANCHOR{
							spline_id = anchor.spline_id,
							point     = point_index,
						})
					}
				}
			}
		}
		for branch in branches {
			mate: LEVEL_SPLINE_NETWORK_ANCHOR
			matched := false
			if branch.from_spline == anchor.spline_id && branch.from_point == anchor.point {
				mate = LEVEL_SPLINE_NETWORK_ANCHOR{
					spline_id = branch.to_spline,
					point     = branch.to_point,
				}
				matched = true
			} else if branch.to_spline == anchor.spline_id && branch.to_point == anchor.point {
				mate = LEVEL_SPLINE_NETWORK_ANCHOR{
					spline_id = branch.from_spline,
					point     = branch.from_point,
				}
				matched = true
			}
			if !matched do continue
			seen := false
			for existing in out {
				if existing.spline_id == mate.spline_id && existing.point == mate.point {
					seen = true
					break
				}
			}
			if !seen do append(&out, mate)
		}
	}
	return out
}

@(private)
level_spline_branch_seed_contains :: proc(
	seeds: []LEVEL_SPLINE_NETWORK_ANCHOR,
	spline_id: CoreEditor.Level_Object_ID,
	point: int,
) -> bool {
	for seed in seeds {
		if seed.spline_id == spline_id && seed.point == point do return true
	}
	return false
}

// level_spline_branch_propagate copies the changed anchor positions through the
// branch graph breadth-first. Seed anchors keep their own positions; every
// reachable connected point is moved to match its parent anchor's world
// position. Returns the number of points updated.
@(private)
level_spline_branch_propagate :: proc(
	splines: []LEVEL_SPLINE,
	branches: []LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
	point_index: int,
	point_indices: []int,
	all: bool,
) -> int {
	if len(branches) == 0 do return 0
	index := level_spline_list_index_by_id(splines, spline_id)
	if index < 0 do return 0
	spline := &splines[index]
	seeds := make([dynamic]LEVEL_SPLINE_NETWORK_ANCHOR, 0, 8, context.temp_allocator)
	defer delete(seeds)
	if all {
		for point in 0 ..< len(spline.points) {
			append(&seeds, LEVEL_SPLINE_NETWORK_ANCHOR{spline_id = spline_id, point = point})
		}
	} else if len(point_indices) > 0 {
		for point in point_indices {
			if point >= 0 && point < len(spline.points) &&
			   !level_spline_branch_seed_contains(seeds[:], spline_id, point) {
				append(&seeds, LEVEL_SPLINE_NETWORK_ANCHOR{spline_id = spline_id, point = point})
			}
		}
	} else if point_index >= 0 && point_index < len(spline.points) {
		append(&seeds, LEVEL_SPLINE_NETWORK_ANCHOR{spline_id = spline_id, point = point_index})
	}
	if len(seeds) == 0 do return 0

	visited := make([dynamic]LEVEL_SPLINE_NETWORK_ANCHOR, 0, len(seeds) + 4, context.temp_allocator)
	defer delete(visited)
	queue := make([dynamic]LEVEL_SPLINE_NETWORK_ANCHOR, 0, len(seeds) + 4, context.temp_allocator)
	defer delete(queue)
	for seed in seeds {
		append(&visited, seed)
		append(&queue, seed)
	}

	updated := 0
	for head := 0; head < len(queue); head += 1 {
		anchor := queue[head]
		source_index := level_spline_list_index_by_id(splines, anchor.spline_id)
		if source_index < 0 do continue
		source := &splines[source_index]
		if anchor.point < 0 || anchor.point >= len(source.points) do continue
		world := level_spline_point_world(source, source.points[anchor.point])
		for branch in branches {
			mate: LEVEL_SPLINE_NETWORK_ANCHOR
			matched := false
			if branch.from_spline == anchor.spline_id && branch.from_point == anchor.point {
				mate = LEVEL_SPLINE_NETWORK_ANCHOR{
					spline_id = branch.to_spline,
					point     = branch.to_point,
				}
				matched = true
			} else if branch.to_spline == anchor.spline_id && branch.to_point == anchor.point {
				mate = LEVEL_SPLINE_NETWORK_ANCHOR{
					spline_id = branch.from_spline,
					point     = branch.from_point,
				}
				matched = true
			}
			if !matched do continue
			seen := false
			for existing in visited {
				if existing.spline_id == mate.spline_id && existing.point == mate.point {
					seen = true
					break
				}
			}
			if seen do continue
			mate_index := level_spline_list_index_by_id(splines, mate.spline_id)
			if mate_index < 0 do continue
			mate_spline := &splines[mate_index]
			if mate.point < 0 || mate.point >= len(mate_spline.points) do continue
			mate_spline.points[mate.point].position = level_spline_position_to_space(mate_spline, world)
			append(&visited, mate)
			append(&queue, mate)
			updated += 1
		}
	}
	if updated > 0 do level_touch_authoring()
	return updated
}

// level_spline_branch_prune_removed_points removes branches incident to deleted
// points and shifts remaining point indices down for points after them.
@(private)
level_spline_branch_on_points_removed :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
	selected: []bool,
) {
	if branches == nil do return
	for i := len(branches^) - 1; i >= 0; i -= 1 {
		branch := &branches^[i]
		remove := false
		if branch.from_spline == spline_id {
			if branch.from_point < 0 || branch.from_point >= len(selected) ||
			   selected[branch.from_point] {
				remove = true
			} else {
				removed_before := 0
				for k in 0 ..< branch.from_point do if selected[k] do removed_before += 1
				branch.from_point -= removed_before
			}
		}
		if branch.to_spline == spline_id {
			if branch.to_point < 0 || branch.to_point >= len(selected) ||
			   selected[branch.to_point] {
				remove = true
			} else {
				removed_before := 0
				for k in 0 ..< branch.to_point do if selected[k] do removed_before += 1
				branch.to_point -= removed_before
			}
		}
		if remove do ordered_remove(branches, i)
	}
}

@(private)
level_spline_branch_on_reversed_points :: proc(
	branches: ^[dynamic]LEVEL_SPLINE_BRANCH,
	spline_id: CoreEditor.Level_Object_ID,
	point_count: int,
) {
	if branches == nil do return
	for &branch in branches^ {
		if branch.from_spline == spline_id && branch.from_point >= 0 && branch.from_point < point_count {
			branch.from_point = point_count - 1 - branch.from_point
		}
		if branch.to_spline == spline_id && branch.to_point >= 0 && branch.to_point < point_count {
			branch.to_point = point_count - 1 - branch.to_point
		}
	}
}

@(private)
level_spline_add_point :: proc(
	spline: ^LEVEL_SPLINE,
	position: [3]f32,
	allocator := context.allocator,
) -> int {
	if spline == nil do return -1
	if spline.points == nil {
		spline.points = make([dynamic]LEVEL_SPLINE_POINT, 0, 4, allocator)
	}
	append(&spline.points, level_spline_default_point(position))
	level_touch_authoring()
	return len(spline.points) - 1
}

@(private)
level_spline_remove_point :: proc(spline: ^LEVEL_SPLINE, index: int) -> bool {
	if spline == nil || index < 0 || index >= len(spline.points) do return false
	ordered_remove(&spline.points, index)
	level_touch_authoring()
	return true
}

@(private)
level_spline_reverse :: proc(spline: ^LEVEL_SPLINE) {
	if spline == nil || len(spline.points) < 2 do return
	lo, hi := 0, len(spline.points) - 1
	for lo < hi {
		spline.points[lo], spline.points[hi] = spline.points[hi], spline.points[lo]
		lo += 1
		hi -= 1
	}
	for &point in spline.points {
		point.in_tangent, point.out_tangent = point.out_tangent, point.in_tangent
	}
	level_touch_authoring()
}

@(private)
level_spline_offset :: proc(spline: ^LEVEL_SPLINE, offset: [3]f32) {
	if spline == nil do return
	for &point in spline.points do point.position += offset
	level_touch_authoring()
}

@(private)
level_spline_position_to_space :: proc(spline: ^LEVEL_SPLINE, world: [3]f32) -> [3]f32 {
	if spline == nil || spline.space != .Local do return world
	inverse := mth.quat_conjugate(level_brush_quat_normalize(spline.rotation))
	return brush_quat_rotate(inverse, world - spline.position)
}

@(private)
level_spline_tangent_to_space :: proc(spline: ^LEVEL_SPLINE, world_tangent: [3]f32) -> [3]f32 {
	if spline == nil || spline.space != .Local do return world_tangent
	inverse := mth.quat_conjugate(level_brush_quat_normalize(spline.rotation))
	return brush_quat_rotate(inverse, world_tangent)
}

// level_spline_split_at splits an open spline at an interior point into two
// open splines sharing that boundary point. The original keeps its id and
// leading points; the returned spline gets `new_id` and trailing points.
@(private)
level_spline_split_at :: proc(
	spline: ^LEVEL_SPLINE,
	point_index: int,
	new_id: CoreEditor.Level_Object_ID,
	allocator := context.allocator,
) -> (second: LEVEL_SPLINE, ok: bool) {
	if spline == nil || spline.closed do return {}, false
	count := len(spline.points)
	if point_index <= 0 || point_index >= count - 1 do return {}, false
	second = LEVEL_SPLINE {
		id       = new_id,
		space    = spline.space,
		position = spline.position,
		rotation = spline.rotation,
		parent   = spline.parent,
	}
	if len(spline.label) > 0 do second.label = strings.clone(spline.label, allocator)
	if len(spline.tags) > 0 do second.tags = strings.clone(spline.tags, allocator)
	second.points = make([dynamic]LEVEL_SPLINE_POINT, 0, count - point_index, allocator)
	for i in point_index ..< count do append(&second.points, spline.points[i])
	resize(&spline.points, point_index + 1)
	level_touch_authoring()
	return second, true
}

// level_spline_join appends `other` to `target` in world space, welding the
// closest endpoint of `other` onto the last point of `target` and preserving
// the other point data in the target's space. `other` is left untouched.
@(private)
level_spline_join :: proc(
	target, other: ^LEVEL_SPLINE,
	reverse_other := false,
	allocator := context.allocator,
) -> bool {
	_ = allocator
	if target == nil || other == nil || target.id == other.id do return false
	if target.closed || other.closed do return false
	target_count := len(target.points)
	other_count := len(other.points)
	if target_count == 0 || other_count == 0 do return false

	reverse := reverse_other
	target_last_world := level_spline_point_world(target, target.points[target_count - 1])
	other_first_world := level_spline_point_world(other, other.points[0])
	other_last_world := level_spline_point_world(other, other.points[other_count - 1])
	if other_count > 1 {
		first_distance := mth.vec3_len(other_first_world - target_last_world)
		last_distance := mth.vec3_len(other_last_world - target_last_world)
		if last_distance < first_distance - LEVEL_SPLINE_EPSILON do reverse = true
	}

	boundary_source := other.points[reverse ? other_count - 1 : 0]
	boundary_out := reverse ? boundary_source.in_tangent : boundary_source.out_tangent
	target.points[target_count - 1].out_tangent = level_spline_tangent_to_space(
		target, level_spline_tangent_world(other, boundary_out),
	)

	for step in 1 ..< other_count {
		source_index := reverse ? other_count - 1 - step : step
		src := other.points[source_index]
		world_position := level_spline_point_world(other, src)
		world_in := level_spline_tangent_world(other, reverse ? src.out_tangent : src.in_tangent)
		world_out := level_spline_tangent_world(other, reverse ? src.in_tangent : src.out_tangent)
		next := src
		next.position = level_spline_position_to_space(target, world_position)
		next.in_tangent = level_spline_tangent_to_space(target, world_in)
		next.out_tangent = level_spline_tangent_to_space(target, world_out)
		append(&target.points, next)
	}
	level_touch_authoring()
	return true
}

@(private)
level_spline_point_enforce_mode :: proc(point: ^LEVEL_SPLINE_POINT) {
	if point == nil do return
	switch point.tangent_mode {
	case .Free:
	case .Mirrored:
		point.in_tangent = {-point.out_tangent[0], -point.out_tangent[1], -point.out_tangent[2]}
	case .Aligned:
		out_len := mth.vec3_len(point.out_tangent)
		in_len := mth.vec3_len(point.in_tangent)
		if out_len > LEVEL_SPLINE_EPSILON {
			dir := mth.vec3_norm(point.out_tangent)
			length := in_len > LEVEL_SPLINE_EPSILON ? in_len : out_len
			point.in_tangent = {-dir[0] * length, -dir[1] * length, -dir[2] * length}
		} else if in_len > LEVEL_SPLINE_EPSILON {
			dir := mth.vec3_norm(point.in_tangent)
			point.out_tangent = {-dir[0] * in_len, -dir[1] * in_len, -dir[2] * in_len}
		}
	}
}

@(private)
level_spline_point_set_out_tangent :: proc(point: ^LEVEL_SPLINE_POINT, tangent: [3]f32) {
	if point == nil do return
	point.out_tangent = tangent
	switch point.tangent_mode {
	case .Free:
	case .Mirrored:
		point.in_tangent = {-tangent[0], -tangent[1], -tangent[2]}
	case .Aligned:
		length := mth.vec3_len(point.in_tangent)
		if length <= LEVEL_SPLINE_EPSILON do length = mth.vec3_len(tangent)
		if mth.vec3_len(tangent) > LEVEL_SPLINE_EPSILON {
			dir := mth.vec3_norm(tangent)
			point.in_tangent = {-dir[0] * length, -dir[1] * length, -dir[2] * length}
		}
	}
}

@(private)
level_spline_point_set_in_tangent :: proc(point: ^LEVEL_SPLINE_POINT, tangent: [3]f32) {
	if point == nil do return
	point.in_tangent = tangent
	switch point.tangent_mode {
	case .Free:
	case .Mirrored:
		point.out_tangent = {-tangent[0], -tangent[1], -tangent[2]}
	case .Aligned:
		length := mth.vec3_len(point.out_tangent)
		if length <= LEVEL_SPLINE_EPSILON do length = mth.vec3_len(tangent)
		if mth.vec3_len(tangent) > LEVEL_SPLINE_EPSILON {
			dir := mth.vec3_norm(tangent)
			point.out_tangent = {-dir[0] * length, -dir[1] * length, -dir[2] * length}
		}
	}
}

@(private)
level_spline_state_equal :: proc(a, b: LEVEL_SPLINE) -> bool {
	eps := f32(1e-5)
	if a.id != b.id || a.closed != b.closed || a.space != b.space || a.parent != b.parent {
		return false
	}
	if a.label != b.label || a.tags != b.tags do return false
	for axis in 0 ..< 3 {
		if abs(a.position[axis] - b.position[axis]) > eps do return false
	}
	if abs(a.rotation.w - b.rotation.w) > eps || abs(a.rotation.x - b.rotation.x) > eps ||
	   abs(a.rotation.y - b.rotation.y) > eps || abs(a.rotation.z - b.rotation.z) > eps {
		return false
	}
	if len(a.points) != len(b.points) do return false
	for pa, i in a.points {
		pb := b.points[i]
		if pa.tangent_mode != pb.tangent_mode do return false
		if abs(pa.width - pb.width) > eps || abs(pa.roll - pb.roll) > eps do return false
		for axis in 0 ..< 3 {
			if abs(pa.position[axis] - pb.position[axis]) > eps do return false
			if abs(pa.in_tangent[axis] - pb.in_tangent[axis]) > eps do return false
			if abs(pa.out_tangent[axis] - pb.out_tangent[axis]) > eps do return false
		}
	}
	return true
}

@(private)
level_spline_span_count :: proc(spline: ^LEVEL_SPLINE) -> int {
	if spline == nil do return 0
	count := len(spline.points)
	if count < 2 do return 0
	return spline.closed ? count : count - 1
}

@(private)
level_spline_point_world :: proc(spline: ^LEVEL_SPLINE, point: LEVEL_SPLINE_POINT) -> [3]f32 {
	if spline == nil do return point.position
	if spline.space != .Local do return point.position
	rotated := brush_quat_rotate(spline.rotation, point.position)
	return spline.position + rotated
}

@(private)
level_spline_tangent_world :: proc(spline: ^LEVEL_SPLINE, tangent: [3]f32) -> [3]f32 {
	if spline == nil || spline.space != .Local do return tangent
	return brush_quat_rotate(spline.rotation, tangent)
}

// level_spline_span_controls resolves one span's Bezier control polygon in
// world space. The second point index is wrapped when the spline is closed.
@(private)
level_spline_span_controls :: proc(
	spline: ^LEVEL_SPLINE,
	span: int,
) -> (p0, c0, c1, p1: [3]f32, a, b: int, ok: bool) {
	spans := level_spline_span_count(spline)
	if span < 0 || span >= spans do return {}, {}, {}, {}, 0, 0, false
	count := len(spline.points)
	a = span
	b = spline.closed ? (span + 1) % count : span + 1
	pa := spline.points[a]
	pb := spline.points[b]
	p0 = level_spline_point_world(spline, pa)
	p1 = level_spline_point_world(spline, pb)
	c0 = p0 + level_spline_tangent_world(spline, pa.out_tangent)
	c1 = p1 + level_spline_tangent_world(spline, pb.in_tangent)
	return p0, c0, c1, p1, a, b, true
}

@(private)
level_spline_bezier :: proc(p0, c0, c1, p1: [3]f32, t: f32) -> [3]f32 {
	u := 1 - t
	uu := u * u
	tt := t * t
	b0 := uu * u
	b1 := 3 * uu * t
	b2 := 3 * u * tt
	b3 := tt * t
	return {
		p0[0] * b0 + c0[0] * b1 + c1[0] * b2 + p1[0] * b3,
		p0[1] * b0 + c0[1] * b1 + c1[1] * b2 + p1[1] * b3,
		p0[2] * b0 + c0[2] * b1 + c1[2] * b2 + p1[2] * b3,
	}
}

@(private)
level_spline_bezier_derivative :: proc(p0, c0, c1, p1: [3]f32, t: f32) -> [3]f32 {
	u := 1 - t
	d0 := 3 * (c0 - p0)
	d1 := 3 * (c1 - c0)
	d2 := 3 * (p1 - c1)
	return {
		u * u * d0[0] + 2 * u * t * d1[0] + t * t * d2[0],
		u * u * d0[1] + 2 * u * t * d1[1] + t * t * d2[1],
		u * u * d0[2] + 2 * u * t * d1[2] + t * t * d2[2],
	}
}

@(private)
level_spline_eval_span :: proc(spline: ^LEVEL_SPLINE, span: int, u: f32) -> [3]f32 {
	p0, c0, c1, p1, _, _, ok := level_spline_span_controls(spline, span)
	if !ok do return {}
	return level_spline_bezier(p0, c0, c1, p1, clamp(u, 0, 1))
}

// level_spline_tangent_span returns a non-zero normalised tangent. Degenerate
// segments fall back to their chord, then a neighbouring span, then +Z.
@(private)
level_spline_tangent_span :: proc(spline: ^LEVEL_SPLINE, span: int, u: f32) -> [3]f32 {
	p0, c0, c1, p1, _, _, ok := level_spline_span_controls(spline, span)
	if !ok do return {0, 0, 1}
	tt := clamp(u, 0, 1)
	derivative := level_spline_bezier_derivative(p0, c0, c1, p1, tt)
	if mth.vec3_len(derivative) > LEVEL_SPLINE_EPSILON {
		return mth.vec3_norm(derivative)
	}
	chord := p1 - p0
	if mth.vec3_len(chord) > LEVEL_SPLINE_EPSILON {
		return mth.vec3_norm(chord)
	}
	spans := level_spline_span_count(spline)
	if span > 0 {
		q0, qc0, qc1, q1, na, nb, neighbor_ok := level_spline_span_controls(spline, span - 1)
		_ = na
		_ = nb
		if neighbor_ok {
			nd := level_spline_bezier_derivative(q0, qc0, qc1, q1, 0.5)
			if mth.vec3_len(nd) > LEVEL_SPLINE_EPSILON do return mth.vec3_norm(nd)
		}
	}
	if span + 1 < spans {
		q0, qc0, qc1, q1, na, nb, neighbor_ok := level_spline_span_controls(spline, span + 1)
		_ = na
		_ = nb
		if neighbor_ok {
			nd := level_spline_bezier_derivative(q0, qc0, qc1, q1, 0.5)
			if mth.vec3_len(nd) > LEVEL_SPLINE_EPSILON do return mth.vec3_norm(nd)
		}
	}
	return {0, 0, 1}
}

@(private)
level_spline_frame :: proc(tangent: [3]f32, roll: f32) -> (normal, binormal: [3]f32) {
	t := mth.vec3_norm(tangent)
	ref := [3]f32{0, 1, 0}
	if abs(t[1]) > 0.95 do ref = {1, 0, 0}
	side := mth.vec3_norm(mth.vec3_cross(t, ref))
	n := mth.vec3_norm(mth.vec3_cross(side, t))
	c := math.cos(roll)
	s := math.sin(roll)
	normal = {
		n[0] * c + side[0] * s,
		n[1] * c + side[1] * s,
		n[2] * c + side[2] * s,
	}
	binormal = {
		side[0] * c - n[0] * s,
		side[1] * c - n[1] * s,
		side[2] * c - n[2] * s,
	}
	return
}

@(private)
level_spline_span_geometry :: proc(
	spline: ^LEVEL_SPLINE,
	span: int,
	u: f32,
) -> (
	position, tangent, normal, binormal: [3]f32,
	width, roll: f32,
	ok: bool,
) {
	p0, c0, c1, p1, a, b, controls_ok := level_spline_span_controls(spline, span)
	if !controls_ok do return {}, {0, 0, 1}, {1, 0, 0}, {0, 1, 0}, 0, 0, false
	tt := clamp(u, 0, 1)
	position = level_spline_bezier(p0, c0, c1, p1, tt)
	tangent = level_spline_tangent_span(spline, span, tt)
	pa := spline.points[a]
	pb := spline.points[b]
	width = mth.lerp(pa.width, pb.width, tt)
	roll = mth.lerp(pa.roll, pb.roll, tt)
	normal, binormal = level_spline_frame(tangent, roll)
	return position, tangent, normal, binormal, width, roll, true
}

@(private)
level_spline_span_length :: proc(spline: ^LEVEL_SPLINE, span: int, steps := LEVEL_SPLINE_SAMPLE_SEGMENTS) -> f32 {
	n := max(steps, 1)
	prev := level_spline_eval_span(spline, span, 0)
	total := f32(0)
	for i in 1 ..= n {
		point := level_spline_eval_span(spline, span, f32(i) / f32(n))
		total += mth.vec3_len(point - prev)
		prev = point
	}
	return total
}

@(private)
level_spline_partial_span_length :: proc(
	spline: ^LEVEL_SPLINE,
	span: int,
	u: f32,
	steps := LEVEL_SPLINE_SAMPLE_SEGMENTS,
) -> f32 {
	end := clamp(u, 0, 1)
	if end <= 0 do return 0
	n := max(steps, 1)
	prev := level_spline_eval_span(spline, span, 0)
	total := f32(0)
	for i in 1 ..= n {
		point := level_spline_eval_span(spline, span, end * f32(i) / f32(n))
		total += mth.vec3_len(point - prev)
		prev = point
	}
	return total
}

// level_spline_length returns the approximate arc length of the spline.
@(private)
level_spline_length :: proc(spline: ^LEVEL_SPLINE, steps := LEVEL_SPLINE_SAMPLE_SEGMENTS) -> f32 {
	total := f32(0)
	for span in 0 ..< level_spline_span_count(spline) {
		total += level_spline_span_length(spline, span, steps)
	}
	return total
}

// level_spline_sample_at samples position, frame, width, roll, distance and t
// for a normalised parameter. Degenerate splines return a stable default frame.
@(private)
level_spline_sample_at :: proc(
	spline: ^LEVEL_SPLINE,
	t: f32,
	steps := LEVEL_SPLINE_SAMPLE_SEGMENTS,
) -> CoreEditor.Level_Spline_Sample {
	tt := t
	if tt != tt do tt = 0
	tt = clamp(tt, 0, 1)
	spans := level_spline_span_count(spline)
	if spans <= 0 {
		sample := CoreEditor.Level_Spline_Sample {
			tangent  = {0, 0, 1},
			normal   = {1, 0, 0},
			binormal = {0, 1, 0},
			t        = tt,
		}
		if spline != nil && len(spline.points) > 0 {
			point := spline.points[0]
			sample.position = level_spline_point_world(spline, point)
			sample.width = point.width
			sample.roll = point.roll
		}
		return sample
	}

	scaled := tt * f32(spans)
	span := int(math.floor(scaled))
	u := scaled - f32(span)
	if span >= spans {
		span = spans - 1
		u = 1
	}
	if span < 0 {
		span = 0
		u = 0
	}

	position, tangent, normal, binormal, width, roll, _ := level_spline_span_geometry(spline, span, u)
	distance := f32(0)
	for previous in 0 ..< span {
		distance += level_spline_span_length(spline, previous, steps)
	}
	distance += level_spline_partial_span_length(spline, span, u, steps)
	return CoreEditor.Level_Spline_Sample {
		position = position,
		tangent  = tangent,
		normal   = normal,
		binormal = binormal,
		width    = width,
		roll     = roll,
		distance = distance,
		t        = tt,
	}
}

// level_spline_build_samples tessellates the whole spline into an evenly
// parameterised sample list with cumulative arc length. The caller owns it.
@(private)
level_spline_build_samples :: proc(
	spline: ^LEVEL_SPLINE,
	per_span := LEVEL_SPLINE_SAMPLE_SEGMENTS,
	allocator := context.allocator,
) -> []CoreEditor.Level_Spline_Sample {
	spans := level_spline_span_count(spline)
	if spans <= 0 {
		if spline == nil || len(spline.points) == 0 do return nil
		out := make([]CoreEditor.Level_Spline_Sample, 1, allocator)
		out[0] = level_spline_sample_at(spline, 0)
		return out
	}
	steps := max(per_span, 1)
	total_steps := spans * steps
	out := make([]CoreEditor.Level_Spline_Sample, total_steps + 1, allocator)
	distance := f32(0)
	prev_pos: [3]f32
	for k in 0 ..= total_steps {
		t := f32(k) / f32(total_steps)
		scaled := t * f32(spans)
		span := int(math.floor(scaled))
		u := scaled - f32(span)
		if k == total_steps {
			span = spans - 1
			u = 1
		}
		if span >= spans {
			span = spans - 1
			u = 1
		}
		position, tangent, normal, binormal, width, roll, ok := level_spline_span_geometry(spline, span, u)
		if !ok do continue
		if k > 0 do distance += mth.vec3_len(position - prev_pos)
		prev_pos = position
		out[k] = CoreEditor.Level_Spline_Sample {
			position = position,
			tangent  = tangent,
			normal   = normal,
			binormal = binormal,
			width    = width,
			roll     = roll,
			distance = distance,
			t        = t,
		}
	}
	return out
}

// level_spline_transform_apply stages a shared gizmo delta onto selected points
// (`point_indices` or `point_index` >= 0) or the whole spline when neither is
// set. `start` is the drag-start snapshot.
@(private)
level_spline_transform_apply :: proc(
	spline: ^LEVEL_SPLINE,
	start: LEVEL_SPLINE,
	pivot, delta: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	point_index: int,
	point_indices: []int = nil,
) {
	if spline == nil || len(spline.points) != len(start.points) do return
	start_local := start
	factor := [3]f32 {
		max(scale[0], 1e-4),
		max(scale[1], 1e-4),
		max(scale[2], 1e-4),
	}
	average_scale := (factor[0] + factor[1] + factor[2]) / 3
	inverse_rotation := mth.quat_conjugate(level_brush_quat_normalize(spline.rotation))

	for i in 0 ..< len(spline.points) {
		if len(point_indices) > 0 {
			selected := false
			for selected_index in point_indices {
				if selected_index == i {
					selected = true
					break
				}
			}
			if !selected do continue
		} else if point_index >= 0 && i != point_index {
			continue
		}
		start_point := start_local.points[i]
		world := level_spline_point_world(&start_local, start_point)
		offset := world - pivot
		scaled_offset := [3]f32 {
			offset[0] * factor[0],
			offset[1] * factor[1],
			offset[2] * factor[2],
		}
		rotated := brush_quat_rotate(rotation, scaled_offset)
		new_world := [3]f32 {
			pivot[0] + rotated[0] + delta[0],
			pivot[1] + rotated[1] + delta[1],
			pivot[2] + rotated[2] + delta[2],
		}
		position := new_world
		if spline.space == .Local {
			position = brush_quat_rotate(inverse_rotation, new_world - spline.position)
		}

		in_world := level_spline_tangent_world(&start_local, start_point.in_tangent)
		out_world := level_spline_tangent_world(&start_local, start_point.out_tangent)
		scaled_in := [3]f32{in_world[0] * factor[0], in_world[1] * factor[1], in_world[2] * factor[2]}
		scaled_out := [3]f32{out_world[0] * factor[0], out_world[1] * factor[1], out_world[2] * factor[2]}
		in_local := brush_quat_rotate(rotation, scaled_in)
		out_local := brush_quat_rotate(rotation, scaled_out)
		if spline.space == .Local {
			in_local = brush_quat_rotate(inverse_rotation, in_local)
			out_local = brush_quat_rotate(inverse_rotation, out_local)
		}

		point := &spline.points[i]
		point.position = position
		point.in_tangent = in_local
		point.out_tangent = out_local
		point.width = max(start_point.width * average_scale, 0.001)
	}
	level_touch_authoring()
}
