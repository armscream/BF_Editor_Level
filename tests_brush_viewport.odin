// Viewport brush interaction tests (geometry mode click-select, drag, handles).
package BF_Editor_Level

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

@(private)
VIEWPORT_BRUSH_TEST_STATE :: struct {
	pointer: CoreUI.UI_Pointer_State,
}

@(private)
viewport_brush_test_pointer :: proc(
	instance: rawptr, ctx_raw: rawptr,
) -> CoreUI.UI_Pointer_State {
	_ = ctx_raw
	state := cast(^VIEWPORT_BRUSH_TEST_STATE)instance
	if state == nil do return {}
	return state.pointer
}

@(private)
viewport_brush_test_info :: proc "c" (
	instance: rawptr, index: u32, out: ^CoreEditor.Editor_Viewport_Info,
) -> bool {
	_ = instance
	if out == nil || index != 0 do return false
	out^ = CoreEditor.Editor_Viewport_Info {
		rect    = {0, 0, 800, 600},
		visible = true,
		focused = true,
	}
	return true
}

@(private)
viewport_brush_test_view_proj :: proc "c" (
	instance: rawptr,
	index: u32,
	out_view_proj: ^[16]f32,
	out_position: ^[3]f32,
) -> bool {
	_ = instance
	if index != 0 do return false
	// Identity maps NDC (0,0,0..1) to world (0,0,0..1): the center ray points +Z.
	if out_view_proj != nil do out_view_proj^ = mth.MAT4_IDENTITY
	if out_position != nil do out_position^ = {0, 0, 0}
	return true
}

@(private)
viewport_brush_test_count :: proc "c" (instance: rawptr) -> u32 {
	_ = instance
	return 1
}

@(private)
viewport_brush_test_select_clear :: proc "c" (instance: rawptr) {
	_ = instance
}

@(private)
viewport_brush_test_install :: proc(
	state: ^VIEWPORT_BRUSH_TEST_STATE,
	service: ^CoreUI.UI_Widget_Service,
	ep: ^CoreEditor.Editor_Extension_Point,
) {
	service^ = CoreUI.UI_Widget_Service {
		instance      = rawptr(state),
		pointer_state = viewport_brush_test_pointer,
	}
	ep^ = CoreEditor.Editor_Extension_Point {
		instance               = rawptr(state),
		api_version            = 32,
		viewport_count         = viewport_brush_test_count,
		viewport_info          = viewport_brush_test_info,
		viewport_view_proj     = viewport_brush_test_view_proj,
		clear_selection        = viewport_brush_test_select_clear,
		push_external_command  = test_undo_push,
		drop_external_commands = test_undo_drop,
	}
	// Escape analysis is told explicitly that these point at caller-owned storage.
	EXT.widgets = cast(^CoreUI.UI_Widget_Service)rawptr(service)
	EXT.ep = cast(^CoreEditor.Editor_Extension_Point)rawptr(ep)
	EXT.built = true
	LEVEL.viewport_overlay_shown = false
	LEVEL_MODES.active = .Geometry
}

@(private)
viewport_brush_test_release_states :: proc() {
	level_brush_viewport_release()
	level_brush_handle_release()
	delete(LEVEL.brush_viewport_start_states)
	LEVEL.brush_viewport_start_states = nil
}

@(private)
viewport_brush_test_default_pointer :: proc() -> CoreUI.UI_Pointer_State {
	return {
		x      = 400,
		y      = 300,
		width  = 800,
		height = 600,
		known  = true,
		pressed = true,
		down   = true,
	}
}

@(test)
test_viewport_press_selects_brush :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Object

	testing.expect(t, level_geometry_add(0), "add a box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}

	handled := level_geometry_viewport_press(nil, 400, 300, 0)
	testing.expect(t, handled, "geometry mode claims the press")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, level_brush_selection_has(LEVEL_DOC_VALUE.surface.brushes[0].id), "brush selected")
}

