// Level authoring undo. Commands are owned here and published to BF_Editor's
// single undo stack through the extension point's external-command bridge.
package BF_Editor_Level

import "base:runtime"
import "core:strings"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
LEVEL_UNDO_TERRAIN_MAX_SAMPLES :: 1 << 18
LEVEL_UNDO_SPLAT_MAX_BYTES :: 1 << 20

@(private)
LEVEL_UNDO_TERRAIN :: struct {
	before: []f32,
	after:  []f32,
}

@(private)
LEVEL_UNDO_SPLAT :: struct {
	before: []u8,
	after:  []u8,
}

@(private)
LEVEL_UNDO_BRUSH_ADD :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_REMOVE :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_GROUP :: struct {
	before: []LEVEL_BRUSH_STATE,
	after:  []LEVEL_BRUSH_STATE,
}

@(private)
LEVEL_UNDO_BRUSH_ENTRY :: struct {
	index: int,
	brush: LEVEL_BRUSH,
}

@(private)
LEVEL_UNDO_BRUSH_REMOVE_MANY :: struct {
	entries: []LEVEL_UNDO_BRUSH_ENTRY,
}

@(private)
LEVEL_UNDO_BRUSH_ADD_MANY :: struct {
	entries: []LEVEL_UNDO_BRUSH_ENTRY,
}

// LEVEL_UNDO_BRUSH_REPLACE_ENTRY stores one brush replaced by zero or more
// brushes (clip sides, subtract fragments). Indices are recorded for the
// before and after states because a replacement can change the brush count.
@(private)
LEVEL_UNDO_BRUSH_REPLACE_ENTRY :: struct {
	before_index: int,
	after_index:  int,
	before:       LEVEL_BRUSH,   // owned
	after:        []LEVEL_BRUSH, // owned
}

@(private)
LEVEL_UNDO_BRUSH_REPLACE :: struct {
	entries: []LEVEL_UNDO_BRUSH_REPLACE_ENTRY,
}

@(private)
LEVEL_UNDO_SPLINE_ADD :: struct {
	index:  int,
	spline: LEVEL_SPLINE,
}

@(private)
LEVEL_UNDO_SPLINE_REMOVE :: struct {
	index:  int,
	spline: LEVEL_SPLINE,
}

@(private)
LEVEL_UNDO_SPLINE_EDIT :: struct {
	before: LEVEL_SPLINE,
	after:  LEVEL_SPLINE,
}

