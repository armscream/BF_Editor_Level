// The Scene Hierarchy tab: a live tree of the loaded MapDB document. Rows are
// rebuilt when the document's structural revision moves; a press selects that
// entity in the editor (Inspector, outline and gizmo follow), and a viewport
// pick mirrors back into the tree's selection.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strings"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
import CoreSchema "../../Core/Schema"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
@(private)
LEVEL_TREE_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 1},
}

// The Scene Hierarchy toolbar and its two popup menus. The menus are ordinary
// panels created after the tree, so they draw and hit-test above it; a press
// outside their rect closes them.
@(private)
LEVEL_HIER_BUTTON_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	has_margin  = true,
	margin      = {3, 0, 3, 0},
	text        = {size = 11},
}

@(private)
LEVEL_HIER_MENU_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	no_margin   = true,
	square      = true,
	variation   = "menu_panel",
}

@(private)
LEVEL_HIER_MENU_ITEM_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	has_margin  = true,
	margin      = {3, 0, 3, 0},
	square      = true,
	variation   = "menu_item",
	text        = {size = 11},
}

@(private)
LEVEL_HIER_ADD_TREE_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 1},
	no_margin   = true,
	text        = {size = 11},
}

@(private)
LEVEL_HIER_ADD_PANEL_W :: f32(220)
@(private)
LEVEL_HIER_ADD_ROW :: f32(18)
@(private)
LEVEL_HIER_ADD_MAX_ROWS :: 18

@(private)
LEVEL_HIER_ADD_W :: f32(64)
@(private)
LEVEL_HIER_ADD_H :: f32(20)
@(private)
LEVEL_HIER_MENU_W :: f32(132)
@(private)
LEVEL_HIER_MENU_ROW :: f32(20)
@(private)
LEVEL_HIER_MENU_ROWS :: f32(2)
@(private)
LEVEL_HIER_MENU_PAD :: f32(2)

// LEVEL_HIER_TREE_TOP leaves rows for the Add button and the search field above
// the tree.
@(private)
LEVEL_HIER_SEARCH_TOP :: LEVEL_PAD + LEVEL_HIER_ADD_H + 2
@(private)
LEVEL_HIER_SEARCH_H :: f32(20)
@(private)
LEVEL_HIER_TREE_TOP :: LEVEL_HIER_SEARCH_TOP + LEVEL_HIER_SEARCH_H + 4

@(private)
LEVEL_HIER_SEARCH_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 0},
	text        = {size = 11},
}

@(private)
LEVEL_TAB_STYLE := CoreUI.UI_Widget_Style {
	no_margin = true,
	square    = true,
}

@(private)
LEVEL_TAB_PAGE_STYLE := CoreUI.UI_Widget_Style {
	blank     = true,
	no_margin = true,
}

// LEVEL_HIERARCHY_MAX_DEPTH bounds the recursive walk; malformed parent links
// (which the mutation layer rejects) can never spin here.
@(private)
LEVEL_HIERARCHY_MAX_DEPTH :: 64

@(private)
level_build_hierarchy :: proc(parent: u64) -> u64 {
	// The rows are rebuilt from the .PostUpdate system, where the context
	// allocator is not the extension's; pin both arrays to EXT.allocator.
	LEVEL.hierarchy_page = parent
	LEVEL.hierarchy_names = make([dynamic]string, 0, 64, EXT.allocator)
	if LEVEL.hierarchy_portal_colors == nil {
		LEVEL.hierarchy_portal_colors = make(map[u32][4]f32, EXT.allocator)
	}
	LEVEL.hierarchy_entities = make([dynamic]u32, 0, 64, EXT.allocator)
	LEVEL.hierarchy_kinds = make([dynamic]LEVEL_HIERARCHY_KIND, 0, 64, EXT.allocator)
	LEVEL.hierarchy_object_ids = make([dynamic]CoreEditor.Level_Object_ID, 0, 16, EXT.allocator)
	LEVEL.hierarchy_point_indices = make([dynamic]int, 0, 16, EXT.allocator)
	LEVEL.selected_brush_ids = make([dynamic]CoreEditor.Level_Object_ID, 0, 8, EXT.allocator)
	LEVEL.selected_generator_ids = make([dynamic]CoreEditor.Level_Object_ID, 0, 8, EXT.allocator)
	LEVEL.selected_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.selected_spline_point = -1
	LEVEL.selected_spline_points = make([dynamic]int, 0, 8, EXT.allocator)
	LEVEL.spline_gizmo_point_indices = make([dynamic]int, 0, 8, EXT.allocator)
	LEVEL.brush_gizmo_start_states = make([dynamic]LEVEL_BRUSH_STATE, 0, 8, EXT.allocator)
	LEVEL.brush_gizmo_rotation = quaternion(w = 1, x = 0, y = 0, z = 0)
	LEVEL.brush_gizmo_scale = {1, 1, 1}
	LEVEL.hierarchy_keys = make([dynamic]string, 0, 64, EXT.allocator)
	LEVEL.hierarchy_instances = make([dynamic]string, 0, 64, EXT.allocator)
	LEVEL.hierarchy_has_children = make([dynamic]bool, 0, 64, EXT.allocator)
	LEVEL.hierarchy_collapsed = make(map[u32]bool, EXT.allocator)
	LEVEL.hierarchy_tree = level_tree(
		parent, "level.hierarchy.tree",
		{LEVEL_PAD, LEVEL_HIER_TREE_TOP, -LEVEL_PAD, -LEVEL_PAD},
		&LEVEL_TREE_STYLE,
	)
	LEVEL.hierarchy_selected_entities = make([dynamic]u32, 0, 8, EXT.allocator)
	level_tip(
		LEVEL.hierarchy_tree,
		"The loaded map's entities plus authored geometry. A press selects the object; Shift adds and Ctrl toggles entity multi-selection.",
	)
	LEVEL.hierarchy_search = level_search_field(
		parent, "level.hierarchy.search", "", "Filter hierarchy...",
		{LEVEL_PAD, LEVEL_HIER_SEARCH_TOP, -LEVEL_PAD, LEVEL_HIER_SEARCH_TOP + LEVEL_HIER_SEARCH_H},
		&LEVEL_HIER_SEARCH_STYLE,
	)
	level_tip(LEVEL.hierarchy_search, "Filters Scene Hierarchy rows by name; matching subtrees keep their ancestors visible.")

	// Created after the tree so they draw above it.
	LEVEL.hierarchy_add = level_button(
		parent, "level.hierarchy.add", "+ Add",
		&LEVEL_HIER_BUTTON_STYLE, level_hierarchy_add_pressed,
	)
	level_tip(LEVEL.hierarchy_add, "Opens the Add menu: empty entity, entity types, primitives, lights, GUI layers, objects and volumes.")
	level_set_offsets(LEVEL.hierarchy_add, {
		LEVEL_PAD, LEVEL_PAD, LEVEL_PAD + LEVEL_HIER_ADD_W, LEVEL_PAD + LEVEL_HIER_ADD_H,
	})

	LEVEL.hierarchy_add_popup = level_popup_panel(
		parent, "level.hierarchy.addpopup", {0, 0, 0, 0}, &LEVEL_HIER_MENU_STYLE,
	)
	LEVEL.hierarchy_add_tree = level_tree(
		LEVEL.hierarchy_add_popup, "level.hierarchy.add.tree",
		{
			LEVEL_HIER_MENU_PAD, LEVEL_HIER_MENU_PAD,
			-LEVEL_HIER_MENU_PAD, -LEVEL_HIER_MENU_PAD,
		},
		&LEVEL_HIER_ADD_TREE_STYLE,
	)
	level_set_visible(LEVEL.hierarchy_add_popup, false)

	LEVEL.hierarchy_context = level_panel(
		parent, "level.hierarchy.context", {0, 0, 0, 0}, &LEVEL_HIER_MENU_STYLE,
	)
	LEVEL.hierarchy_context_delete = level_button(
		LEVEL.hierarchy_context, "level.hierarchy.context.delete", "Delete",
		&LEVEL_HIER_MENU_ITEM_STYLE, level_hierarchy_context_delete_pressed,
	)
	LEVEL.hierarchy_context_duplicate = level_button(
		LEVEL.hierarchy_context, "level.hierarchy.context.duplicate", "Duplicate",
		&LEVEL_HIER_MENU_ITEM_STYLE, level_hierarchy_context_duplicate_pressed,
	)
	level_tip(LEVEL.hierarchy_context_delete, "Deletes the right-clicked entity and its subtree.")
	level_tip(LEVEL.hierarchy_context_duplicate, "Duplicates the right-clicked entity and its subtree.")
	level_hierarchy_layout_menu(
		LEVEL.hierarchy_context, LEVEL.hierarchy_context_delete, LEVEL.hierarchy_context_duplicate,
		LEVEL_HIER_MENU_ROWS,
	)
	level_set_visible(LEVEL.hierarchy_context, false)

	return LEVEL.hierarchy_tree
}