@(test)
test_brush_face_pick_uv_and_centroid :: proc(t: ^testing.T) {
	brush := brush_test_make(.Box, {0, 0, 2}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	testing.expect_value(t, len(brush.faces), 6)

	face_index, distance, hit, ok := level_brush_face_raycast(&brush, {0, 0, 0}, {0, 0, 1})
	testing.expect(t, ok, "center ray hits the -Z face")
	testing.expect(t, face_index >= 0, "face index returned")
	testing.expect(t, abs(distance - 1) < 1e-4, "nearest face at z=1")
	testing.expect(t, abs(hit.z - 1) < 1e-4, "hit point on the face")
	if face_index >= 0 {
		centroid, centroid_ok := level_brush_face_centroid(&brush, brush.faces[face_index])
		testing.expect(t, centroid_ok)
		testing.expect(t, abs(centroid.x) < 1e-4 && abs(centroid.y) < 1e-4 && abs(centroid.z - 1) < 1e-4)
	}

	if len(brush.faces) > 0 {
		plane, plane_ok := brush_face_local_plane(&brush, brush.faces[0])
		testing.expect(t, plane_ok)
		face := &brush.faces[0]
		face.uv_u = {1, 2, 3}
		face.uv_v = {4, 5, 6}
		face.uv_scale = {5, 6}
		face.uv_offset = {7, 8}
		face.uv_rotation = 0.75
		testing.expect(t, level_brush_face_reset_uv(&brush, 0))
		u, v := brush_plane_basis(plane.normal)
		testing.expect(t, face.uv_u == u && face.uv_v == v, "UV axes rebuilt from the plane")
		testing.expect(t, face.uv_scale == [2]f32{1, 1}, "UV scale neutral")
		testing.expect(t, face.uv_offset == [2]f32{0, 0}, "UV offset neutral")
		testing.expect_value(t, face.uv_rotation, f32(0))
	}
	testing.expect(t, !level_brush_face_reset_uv(&brush, 99), "bad face index rejected")
}

@(test)
test_viewport_handle_pick_modes :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active

	state := VIEWPORT_BRUSH_TEST_STATE {}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	// Picking only needs the pane view-projection matrix.
	ep.viewport_info = nil
	ep.viewport_count = nil
	ep.api_version = 28

	added := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {0, 0, 2}, quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0, EXT.allocator,
	)
	testing.expect_value(t, added, 0)
	if added < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	level_brush_selection_set(brush.id)
	testing.expect(t, level_brush_selection_has(brush.id), "brush selected for handle pick")

	rect := [4]f32{0, 0, 800, 600}
	// Identity projection of the 1 m box at (0,0,2): corners project to a
	// 400x300 rectangle centered on the view, spanning x 200..600 and y 150..450.
	kind, index, world, ok := level_brush_viewport_pick_handle(200, 150, rect, 0, .Vertex)
	testing.expect(t, ok, "vertex handle picked")
	testing.expect_value(t, kind, LEVEL_BRUSH_HANDLE_KIND.Vertex)
	testing.expect(t, index >= 0)

	// A quarter of the way along the top edge, far from the old midpoint-only
	// hit test, still selects the edge.
	kind, _, world, ok = level_brush_viewport_pick_handle(300, 150, rect, 0, .Edge)
	testing.expect(t, ok, "edge segment picked away from midpoint")
	testing.expect_value(t, kind, LEVEL_BRUSH_HANDLE_KIND.Edge)
	testing.expect(t, abs(world.y - 0.5) < 1e-4, "edge pick returns a point along the edge")

	_, _, _, ok = level_brush_viewport_pick_handle(400, 300, rect, 0, .Object)
	testing.expect(t, !ok, "object mode does not pick handles")
	_, _, _, ok = level_brush_viewport_pick_handle(400, 300, rect, 0, .Face)
	testing.expect(t, !ok, "face mode uses surface raycast, not handle pick")
}

@(test)
test_viewport_face_mode_selects_and_drags_face :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Face

	testing.expect(t, level_geometry_add(0), "add a box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}
	brush.size = {1, 1, 1}
	testing.expect(t, level_brush_sync_faces(brush, EXT.allocator))
	if len(brush.faces) == 0 do return

	handled := level_geometry_viewport_press(nil, 400, 300, 0)
	testing.expect(t, handled, "face mode claims the press")
	testing.expect_value(t, LEVEL.brush_handle_kind, LEVEL_BRUSH_HANDLE_KIND.Face)
	testing.expect(t, LEVEL.brush_handle_pending, "face drag armed")
	face_id := LEVEL.brush_handle_face_id
	testing.expect(t, face_id != 0, "picked face has a stable ID")
	testing.expect_value(t, LEVEL.brush_face_fields.face_id, face_id)
	face_index := level_brush_face_index_by_id(brush, face_id)
	testing.expect(t, face_index >= 0)
	if face_index < 0 do return
	before_plane, before_ok := level_brush_face_world_plane(brush, brush.faces[face_index])
	testing.expect(t, before_ok)
	testing.expect(t, before_plane.normal.z < -0.99, "clicked the -Z face")

	// Identity projection looks straight down the face normal, so the drag uses
	// the vertical fallback: 300 px/m at z=1.5, dragging up 30 px pushes the
	// face 0.1 m outward.
	state.pointer = {
		x       = 400,
		y       = 270,
		width   = 800,
		height  = 600,
		known   = true,
		down    = true,
		pressed = false,
	}
	level_brush_handle_step()
	testing.expect(t, LEVEL.brush_handle_dragging, "pointer movement started the drag")
	face_index = level_brush_face_index_by_id(brush, face_id)
	testing.expect(t, face_index >= 0, "face ID survives the push")
	if face_index >= 0 {
		after_plane, after_ok := level_brush_face_world_plane(brush, brush.faces[face_index])
		testing.expect(t, after_ok)
		testing.expect(t, abs((after_plane.distance - before_plane.distance) - 0.1) < 1e-4,
			"face pushed outward along its normal")
	}

	state.pointer.released = true
	state.pointer.down = false
	level_brush_handle_step()
	testing.expect(t, !LEVEL.brush_handle_pending, "face drag released")
	testing.expect(t, !LEVEL.brush_handle_start_state_valid, "face drag state freed")
	testing.expect_value(t, len(TEST_UNDO_STACK), 2) // add brush + move face

	// Clicking off the brush in a sub-element mode keeps the brush selected.
	testing.expect(t, level_geometry_viewport_press(nil, 400, 50, 0), "off-brush press handled")
	testing.expect(t, level_brush_selection_has(brush.id), "miss in face mode keeps the brush selected")
}

