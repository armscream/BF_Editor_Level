// The tool-mode registry: the single place that knows which authoring modes
// exist, which are implemented, and which need an open level document. A mode
// selects the tool the panel drives and gates its section's buttons.
package BF_Editor_Level

import "core:fmt"
import "base:runtime"
import "../../Core"

import CoreUI "../../Core/UI"
import CoreEditor "../../Core/Editor"
LEVEL_MODE :: enum u8 {
	Select,
	Terrain,
	Sculpt,
	Splat,
	Geometry,
}
LEVEL_MODE_COUNT :: 5

@(private)
LEVEL_MODE_DESC :: struct {
	label:          string,
	implemented:    bool,
	needs_document: bool,
	has_section:    bool,
	section:        LEVEL_SECTION,
}

@(private)
LEVEL_MODE_REGISTRY :: struct {
	modes:  [LEVEL_MODE_COUNT]LEVEL_MODE_DESC,
	active: LEVEL_MODE,
	// Splat mode switches the viewport to the Splat Map overlay and restores
	// the previous view when leaving.
	splat_view_stash: bool,
	splat_view_prev:  Core.Debug_View,
}

@(private)
LEVEL_MODES: LEVEL_MODE_REGISTRY

@(private)
level_modes_init :: proc() {
	LEVEL_MODES = {
		modes = {
			{label = "Select",   implemented = true},
			{label = "Terrain",  implemented = true, has_section = true, section = .Terrain},
			{label = "Sculpt",   implemented = true},
			{label = "Splat",    implemented = true, has_section = true, section = .Splat},
			{label = "Geometry", implemented = true, has_section = true, section = .Geometry},
		},
		active = .Select,
	}
}

// level_mode_selectable is the condition to enter a mode; level_mode_implemented
// additionally decides whether its action buttons work.
@(private)
level_mode_selectable :: proc(mode: LEVEL_MODE) -> bool {
	d := LEVEL_MODES.modes[int(mode)]
	if d.needs_document && !level_doc_open() do return false
	return true
}

@(private)
level_mode_implemented :: proc(mode: LEVEL_MODE) -> bool {
	return LEVEL_MODES.modes[int(mode)].implemented
}

@(private)
level_mode_view_follow :: proc(prev, mode: LEVEL_MODE) {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_debug_view == nil || renderer.get_debug_view == nil {
		return
	}
	if mode == .Splat && prev != .Splat {
		LEVEL_MODES.splat_view_prev = renderer.get_debug_view()
		LEVEL_MODES.splat_view_stash = true
		renderer.set_debug_view(.Splatmap)
	} else if prev == .Splat && mode != .Splat && LEVEL_MODES.splat_view_stash {
		LEVEL_MODES.splat_view_stash = false
		if renderer.get_debug_view() == .Splatmap {
			renderer.set_debug_view(LEVEL_MODES.splat_view_prev)
		}
	}
}

@(private)
level_mode_activate :: proc(mode: LEVEL_MODE) -> bool {
	d := &LEVEL_MODES.modes[int(mode)]
	if !level_mode_selectable(mode) {
		level_log(fmt.tprintf("mode: %s needs an open level\n", d.label))
		return false
	}
	if LEVEL_MODES.active != mode {
		prev := LEVEL_MODES.active
		LEVEL_MODES.active = mode
		level_log(fmt.tprintf("mode: %s\n", d.label))
		level_mode_view_follow(prev, mode)
		// Entering Geometry mode reloads the face material picker library so
		// newly baked materials show up without restarting the editor.
		if mode == .Geometry do level_material_palette_refresh()
	}
	// Each mode owns one Level panel section: fold the others away, open the
	// active section and bring its header to the top of the panel.
	for s in 0 ..< LEVEL_SECTION_COUNT {
		if LEVEL.sections[s].container == 0 do continue
		target := d.has_section && LEVEL_SECTION(s) == d.section
		level_section_set_open(LEVEL_SECTION(s), target)
	}
	if d.has_section do level_section_scroll_request(d.section)
	if mode == .Sculpt do level_select_sculpt_inspector()
	level_viewport_controls_refresh()
	level_modes_gate()
	return true
}

// level_modes_gate enables a shelved section's buttons only while its mode is
// active and implemented.
@(private)
level_modes_gate :: proc() {
	level_mode_gate_group(LEVEL.terrain_live[:], .Terrain)
	level_mode_gate_group(LEVEL.sculpt_tools[:], .Sculpt)
	level_mode_gate_group(LEVEL.splat_tools[:], .Splat)
	level_mode_gate_group(LEVEL.geometry_tools[:], .Geometry)
}

@(private)
level_mode_gate_group :: proc(ids: []u64, mode: LEVEL_MODE) {
	on := LEVEL_MODES.active == mode && level_mode_implemented(mode)
	for id in ids do level_set_enabled(id, on)
}


// level_shortcut_mode is the callback every mode hotkey shares. The mode is
// passed as the user pointer, so one callback serves the whole table.
@(private)
level_shortcut_mode :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	mode := LEVEL_MODE(uintptr(user))
	if int(mode) >= LEVEL_MODE_COUNT do return
	_ = level_mode_activate(mode)
}

@(private)
LEVEL_MODE_HOTKEYS := [LEVEL_MODE_COUNT]struct {
	key, label, default_spec: string,
	mode: LEVEL_MODE,
} {
	{"level_mode_select", "Level: Select mode", "1", .Select},
	{"level_mode_terrain", "Level: Terrain mode", "2", .Terrain},
	{"level_mode_sculpt", "Level: Sculpt mode", "3", .Sculpt},
	{"level_mode_splat", "Level: Splat mode", "4", .Splat},
	{"level_mode_geometry", "Level: Geometry mode", "5", .Geometry},
}

// level_register_hotkeys adds the Blender-style 1..5 mode shortcuts and the
// terrain brush controls to the editor's configurable table. They appear in
// Editor Settings like any other binding and are persisted in editor.toml.
@(private)
level_register_hotkeys :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 13 || ep.add_hotkey == nil do return
	for entry in LEVEL_MODE_HOTKEYS {
		_ = ep.add_hotkey(
			ep.instance,
			CoreEditor.editor_string(entry.key),
			CoreEditor.editor_string(entry.label),
			CoreEditor.editor_string(entry.default_spec),
			level_shortcut_mode,
			rawptr(uintptr(entry.mode)),
		)
	}
	for entry in LEVEL_EXTRA_HOTKEYS {
		_ = ep.add_hotkey(
			ep.instance,
			CoreEditor.editor_string(entry.key),
			CoreEditor.editor_string(entry.label),
			CoreEditor.editor_string(entry.default_spec),
			level_shortcut_action,
			rawptr(uintptr(entry.action)),
		)
	}
}

// level_remove_hotkeys drops the mode shortcuts before unload so no callback
// points into the unloaded extension.
@(private)
level_remove_hotkeys :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 13 || ep.remove_hotkey == nil do return
	for entry in LEVEL_MODE_HOTKEYS {
		ep.remove_hotkey(ep.instance, CoreEditor.editor_string(entry.key))
	}
	for entry in LEVEL_EXTRA_HOTKEYS {
		ep.remove_hotkey(ep.instance, CoreEditor.editor_string(entry.key))
	}
}

// level_modes_step keeps the active mode valid when the level document closes.
@(private)
level_modes_step :: proc() {
	if !level_mode_selectable(LEVEL_MODES.active) {
		level_mode_activate(.Select)
	}
}