// level_hierarchy_layout_menu places up to two item buttons inside a menu panel.
@(private)
level_hierarchy_layout_menu :: proc(menu, first, second: u64, rows := LEVEL_HIER_MENU_ROWS) {
	if menu == 0 do return
	level_set_offsets(menu, {0, 0, LEVEL_HIER_MENU_W, LEVEL_HIER_MENU_PAD * 2 + LEVEL_HIER_MENU_ROW * rows})
	if first != 0 do level_set_offsets(first, {
		LEVEL_HIER_MENU_PAD, LEVEL_HIER_MENU_PAD,
		LEVEL_HIER_MENU_W - LEVEL_HIER_MENU_PAD,
		LEVEL_HIER_MENU_PAD + LEVEL_HIER_MENU_ROW,
	})
	if second != 0 do level_set_offsets(second, {
		LEVEL_HIER_MENU_PAD, LEVEL_HIER_MENU_PAD + LEVEL_HIER_MENU_ROW,
		LEVEL_HIER_MENU_W - LEVEL_HIER_MENU_PAD,
		LEVEL_HIER_MENU_PAD + LEVEL_HIER_MENU_ROW * 2,
	})
}

@(private)
level_hierarchy_filter_text :: proc() -> string {
	return string(LEVEL.hierarchy_filter_buf[:LEVEL.hierarchy_filter_len])
}

// level_hierarchy_filter_matches does an ASCII case-insensitive substring match
// for the Scene Hierarchy search field. An empty filter matches everything.
level_hierarchy_filter_matches :: proc(text, filter: string) -> bool {
	if len(filter) == 0 do return true
	if len(text) < len(filter) do return false
	for start in 0 ..= len(text) - len(filter) {
		matched := true
		for i in 0 ..< len(filter) {
			a := text[start + i]
			b := filter[i]
			if a >= 'A' && a <= 'Z' do a += 32
			if b >= 'A' && b <= 'Z' do b += 32
			if a != b {
				matched = false
				break
			}
		}
		if matched do return true
	}
	return false
}