@(test)
test_brush_face_apply_material_and_reset_uv_buttons :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}

	testing.expect(t, level_geometry_add(0), "add a box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	if len(brush.faces) == 0 {
		testing.expect(t, false, "new box has face records")
		return
	}
	face := &brush.faces[0]
	level_string_own(&face.material, "wood", EXT.allocator)
	LEVEL.brush_face_fields.face_id = face.id
	level_brush_face_apply_all_pressed(nil, 0)
	for other in brush.faces {
		if other.material != "wood" {
			testing.expect(t, false, "material applied to every face")
			break
		}
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 2) // add brush + apply material

	face = &brush.faces[0]
	face.uv_u = {1, 2, 3}
	face.uv_scale = {5, 6}
	face.uv_offset = {7, 8}
	face.uv_rotation = 0.75
	LEVEL.brush_face_fields.face_id = face.id
	level_brush_face_reset_uv_pressed(nil, 0)
	testing.expect(t, face.uv_scale == [2]f32{1, 1}, "reset button restores UV scale")
	testing.expect(t, face.uv_offset == [2]f32{0, 0}, "reset button clears UV offset")
	testing.expect_value(t, face.uv_rotation, f32(0))
	testing.expect_value(t, len(TEST_UNDO_STACK), 3) // + reset face UV
}

@(test)
test_brush_material_palette_reads_bmat :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do return
	defer delete(temp, context.allocator)
	root, root_err := filepath.join({temp, "bf_brush_material_palette"}, context.allocator)
	if root_err != nil do return
	defer {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	_ = os.remove_all(root)
	mat_dir, dir_err := filepath.join({root, "materials"}, context.allocator)
	if dir_err != nil do return
	defer delete(mat_dir, context.allocator)
	if os.make_directory_all(mat_dir) != nil do return
	bmat_path, bmat_err := filepath.join({mat_dir, "materials.bmat"}, context.allocator)
	if bmat_err != nil do return
	defer delete(bmat_path, context.allocator)

	materials := [2]formats.Bmat_Material_Input {
		formats.BMAT_MATERIAL_INPUT_DEFAULT,
		formats.BMAT_MATERIAL_INPUT_DEFAULT,
	}
	materials[0].name = "Wood"
	materials[1].name = "Stone"
	if !formats.bmat_write_materials_file(bmat_path, materials[:], false, context.allocator) {
		testing.expect(t, false, "seed materials.bmat writes")
		return
	}

	level_material_palette_free()
	old_alloc := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	settings: Core.Project_Settings
	settings.asset_root = root
	settings.asset_root_absolute = root
	EXT.settings = &settings
	defer {
		level_material_palette_free()
		EXT.allocator = old_alloc
		EXT.settings = old_settings
	}

	level_material_palette_refresh()
	testing.expect_value(t, len(LEVEL.material_palette), 2)
	found_wood := false
	found_stone := false
	for name in LEVEL.material_palette {
		if name == "Wood" do found_wood = true
		if name == "Stone" do found_stone = true
	}
	testing.expect(t, found_wood, "Wood material is listed")
	testing.expect(t, found_stone, "Stone material is listed")

	level_material_palette_refresh()
	testing.expect_value(t, len(LEVEL.material_palette), 2)
}

@(test)
test_brush_material_items_pick_library :: proc(t: ^testing.T) {
	old_palette := LEVEL.material_palette
	old_loaded := LEVEL.material_palette_loaded
	defer {
		delete(LEVEL.material_palette)
		LEVEL.material_palette = old_palette
		LEVEL.material_palette_loaded = old_loaded
	}
	LEVEL.material_palette = make([dynamic]string, 0, 4, context.allocator)
	append(&LEVEL.material_palette, "wood")
	append(&LEVEL.material_palette, "stone")

	names, selected, sig_empty := level_brush_material_items("")
	sig_stone: u64
	sig_custom: u64
	testing.expect_value(t, len(names), 3)
	testing.expect_value(t, names[0], "(primitive material)")
	testing.expect_value(t, names[1], "wood")
	testing.expect_value(t, names[2], "stone")
	testing.expect_value(t, selected, i32(0))

	names, selected, sig_stone = level_brush_material_items("stone")
	testing.expect_value(t, selected, i32(2))
	testing.expect_value(t, sig_stone, sig_empty) // list unchanged, selection only

	names, selected, sig_custom = level_brush_material_items("glass")
	testing.expect_value(t, len(names), 4)
	testing.expect_value(t, names[3], "glass")
	testing.expect_value(t, selected, i32(3))
	testing.expect(t, sig_custom != sig_empty, "custom material changes the item signature")
}