@(private)
LEVEL_UNDO_PCG_ADD :: struct {
	index:     int,
	generator: LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_REMOVE :: struct {
	index:     int,
	generator: LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_PCG_EDIT :: struct {
	before: LEVEL_PCG_GENERATOR,
	after:  LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL_UNDO_COMMAND :: union {
	LEVEL_UNDO_TERRAIN,
	LEVEL_UNDO_SPLAT,
	LEVEL_UNDO_BRUSH_ADD,
	LEVEL_UNDO_BRUSH_REMOVE,
	LEVEL_UNDO_BRUSH_GROUP,
	LEVEL_UNDO_BRUSH_REMOVE_MANY,
	LEVEL_UNDO_BRUSH_ADD_MANY,
	LEVEL_UNDO_BRUSH_REPLACE,
	LEVEL_UNDO_SPLINE_ADD,
	LEVEL_UNDO_SPLINE_REMOVE,
	LEVEL_UNDO_SPLINE_EDIT,
	LEVEL_UNDO_PCG_ADD,
	LEVEL_UNDO_PCG_REMOVE,
	LEVEL_UNDO_PCG_EDIT,
}

@(private)
level_undo_copy_f32 :: proc(src: []f32, allocator := context.allocator) -> []f32 {
	if len(src) == 0 do return nil
	out := make([]f32, len(src), allocator)
	copy(out, src)
	return out
}

@(private)
level_undo_copy_u8 :: proc(src: []u8, allocator := context.allocator) -> []u8 {
	if len(src) == 0 do return nil
	out := make([]u8, len(src), allocator)
	copy(out, src)
	return out
}

@(private)
level_brush_clone :: proc(src: ^LEVEL_BRUSH, allocator := context.allocator) -> LEVEL_BRUSH {
	out := src^
	if len(src.texture) > 0 do out.texture = strings.clone(src.texture, allocator)
	if len(src.planes) > 0 {
		out.planes = make([]LEVEL_PLANE, len(src.planes), allocator)
		copy(out.planes, src.planes)
	}
	return out
}

@(private)
level_brush_insert_copy :: proc(
	surface: ^LEVEL_SURFACE,
	index: int,
	src: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> bool {
	if index < 0 || index > len(surface.brushes) do return false
	level_surface_init(surface, allocator)
	append(&surface.brushes, LEVEL_BRUSH{})
	for i := len(surface.brushes) - 1; i > index; i -= 1 {
		surface.brushes[i] = surface.brushes[i - 1]
	}
	surface.brushes[index] = level_brush_clone(src, allocator)
	return true
}

@(private)
level_undo_free_brush_states :: proc(states: []LEVEL_BRUSH_STATE) {
	for &state in states do level_brush_state_free(&state, EXT.allocator)
	if states != nil do delete(states, EXT.allocator)
}

@(private)
level_undo_command_free :: proc(command: ^LEVEL_UNDO_COMMAND) {
	if command == nil do return
	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		if c.before != nil do delete(c.before, EXT.allocator)
		if c.after != nil do delete(c.after, EXT.allocator)
	case LEVEL_UNDO_SPLAT:
		if c.before != nil do delete(c.before, EXT.allocator)
		if c.after != nil do delete(c.after, EXT.allocator)
	case LEVEL_UNDO_BRUSH_ADD:
		level_brush_free(&c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REMOVE:
		level_brush_free(&c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		level_undo_free_brush_states(c.before)
		level_undo_free_brush_states(c.after)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		for &entry in c.entries do level_brush_free(&entry.brush, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		for &entry in c.entries do level_brush_free(&entry.brush, EXT.allocator)
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REPLACE:
		for &entry in c.entries {
			level_brush_free(&entry.before, EXT.allocator)
			for &brush in entry.after do level_brush_free(&brush, EXT.allocator)
			if entry.after != nil do delete(entry.after, EXT.allocator)
		}
		if c.entries != nil do delete(c.entries, EXT.allocator)
	case LEVEL_UNDO_SPLINE_ADD:
		level_spline_free(&c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		level_spline_free(&c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		level_spline_free(&c.before, EXT.allocator)
		level_spline_free(&c.after, EXT.allocator)
	case LEVEL_UNDO_PCG_ADD:
		level_pcg_generator_free(&c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		level_pcg_generator_free(&c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_EDIT:
		level_pcg_generator_free(&c.before, EXT.allocator)
		level_pcg_generator_free(&c.after, EXT.allocator)
	}
	free(command, EXT.allocator)
}

@(private)
level_undo_push :: proc(command: ^LEVEL_UNDO_COMMAND, label: string) -> bool {
	ep := EXT.ep
	if ep == nil || ep.api_version < 11 || ep.push_external_command == nil {
		level_undo_command_free(command)
		return false
	}
	desc := CoreEditor.Editor_External_Command {
		owner  = rawptr(&EXT),
		user   = rawptr(command),
		label  = CoreEditor.Editor_String{data = raw_data(label), len = u32(len(label))},
		apply  = level_undo_apply,
		revert = level_undo_revert,
		drop   = level_undo_drop,
	}
	if !ep.push_external_command(ep.instance, &desc) {
		level_undo_command_free(command)
		return false
	}
	return true
}

@(private)
level_undo_push_terrain :: proc(before, after: []f32) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		if before != nil do delete(before, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_TERRAIN{before = before, after = after}
	return level_undo_push(command, "Sculpt terrain")
}

@(private)
level_undo_push_splat :: proc(before, after: []u8) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		if before != nil do delete(before, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLAT{before = before, after = after}
	return level_undo_push(command, "Paint splat")
}

@(private)
level_undo_push_brush_add :: proc(index: int) -> bool {
	surface := &LEVEL_DOC_VALUE.surface
	if index < 0 || index >= len(surface.brushes) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_ADD {
		index = index,
		brush = level_brush_clone(&surface.brushes[index], EXT.allocator),
	}
	return level_undo_push(command, "Add brush")
}

@(private)
level_undo_push_brush_remove :: proc(index: int) -> bool {
	surface := &LEVEL_DOC_VALUE.surface
	if index < 0 || index >= len(surface.brushes) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REMOVE {
		index = index,
		brush = level_brush_clone(&surface.brushes[index], EXT.allocator),
	}
	return level_undo_push(command, "Delete brush")
}

@(private)
level_undo_push_brush_group :: proc(
	before, after: []LEVEL_BRUSH_STATE, label := "Transform brushes",
) -> bool {
	if len(before) == 0 || len(before) != len(after) {
		level_undo_free_brush_states(before)
		level_undo_free_brush_states(after)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_GROUP{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_brush_remove_many :: proc(entries: []LEVEL_UNDO_BRUSH_ENTRY) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REMOVE_MANY{entries = entries}
	return level_undo_push(command, "Delete brushes")
}

@(private)
level_undo_push_brush_add_many :: proc(entries: []LEVEL_UNDO_BRUSH_ENTRY) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_ADD_MANY{entries = entries}
	return level_undo_push(command, "Duplicate brushes")
}

@(private)
level_undo_push_brush_replace :: proc(
	entries: []LEVEL_UNDO_BRUSH_REPLACE_ENTRY, label: string,
) -> bool {
	if len(entries) == 0 {
		if entries != nil do delete(entries, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_BRUSH_REPLACE{entries = entries}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_spline_add :: proc(index: int) -> bool {
	splines := &LEVEL_DOC_VALUE.splines
	if index < 0 || index >= len(splines^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_ADD {
		index = index,
		spline = level_spline_clone(&splines^[index], EXT.allocator),
	}
	return level_undo_push(command, "Add spline")
}

@(private)
level_undo_push_spline_remove :: proc(index: int) -> bool {
	splines := &LEVEL_DOC_VALUE.splines
	if index < 0 || index >= len(splines^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_REMOVE {
		index = index,
		spline = level_spline_clone(&splines^[index], EXT.allocator),
	}
	return level_undo_push(command, "Delete spline")
}

@(private)
level_undo_push_spline_edit :: proc(before, after: LEVEL_SPLINE, label := "Edit spline") -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_spline_free(&before_local, EXT.allocator)
		level_spline_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_SPLINE_EDIT{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_undo_push_pcg_add :: proc(index: int) -> bool {
	generators := &LEVEL_DOC_VALUE.generators
	if index < 0 || index >= len(generators^) do return false
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_ADD {
		index = index,
		generator = level_pcg_generator_clone(&generators^[index], EXT.allocator),
	}
	return level_undo_push(command, "Add PCG generator")
}

@(private)
level_undo_push_pcg_remove :: proc(index: int, generator: LEVEL_PCG_GENERATOR) -> bool {
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_REMOVE{index = index, generator = generator}
	return level_undo_push(command, "Delete PCG generator")
}

@(private)
level_undo_push_pcg_edit :: proc(
	before: LEVEL_PCG_GENERATOR,
	after: LEVEL_PCG_GENERATOR,
	label := "Edit PCG generator",
) -> bool {
	if before.id == CoreEditor.LEVEL_OBJECT_ID_INVALID || before.id != after.id {
		before_local := before
		after_local := after
		level_pcg_generator_free(&before_local, EXT.allocator)
		level_pcg_generator_free(&after_local, EXT.allocator)
		return false
	}
	command := new(LEVEL_UNDO_COMMAND, EXT.allocator)
	command^ = LEVEL_UNDO_PCG_EDIT{before = before, after = after}
	return level_undo_push(command, label)
}

@(private)
level_spline_insert_copy :: proc(
	splines: ^[dynamic]LEVEL_SPLINE,
	index: int,
	src: ^LEVEL_SPLINE,
	allocator := context.allocator,
) -> bool {
	if splines == nil || src == nil do return false
	if splines^ == nil do splines^ = make([dynamic]LEVEL_SPLINE, 0, 4, allocator)
	if index < 0 do return false
	insert_index := index
	if insert_index > len(splines^) do insert_index = len(splines^)
	append(splines, LEVEL_SPLINE{})
	for i := len(splines^) - 1; i > insert_index; i -= 1 {
		splines^[i] = splines^[i - 1]
	}
	splines^[insert_index] = level_spline_clone(src, allocator)
	level_touch_authoring()
	return true
}

@(private)
level_spline_remove_at :: proc(
	splines: ^[dynamic]LEVEL_SPLINE,
	index: int,
	allocator := context.allocator,
) -> bool {
	if splines == nil || index < 0 || index >= len(splines^) do return false
	level_spline_free(&splines^[index], allocator)
	ordered_remove(splines, index)
	level_touch_authoring()
	return true
}

@(private)
level_spline_replace_with_clone :: proc(
	id: CoreEditor.Level_Object_ID,
	source: ^LEVEL_SPLINE,
) -> bool {
	index := level_spline_index_by_id(id)
	if index < 0 do return false
	splines := &LEVEL_DOC_VALUE.splines
	level_spline_free(&splines^[index], EXT.allocator)
	splines^[index] = level_spline_clone(source, EXT.allocator)
	level_touch_authoring()
	return true
}

// level_brush_replace_span replaces `remove_count` brushes at `index` with
// clones of `inserts`. The caller keeps ownership of `inserts`.
@(private)
level_brush_replace_span :: proc(
	surface: ^LEVEL_SURFACE,
	index, remove_count: int,
	inserts: []LEVEL_BRUSH,
	allocator := context.allocator,
) -> bool {
	if index < 0 || remove_count < 0 || index + remove_count > len(surface.brushes) {
		return false
	}
	next := make([dynamic]LEVEL_BRUSH, 0, len(surface.brushes) - remove_count + len(inserts), allocator)
	for i in 0 ..< index do append(&next, surface.brushes[i])
	for &brush in inserts do append(&next, level_brush_clone(&brush, allocator))
	for i in index + remove_count ..< len(surface.brushes) do append(&next, surface.brushes[i])
	for i in index ..< index + remove_count do level_brush_free(&surface.brushes[i], allocator)
	delete(surface.brushes)
	surface.brushes = next
	return true
}

@(private)
level_undo_apply_brush_states :: proc(states: []LEVEL_BRUSH_STATE) -> bool {
	if len(states) == 0 do return false
	applied := 0
	for state in states {
		index := level_brush_index_by_id(state.id)
		if index < 0 do continue
		level_brush_state_apply(&LEVEL_DOC_VALUE.surface.brushes[index], state, EXT.allocator)
		applied += 1
	}
	if applied == 0 do return false
	level_touch_authoring()
	return true
}

@(private)
level_undo_apply :: proc "c" (user: rawptr) -> bool {
	context = runtime.default_context()
	command := cast(^LEVEL_UNDO_COMMAND)user
	if command == nil do return false

	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		terrain := &LEVEL_DOC_VALUE.terrain
		if terrain.heights == nil || len(terrain.heights) != len(c.after) do return false
		copy(terrain.heights, c.after)
		level_terrain_deltas_from_heights(terrain)
		terrain.revision += 1
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLAT:
		splat := &LEVEL_DOC_VALUE.terrain.splat
		if splat.texels == nil || len(splat.texels) != len(c.after) do return false
		copy(splat.texels, c.after)
		level_splat_touch(splat)
		return true
	case LEVEL_UNDO_BRUSH_ADD:
		return level_brush_insert_copy(&LEVEL_DOC_VALUE.surface, c.index, &c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_REMOVE:
		return level_brush_remove(&LEVEL_DOC_VALUE.surface, c.index, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		return level_undo_apply_brush_states(c.after)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		removed := 0
		for entry in c.entries {
			index := level_brush_index_by_id(entry.brush.id)
			if index >= 0 && level_brush_remove(&LEVEL_DOC_VALUE.surface, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		added := 0
		for &entry in c.entries {
			if level_brush_insert_copy(
				&LEVEL_DOC_VALUE.surface, entry.index, &entry.brush, EXT.allocator,
			) {
				added += 1
			}
		}
		if added > 0 do level_touch_authoring()
		return added > 0
	case LEVEL_UNDO_BRUSH_REPLACE:
		surface := &LEVEL_DOC_VALUE.surface
		for entry in c.entries {
			if entry.before_index < 0 || entry.before_index >= len(surface.brushes) do return false
			if surface.brushes[entry.before_index].id != entry.before.id do return false
		}
		for index := len(c.entries) - 1; index >= 0; index -= 1 {
			entry := c.entries[index]
			if !level_brush_replace_span(
				surface, entry.before_index, 1, entry.after, EXT.allocator,
			) {
				return false
			}
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLINE_ADD:
		return level_spline_insert_copy(&LEVEL_DOC_VALUE.splines, c.index, &c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		index := level_spline_index_by_id(c.spline.id)
		return level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		return level_spline_replace_with_clone(c.before.id, &c.after)
	case LEVEL_UNDO_PCG_ADD:
		return level_pcg_generator_insert_copy(&LEVEL_DOC_VALUE.generators, c.index, &c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		index := level_pcg_generator_index_by_id(c.generator.id)
		return level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator)
	case LEVEL_UNDO_PCG_EDIT:
		return level_pcg_generator_replace_with_clone(c.before.id, &c.after)
	}
	return false
}

@(private)
level_undo_revert :: proc "c" (user: rawptr) -> bool {
	context = runtime.default_context()
	command := cast(^LEVEL_UNDO_COMMAND)user
	if command == nil do return false

	switch &c in command^ {
	case LEVEL_UNDO_TERRAIN:
		terrain := &LEVEL_DOC_VALUE.terrain
		if terrain.heights == nil || len(terrain.heights) != len(c.before) do return false
		copy(terrain.heights, c.before)
		level_terrain_deltas_from_heights(terrain)
		terrain.revision += 1
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLAT:
		splat := &LEVEL_DOC_VALUE.terrain.splat
		if splat.texels == nil || len(splat.texels) != len(c.before) do return false
		copy(splat.texels, c.before)
		level_splat_touch(splat)
		return true
	case LEVEL_UNDO_BRUSH_ADD:
		surface := &LEVEL_DOC_VALUE.surface
		if c.index < 0 || c.index >= len(surface.brushes) do return false
		level_brush_free(&surface.brushes[c.index], EXT.allocator)
		ordered_remove(&surface.brushes, c.index)
		level_touch_authoring()
		return true
	case LEVEL_UNDO_BRUSH_REMOVE:
		return level_brush_insert_copy(&LEVEL_DOC_VALUE.surface, c.index, &c.brush, EXT.allocator)
	case LEVEL_UNDO_BRUSH_GROUP:
		return level_undo_apply_brush_states(c.before)
	case LEVEL_UNDO_BRUSH_REMOVE_MANY:
		surface := &LEVEL_DOC_VALUE.surface
		for &entry in c.entries {
			if !level_brush_insert_copy(surface, entry.index, &entry.brush, EXT.allocator) do return false
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_BRUSH_ADD_MANY:
		removed := 0
		for entry in c.entries {
			index := level_brush_index_by_id(entry.brush.id)
			if index >= 0 && level_brush_remove(&LEVEL_DOC_VALUE.surface, index, EXT.allocator) {
				removed += 1
			}
		}
		return removed > 0
	case LEVEL_UNDO_BRUSH_REPLACE:
		surface := &LEVEL_DOC_VALUE.surface
		for entry in c.entries {
			if entry.after_index < 0 do return false
			if entry.after_index + len(entry.after) > len(surface.brushes) do return false
			if len(entry.after) > 0 &&
			   surface.brushes[entry.after_index].id != entry.after[0].id {
				return false
			}
		}
		for index := len(c.entries) - 1; index >= 0; index -= 1 {
			entry := c.entries[index]
			single := [1]LEVEL_BRUSH{entry.before}
			if !level_brush_replace_span(
				surface, entry.after_index, len(entry.after), single[:], EXT.allocator,
			) {
				return false
			}
		}
		level_touch_authoring()
		return true
	case LEVEL_UNDO_SPLINE_ADD:
		index := level_spline_index_by_id(c.spline.id)
		return level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
	case LEVEL_UNDO_SPLINE_REMOVE:
		return level_spline_insert_copy(&LEVEL_DOC_VALUE.splines, c.index, &c.spline, EXT.allocator)
	case LEVEL_UNDO_SPLINE_EDIT:
		return level_spline_replace_with_clone(c.before.id, &c.before)
	case LEVEL_UNDO_PCG_ADD:
		index := level_pcg_generator_index_by_id(c.generator.id)
		return level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator)
	case LEVEL_UNDO_PCG_REMOVE:
		return level_pcg_generator_insert_copy(&LEVEL_DOC_VALUE.generators, c.index, &c.generator, EXT.allocator)
	case LEVEL_UNDO_PCG_EDIT:
		return level_pcg_generator_replace_with_clone(c.before.id, &c.before)
	}
	return false
}

@(private)
level_undo_drop :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	level_undo_command_free(cast(^LEVEL_UNDO_COMMAND)user)
}

@(private)
level_undo_drop_all :: proc() {
	ep := EXT.ep
	if ep != nil && ep.drop_external_commands != nil {
		ep.drop_external_commands(ep.instance, rawptr(&EXT))
	}
}

@(private)
level_undo_begin_terrain_stroke :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	if LEVEL.sculpt_undo_before != nil || terrain.heights == nil do return
	if len(terrain.heights) > LEVEL_UNDO_TERRAIN_MAX_SAMPLES {
		level_log("authoring: terrain too large for undo; stroke not recorded\n")
		return
	}
	LEVEL.sculpt_undo_before = level_undo_copy_f32(terrain.heights, EXT.allocator)
}

@(private)
level_undo_end_terrain_stroke :: proc() {
	if LEVEL.sculpt_undo_before == nil do return
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.heights != nil && len(terrain.heights) == len(LEVEL.sculpt_undo_before) {
		after := level_undo_copy_f32(terrain.heights, EXT.allocator)
		if after != nil {
			// The push consumes both slices, including on failure.
			_ = level_undo_push_terrain(LEVEL.sculpt_undo_before, after)
			LEVEL.sculpt_undo_before = nil
			return
		}
	}
	delete(LEVEL.sculpt_undo_before, EXT.allocator)
	LEVEL.sculpt_undo_before = nil
}

@(private)
level_undo_begin_splat_stroke :: proc() {
	splat := &LEVEL_DOC_VALUE.terrain.splat
	if LEVEL.splat_undo_before != nil || splat.texels == nil do return
	if len(splat.texels) > LEVEL_UNDO_SPLAT_MAX_BYTES {
		level_log("authoring: splat too large for undo; stroke not recorded\n")
		return
	}
	LEVEL.splat_undo_before = level_undo_copy_u8(splat.texels, EXT.allocator)
}

@(private)
level_undo_end_splat_stroke :: proc() {
	if LEVEL.splat_undo_before == nil do return
	splat := &LEVEL_DOC_VALUE.terrain.splat
	if splat.texels != nil && len(splat.texels) == len(LEVEL.splat_undo_before) {
		after := level_undo_copy_u8(splat.texels, EXT.allocator)
		if after != nil {
			// The push consumes both slices, including on failure.
			_ = level_undo_push_splat(LEVEL.splat_undo_before, after)
			LEVEL.splat_undo_before = nil
			return
		}
	}
	delete(LEVEL.splat_undo_before, EXT.allocator)
	LEVEL.splat_undo_before = nil
}