// level_hierarchy_step rebuilds the rows on structural document changes and
// keeps the tree selection and the editor selection in sync. It runs even when
// another tab covers the panel so a viewport pick is already reflected when the
// user switches back.
@(private)
level_hierarchy_step :: proc() {
	tree := LEVEL.hierarchy_tree
	if tree == 0 do return

	if LEVEL.hierarchy_search != 0 {
		buf: [96]u8
		text := level_get_text(LEVEL.hierarchy_search, buf[:])
		current := level_hierarchy_filter_text()
		if text != current {
			n := min(len(text), len(LEVEL.hierarchy_filter_buf))
			copy(LEVEL.hierarchy_filter_buf[:n], text[:n])
			LEVEL.hierarchy_filter_len = n
			LEVEL.hierarchy_revision = ~u64(0)
		}
	}

	revision := Core.engine_mapdb_revision()
	brush_signature := level_surface_signature()
	spline_signature := level_spline_signature()
	generator_signature := level_pcg_generator_signature()
	prefab_signature := level_prefab_instance_signature()
	socket_signature := level_socket_signature()
	layer_signature := level_layer_signature()
	portal_signature := level_portal_membership_signature()
	selection_signature := level_hierarchy_sync_selected_entities()
	if revision != LEVEL.hierarchy_revision ||
	   brush_signature != LEVEL.hierarchy_brush_signature ||
	   spline_signature != LEVEL.hierarchy_spline_signature ||
	   generator_signature != LEVEL.hierarchy_generator_signature ||
	   prefab_signature != LEVEL.hierarchy_prefab_signature ||
	   socket_signature != LEVEL.hierarchy_socket_signature ||
	   layer_signature != LEVEL.hierarchy_layer_signature ||
	   portal_signature != LEVEL.hierarchy_portal_signature ||
	   selection_signature != LEVEL.hierarchy_selection_signature {
		LEVEL.hierarchy_revision = revision
		LEVEL.hierarchy_brush_signature = brush_signature
		LEVEL.hierarchy_spline_signature = spline_signature
		LEVEL.hierarchy_generator_signature = generator_signature
		LEVEL.hierarchy_prefab_signature = prefab_signature
		LEVEL.hierarchy_socket_signature = socket_signature
		LEVEL.hierarchy_layer_signature = layer_signature
		LEVEL.hierarchy_portal_signature = portal_signature
		LEVEL.hierarchy_selection_signature = selection_signature
		level_hierarchy_save_expansion()
		level_hierarchy_rebuild()
	}

	level_hierarchy_menus_step(tree)
	level_hierarchy_drag_step(tree)
	level_hierarchy_visibility_step(tree)

	ep := EXT.ep

	// A press in the tree selects the row's object. `selected` was written by this
	// same poll, so a mirror write below cannot bounce back as a new press.
	selected := level_tree_selected(tree)
	if selected != LEVEL.hierarchy_selected {
		LEVEL.hierarchy_selected = selected
		if selected >= 0 && int(selected) < len(LEVEL.hierarchy_kinds) {
			index := int(selected)
			switch LEVEL.hierarchy_kinds[index] {
			case .Entity:
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				entity := LEVEL.hierarchy_entities[index]
				if !level_layer_entity_selectable(entity) {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
					break
				}
				mods := level_pointer().mods
				additive := (mods & (CoreUI.UI_MOD_SHIFT | CoreUI.UI_MOD_CTRL)) != 0
				toggle := (mods & CoreUI.UI_MOD_CTRL) != 0
				selected_ok := false
				if additive && ep != nil && ep.api_version >= 23 && ep.select_entity_mods != nil {
					selected_ok = ep.select_entity_mods(ep.instance, entity, true, toggle)
				} else if ep != nil && ep.select_entity != nil {
					selected_ok = ep.select_entity(ep.instance, entity)
				}
				if !selected_ok {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				} else if toggle && ep != nil && ep.selected_entity != nil {
					primary: u32
					if !ep.selected_entity(ep.instance, &primary) {
						LEVEL.hierarchy_selected = -1
						level_tree_set_selected(tree, -1)
					}
				}
			case .Component, .System:
				owner := LEVEL.hierarchy_entities[index]
				if !level_layer_entity_selectable(owner) {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
					break
				}
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				if ep != nil {
					if ep.select_entity != nil {
						_ = ep.select_entity(ep.instance, owner)
					}
					if ep.api_version >= 17 {
						key := LEVEL.hierarchy_keys[index]
						if LEVEL.hierarchy_kinds[index] == .Component {
							instance := LEVEL.hierarchy_instances[index]
							if ep.focus_inspector_component != nil {
								_ = ep.focus_inspector_component(
									ep.instance, owner,
									CoreEditor.Editor_String{data = raw_data(key), len = u32(len(key))},
									CoreEditor.Editor_String{data = raw_data(instance), len = u32(len(instance))},
								)
							}
						} else if ep.focus_inspector_system != nil {
							_ = ep.focus_inspector_system(
								ep.instance, owner,
								CoreEditor.Editor_String{data = raw_data(key), len = u32(len(key))},
							)
						}
					}
				}
			case .Brush:
				// An authoring object has no MapDB entity: drop the entity
				// selection (and its gizmo) instead of mirroring a stale one.
				id := LEVEL.hierarchy_object_ids[index]
				mods := level_pointer().mods
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				if (mods & CoreUI.UI_MOD_CTRL) != 0 {
					_ = level_brush_selection_toggle(id)
				} else if (mods & CoreUI.UI_MOD_SHIFT) != 0 {
					_ = level_brush_selection_add(id)
				} else {
					level_brush_selection_set(id)
				}
				if len(LEVEL.selected_brush_ids) == 0 {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .Spline, .SplinePoint:
				id := LEVEL.hierarchy_object_ids[index]
				level_brush_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				matched := false
				if LEVEL.hierarchy_kinds[index] == .SplinePoint {
					point := LEVEL.hierarchy_point_indices[index]
					mods := level_pointer().mods
					if (mods & CoreUI.UI_MOD_CTRL) != 0 {
						matched = level_spline_selection_toggle_point(id, point)
					} else if (mods & CoreUI.UI_MOD_SHIFT) != 0 {
						matched = level_spline_selection_add_point(id, point)
					} else {
						matched = level_spline_selection_set(id, point)
					}
				} else {
					matched = level_spline_selection_set(id, -1)
				}
				if !matched {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .Generator:
				id := LEVEL.hierarchy_object_ids[index]
				mods := level_pointer().mods
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				matched := false
				if (mods & CoreUI.UI_MOD_CTRL) != 0 {
					matched = level_pcg_selection_toggle(id)
				} else if (mods & CoreUI.UI_MOD_SHIFT) != 0 {
					matched = level_pcg_selection_add(id)
				} else {
					matched = level_pcg_selection_set(id)
				}
				if !matched || len(LEVEL.selected_generator_ids) == 0 {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .PrefabInstance:
				id := LEVEL.hierarchy_object_ids[index]
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_socket_selection_clear()
				if !level_prefab_selection_set(id) {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .Socket:
				id := LEVEL.hierarchy_object_ids[index]
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				if !level_socket_selection_set(id) {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .Layer:
				id := LEVEL.hierarchy_object_ids[index]
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				if !level_layer_selection_set(id) {
					LEVEL.hierarchy_selected = -1
					level_tree_set_selected(tree, -1)
				}
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			case .Group:
				level_brush_selection_clear()
				level_spline_selection_clear()
				level_pcg_selection_clear()
				level_prefab_selection_clear()
				level_socket_selection_clear()
				if ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
			}
		}
	}

	if ep != nil && ep.selected_entity != nil {
		entity: u32
		if ep.selected_entity(ep.instance, &entity) {
			if len(LEVEL.selected_brush_ids) > 0 do level_brush_selection_clear()
			if LEVEL.selected_spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID do level_spline_selection_clear()
			if LEVEL.selected_generator_id != CoreEditor.LEVEL_OBJECT_ID_INVALID do level_pcg_selection_clear()
			if LEVEL.selected_prefab_id != CoreEditor.LEVEL_OBJECT_ID_INVALID do level_prefab_selection_clear()
			if LEVEL.selected_socket_id != CoreEditor.LEVEL_OBJECT_ID_INVALID do level_socket_selection_clear()
			keep_row := false
			if LEVEL.hierarchy_selected >= 0 && int(LEVEL.hierarchy_selected) < len(LEVEL.hierarchy_kinds) {
				index := int(LEVEL.hierarchy_selected)
				kind := LEVEL.hierarchy_kinds[index]
				keep_row = (kind == .Component || kind == .System) &&
					LEVEL.hierarchy_entities[index] == entity
			}
			if !keep_row {
				if index := level_hierarchy_find(entity); index >= 0 && i32(index) != LEVEL.hierarchy_selected {
					level_brush_selection_clear()
					LEVEL.hierarchy_selected = i32(index)
					level_tree_set_selected(tree, i32(index))
				}
			}
		} else if LEVEL.hierarchy_selected >= 0 {
			// The editor dropped its selection (a viewport click on empty space). An
			// authoring row has no entity selection by design, so it keeps the highlight.
			index := int(LEVEL.hierarchy_selected)
			kind := LEVEL.hierarchy_kinds[index] if index < len(LEVEL.hierarchy_kinds) else LEVEL_HIERARCHY_KIND.Group
			if !level_hierarchy_kind_is_authoring(kind) {
				LEVEL.hierarchy_selected = -1
				level_tree_set_selected(tree, -1)
			}
		}
	}

	// Mirror authoring socket selection (viewport pick, inspector or Add Socket)
	// into the tree row so the new socket is visibly selected under its owner.
	if LEVEL.selected_socket_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if row := level_hierarchy_find_row(
			.Socket, u32(0), LEVEL.selected_socket_id, -1, "", "",
		); row >= 0 && i32(row) != LEVEL.hierarchy_selected {
			LEVEL.hierarchy_selected = i32(row)
			level_tree_set_selected(tree, i32(row))
		}
	}
}

@(private)
level_hierarchy_tree_item_at :: proc(tree: u64, x, y: f32) -> int {
	ui := EXT.ui
	if tree == 0 || ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil do return -1
	gui := cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
	if gui == nil do return -1
	handle := CGUI.Widget_ID {
		index      = u32(tree & 0xFFFF_FFFF),
		generation = u32(tree >> 32),
	}
	return CGUI.Tree_Item_At_Point(gui, handle, x, y)
}

@(private)
level_hierarchy_tree_trailing_at :: proc(tree: u64, x, y: f32) -> int {
	ui := EXT.ui
	if tree == 0 || ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil do return -1
	gui := cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
	if gui == nil do return -1
	handle := CGUI.Widget_ID {
		index      = u32(tree & 0xFFFF_FFFF),
		generation = u32(tree >> 32),
	}
	return CGUI.Tree_Trailing_Item_At_Point(gui, handle, x, y)
}

@(private)
level_hierarchy_tree_set_trailing :: proc(
	tree: u64,
	index: i32,
	has_trailing: bool,
	visible: bool,
) {
	ui := EXT.ui
	if tree == 0 || index < 0 || ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil do return
	gui := cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
	if gui == nil do return
	handle := CGUI.Widget_ID {
		index      = u32(tree & 0xFFFF_FFFF),
		generation = u32(tree >> 32),
	}
	CGUI.Tree_Set_Item_Trailing(gui, handle, int(index), has_trailing, visible)
}

// level_hierarchy_visibility_step toggles an entity's MapDB Visible flag when
// its trailing eye / closed-eye control is clicked.
@(private)
level_hierarchy_visibility_step :: proc(tree: u64) {
	if LEVEL.hierarchy_tabs != 0 && level_tab_active(LEVEL.hierarchy_tabs) != 1 do return
	ptr := level_pointer()
	if !ptr.known || !ptr.released || ptr.right_released do return
	row := level_hierarchy_tree_trailing_at(tree, ptr.x, ptr.y)
	if row < 0 || row >= len(LEVEL.hierarchy_kinds) do return
	if LEVEL.hierarchy_kinds[row] != .Entity do return
	entity := LEVEL.hierarchy_entities[row]
	if !level_layer_entity_editable(entity) do return
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(entity, &info).error != .None do return
	old_flags := info.flags
	new_flags := old_flags
	if .Visible in new_flags {
		new_flags -= {.Visible}
	} else {
		new_flags += {.Visible}
	}
	if Core.engine_mapdb_set_entity_flags(entity, new_flags).error != .None do return
	visible := .Visible in new_flags
	level_hierarchy_tree_set_trailing(tree, i32(row), true, visible)
	_ = level_undo_push_entity_flags(entity, old_flags, new_flags)
}

@(private)
level_hierarchy_drag_clear :: proc() {
	LEVEL.hierarchy_drag_pending = false
	LEVEL.hierarchy_dragging = false
	LEVEL.hierarchy_drag_entity = 0
	LEVEL.hierarchy_drag_target = 0
	LEVEL.hierarchy_drag_has_target = false
}

@(private)
level_hierarchy_reparent_entity :: proc(entity, parent: u32) -> bool {
	if entity == parent do return false
	if !level_layer_entity_editable(entity) || !level_layer_entity_editable(parent) do return false
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(entity, &info).error != .None {
		level_log("hierarchy: dragged entity no longer exists\n", reveal = true)
		return false
	}
	if info.has_parent && info.parent == parent do return false
	old_parent := info.parent
	old_has := info.has_parent
	if Core.engine_mapdb_get_entity(parent, &info).error != .None do return false
	result := level_entity_parent_apply(entity, parent, true)
	if result.error != .None {
		level_log("hierarchy: reparent failed (self/cycle or stale entity)\n", reveal = true)
		return false
	}
	_ = level_undo_push_entity_parent(
		entity, old_parent, old_has, parent, true, "Reparent entity",
	)
	return true
}

@(private)
level_hierarchy_drag_step :: proc(tree: u64) {
	if LEVEL.hierarchy_tabs != 0 && level_tab_active(LEVEL.hierarchy_tabs) != 1 {
		level_hierarchy_drag_clear()
		return
	}
	ptr := level_pointer()
	if !ptr.known {
		level_hierarchy_drag_clear()
		return
	}
	if ptr.pressed && !ptr.right_pressed && !ptr.right_down &&
	   (ptr.mods & (CoreUI.UI_MOD_SHIFT | CoreUI.UI_MOD_CTRL)) == 0 {
		level_hierarchy_drag_clear()
		row := level_hierarchy_tree_item_at(tree, ptr.x, ptr.y)
		if row >= 0 && int(row) < len(LEVEL.hierarchy_kinds) &&
		   LEVEL.hierarchy_kinds[row] == .Entity &&
		   level_hierarchy_tree_trailing_at(tree, ptr.x, ptr.y) < 0 &&
		   level_layer_entity_editable(LEVEL.hierarchy_entities[row]) {
			LEVEL.hierarchy_drag_pending = true
			LEVEL.hierarchy_drag_entity = LEVEL.hierarchy_entities[row]
			LEVEL.hierarchy_drag_start = {ptr.x, ptr.y}
		}
	}
	if !LEVEL.hierarchy_drag_pending && !LEVEL.hierarchy_dragging do return
	if !ptr.down || ptr.released {
		target := LEVEL.hierarchy_drag_target
		has_target := LEVEL.hierarchy_drag_has_target
		source := LEVEL.hierarchy_drag_entity
		dropping := LEVEL.hierarchy_dragging
		level_hierarchy_drag_clear()
		if dropping && has_target && target != source {
			_ = level_hierarchy_reparent_entity(source, target)
		}
		return
	}
	if LEVEL.hierarchy_drag_pending && !LEVEL.hierarchy_dragging {
		dx := ptr.x - LEVEL.hierarchy_drag_start[0]
		dy := ptr.y - LEVEL.hierarchy_drag_start[1]
		if abs(dx) + abs(dy) >= 4 do LEVEL.hierarchy_dragging = true
	}
	if LEVEL.hierarchy_dragging {
		row := level_hierarchy_tree_item_at(tree, ptr.x, ptr.y)
		if row >= 0 && int(row) < len(LEVEL.hierarchy_kinds) &&
		   LEVEL.hierarchy_kinds[row] == .Entity &&
		   level_layer_entity_editable(LEVEL.hierarchy_entities[row]) {
				LEVEL.hierarchy_drag_target = LEVEL.hierarchy_entities[row]
			LEVEL.hierarchy_drag_has_target = true
		} else {
			LEVEL.hierarchy_drag_target = 0
			LEVEL.hierarchy_drag_has_target = false
		}
	}
}

// level_hierarchy_menus_step opens the Add popup and the right-click context
// menu and closes them on an outside press. It runs at .PostUpdate so the
// pointer edges dispatched at .PreUpdate are already settled.
@(private)
level_hierarchy_menus_step :: proc(tree: u64) {
	// Only while the Scene Hierarchy tab owns the host; the menu rects would
	// otherwise overlap the Level Tools tab.
	if LEVEL.hierarchy_tabs != 0 && level_tab_active(LEVEL.hierarchy_tabs) != 1 {
		if LEVEL.hierarchy_add_open do level_hierarchy_close_add_popup()
		return
	}

	if LEVEL.hierarchy_add_open && LEVEL.hierarchy_add_tree != 0 {
		selected := level_tree_selected(LEVEL.hierarchy_add_tree)
		if selected >= 0 {
			index := int(selected)
			if index < len(LEVEL.hierarchy_add_entries) {
				entry := LEVEL.hierarchy_add_entries[index]
				if entry.kind == .Folder {
					level_tree_set_selected(LEVEL.hierarchy_add_tree, -1)
				} else {
					level_hierarchy_add_entry_run(entry)
					level_hierarchy_close_add_popup()
				}
			} else {
				level_tree_set_selected(LEVEL.hierarchy_add_tree, -1)
			}
		}
		if LEVEL.hierarchy_add_open do level_hierarchy_add_update_layout()
	}

	ptr := level_pointer()
	if !ptr.known do return

	if ptr.right_pressed {
		if rect, ok := level_rect(tree); ok && level_point_in_rect(ptr.x, ptr.y, rect) {
			// The context menu is entity-only; authoring brushes are deleted from
			// their details row.
			if LEVEL.hierarchy_selected >= 0 &&
			   int(LEVEL.hierarchy_selected) < len(LEVEL.hierarchy_kinds) &&
			   LEVEL.hierarchy_kinds[int(LEVEL.hierarchy_selected)] == .Entity {
				entity := LEVEL.hierarchy_entities[int(LEVEL.hierarchy_selected)]
				if level_layer_entity_editable(entity) {
					LEVEL.hierarchy_context_entity = entity
					if LEVEL.hierarchy_add_open do level_hierarchy_close_add_popup()
					level_hierarchy_open_context(ptr.x, ptr.y)
				}
			}
		}
	}

	// CalcUI sets lmb_pressed for a right press too, so a right press that just
	// opened the context menu must not immediately close it.
	if ptr.pressed && !ptr.right_pressed {
		level_hierarchy_close_if_outside(LEVEL.hierarchy_context, ptr.x, ptr.y)
		// A press on the Add button itself is the popup's own toggle; closing
		// here would make the following release re-open it.
		over_add := false
		if rect, ok := level_rect(LEVEL.hierarchy_add); ok {
			over_add = level_point_in_rect(ptr.x, ptr.y, rect)
		}
		if LEVEL.hierarchy_add_open && !over_add {
			inside := false
			if rect, ok := level_rect(LEVEL.hierarchy_add_popup); ok {
				inside = level_point_in_rect(ptr.x, ptr.y, rect)
			}
			if !inside do level_hierarchy_close_add_popup()
		}
	}
}

@(private)
level_hierarchy_close_if_outside :: proc(menu: u64, x, y: f32) {
	if menu == 0 || !level_widget_visible(menu) do return
	if rect, ok := level_rect(menu); ok && level_point_in_rect(x, y, rect) do return
	level_set_visible(menu, false)
}

@(private)
level_hierarchy_open_context :: proc(x, y: f32) {
	page, ok := level_rect(LEVEL.hierarchy_page)
	if !ok || page[2] <= 1 do return
	w := LEVEL_HIER_MENU_W
	h := LEVEL_HIER_MENU_PAD * 2 + LEVEL_HIER_MENU_ROW * LEVEL_HIER_MENU_ROWS
	lx := clamp(x - page[0], 0, max(page[2] - w, 0))
	ly := clamp(y - page[1], 0, max(page[3] - h, 0))
	level_set_offsets(LEVEL.hierarchy_context, {lx, ly, lx + w, ly + h})
	level_set_visible(LEVEL.hierarchy_context, true)
}

@(private)
level_point_in_rect :: proc(x, y: f32, r: [4]f32) -> bool {
	return x >= r[0] && y >= r[1] && x <= r[0] + r[2] && y <= r[1] + r[3]
}

@(private = "file")
level_hierarchy_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_hierarchy_add_popup_toggle()
}


@(private = "file")
level_hierarchy_context_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_set_visible(LEVEL.hierarchy_context, false)
	ep := EXT.ep
	if ep == nil || ep.delete_entity == nil do return
	_ = ep.delete_entity(ep.instance, LEVEL.hierarchy_context_entity)
}

@(private = "file")
level_hierarchy_context_duplicate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_set_visible(LEVEL.hierarchy_context, false)
	ep := EXT.ep
	if ep == nil || ep.duplicate_entity == nil do return
	_ = ep.duplicate_entity(ep.instance, LEVEL.hierarchy_context_entity)
}

@(private)
level_hierarchy_record :: proc(
	name: string,
	entity: u32,
	kind: LEVEL_HIERARCHY_KIND,
	object_id: CoreEditor.Level_Object_ID,
	point_index: int,
	key, instance: string,
	has_children: bool,
) {
	append(&LEVEL.hierarchy_names, name)
	append(&LEVEL.hierarchy_entities, entity)
	append(&LEVEL.hierarchy_kinds, kind)
	append(&LEVEL.hierarchy_object_ids, object_id)
	append(&LEVEL.hierarchy_point_indices, point_index)
	append(&LEVEL.hierarchy_keys, len(key) > 0 ? strings.clone(key, EXT.allocator) : "")
	append(&LEVEL.hierarchy_instances, len(instance) > 0 ? strings.clone(instance, EXT.allocator) : "")
	append(&LEVEL.hierarchy_has_children, has_children)
	if kind == .Entity && LEVEL.hierarchy_tree != 0 {
		info: Core.Map_DB_Entity_Info
		visible := true
		if Core.engine_mapdb_get_entity(entity, &info).error == .None {
			visible = .Visible in info.flags
		}
		row := i32(len(LEVEL.hierarchy_kinds) - 1)
		level_hierarchy_tree_set_trailing(LEVEL.hierarchy_tree, row, true, visible)
		if color, is_portal_target := LEVEL.hierarchy_portal_colors[entity]; is_portal_target {
			level_tree_set_color(LEVEL.hierarchy_tree, row, color, true)
		}
	}
}

@(private)
level_hierarchy_save_expansion :: proc() {
	tree := LEVEL.hierarchy_tree
	if tree == 0 do return
	for i in 0 ..< len(LEVEL.hierarchy_kinds) {
		if LEVEL.hierarchy_kinds[i] != .Entity || !LEVEL.hierarchy_has_children[i] do continue
		entity := LEVEL.hierarchy_entities[i]
		if level_tree_expanded(tree, i32(i)) {
			if _, found := LEVEL.hierarchy_collapsed[entity]; found {
				delete_key(&LEVEL.hierarchy_collapsed, entity)
			}
		} else {
			LEVEL.hierarchy_collapsed[entity] = true
		}
	}
}

@(private)
level_hierarchy_find_row :: proc(
	kind: LEVEL_HIERARCHY_KIND,
	entity: u32,
	object_id: CoreEditor.Level_Object_ID,
	point_index: int,
	key, instance: string,
) -> int {
	for i in 0 ..< len(LEVEL.hierarchy_kinds) {
		if LEVEL.hierarchy_kinds[i] != kind || LEVEL.hierarchy_entities[i] != entity do continue
		if kind == .Brush && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if (kind == .Spline || kind == .SplinePoint) && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if kind == .Generator && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if kind == .PrefabInstance && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if kind == .Socket && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if kind == .Layer && LEVEL.hierarchy_object_ids[i] != object_id do continue
		if kind == .SplinePoint && LEVEL.hierarchy_point_indices[i] != point_index do continue
		if kind != .Component && kind != .System do return i
		if LEVEL.hierarchy_keys[i] == key && LEVEL.hierarchy_instances[i] == instance do return i
	}
	return -1
}

@(private)
level_hierarchy_add_owner_sockets :: proc(
	tree: u64, owner: CoreEditor.Level_Object_ID, owner_row: i32,
) -> bool {
	if tree == 0 || owner_row < 0 do return false
	added := false
	for &socket in LEVEL_DOC_VALUE.sockets {
		if socket.owner != owner do continue
		if !level_layer_object_visible(socket.id) do continue
		label := level_socket_label(&socket, EXT.allocator)
		row := level_tree_add(tree, label, owner_row)
		if row < 0 {
			delete(label, EXT.allocator)
			continue
		}
		level_hierarchy_record(
			label, u32(0), LEVEL_HIERARCHY_KIND.Socket,
			socket.id, -1, "", "", false,
		)
		level_tree_set_icon(tree, row, level_socket_icon_texture())
	}
	if added && int(owner_row) < len(LEVEL.hierarchy_has_children) {
		LEVEL.hierarchy_has_children[int(owner_row)] = true
	}
	return added
}

@(private)
level_hierarchy_rebuild :: proc() {
	tree := LEVEL.hierarchy_tree
	if tree == 0 do return

	saved_valid := false
	saved_kind: LEVEL_HIERARCHY_KIND
	saved_entity: u32
	saved_object_id: CoreEditor.Level_Object_ID
	saved_point_index := -1
	saved_key_buf: [96]u8
	saved_key_len := 0
	saved_inst_buf: [96]u8
	saved_inst_len := 0
	if LEVEL.hierarchy_selected >= 0 && int(LEVEL.hierarchy_selected) < len(LEVEL.hierarchy_kinds) {
		saved_valid = true
		sel := int(LEVEL.hierarchy_selected)
		saved_kind = LEVEL.hierarchy_kinds[sel]
		saved_entity = LEVEL.hierarchy_entities[sel]
		if saved_kind == .Brush || saved_kind == .Spline || saved_kind == .SplinePoint ||
		   saved_kind == .Generator || saved_kind == .PrefabInstance || saved_kind == .Socket ||
		   saved_kind == .Layer {
			saved_object_id = LEVEL.hierarchy_object_ids[sel]
		}
		if saved_kind == .SplinePoint do saved_point_index = LEVEL.hierarchy_point_indices[sel]
		if key := LEVEL.hierarchy_keys[sel]; len(key) > 0 {
			saved_key_len = min(len(key), len(saved_key_buf))
			copy(saved_key_buf[:saved_key_len], key[:saved_key_len])
		}
		if instance := LEVEL.hierarchy_instances[sel]; len(instance) > 0 {
			saved_inst_len = min(len(instance), len(saved_inst_buf))
			copy(saved_inst_buf[:saved_inst_len], instance[:saved_inst_len])
		}
	}

	level_tree_clear(tree)
	level_hierarchy_clear_names()
	level_portal_collect_colors(&LEVEL.hierarchy_portal_colors, EXT.allocator)
	LEVEL.hierarchy_selected = -1
	filter := level_hierarchy_filter_text()
	owner_rows := make(map[CoreEditor.Level_Object_ID]i32, EXT.allocator)
	defer delete(owner_rows)

	// Authoring objects are merged above the MapDB entities under synthetic
	// groups, so brushes are browsable without a backing entity.
	if len(LEVEL_DOC_VALUE.layers) > 0 {
		group := i32(-1)
		for &layer in LEVEL_DOC_VALUE.layers {
			label := level_layer_label(&layer, EXT.allocator)
			if !level_hierarchy_filter_matches(label, filter) {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "Layers"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			level_hierarchy_record(
				label, u32(0), LEVEL_HIERARCHY_KIND.Layer,
				layer.id, -1, "", "", false,
			)
		}
	}

	surface := &LEVEL_DOC_VALUE.surface
	{
		group := i32(-1)
		for brush in surface.brushes {
			if !level_layer_object_visible(brush.id) do continue
			label := fmt.aprintf(
				"%s #%v", level_brush_kind_name(brush.kind), u64(brush.id),
				allocator = EXT.allocator,
			)
			if !level_hierarchy_filter_matches(label, filter) {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "Primitives"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			level_hierarchy_record(
				label, u32(0), LEVEL_HIERARCHY_KIND.Brush,
				brush.id, -1, "", "", false,
			)
			owner_rows[brush.id] = row
			_ = level_hierarchy_add_owner_sockets(tree, brush.id, row)
		}
	}

	{
		group := i32(-1)
		for spline in LEVEL_DOC_VALUE.splines {
			if !level_layer_object_visible(spline.id) do continue
			label := len(spline.label) > 0 ? strings.clone(spline.label, EXT.allocator) : fmt.aprintf(
				"Spline #%v", u64(spline.id), allocator = EXT.allocator,
			)
			spline_matches := level_hierarchy_filter_matches(label, filter)
			any_point_matches := false
			if len(filter) > 0 && !spline_matches {
				for _, point_index in spline.points {
					point_label := fmt.aprintf("Point %d", point_index, allocator = context.temp_allocator)
					if level_hierarchy_filter_matches(point_label, filter) {
						any_point_matches = true
						break
					}
				}
			}
			if !spline_matches && !any_point_matches {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "Splines"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			owner_rows[spline.id] = row
			point_visible := spline_matches || len(filter) == 0
			if point_visible {
				has_points := len(spline.points) > 0
				level_hierarchy_record(
					label, u32(0), LEVEL_HIERARCHY_KIND.Spline,
					spline.id, -1, "", "", has_points,
				)
				for _, point_index in spline.points {
					point_label := fmt.aprintf("Point %d", point_index, allocator = EXT.allocator)
					point_row := level_tree_add(tree, point_label, row)
					if point_row < 0 {
						delete(point_label, EXT.allocator)
						continue
					}
					level_hierarchy_record(
						point_label, u32(0), LEVEL_HIERARCHY_KIND.SplinePoint,
						spline.id, point_index, "", "", false,
					)
				}
			} else {
				added := 0
				level_hierarchy_record(
					label, u32(0), LEVEL_HIERARCHY_KIND.Spline,
					spline.id, -1, "", "", false,
				)
				for _, point_index in spline.points {
					point_label := fmt.aprintf("Point %d", point_index, allocator = EXT.allocator)
					if !level_hierarchy_filter_matches(point_label, filter) {
						delete(point_label, EXT.allocator)
						continue
					}
					point_row := level_tree_add(tree, point_label, row)
					if point_row < 0 {
						delete(point_label, EXT.allocator)
						continue
					}
					added += 1
					level_hierarchy_record(
						point_label, u32(0), LEVEL_HIERARCHY_KIND.SplinePoint,
						spline.id, point_index, "", "", false,
					)
				}
				if added > 0 && int(row) < len(LEVEL.hierarchy_has_children) {
					LEVEL.hierarchy_has_children[int(row)] = true
				}
			}
			_ = level_hierarchy_add_owner_sockets(tree, spline.id, row)
		}
	}

	{
		group := i32(-1)
		for generator in LEVEL_DOC_VALUE.generators {
			if !level_layer_object_visible(generator.id) do continue
			label := len(generator.name) > 0 ? strings.clone(generator.name, EXT.allocator) : fmt.aprintf(
				"Bounds #%v", u64(generator.id), allocator = EXT.allocator,
			)
			if !level_hierarchy_filter_matches(label, filter) {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "PCG Bounds"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			level_hierarchy_record(
				label, u32(0), LEVEL_HIERARCHY_KIND.Generator,
				generator.id, -1, "", "", false,
			)
			owner_rows[generator.id] = row
			_ = level_hierarchy_add_owner_sockets(tree, generator.id, row)
		}
	}

	{
		group := i32(-1)
		for &instance in LEVEL_DOC_VALUE.prefabs {
			if !level_layer_object_visible(instance.id) do continue
			label := level_prefab_instance_label(&instance, EXT.allocator)
			if !level_hierarchy_filter_matches(label, filter) {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "Prefabs"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			level_hierarchy_record(
				label, u32(0), LEVEL_HIERARCHY_KIND.PrefabInstance,
				instance.id, -1, "", "", false,
			)
			owner_rows[instance.id] = row
			_ = level_hierarchy_add_owner_sockets(tree, instance.id, row)
		}
	}

	{
		group := i32(-1)
		for &socket in LEVEL_DOC_VALUE.sockets {
			if !level_layer_object_visible(socket.id) do continue
			if socket.owner != CoreEditor.LEVEL_OBJECT_ID_INVALID {
				if _, has_owner_row := owner_rows[socket.owner]; has_owner_row do continue
				if !level_layer_object_visible(socket.owner) do continue
			}
			label := level_socket_label(&socket, EXT.allocator)
			if !level_hierarchy_filter_matches(label, filter) {
				delete(label, EXT.allocator)
				continue
			}
			if group < 0 {
				group_label := "Sockets"
				group = level_tree_add(tree, group_label, -1)
				if group < 0 {
					delete(label, EXT.allocator)
					continue
				}
				level_hierarchy_record(
					strings.clone(group_label, EXT.allocator), u32(0), LEVEL_HIERARCHY_KIND.Group,
					CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", true,
				)
			}
			row := level_tree_add(tree, label, group)
			if row < 0 {
				delete(label, EXT.allocator)
				continue
			}
			level_hierarchy_record(
				label, u32(0), LEVEL_HIERARCHY_KIND.Socket,
				socket.id, -1, "", "", false,
			)
			level_tree_set_icon(tree, row, level_socket_icon_texture())
		}
	}

	root_count := Core.engine_mapdb_roots(nil, 0)
	if root_count > 0 {
		roots := make([]u32, int(root_count), EXT.allocator)
		defer delete(roots, EXT.allocator)
		count := Core.engine_mapdb_roots(raw_data(roots), u32(len(roots)))
		if count < u32(len(roots)) do roots = roots[:count]
		for root in roots {
			level_hierarchy_add(root, -1, 0, false, filter)
		}
	}

	if saved_valid {
		restored := level_hierarchy_find_row(
			saved_kind, saved_entity, saved_object_id, saved_point_index,
			string(saved_key_buf[:saved_key_len]),
			string(saved_inst_buf[:saved_inst_len]),
		)
		if restored >= 0 {
			LEVEL.hierarchy_selected = i32(restored)
			level_tree_set_selected(tree, i32(restored))
		}
	}
}

// level_hierarchy_entity_descendant_matches reports whether any component,
// system or descendant row matches `filter`.
@(private)
level_hierarchy_entity_descendant_matches :: proc(
	entity_index: u32,
	depth: int,
	filter: string,
) -> bool {
	if depth > LEVEL_HIERARCHY_MAX_DEPTH do return false

	component_count := Core.engine_mapdb_component_count(entity_index)
	for i in 0 ..< component_count {
		info: Core.Map_DB_Component_Info
		if Core.engine_mapdb_component_at(entity_index, i, &info).error != .None do continue
		label := level_component_row_label(
			EXT.schemas, string(info.type_key[:info.type_key_length]),
			string(info.name[:info.name_length]),
		)
		matched := level_hierarchy_filter_matches(label, filter)
		delete(label, EXT.allocator)
		if matched do return true
	}

	system_count := Core.engine_mapdb_system_count(entity_index)
	for i in 0 ..< system_count {
		info: Core.Map_DB_System_Info
		if Core.engine_mapdb_system_at(entity_index, i, &info).error != .None do continue
		label := level_system_row_label(
			EXT.schemas, string(info.type_key[:info.type_key_length]), info.enabled,
		)
		matched := level_hierarchy_filter_matches(label, filter)
		delete(label, EXT.allocator)
		if matched do return true
	}

	children: [64]u32
	count := Core.engine_mapdb_children(entity_index, &children[0], u32(len(children)))
	if count <= u32(len(children)) {
		for i in 0 ..< count {
			if level_hierarchy_entity_matches(children[i], depth + 1, filter) do return true
		}
		return false
	}
	wide := make([]u32, int(count), EXT.allocator)
	defer delete(wide, EXT.allocator)
	n := Core.engine_mapdb_children(entity_index, raw_data(wide), u32(len(wide)))
	if n > u32(len(wide)) do n = u32(len(wide))
	for i in 0 ..< n {
		if level_hierarchy_entity_matches(wide[i], depth + 1, filter) do return true
	}
	return false
}

@(private)
level_hierarchy_entity_matches :: proc(entity_index: u32, depth: int, filter: string) -> bool {
	if depth > LEVEL_HIERARCHY_MAX_DEPTH do return false
	label := level_hierarchy_label(entity_index)
	matched := level_hierarchy_filter_matches(label, filter)
	delete(label, EXT.allocator)
	if matched do return true
	return level_hierarchy_entity_descendant_matches(entity_index, depth, filter)
}

// level_hierarchy_add appends `entity` and its descendants in document order.
// `tree_add_item` borrows the label, so the clone lives in hierarchy_names
// until the next rebuild. Returns true when a row was added.
@(private)
level_hierarchy_add :: proc(
	entity_index: u32,
	parent: i32,
	depth: int,
	ancestor_match: bool,
	filter: string,
) -> bool {
	if depth > LEVEL_HIERARCHY_MAX_DEPTH do return false
	if !level_layer_entity_visible(entity_index) do return false

	label := level_hierarchy_label(entity_index)
	self_match := level_hierarchy_filter_matches(label, filter)
	if len(filter) > 0 && !ancestor_match && !self_match &&
	   !level_hierarchy_entity_descendant_matches(entity_index, depth, filter) {
		delete(label, EXT.allocator)
		return false
	}
	index := level_tree_add(LEVEL.hierarchy_tree, label, parent)
	if index < 0 {
		delete(label, EXT.allocator)
		return false
	}
	level_hierarchy_record(
		label, entity_index, LEVEL_HIERARCHY_KIND.Entity,
		CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, "", "", false,
	)
	propagate := ancestor_match || self_match
	has_children := false

	component_count := Core.engine_mapdb_component_count(entity_index)
	for i in 0 ..< component_count {
		info: Core.Map_DB_Component_Info
		if Core.engine_mapdb_component_at(entity_index, i, &info).error != .None do continue
		type_key := string(info.type_key[:info.type_key_length])
		instance := string(info.name[:info.name_length])
		row_label := level_component_row_label(EXT.schemas, type_key, instance)
		if len(filter) > 0 && !propagate &&
		   !level_hierarchy_filter_matches(row_label, filter) {
			delete(row_label, EXT.allocator)
			continue
		}
		row := level_tree_add(LEVEL.hierarchy_tree, row_label, index)
		if row < 0 {
			delete(row_label, EXT.allocator)
			continue
		}
		level_hierarchy_record(
			row_label, entity_index, LEVEL_HIERARCHY_KIND.Component,
			CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, type_key, instance, false,
		)
		has_children = true
	}

	system_count := Core.engine_mapdb_system_count(entity_index)
	for i in 0 ..< system_count {
		info: Core.Map_DB_System_Info
		if Core.engine_mapdb_system_at(entity_index, i, &info).error != .None do continue
		system_key := string(info.type_key[:info.type_key_length])
		row_label := level_system_row_label(EXT.schemas, system_key, info.enabled)
		if len(filter) > 0 && !propagate &&
		   !level_hierarchy_filter_matches(row_label, filter) {
			delete(row_label, EXT.allocator)
			continue
		}
		row := level_tree_add(LEVEL.hierarchy_tree, row_label, index)
		if row < 0 {
			delete(row_label, EXT.allocator)
			continue
		}
		level_hierarchy_record(
			row_label, entity_index, LEVEL_HIERARCHY_KIND.System,
			CoreEditor.LEVEL_OBJECT_ID_INVALID, -1, system_key, "", false,
		)
		has_children = true
	}

	// Most nodes are leaves or have a handful of children; only a wide parent
	// needs a heap buffer, so the walk stays allocation-free in the common case.
	children: [64]u32
	count := Core.engine_mapdb_children(entity_index, &children[0], u32(len(children)))
	if count <= u32(len(children)) {
		for i in 0 ..< count {
			if level_hierarchy_add(children[i], index, depth + 1, propagate, filter) {
				has_children = true
			}
		}
	} else {
		wide := make([]u32, int(count), EXT.allocator)
		defer delete(wide, EXT.allocator)
		n := Core.engine_mapdb_children(entity_index, raw_data(wide), u32(len(wide)))
		if n > u32(len(wide)) do n = u32(len(wide))
		for i in 0 ..< n {
			if level_hierarchy_add(wide[i], index, depth + 1, propagate, filter) {
				has_children = true
			}
		}
	}
	LEVEL.hierarchy_has_children[index] = has_children
	if has_children {
		if collapsed, ok := LEVEL.hierarchy_collapsed[entity_index]; ok && collapsed {
			level_tree_set_expanded(LEVEL.hierarchy_tree, index, false)
		}
	}
	return true
}

level_component_row_label :: proc(
	schemas: ^CoreSchema.Schema_Registry,
	type_key, instance: string,
) -> string {
	name := type_key
	if schemas != nil && schemas.initialized {
		if schema := CoreSchema.component_schema_find(&schemas.components, type_key); schema != nil && len(schema.display_name) > 0 {
			name = schema.display_name
		}
	}
	if len(instance) > 0 {
		return fmt.aprintf("%s: %s", name, instance, allocator = EXT.allocator)
	}
	return strings.clone(name, EXT.allocator)
}

level_system_row_label :: proc(
	schemas: ^CoreSchema.Schema_Registry,
	system_key: string,
	enabled: bool,
) -> string {
	name := system_key
	if schemas != nil && schemas.initialized {
		if schema := CoreSchema.system_schema_find(&schemas.systems, system_key); schema != nil && len(schema.display_name) > 0 {
			name = schema.display_name
		}
	}
	return fmt.aprintf(
		"%s System: %s", enabled ? "[x]" : "[ ]", name,
		allocator = EXT.allocator,
	)
}

@(private)
level_hierarchy_label :: proc(entity_index: u32) -> string {
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(entity_index, &info).error != .None {
		return fmt.aprintf("Entity #%d", entity_index, allocator = EXT.allocator)
	}

	marker := level_hierarchy_marker(&info, entity_index)
	label: string
	if info.name_length > 0 {
		name := string(info.name[:info.name_length])
		if len(marker) > 0 {
			label = fmt.aprintf("%s%s", marker, name, allocator = EXT.allocator)
		} else {
			label = strings.clone(name, EXT.allocator)
		}
	} else {
		label = fmt.aprintf(
			"%s%s #%d", marker, level_hierarchy_kind_name(info.kind), entity_index,
			allocator = EXT.allocator,
		)
	}
	if len(LEVEL.hierarchy_selected_entities) > 1 &&
	   level_hierarchy_entity_multi_selected(entity_index) {
		marked := fmt.aprintf("* %s", label, allocator = EXT.allocator)
		delete(label, EXT.allocator)
		return marked
	}
	return label
}

// level_hierarchy_entity_multi_selected reports whether `entity_index` is one
// of the host's multi-selected roots (the tree widget itself holds one row).
@(private)
level_hierarchy_entity_multi_selected :: proc(entity_index: u32) -> bool {
	for selected in LEVEL.hierarchy_selected_entities {
		if selected == entity_index do return true
	}
	return false
}

// level_hierarchy_selection_signature fingerprints a multi-selection so the
// tree rebuilds row markers when its extent changes. A single selection keeps
// signature 0 so ordinary click selection never rebuilds the tree.
@(private)
level_hierarchy_selection_signature :: proc() -> u64 {
	selected := &LEVEL.hierarchy_selected_entities
	if len(selected^) <= 1 do return 0
	sig := u64(len(selected^))
	for entity in selected^ {
		sig = sig * 0x100_0000_01B3 ~ u64(entity)
	}
	return sig
}

// level_hierarchy_sync_selected_entities mirrors the host selection roots into
// the extension and returns the marker rebuild signature.
@(private)
level_hierarchy_sync_selected_entities :: proc() -> u64 {
	selected := &LEVEL.hierarchy_selected_entities
	if selected^ == nil {
		selected^ = make([dynamic]u32, 0, 8, EXT.allocator)
	}
	clear(selected)
	ep := EXT.ep
	if ep != nil && ep.api_version >= 23 && ep.selected_entities != nil {
		buf: [64]u32
		count := ep.selected_entities(ep.instance, &buf[0], u32(len(buf)))
		if count > u32(len(buf)) do count = u32(len(buf))
		for i in 0 ..< count do append(selected, buf[i])
	}
	return level_hierarchy_selection_signature()
}

// level_hierarchy_marker tags rows that have a viewport billboard, so the two
// surfaces use the same vocabulary. A root node with no render model and no
// children is an authoring object (terrain, spline, generator).
@(private)
level_hierarchy_marker :: proc(info: ^Core.Map_DB_Entity_Info, entity_index: u32) -> string {
	if info.has_light || info.kind == .Light do return "[L] "
	if info.kind == .Prefab do return "[P] "
	if info.archetype_length > 0 &&
	   string(info.archetype[:info.archetype_length]) == "entity-spawn" {
		return "[S] "
	}
	if info.has_render_model || info.has_parent do return ""
	if Core.engine_mapdb_children(entity_index, nil, 0) != 0 do return ""
	#partial switch info.kind {
	case .Node, .Custom, .Audio_Source, .Particle:
		if info.name_length == 7 && string(info.name[:info.name_length]) == "Terrain" {
			return "[T] "
		}
		return "[A] "
	}
	return ""
}

@(private)
level_hierarchy_kind_name :: proc(kind: Core.Map_DB_Entity_Kind) -> string {
	switch kind {
	case .Node:          return "Node"
	case .Mesh_Instance: return "Mesh"
	case .Light:         return "Light"
	case .Audio_Source:  return "Audio"
	case .Particle:      return "Particle"
	case .Prefab:        return "Prefab"
	case .Custom:        return "Custom"
	}
	return "Entity"
}

@(private)
level_hierarchy_find :: proc(entity_index: u32) -> int {
	for entity, i in LEVEL.hierarchy_entities {
		if entity == entity_index do return i
	}
	return -1
}

@(private)
level_hierarchy_clear_names :: proc() {
	for name in LEVEL.hierarchy_names do delete(name, EXT.allocator)
	clear(&LEVEL.hierarchy_names)
	clear(&LEVEL.hierarchy_entities)
	clear(&LEVEL.hierarchy_kinds)
	clear(&LEVEL.hierarchy_object_ids)
	clear(&LEVEL.hierarchy_point_indices)
	for key in LEVEL.hierarchy_keys {
		if len(key) > 0 do delete(key, EXT.allocator)
	}
	clear(&LEVEL.hierarchy_keys)
	for instance in LEVEL.hierarchy_instances {
		if len(instance) > 0 do delete(instance, EXT.allocator)
	}
	clear(&LEVEL.hierarchy_instances)
	clear(&LEVEL.hierarchy_has_children)
}

// level_surface_signature is a cheap fingerprint of the brush set. The tree
// rebuilds when it changes (adding, deleting or reordering brushes) without
// polling the full authoring revision, which moves on every sculpt stroke.
@(private)
level_surface_signature :: proc() -> u64 {
	sig := u64(len(LEVEL_DOC_VALUE.surface.brushes))
	for brush in LEVEL_DOC_VALUE.surface.brushes {
		sig = sig * 0x100_0000_01B3 ~ u64(brush.id)
	}
	return sig
}

// level_spline_signature fingerprints the spline set and point counts so the
// tree rebuilds when rows appear, disappear or gain/lose point children.
@(private)
level_spline_signature :: proc() -> u64 {
	sig := u64(len(LEVEL_DOC_VALUE.splines))
	for spline in LEVEL_DOC_VALUE.splines {
		sig = sig * 0x100_0000_01B3 ~ u64(spline.id)
		sig = sig * 0x100_0000_01B3 ~ u64(len(spline.points))
		sig = sig * 0x100_0000_01B3 ~ (spline.closed ? 1 : 0)
	}
	return sig
}

@(private)
level_hierarchy_kind_is_authoring :: proc(kind: LEVEL_HIERARCHY_KIND) -> bool {
	#partial switch kind {
	case .Brush, .Group, .Spline, .SplinePoint, .Generator, .PrefabInstance, .Socket, .Layer:
		return true
	}
	return false
}

@(private)
level_spline_points_ensure :: proc() {
	if LEVEL.selected_spline_points == nil {
		LEVEL.selected_spline_points = make([dynamic]int, 0, 8, EXT.allocator)
	}
}

@(private)
level_spline_gizmo_points_ensure :: proc() {
	if LEVEL.spline_gizmo_point_indices == nil {
		LEVEL.spline_gizmo_point_indices = make([dynamic]int, 0, 8, EXT.allocator)
	}
}

@(private)
level_spline_selection_clear :: proc() {
	clear(&LEVEL.selected_spline_points)
	LEVEL.selected_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.selected_spline_point = -1
}

@(private)
level_spline_selection_point_find :: proc(point_index: int) -> int {
	for existing, i in LEVEL.selected_spline_points {
		if existing == point_index do return i
	}
	return -1
}

@(private)
level_spline_point_selected :: proc(point_index: int) -> bool {
	if point_index < 0 || LEVEL.selected_spline_point < 0 do return false
	if len(LEVEL.selected_spline_points) == 0 {
		return point_index == LEVEL.selected_spline_point
	}
	return level_spline_selection_point_find(point_index) >= 0
}

@(private)
level_spline_point_selection_count :: proc() -> int {
	if LEVEL.selected_spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID ||
	   LEVEL.selected_spline_point < 0 {
		return 0
	}
	if len(LEVEL.selected_spline_points) == 0 do return 1
	return len(LEVEL.selected_spline_points)
}

@(private)
level_spline_selection_set :: proc(
	id: CoreEditor.Level_Object_ID,
	point_index: int = -1,
) -> bool {
	index := level_spline_index_by_id(id)
	if index < 0 || !level_layer_object_selectable(id) do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	resolved_point := point_index
	if resolved_point >= len(spline.points) || resolved_point < -1 do resolved_point = -1
	level_spline_points_ensure()
	clear(&LEVEL.selected_spline_points)
	LEVEL.selected_spline_id = id
	LEVEL.selected_spline_point = resolved_point
	if resolved_point >= 0 do append(&LEVEL.selected_spline_points, resolved_point)
	LEVEL.last_spline_id = id
	return true
}

@(private)
level_spline_selection_add_point :: proc(
	id: CoreEditor.Level_Object_ID,
	point_index: int,
) -> bool {
	index := level_spline_index_by_id(id)
	if index < 0 || !level_layer_object_selectable(id) do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if point_index < 0 || point_index >= len(spline.points) do return false
	level_spline_points_ensure()
	if LEVEL.selected_spline_id != id || LEVEL.selected_spline_point < 0 {
		clear(&LEVEL.selected_spline_points)
		LEVEL.selected_spline_id = id
		append(&LEVEL.selected_spline_points, point_index)
	} else if level_spline_selection_point_find(point_index) < 0 {
		append(&LEVEL.selected_spline_points, point_index)
	}
	LEVEL.selected_spline_point = point_index
	LEVEL.last_spline_id = id
	return true
}

@(private)
level_spline_selection_toggle_point :: proc(
	id: CoreEditor.Level_Object_ID,
	point_index: int,
) -> bool {
	index := level_spline_index_by_id(id)
	if index < 0 || !level_layer_object_selectable(id) do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if point_index < 0 || point_index >= len(spline.points) do return false
	level_spline_points_ensure()
	if LEVEL.selected_spline_id != id || LEVEL.selected_spline_point < 0 {
		clear(&LEVEL.selected_spline_points)
		LEVEL.selected_spline_id = id
		append(&LEVEL.selected_spline_points, point_index)
		LEVEL.selected_spline_point = point_index
		LEVEL.last_spline_id = id
		return true
	}
	if existing := level_spline_selection_point_find(point_index); existing >= 0 {
		ordered_remove(&LEVEL.selected_spline_points, existing)
		if len(LEVEL.selected_spline_points) == 0 {
			level_spline_selection_clear()
			return false
		}
		LEVEL.selected_spline_point = LEVEL.selected_spline_points[len(LEVEL.selected_spline_points) - 1]
		return true
	}
	append(&LEVEL.selected_spline_points, point_index)
	LEVEL.selected_spline_point = point_index
	return true
}

@(private)
level_spline_selection_prune :: proc() {
	if LEVEL.selected_spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		clear(&LEVEL.selected_spline_points)
		LEVEL.selected_spline_point = -1
		return
	}
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 || !level_layer_object_selectable(LEVEL.selected_spline_id) {
		level_spline_selection_clear()
		return
	}
	spline := &LEVEL_DOC_VALUE.splines[index]
	count := len(spline.points)
	for i := len(LEVEL.selected_spline_points) - 1; i >= 0; i -= 1 {
		point_index := LEVEL.selected_spline_points[i]
		valid := point_index >= 0 && point_index < count
		if valid {
			for earlier in 0 ..< i {
				if LEVEL.selected_spline_points[earlier] == point_index {
					valid = false
					break
				}
			}
		}
		if !valid do ordered_remove(&LEVEL.selected_spline_points, i)
	}
	if LEVEL.selected_spline_point >= count || LEVEL.selected_spline_point < -1 {
		LEVEL.selected_spline_point = -1
	}
	if LEVEL.selected_spline_point >= 0 {
		level_spline_points_ensure()
		if len(LEVEL.selected_spline_points) == 0 {
			append(&LEVEL.selected_spline_points, LEVEL.selected_spline_point)
		} else if level_spline_selection_point_find(LEVEL.selected_spline_point) < 0 {
			LEVEL.selected_spline_point = LEVEL.selected_spline_points[len(LEVEL.selected_spline_points) - 1]
		}
	} else {
		clear(&LEVEL.selected_spline_points)
	}
}

@(private)
level_brush_kind_name :: proc(kind: LEVEL_BRUSH_KIND) -> string {
	switch kind {
	case .Box:      return "Box"
	case .Cylinder: return "Cylinder"
	case .Stairs:   return "Stairs"
	case .Convex:   return "Convex"
	case .Plane:    return "Plane"
	case .Sphere:   return "Sphere"
	case .Capsule:  return "Capsule"
	case .Cone:     return "Cone"
	case .Wedge:    return "Wedge"
	case .Quad:     return "Quad"
	case .Torus:       return "Torus"
	case .Arch:        return "Arch"
	case .Pipe:        return "Pipe"
	case .Rounded_Box: return "Rounded Box"
	case .Chamfer_Box: return "Chamfer Box"
	case .Half_Cylinder: return "Half-Cylinder"
	case .Custom_Mesh: return "Custom Mesh"
	case .Mesh:        return "Mesh"
	}
	return "Primitive"
}

// level_brush_index_by_id finds a brush by its stable object id.
@(private)
level_brush_index_by_id :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for brush, i in LEVEL_DOC_VALUE.surface.brushes {
		if brush.id == id do return i
	}
	return -1
}

@(private)
level_brush_selection_valid :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return level_brush_index_by_id(id) >= 0 && level_layer_object_selectable(id)
}

@(private)
level_brush_selection_ensure :: proc() {
	CoreEditor.editor_selection_ensure(&LEVEL.selected_brush_ids, EXT.allocator)
}

@(private)
level_brush_selection_clear :: proc() {
	CoreEditor.editor_selection_clear(&LEVEL.selected_brush_ids, &LEVEL.selected_brush_id)
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_brush_selection_find :: proc(id: CoreEditor.Level_Object_ID) -> int {
	return CoreEditor.editor_selection_find(LEVEL.selected_brush_ids[:], id)
}

@(private)
level_brush_selection_has :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_has(LEVEL.selected_brush_ids[:], id)
}

@(private)
level_brush_selection_set :: proc(id: CoreEditor.Level_Object_ID) {
	_ = CoreEditor.editor_selection_set(
		&LEVEL.selected_brush_ids, &LEVEL.selected_brush_id, id,
		level_brush_selection_valid, EXT.allocator,
	)
}

@(private)
level_brush_selection_add :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_add(
		&LEVEL.selected_brush_ids, &LEVEL.selected_brush_id, id,
		level_brush_selection_valid, EXT.allocator,
	)
}