@(test)
test_viewport_shift_click_adds_brush_to_selection :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Object

	testing.expect(t, level_geometry_add(0), "add first box")
	testing.expect(t, level_geometry_add(0), "add second box")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 2)
	if len(LEVEL_DOC_VALUE.surface.brushes) < 2 do return
	first := &LEVEL_DOC_VALUE.surface.brushes[0]
	second := &LEVEL_DOC_VALUE.surface.brushes[1]
	first.position = {-0.7, 0, 2}
	first.size = {0.5, 0.5, 0.5}
	second.position = {0.7, 0, 2}
	second.size = {0.5, 0.5, 0.5}
	_ = level_brush_sync_faces(first, EXT.allocator)
	_ = level_brush_sync_faces(second, EXT.allocator)

	// Identity projection: x=-0.7 maps to screen x=120, x=0.7 to 680.
	testing.expect(t, level_geometry_viewport_press(nil, 120, 300, 0), "select first brush")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, level_brush_selection_has(first.id), "first brush selected")

	testing.expect(t, level_geometry_viewport_press(nil, 680, 300, CoreUI.UI_MOD_SHIFT), "shift select second")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 2)
	testing.expect(t, level_brush_selection_has(first.id), "first brush stays selected")
	testing.expect(t, level_brush_selection_has(second.id), "second brush added")

	testing.expect(t, level_geometry_viewport_press(nil, 680, 300, CoreUI.UI_MOD_CTRL), "ctrl toggles second")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, level_brush_selection_has(first.id), "first brush remains")
}

@(private)
viewport_test_release_handle :: proc(state: ^VIEWPORT_BRUSH_TEST_STATE) {
	state.pointer.released = true
	state.pointer.down = false
	state.pointer.pressed = false
	level_brush_handle_step()
	state.pointer = {
		x       = state.pointer.x,
		y       = state.pointer.y,
		width   = 800,
		height  = 600,
		known   = true,
		pressed = true,
		down    = true,
	}
}

@(test)
test_viewport_vertex_ctrl_multiselect_and_element_gizmo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	defer level_brush_elements_clear()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_gizmo_pivot := LEVEL.brush_gizmo_pivot
	defer LEVEL.brush_gizmo_pivot = old_gizmo_pivot
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields

	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()
	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Vertex

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}
	brush.size = {1, 1, 1}
	_ = level_brush_sync_faces(brush, EXT.allocator)
	level_brush_selection_set(brush.id)
	level_brush_elements_sync()

	state.pointer.x = 200
	state.pointer.y = 150
	testing.expect(t, level_geometry_viewport_press(nil, 200, 150, 0), "pick vertex handle")
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), 1)
	viewport_test_release_handle(&state)

	state.pointer.x = 600
	state.pointer.y = 150
	state.pointer.mods = CoreUI.UI_MOD_CTRL
	testing.expect(t, level_geometry_viewport_press(nil, 600, 150, CoreUI.UI_MOD_CTRL), "ctrl add vertex")
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), 2)
	viewport_test_release_handle(&state)

	pivot, _, pose_ok := level_brush_gizmo_pose()
	testing.expect(t, pose_ok, "element gizmo pose")
	testing.expect(t, abs(pivot.x) < 1e-3 && abs(pivot.y - 0.5) < 1e-3, "pose at selected vertex median")

	topology_before, topo_ok := level_brush_local_topology(brush, context.temp_allocator)
	testing.expect_value(t, topo_ok, BRUSH_TOPOLOGY_ERROR.None)
	max_before := f32(-1e30)
	for vertex in topology_before.vertices do max_before = max(max_before, vertex.x)
	selected_before := make(
		[dynamic][3]f32, 0, len(LEVEL.brush_elem_vertices), context.temp_allocator,
	)
	for index in LEVEL.brush_elem_vertices do append(&selected_before, topology_before.vertices[index])
	level_brush_topology_free(&topology_before)

	LEVEL.brush_gizmo_pivot = pivot
	level_brush_gizmo_begin(nil)
	gizmo_state := CoreUI.UI_Gizmo3D_State {
		position = {pivot.x + 0.25, pivot.y, pivot.z},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	level_brush_gizmo_update(nil, &gizmo_state)
	level_brush_gizmo_end(nil)
	topology_after, after_ok := level_brush_local_topology(brush, context.temp_allocator)
	testing.expect_value(t, after_ok, BRUSH_TOPOLOGY_ERROR.None)
	max_after := f32(-1e30)
	for vertex in topology_after.vertices do max_after = max(max_after, vertex.x)
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), len(selected_before))
	for target, i in selected_before {
		if i >= len(LEVEL.brush_elem_vertices) do break
		index := LEVEL.brush_elem_vertices[i]
		if index < 0 || index >= len(topology_after.vertices) do continue
		vertex := topology_after.vertices[index]
		testing.expect(
			t,
			abs(vertex[0] - (target[0] + 0.25)) < 1e-3 &&
			abs(vertex[1] - target[1]) < 1e-3 && abs(vertex[2] - target[2]) < 1e-3,
			"selection follows moved vertex",
		)
	}
	level_brush_topology_free(&topology_after)
	testing.expect(t, abs((max_after - max_before) - 0.25) < 1e-4, "gizmo translated selected vertices")
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
}

