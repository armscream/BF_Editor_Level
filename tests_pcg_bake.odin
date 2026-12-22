// PCG baked asset output tests: instanced source geometry merges into a cooked
// .bmesh/.bmodel pair with transformed bounds, material groups and budget checks.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import formats "../../Shared/Asset_Formats"
import cook "../../Tools/asset_cook"

@(private)
PCG_BAKE_TEST_FILES :: struct {
	root:       string,
	mesh:       string,
	model:      string,
	source_mesh: string,
	source_model: string,
}

@(private)
pcg_bake_test_join_file :: proc(root, name: string, t: ^testing.T) -> string {
	path, err := filepath.join({root, name}, context.allocator)
	if err != nil do testing.fail_now(t, "could not join temp file")
	return path
}

@(private)
pcg_bake_test_setup :: proc(t: ^testing.T) -> PCG_BAKE_TEST_FILES {
	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(temp, context.allocator)
	name := fmt.aprintf("bf_pcg_bake_%v", time.tick_now(), allocator = context.allocator)
	defer delete(name, context.allocator)
	root, join_err := filepath.join({temp, name}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build temp path")
	if err := os.make_directory_all(root); err != nil do testing.fail_now(t, "could not create temp directory")
	files := PCG_BAKE_TEST_FILES{root = root}
	files.mesh = pcg_bake_test_join_file(root, "baked.bmesh", t)
	files.model = pcg_bake_test_join_file(root, "baked.bmodel", t)
	files.source_mesh = pcg_bake_test_join_file(root, "source.bmesh", t)
	files.source_model = pcg_bake_test_join_file(root, "source.bmodel", t)
	return files
}

@(private)
pcg_bake_test_cleanup :: proc(files: ^PCG_BAKE_TEST_FILES) {
	if files == nil do return
	for path in ([]string{
		files.mesh, files.model, files.source_mesh, files.source_model,
	}) {
		if len(path) > 0 do _ = os.remove(path)
	}
	if len(files.root) > 0 {
		_ = os.remove(files.root)
		delete(files.root, context.allocator)
	}
	if len(files.mesh) > 0 do delete(files.mesh, context.allocator)
	if len(files.model) > 0 do delete(files.model, context.allocator)
	if len(files.source_mesh) > 0 do delete(files.source_mesh, context.allocator)
	if len(files.source_model) > 0 do delete(files.source_model, context.allocator)
	files^ = {}
}

@(private)
pcg_bake_test_write_source :: proc(t: ^testing.T, files: ^PCG_BAKE_TEST_FILES) -> bool {
	records := make([]cook.Vertex_Record, 3, context.allocator)
	defer delete(records, context.allocator)
	records[0] = cook.Vertex_Record {
		position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}, tangent = {1, 0, 0, 1},
	}
	records[1] = cook.Vertex_Record {
		position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}, tangent = {1, 0, 0, 1},
	}
	records[2] = cook.Vertex_Record {
		position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}, tangent = {1, 0, 0, 1},
	}
	indices := []u32{0, 1, 2}
	lod_lists := [1][]u32{indices}
	lod_errors := [1]f32{0}
	bounds := cook.compute_mesh_bounds_records(records)
	submeshes := [1]cook.Cook_Submesh{{
		indices       = indices,
		records       = records,
		lod_indices   = lod_lists[:],
		lod_errors    = lod_errors[:],
		bounds        = bounds,
		material_name = "paint",
	}}
	ap := Core.DEFAULT_ASSET_PIPELINE_SETTINGS
	write := cook.cook_write_bmesh(files.source_mesh, submeshes[:], &ap, false)
	if !write.ok {
		testing.expectf(t, false, "source bmesh write failed: %s", write.message)
		return false
	}
	model_meshes := [1]cook.Cook_Model_Mesh{{
		bmesh_source    = "source.bmesh",
		material_source = "",
		slot            = 0,
		lod_count       = 1,
		bounds_min      = bounds.pos_min,
		bounds_max      = bounds.pos_max,
		skin            = false,
		material_index  = cook.MATERIAL_INDEX_INVALID,
	}}
	model_ok, model_msg := cook.cook_write_bmodel(
		files.source_model, "Source", bounds.pos_min, bounds.pos_max, model_meshes[:], "", "", nil,
	)
	if !model_ok {
		testing.expectf(t, false, "source bmodel write failed: %s", model_msg)
		return false
	}
	return true
}