@(private)
level_brush_selection_toggle :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_toggle(
		&LEVEL.selected_brush_ids, &LEVEL.selected_brush_id, id,
		level_brush_selection_valid, EXT.allocator,
	)
}

@(private)
level_brush_selection_prune :: proc() {
	CoreEditor.editor_selection_prune(
		&LEVEL.selected_brush_ids, &LEVEL.selected_brush_id, level_brush_selection_valid,
	)
}

@(private)
level_hierarchy_free :: proc() {
	// Drop the borrowed row labels before freeing them: the tree may outlive
	// this call during teardown.
	level_tree_clear(LEVEL.hierarchy_tree)
	level_hierarchy_clear_names()
	level_tree_clear(LEVEL.hierarchy_add_tree)
	level_hierarchy_add_entries_free(&LEVEL.hierarchy_add_entries, EXT.allocator)
	LEVEL.hierarchy_add_popup = 0
	LEVEL.hierarchy_add_tree = 0
	LEVEL.hierarchy_add_open = false
	LEVEL.hierarchy_add_rows = 0
	LEVEL.hierarchy_add_layout = {}
	LEVEL.hierarchy_add_layout_valid = false
	level_brush_gizmo_release()
	level_brush_viewport_release()
	delete(LEVEL.brush_viewport_start_states)
	LEVEL.brush_viewport_start_states = nil
	level_spline_gizmo_release()
	level_spline_edit_release()
	level_layer_edit_release()
	level_pcg_gizmo_release()
	delete(LEVEL.brush_gizmo_start_states)
	LEVEL.brush_gizmo_start_states = nil
	delete(LEVEL.selected_brush_ids)
	LEVEL.selected_brush_ids = nil
	delete(LEVEL.selected_generator_ids)
	LEVEL.selected_generator_ids = nil
	level_spline_selection_clear()
	delete(LEVEL.selected_spline_points)
	LEVEL.selected_spline_points = nil
	delete(LEVEL.spline_gizmo_point_indices)
	LEVEL.spline_gizmo_point_indices = nil
	delete(LEVEL.pcg_gizmo_start_generators)
	LEVEL.pcg_gizmo_start_generators = nil
	delete(LEVEL.hierarchy_names)
	delete(LEVEL.hierarchy_entities)
	delete(LEVEL.hierarchy_kinds)
	delete(LEVEL.hierarchy_object_ids)
	delete(LEVEL.hierarchy_point_indices)
	delete(LEVEL.hierarchy_keys)
	delete(LEVEL.hierarchy_instances)
	delete(LEVEL.hierarchy_has_children)
	delete(LEVEL.hierarchy_selected_entities)
	LEVEL.hierarchy_selected_entities = nil
	delete(LEVEL.hierarchy_portal_colors)
	LEVEL.hierarchy_portal_colors = nil
	delete(LEVEL.hierarchy_collapsed)
	LEVEL.hierarchy_names = nil
	LEVEL.hierarchy_entities = nil
	LEVEL.hierarchy_kinds = nil
	LEVEL.hierarchy_object_ids = nil
	LEVEL.hierarchy_point_indices = nil
	LEVEL.hierarchy_keys = nil
	LEVEL.hierarchy_instances = nil
	LEVEL.hierarchy_has_children = nil
	LEVEL.hierarchy_collapsed = nil
	LEVEL.hierarchy_tree = 0
	LEVEL.hierarchy_search = 0
	LEVEL.hierarchy_filter_len = 0
	LEVEL.hierarchy_revision = ~u64(0)
	LEVEL.hierarchy_brush_signature = ~u64(0)
	LEVEL.hierarchy_portal_signature = ~u64(0)
	LEVEL.hierarchy_selection_signature = ~u64(0)
	LEVEL.hierarchy_selected = -1
	level_hierarchy_drag_clear()
	LEVEL.selected_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
}