@(test)
test_viewport_face_handle_ctrl_multiselect_and_pivot_mode :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	defer level_brush_elements_clear()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields

	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()
	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Face

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}
	brush.size = {1, 1, 1}
	_ = level_brush_sync_faces(brush, EXT.allocator)
	level_brush_selection_set(brush.id)
	level_brush_elements_sync()

	state.pointer.x = 600
	state.pointer.y = 300
	testing.expect(t, level_geometry_viewport_press(nil, 600, 300, 0), "pick +X face handle")
	testing.expect_value(t, len(LEVEL.brush_elem_faces), 1)
	viewport_test_release_handle(&state)

	state.pointer.x = 200
	state.pointer.y = 300
	state.pointer.mods = CoreUI.UI_MOD_CTRL
	testing.expect(t, level_geometry_viewport_press(nil, 200, 300, CoreUI.UI_MOD_CTRL), "ctrl add -X face")
	testing.expect_value(t, len(LEVEL.brush_elem_faces), 2)
	viewport_test_release_handle(&state)

	LEVEL.brush_select_mode = .Pivot
	level_brush_selection_clear()
	level_brush_selection_prune()
	state.pointer = viewport_brush_test_default_pointer()
	testing.expect(t, level_geometry_viewport_press(nil, 400, 300, 0), "pivot press handled")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, LEVEL.brush_viewport_pending, "pivot press arms whole-brush drag")
	viewport_brush_test_release_states()
}

@(test)
test_viewport_marquee_selects_object_and_vertex :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	defer level_brush_elements_clear()
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_method := LEVEL.select_method
	defer LEVEL.select_method = old_method
	LEVEL.select_method = .Box

	level_brush_elements_clear()
	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL.brush_select_mode = .Object
	LEVEL.brush_marquee_widget = 0

	testing.expect(t, level_geometry_add(0), "add left box")
	testing.expect(t, level_geometry_add(0), "add right box")
	left := &LEVEL_DOC_VALUE.surface.brushes[0]
	right := &LEVEL_DOC_VALUE.surface.brushes[1]
	left.position = {-0.7, 0, 2}
	left.size = {0.4, 0.4, 0.4}
	right.position = {0.7, 0, 2}
	right.size = {0.4, 0.4, 0.4}
	_ = level_brush_sync_faces(left, EXT.allocator)
	_ = level_brush_sync_faces(right, EXT.allocator)

	// Empty-space press then drag across the left box only.
	state.pointer = {
		x = 300, y = 50, width = 800, height = 600,
		known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 300, 50, 0), "marquee press handled")
	testing.expect(t, LEVEL.brush_marquee_pending, "miss arms marquee")
	state.pointer.x = 10
	state.pointer.y = 500
	state.pointer.pressed = false
	level_geometry_marquee_step()
	testing.expect(t, LEVEL.brush_marquee_active, "drag activates marquee")
	state.pointer.released = true
	state.pointer.down = false
	level_geometry_marquee_step()
	testing.expect(t, !LEVEL.brush_marquee_active && !LEVEL.brush_marquee_pending, "marquee finishes")
	testing.expect(t, level_brush_selection_has(left.id), "left brush selected by marquee")
	testing.expect(t, !level_brush_selection_has(right.id), "right brush outside marquee")

	// Vertex mode box select covers only the top-left corner vertex.
	LEVEL.brush_select_mode = .Vertex
	level_brush_selection_set(left.id)
	level_brush_elements_clear()
	level_brush_elements_sync()
	left.position = {0, 0, 2}
	left.size = {1, 1, 1}
	_ = level_brush_sync_faces(left, EXT.allocator)
	state.pointer = {
		x = 100, y = 100, width = 800, height = 600,
		known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 100, 100, 0), "vertex marquee press")
	state.pointer.x = 250
	state.pointer.y = 200
	state.pointer.pressed = false
	level_geometry_marquee_step()
	state.pointer.released = true
	state.pointer.down = false
	level_geometry_marquee_step()
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), 2)
}