@(test)
test_pcg_bake_merges_instances_into_cooked_model :: proc(t: ^testing.T) {
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return

	identity: quaternion128 = quaternion(w = 1, x = 0, y = 0, z = 0)
	points := make([]LEVEL_PCG_POINT, 2, context.allocator)
	defer delete(points, context.allocator)
	points[0] = LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(1), position = {10, 0, 0},
		rotation = identity, scale = {1, 1, 1}, asset_slot = 0,
	}
	points[1] = LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(2), position = {0, 5, 0},
		rotation = identity, scale = {2, 2, 2}, asset_slot = 0,
	}
	assets := make([]LEVEL_PCG_ASSET, 1, context.allocator)
	defer {
		if len(assets[0].source) > 0 do delete(assets[0].source, context.allocator)
		delete(assets, context.allocator)
	}
	assets[0] = LEVEL_PCG_ASSET {
		asset_id = Core.ASSET_INVALID,
		source   = strings.clone("source.bmodel", context.allocator),
		weight   = 1,
	}

	result := level_pcg_bake_to_paths(
		points, assets, files.root, files.model, files.mesh, "source.bmesh", "Baked",
		context.allocator,
	)
	defer level_pcg_bake_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "bake succeeds")
	if !result.ok {
		testing.expectf(t, false, "bake error: %s", result.message)
		return
	}
	testing.expect_value(t, result.point_count, 2)
	testing.expect_value(t, result.instance_count, 2)
	testing.expect_value(t, result.vertex_count, 6)
	testing.expect_value(t, result.triangle_count, 2)
	testing.expect_value(t, result.material_count, 1)

	model_data, model_err := os.read_entire_file(files.model, context.allocator)
	testing.expect(t, model_err == nil, "baked model file exists")
	if model_err != nil do return
	defer delete(model_data, context.allocator)
	model_view, model_parsed := formats.bmodel_view_parse(model_data, context.allocator)
	testing.expect(t, model_parsed, "baked model parses")
	if !model_parsed do return
	defer formats.bmodel_view_destroy(&model_view)
	testing.expect_value(t, len(model_view.models), 1)
	testing.expect_value(t, len(model_view.meshes), 1)
	if len(model_view.meshes) > 0 {
		testing.expect_value(t, formats.bmodel_mesh_source(&model_view, model_view.meshes[0]), "source.bmesh")
	}
	if len(model_view.models) > 0 {
		model := model_view.models[0]
		testing.expect(t, abs(model.bounds_min[0]) < 1e-4)
		testing.expect(t, abs(model.bounds_min[1]) < 1e-4)
		testing.expect(t, abs(model.bounds_max[0] - 11) < 1e-4)
		testing.expect(t, abs(model.bounds_max[1] - 7) < 1e-4)
	}

	mesh_data, mesh_err := os.read_entire_file(files.mesh, context.allocator)
	testing.expect(t, mesh_err == nil, "baked mesh file exists")
	if mesh_err != nil do return
	defer delete(mesh_data, context.allocator)
	mesh_view, mesh_parsed := formats.bmesh_view_parse(mesh_data, context.allocator)
	testing.expect(t, mesh_parsed, "baked mesh parses")
	if !mesh_parsed do return
	defer formats.bmesh_view_destroy(&mesh_view)
	testing.expect_value(t, mesh_view.info.vertex_count, 6)
	testing.expect_value(t, mesh_view.info.triangle_count, 2)
	testing.expect_value(t, len(mesh_view.submeshes), 1)
	if len(mesh_view.submeshes) > 0 {
		testing.expect_value(t, formats.bmesh_string(&mesh_view, mesh_view.submeshes[0].material_name_offset), "paint")
	}
}

