// Viewport brush interaction tests (geometry mode click-select, drag, handles).
package BF_Editor_Level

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
	EXT.widgets = service
	EXT.ep = ep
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
	testing.expect_value(t, names[0], "(brush material)")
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