@(test)
test_uv_actions_edit_selected_faces_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_brush_elements_clear()
	old_ep_built := EXT.built
	defer EXT.built = old_ep_built
	EXT.built = true
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	level_brush_selection_set(brush.id)
	LEVEL.brush_elem_brush_id = brush.id
	face := &brush.faces[0]
	face.uv_scale = {2, 3}
	face.uv_rotation = 0
	level_brush_elements_add_face(face.id)

	level_uv_action_pressed(rawptr(uintptr(LEVEL_UV_ACTION.Flip_U)), 0)
	face = &brush.faces[level_brush_face_index_by_id(brush, face.id)]
	testing.expect_value(t, face.uv_scale[0], f32(-2))
	level_uv_action_pressed(rawptr(uintptr(LEVEL_UV_ACTION.Rotate_Left)), 0)
	testing.expect(t, abs(face.uv_rotation - 1.5707963) < 1e-4, "rotate left by 90 degrees")
	level_uv_action_pressed(rawptr(uintptr(LEVEL_UV_ACTION.Fit_UV)), 0)
	face = &brush.faces[level_brush_face_index_by_id(brush, face.id)]
	testing.expect(t, face.uv_scale[0] > 0 && face.uv_scale[1] > 0, "fit keeps positive scale")
	testing.expect_value(t, len(TEST_UNDO_STACK), 4) // add brush + 3 UV actions
}

@(test)
test_uv_selected_face_indices_covers_whole_brush :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_brush_elements_clear()
	old_ep_built := EXT.built
	defer EXT.built = old_ep_built
	EXT.built = true
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	if len(brush.faces) == 0 {
		testing.expect(t, false, "box has faces")
		return
	}
	level_brush_selection_set(brush.id)
	LEVEL.brush_elem_brush_id = brush.id

	LEVEL.brush_select_mode = .Face
	indices := level_uv_selected_face_indices(brush, context.temp_allocator)
	testing.expect_value(t, len(indices), len(brush.faces))
	for index, i in indices do testing.expect_value(t, index, i)

	LEVEL.brush_select_mode = .Object
	indices = level_uv_selected_face_indices(brush, context.temp_allocator)
	testing.expect_value(t, len(indices), len(brush.faces))
	for index, i in indices do testing.expect_value(t, index, i)
}

@(private)
partuv_test_expect_uvs_valid :: proc(t: ^testing.T, brush: ^LEVEL_BRUSH, label: string) {
	if brush == nil || len(brush.faces) == 0 {
		testing.expect(t, false, label)
		return
	}
	for face in brush.faces {
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 {
			testing.expect(t, false, label)
			return
		}
		area := f32(0)
		previous := level_brush_face_uv(face, loop[len(loop) - 1])
		for point in loop {
			current := level_brush_face_uv(face, point)
			if current[0] < -1e-4 || current[0] > 1.0 + 1e-4 ||
			   current[1] < -1e-4 || current[1] > 1.0 + 1e-4 {
				testing.expect(t, false, label)
				return
			}
			area += previous[0] * current[1] - current[0] * previous[1]
			previous = current
		}
		if area <= 1e-6 {
			testing.expect(t, false, label)
			return
		}
	}
	testing.expect(t, true, label)
}

@(test)
test_partuv_unwrap_box_packs_atlas_and_undoes :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_brush_elements_clear()
	old_ep_built := EXT.built
	defer EXT.built = old_ep_built
	EXT.built = true
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	level_brush_selection_set(brush.id)
	LEVEL.brush_elem_brush_id = brush.id
	LEVEL.brush_select_mode = .Face

	level_uv_action_pressed(rawptr(uintptr(LEVEL_UV_ACTION.Unwrap)), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	partuv_test_expect_uvs_valid(t, brush, "box unwrap fits the unit atlas")
}

@(test)
test_partuv_unwrap_cylinder_packs_atlas :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_brush_elements_clear()
	old_ep_built := EXT.built
	defer EXT.built = old_ep_built
	EXT.built = true
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}
	level_brush_elements_clear()

	testing.expect(t, level_geometry_add(1, 8), "add cylinder")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	level_brush_selection_set(brush.id)
	LEVEL.brush_elem_brush_id = brush.id
	LEVEL.brush_select_mode = .Face

	level_uv_action_pressed(rawptr(uintptr(LEVEL_UV_ACTION.Unwrap)), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	partuv_test_expect_uvs_valid(t, brush, "cylinder unwrap fits the unit atlas")
}