@(test)
test_pcg_bake_rejects_missing_sources_and_empty_inputs :: proc(t: ^testing.T) {
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)

	identity: quaternion128 = quaternion(w = 1, x = 0, y = 0, z = 0)
	point := LEVEL_PCG_POINT {
		id = CoreEditor.Level_Object_ID(1), position = {0, 0, 0},
		rotation = identity, scale = {1, 1, 1}, asset_slot = 0,
	}
	assets := make([]LEVEL_PCG_ASSET, 1, context.allocator)
	defer {
		if len(assets[0].source) > 0 do delete(assets[0].source, context.allocator)
		delete(assets, context.allocator)
	}
	assets[0] = LEVEL_PCG_ASSET {
		asset_id = Core.ASSET_INVALID,
		source   = strings.clone("missing.bmodel", context.allocator),
		weight   = 1,
	}
	result := level_pcg_bake_to_paths(
		[]LEVEL_PCG_POINT{point}, assets, files.root, files.model, files.mesh,
		"source.bmesh", "Baked",
		context.allocator,
	)
	testing.expect(t, !result.ok, "missing source is rejected")
	testing.expect(t, len(result.message) > 0, "failure has a message")
	level_pcg_bake_result_free(&result, context.allocator)

	empty := level_pcg_bake_to_paths(
		nil, assets, files.root, files.model, files.mesh, "source.bmesh", "Baked",
		context.allocator,
	)
	testing.expect(t, !empty.ok, "empty points are rejected")
	level_pcg_bake_result_free(&empty, context.allocator)

	if !pcg_bake_test_write_source(t, &files) do return
	bad_slot := point
	bad_slot.asset_slot = 9
	slot_result := level_pcg_bake_to_paths(
		[]LEVEL_PCG_POINT{bad_slot}, assets, files.root, files.model, files.mesh,
		"source.bmesh", "Baked",
		context.allocator,
	)
	testing.expect(t, !slot_result.ok, "missing asset slot is rejected")
	level_pcg_bake_result_free(&slot_result, context.allocator)
}

@(test)
test_brush_custom_mesh_primitive :: proc(t: ^testing.T) {
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return

	old_alloc := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	settings: Core.Project_Settings
	settings.asset_root = files.root
	settings.asset_root_absolute = files.root
	EXT.settings = &settings
	defer {
		EXT.allocator = old_alloc
		EXT.settings = old_settings
	}

	brush := brush_test_make(.Custom_Mesh, {0, 0, 0}, {2, 2, 2}, 0)
	brush.source = strings.clone("source.bmesh", context.allocator)
	defer level_brush_free(&brush, context.allocator)

	_, topo_error := level_brush_topology(&brush, context.allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.Unsupported_Kind)

	mesh, built := level_mesh_primitive_build(&brush, context.allocator)
	defer level_mesh_primitive_free(&mesh)
	testing.expect(t, built, "custom mesh builds from a cooked .bmesh")
	if !built do return
	testing.expect_value(t, len(mesh.positions), 3)
	testing.expect_value(t, len(mesh.normals), 3)
	testing.expect_value(t, len(mesh.uvs), 3)
	testing.expect_value(t, len(mesh.indices), 3)
	testing.expect(t, len(mesh.wire_edges) > 0, "custom mesh has wire edges")

	distance, hit := level_brush_ray_intersect(
		&brush, {0.2, 0.2, 5}, {0, 0, -1}, 0, context.allocator,
	)
	testing.expect(t, hit, "custom mesh ray intersects")
	testing.expect(t, abs(distance - 5) < 1e-3, "custom mesh hit is at the source plane")

	delete(brush.source, context.allocator)
	brush.source = ""
	empty_mesh, empty_built := level_mesh_primitive_build(&brush, context.allocator)
	defer level_mesh_primitive_free(&empty_mesh)
	testing.expect(t, !empty_built, "empty source does not build")
}
