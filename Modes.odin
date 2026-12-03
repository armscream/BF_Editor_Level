// The tool-mode registry: the single place that knows which authoring modes
// exist, which are implemented, and which need an open level document. A mode
// selects the tool the panel drives and gates its section's buttons.
package BF_Editor_Level

import "core:fmt"
import "../../Core"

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
	combo:  u64,
	last:   i32, // the combo index last applied, so a poll sees a real change
}

@(private)
LEVEL_MODES: LEVEL_MODE_REGISTRY

@(private)
level_modes_init :: proc() {
	LEVEL_MODES = {
		modes = {
			{label = "Select",   implemented = true},
			{label = "Terrain",  implemented = true, has_section = true, section = .Terrain},
			{label = "Sculpt",   implemented = true, has_section = true, section = .Sculpting},
			{label = "Splat",    implemented = true, has_section = true, section = .Splat},
			{label = "Geometry", implemented = true, has_section = true, section = .Geometry},
		},
		active = .Select,
		last   = 0,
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
level_mode_activate :: proc(mode: LEVEL_MODE) -> bool {
	d := &LEVEL_MODES.modes[int(mode)]
	if !level_mode_selectable(mode) {
		level_log(fmt.tprintf("mode: %s needs an open level\n", d.label))
		return false
	}
	if LEVEL_MODES.active != mode {
		LEVEL_MODES.active = mode
		level_log(fmt.tprintf("mode: %s\n", d.label))
		if d.has_section do level_section_set_open(d.section, true)
	}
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

@(private)
level_modes_build :: proc(parent: u64) {
	level_label(parent, "level.mode.label", "Mode", &LEVEL_LABEL_STYLE)
	items: [LEVEL_MODE_COUNT]Core.UI_Widget_String
	for i in 0 ..< LEVEL_MODE_COUNT {
		level_combo_item(LEVEL_MODES.modes[i].label, i, items[:])
	}
	LEVEL_MODES.combo = level_combo(
		parent, "level.mode", &LEVEL_CONTROL_STYLE, items[:], i32(LEVEL_MODES.active),
	)
	LEVEL_MODES.last = i32(LEVEL_MODES.active)
}

// level_modes_step reconciles the combo selection with the registry. A mode that
// cannot be entered snaps the combo back and logs why, and losing the document
// drops out of a document mode.
@(private)
level_modes_step :: proc() {
	if !level_mode_selectable(LEVEL_MODES.active) {
		level_mode_activate(.Select)
		LEVEL_MODES.last = i32(LEVEL_MODES.active)
		if LEVEL_MODES.combo != 0 do level_set_selected(LEVEL_MODES.combo, LEVEL_MODES.last)
	}
	if LEVEL_MODES.combo == 0 do return

	selected := level_get_selected(LEVEL_MODES.combo)
	if selected == LEVEL_MODES.last do return
	if selected < 0 || int(selected) >= LEVEL_MODE_COUNT {
		level_set_selected(LEVEL_MODES.combo, LEVEL_MODES.last)
		return
	}
	if level_mode_activate(LEVEL_MODE(selected)) {
		LEVEL_MODES.last = selected
	} else {
		level_set_selected(LEVEL_MODES.combo, i32(LEVEL_MODES.active))
		LEVEL_MODES.last = i32(LEVEL_MODES.active)
	}
}