@(test)
test_uv_fit_align_justify_helpers :: proc(t: ^testing.T) {
	brush := brush_test_make(.Box, {0, 0, 0}, {2, 4, 6}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	if len(brush.faces) == 0 do return
	face := &brush.faces[0]
	loop := brush_face_loop(&brush, face^)
	if len(loop) < 3 do return

	// Stretch fit fills the 0..1 square on both axes.
	face.uv_rotation = 0
	testing.expect(t, level_brush_face_uv_fit(face, loop, false), "stretch fit")
	min_u, max_u, min_v, max_v := f32(1e30), f32(-1e30), f32(1e30), f32(-1e30)
	for point in loop {
		uv := level_brush_face_uv(face^, point)
		min_u = min(min_u, uv[0])
		max_u = max(max_u, uv[0])
		min_v = min(min_v, uv[1])
		max_v = max(max_v, uv[1])
	}
	testing.expect(t, abs(min_u) < 1e-4 && abs(max_u - 1) < 1e-4, "fit fills U 0..1")
	testing.expect(t, abs(min_v) < 1e-4 && abs(max_v - 1) < 1e-4, "fit fills V 0..1")

	// Aspect fit keeps a uniform scale.
	testing.expect(t, level_brush_face_uv_fit(face, loop, true), "aspect fit")
	testing.expect(t, abs(face.uv_scale[0] - face.uv_scale[1]) < 1e-6, "aspect fit is uniform")

	// Justify shifts the texture so the minimum sits at 0.
	face.uv_offset = {0.37, -0.21}
	testing.expect(t, level_brush_face_uv_justify(face, loop, 0), "justify U")
	min_u = 1e30
	for point in loop do min_u = min(min_u, level_brush_face_uv(face^, point)[0])
	testing.expect(t, abs(min_u) < 1e-4, "justify U starts at 0")
	testing.expect(t, level_brush_face_uv_justify(face, loop, 1), "justify V")
	min_v = 1e30
	for point in loop do min_v = min(min_v, level_brush_face_uv(face^, point)[1])
	testing.expect(t, abs(min_v) < 1e-4, "justify V starts at 0")

	// Align rebuilds the axes from the face plane: rotation 0 and orthogonal axes.
	face.uv_rotation = 0.7
	testing.expect(t, level_brush_face_uv_align(&brush, face, loop), "align")
	testing.expect(t, abs(face.uv_rotation) < 1e-6, "align resets rotation")
	testing.expect(t, abs(brush_dot3(face.uv_u, face.uv_v)) < 1e-4, "align axes orthogonal")
	u_len := math.sqrt(brush_dot3(face.uv_u, face.uv_u))
	v_len := math.sqrt(brush_dot3(face.uv_v, face.uv_v))
	testing.expect(t, abs(u_len - 1) < 1e-4 && abs(v_len - 1) < 1e-4, "align axes unit length")
	plane, plane_ok := brush_face_local_plane(&brush, face^)
	testing.expect(t, plane_ok, "face plane")
	if plane_ok {
		testing.expect(t, abs(brush_dot3(face.uv_u, plane.normal)) < 1e-4, "U in face plane")
		testing.expect(t, abs(brush_dot3(face.uv_v, plane.normal)) < 1e-4, "V in face plane")
	}
}

@(private)
uv_drag_test_face :: proc() -> (LEVEL_BRUSH_FACE, LEVEL_UV_FACE_ORIG) {
	f := LEVEL_BRUSH_FACE {
		uv_scale    = {1, 1},
		uv_offset   = {0, 0},
		uv_rotation = 0,
	}
	o := LEVEL_UV_FACE_ORIG {
		index       = 0,
		uv_scale    = {1, 1},
		uv_offset   = {0, 0},
		uv_rotation = 0,
	}
	return f, o
}

@(test)
test_uv_drag_translate_scale_rotate :: proc(t: ^testing.T) {
	face: LEVEL_BRUSH_FACE
	orig: LEVEL_UV_FACE_ORIG

	// Translate without snap.
	face, orig = uv_drag_test_face()
	testing.expect(
		t, level_uv_drag_apply(&face, orig, .Translate, {0, 0}, {0.2, 0.3}, {1, 0}, false),
		"translate changes offset",
	)
	testing.expect(t, abs(face.uv_offset[0] - 0.2) < 1e-5 && abs(face.uv_offset[1] - 0.3) < 1e-5)

	// Translate with 1/16 snap.
	face, orig = uv_drag_test_face()
	testing.expect(
		t, level_uv_drag_apply(&face, orig, .Translate, {0, 0}, {0.2, 0.3}, {1, 0}, true),
		"translate snap changes offset",
	)
	testing.expect(t, abs(face.uv_offset[0] - 0.1875) < 1e-5, "snap U to 3/16")
	testing.expect(t, abs(face.uv_offset[1] - 0.3125) < 1e-5, "snap V to 5/16")

	// Scale U via the U handle.
	face, orig = uv_drag_test_face()
	testing.expect(
		t, level_uv_drag_apply(&face, orig, .Scale_U, {1, 0}, {2, 0}, {1, 0}, false),
		"scale U",
	)
	testing.expect(t, abs(face.uv_scale[0] - 2) < 1e-5, "U scale doubles")
	testing.expect(t, abs(face.uv_scale[1] - 1) < 1e-5, "V scale untouched")

	// Rotate 90 degrees via Ctrl+drag.
	face, orig = uv_drag_test_face()
	testing.expect(
		t, level_uv_drag_apply(&face, orig, .Rotate, {1, 0}, {0, 1}, {1, 0}, false),
		"rotate",
	)
	testing.expect(t, abs(face.uv_rotation - math.PI * 0.5) < 1e-5, "rotation quarter turn")
}

@(test)
test_viewport_edge_and_face_edit_after_vertex_move :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	defer level_brush_elements_clear()
	defer if LEVEL_OPERATOR.active do level_geometry_operator_finish(false)
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}
	brush.size = {1, 1, 1}
	_ = level_brush_sync_faces(brush, EXT.allocator)
	original_id := brush.id
	level_brush_selection_set(original_id)
	LEVEL.brush_elem_brush_id = original_id
	LEVEL.brush_select_mode = .Vertex
	level_brush_elements_clear()

	_, moved := level_brush_vertices_translate(
		brush, []int{0}, {0.35, 0.25, 0.1}, context.allocator,
	)
	testing.expect(t, moved, "vertex move deforms the box")
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(brush.faces), 6)
	for face in brush.faces {
		testing.expect_value(t, face.count, u32(4))
	}

	LEVEL.brush_select_mode = .Edge
	level_brush_elements_clear()
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect(t, len(topology.edges) > 0)
	edge := topology.edges[0]
	a_world := level_brush_local_to_world(brush, topology.vertices[edge[0]])
	b_world := level_brush_local_to_world(brush, topology.vertices[edge[1]])
	level_brush_topology_free(&topology)
	mid := [3]f32{(a_world.x + b_world.x) * 0.5, (a_world.y + b_world.y) * 0.5, (a_world.z + b_world.z) * 0.5}
	sx, sy, projected := level_brush_viewport_project(mid, [4]f32{0, 0, 800, 600}, 0)
	testing.expect(t, projected, "edge midpoint projects")
	state.pointer = {
		x = sx, y = sy, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, sx, sy, 0), "edge press picks handle")
	testing.expect_value(t, len(LEVEL.brush_elem_edges), 1)
	viewport_test_release_handle(&state)

	_, edge_moved := level_brush_edges_translate(
		brush, LEVEL.brush_elem_edges[:], {0.1, 0, 0}, context.allocator,
	)
	testing.expect(t, edge_moved, "edge transforms after vertex move")

	LEVEL.brush_select_mode = .Face
	level_brush_elements_clear()
	state.pointer = {
		x = 400, y = 300, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 400, 300, 0), "face press picks handle")
	testing.expect_value(t, len(LEVEL.brush_elem_faces), 1)
	viewport_test_release_handle(&state)

	offsets := []f32{0.2}
	_, face_pushed := level_brush_faces_push_offsets(
		brush, LEVEL.brush_elem_faces[:], offsets, context.allocator,
	)
	testing.expect(t, face_pushed, "face transforms after vertex move")
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(brush.faces), 6)
	for face in brush.faces {
		testing.expect_value(t, face.count, u32(4))
	}

	LEVEL.brush_select_mode = .Edge
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = original_id
	topology, topo_error = level_brush_local_topology(brush, context.temp_allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect(t, len(topology.edges) > 0)
	level_brush_elements_add_edge(0)
	level_brush_topology_free(&topology)
	testing.expect(t, level_geometry_operator_begin(.Loop_Cut), "loop cut starts after mesh edits")
	level_geometry_operator_finish(false)
	testing.expect_value(t, brush.id, original_id)
	testing.expect_value(t, len(brush.faces), 6)
}

