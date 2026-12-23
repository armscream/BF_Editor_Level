// Extension viewport icons: spline, generator and socket glyphs projected by the
// host per pane through the v28 icon provider. Clicks route back through the
// shared authoring selection so the hierarchy, gizmo and undo stay in sync.
package BF_Editor_Level

import "base:runtime"
import CoreEditor "../../Core/Editor"

@(private)
LEVEL_ICON_KIND_SPLINE :: u8(1)

@(private)
LEVEL_ICON_KIND_GENERATOR :: u8(2)

@(private)
LEVEL_ICON_KIND_SOCKET :: u8(3)

@(private)
level_icon_provider :: proc "c" (
	user: rawptr,
	pane: u32,
	out: [^]CoreEditor.Editor_Icon_Entry,
	capacity: u32,
) -> u32 {
	context = runtime.default_context()
	_ = user
	_ = pane
	if out == nil || capacity == 0 do return 0
	count := 0
	limit := int(capacity)

	for &spline in LEVEL_DOC_VALUE.splines {
		if count >= limit do break
		if len(spline.points) == 0 || !level_layer_object_visible(spline.id) do continue
		position := level_spline_sample_at(&spline, 0.5).position
		label := len(spline.label) > 0 ? spline.label : "Spline"
		out[count] = CoreEditor.Editor_Icon_Entry {
			position = position,
			glyph    = 'S',
			kind     = LEVEL_ICON_KIND_SPLINE,
			selected = LEVEL.selected_spline_id == spline.id,
			id       = spline.id,
			label    = CoreEditor.editor_string(label),
		}
		count += 1
	}

	for &generator in LEVEL_DOC_VALUE.generators {
		if count >= limit do break
		if !level_layer_object_visible(generator.id) do continue
		position := generator.transform.position
		uses_transform := level_pcg_bounds_uses_transform(&generator)
		bounds := uses_transform ? level_pcg_bounds_world_aabb(&generator) : generator.bounds
		if (generator.have_bounds || uses_transform) && level_pcg_bounds_local_valid(bounds) {
			position = {
				(bounds.min.x + bounds.max.x) * 0.5,
				(bounds.min.y + bounds.max.y) * 0.5,
				(bounds.min.z + bounds.max.z) * 0.5,
			}
		}
		label := len(generator.name) > 0 ? generator.name : "PCG generator"
		out[count] = CoreEditor.Editor_Icon_Entry {
			position = position,
			glyph    = 'G',
			kind     = LEVEL_ICON_KIND_GENERATOR,
			selected = level_pcg_selection_has(generator.id),
			id       = generator.id,
			label    = CoreEditor.editor_string(label),
		}
		count += 1
	}

	if LEVEL_MODES.active == .Socket {
		for &socket in LEVEL_DOC_VALUE.sockets {
			if count >= limit do break
			if !level_layer_object_visible(socket.id) do continue
			if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID &&
			   !level_layer_object_visible(socket.owner) {
				continue
			}
			position, position_ok := level_socket_world_position(&socket)
			if !position_ok do continue
			label := len(socket.name) > 0 ? socket.name : "Socket"
			out[count] = CoreEditor.Editor_Icon_Entry {
				position = position,
				glyph    = 'O',
				kind     = LEVEL_ICON_KIND_SOCKET,
				selected = LEVEL.selected_socket_id == socket.id,
				id       = socket.id,
				label    = CoreEditor.editor_string(label),
			}
			count += 1
		}
	}

	return u32(count)
}

@(private)
level_icon_click :: proc "c" (
	user: rawptr,
	kind: u8,
	id: CoreEditor.Level_Object_ID,
	additive: bool,
	toggle: bool,
) -> bool {
	context = runtime.default_context()
	_ = user
	matched := false
	switch kind {
	case LEVEL_ICON_KIND_SPLINE:
		level_brush_selection_clear()
		level_pcg_selection_clear()
		level_prefab_selection_clear()
		level_socket_selection_clear()
		if toggle && LEVEL.selected_spline_id == id {
			level_spline_selection_clear()
			matched = false
		} else {
			matched = level_spline_selection_set(id, -1)
		}
	case LEVEL_ICON_KIND_GENERATOR:
		level_brush_selection_clear()
		level_spline_selection_clear()
		level_prefab_selection_clear()
		level_socket_selection_clear()
		if toggle {
			matched = level_pcg_selection_toggle(id)
		} else if additive {
			matched = level_pcg_selection_add(id)
		} else {
			matched = level_pcg_selection_set(id)
		}
	case LEVEL_ICON_KIND_SOCKET:
		matched = level_socket_viewport_select(id)
	case:
		return false
	}
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	return matched
}