@(test)
test_viewport_reselect_after_subdivide_edit :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer viewport_brush_test_release_states()
	defer level_brush_elements_clear()
	defer if LEVEL_OPERATOR.active do level_geometry_operator_finish(false)
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_select_method := LEVEL.select_method
	defer LEVEL.select_method = old_select_method
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	LEVEL.brush_face_fields = {}
	LEVEL.select_method = .Single

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)

	testing.expect(t, level_geometry_add(0), "add box")
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	brush.position = {0, 0, 2}
	brush.size = {1, 1, 1}
	_ = level_brush_sync_faces(brush, EXT.allocator)
	original_id := brush.id
	level_brush_selection_set(original_id)

	LEVEL.brush_select_mode = .Vertex
	level_brush_elements_clear()
	testing.expect(t, level_geometry_operator_begin(.Subdivide), "subdivide the box")
	level_geometry_operator_finish(true)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	testing.expect_value(t, LEVEL_DOC_VALUE.surface.brushes[0].id, original_id)

	// Subdividing a 1 m box keeps all corner vertices projected on the same
	// 200..600 x 150..450 rectangle; re-selecting aspects must still work.
	state.pointer = {
		x = 200, y = 450, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 200, 450, 0), "vertex press handled")
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), 1)
	viewport_test_release_handle(&state)

	LEVEL.brush_select_mode = .Edge
	level_brush_elements_clear()
	state.pointer = {
		x = 400, y = 450, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 400, 450, 0), "edge press handled")
	testing.expect_value(t, len(LEVEL.brush_elem_edges), 1)
	viewport_test_release_handle(&state)

	LEVEL.brush_select_mode = .Face
	level_brush_elements_clear()
	state.pointer = {
		x = 400, y = 300, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 400, 300, 0), "face press handled")
	testing.expect_value(t, len(LEVEL.brush_elem_faces), 1)
	viewport_test_release_handle(&state)

	LEVEL.brush_select_mode = .Object
	level_brush_selection_clear()
	state.pointer = {
		x = 400, y = 300, width = 800, height = 600, known = true, pressed = true, down = true,
	}
	testing.expect(t, level_geometry_viewport_press(nil, 400, 300, 0), "object press handled")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, level_brush_selection_has(original_id), "edited object stays one selectable object")
	viewport_test_release_handle(&state)
}
