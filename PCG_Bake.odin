// PCG `.Bake_Assets` output: evaluate an instanced point set, merge the selected
// source model geometry through each point transform and write a cooked
// `.bmesh` + `.bmodel` pair through the shared public cook API.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"
import cook "../../Tools/asset_cook"

LEVEL_PCG_BAKE_CAP :: 2048

LEVEL_PCG_BAKE_RESULT :: struct {
	ok:             bool,
	message:        string, // owned
	point_count:    int,
	instance_count: int,
	vertex_count:   int,
	triangle_count: int,
	material_count: int,
	model_path:     string, // owned
	mesh_path:      string, // owned
}

@(private)
level_pcg_bake_result_free :: proc(
	result: ^LEVEL_PCG_BAKE_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	if len(result.message) > 0 do delete(result.message, allocator)
	if len(result.model_path) > 0 do delete(result.model_path, allocator)
	if len(result.mesh_path) > 0 do delete(result.mesh_path, allocator)
	result^ = {}
}

@(private)
pcg_bake_set_error :: proc(
	result: ^LEVEL_PCG_BAKE_RESULT,
	message: string,
	allocator: mem.Allocator,
) {
	if len(result.message) > 0 do delete(result.message, allocator)
	result.message = strings.clone(message, allocator)
}

@(private)
PCG_BAKE_SOURCE_GROUP :: struct {
	material: string, // owned
	records:  []cook.Vertex_Record,
	indices:  []u32,
}

@(private)
PCG_BAKE_SOURCE :: struct {
	ok:     bool,
	error:  string, // owned
	groups: [dynamic]PCG_BAKE_SOURCE_GROUP,
}

@(private)
pcg_bake_source_free :: proc(source: ^PCG_BAKE_SOURCE, allocator: mem.Allocator) {
	if source == nil do return
	if len(source.error) > 0 do delete(source.error, allocator)
	for &group in source.groups {
		if len(group.material) > 0 do delete(group.material, allocator)
		if group.records != nil do delete(group.records, allocator)
		if group.indices != nil do delete(group.indices, allocator)
	}
	if source.groups != nil do delete(source.groups)
	source^ = {}
}

@(private)
pcg_bake_source_fail :: proc(
	source: ^PCG_BAKE_SOURCE,
	message: string,
	allocator: mem.Allocator,
) {
	if len(source.error) > 0 do delete(source.error, allocator)
	source.error = strings.clone(message, allocator)
	source.ok = false
}

// pcg_bake_oct_decode reverses the octahedral projection written by
// asset_cook.encode_octahedral, including the lower-hemisphere fold.
@(private)
pcg_bake_oct_decode :: proc(e: [2]f32) -> [3]f32 {
	n := [3]f32{e[0], e[1], 1.0 - abs(e[0]) - abs(e[1])}
	if n[2] < 0 {
		n[0] = (1.0 - abs(e[1])) * (1.0 if e[0] >= 0 else -1.0)
		n[1] = (1.0 - abs(e[0])) * (1.0 if e[1] >= 0 else -1.0)
	}
	length := math.sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2])
	if length > 1e-8 {
		n[0] /= length
		n[1] /= length
		n[2] /= length
	}
	return n
}

@(private)
pcg_bake_decode_position :: proc(
	v: formats.Gpu_Vertex_Position,
	dq: formats.Gpu_Mesh_Dequant,
) -> [3]f32 {
	inv := f32(1.0 / 65535.0)
	return {
		f32(v.packed[0] >> 16) * inv * dq.position_scale.x + dq.position_bias.x,
		f32(v.packed[0] & 0xFFFF) * inv * dq.position_scale.y + dq.position_bias.y,
		f32(v.packed[1] >> 16) * inv * dq.position_scale.z + dq.position_bias.z,
	}
}

@(private)
pcg_bake_decode_values :: proc(
	rec: ^cook.Vertex_Record,
	v: formats.Gpu_Vertex_Position,
	attr: formats.Gpu_Vertex_Attributes,
	dq: formats.Gpu_Mesh_Dequant,
) {
	rec.position = pcg_bake_decode_position(v, dq)
	nx_byte := u8(attr.packed[0] & 0xFF)
	ny_byte := u8((attr.packed[0] >> 8) & 0xFF)
	tx_byte := u8((attr.packed[0] >> 16) & 0xFF)
	ty_byte := u8((attr.packed[0] >> 24) & 0xFF)
	rec.normal = pcg_bake_oct_decode({
		cook.oct_byte_decode(nx_byte),
		cook.oct_byte_decode(ny_byte),
	})
	tangent := pcg_bake_oct_decode({
		cook.oct_byte_decode(tx_byte),
		cook.oct_tangent_byte_decode(ty_byte),
	})
	handedness := f32(1.0) if (ty_byte & 1) != 0 else f32(-1.0)
	rec.tangent = {tangent[0], tangent[1], tangent[2], handedness}
	inv := f32(1.0 / 65535.0)
	rec.uv = {
		f32(attr.packed[1] & 0xFFFF) * inv * dq.uv_scale.x + dq.uv_bias.x,
		f32(attr.packed[1] >> 16) * inv * dq.uv_scale.y + dq.uv_bias.y,
	}
}

// pcg_bake_decode_submesh copies one bmesh submesh's LOD0 geometry into owned
// source-local records and relative indices.
@(private)
pcg_bake_decode_submesh :: proc(
	view: ^formats.Bmesh_View,
	sub_index: int,
	fallback_material: string,
	allocator: mem.Allocator,
) -> (group: PCG_BAKE_SOURCE_GROUP, ok: bool) {
	if view == nil do return {}, false
	sub: formats.BMESH_Submesh_Header
	if len(view.submeshes) > 0 {
		index := sub_index
		if index < 0 || index >= len(view.submeshes) do index = 0
		sub = view.submeshes[index]
	} else {
		if sub_index != 0 do return {}, false
		stride := formats.bmesh_index_stride(view)
		if stride == 0 do return {}, false
		sub = {
			vertex_offset = 0,
			vertex_count  = view.info.vertex_count,
			index_offset  = 0,
			index_count   = u32(len(view.indices) / int(stride)),
		}
	}
	if sub.vertex_count == 0 || sub.index_count < 3 do return {}, false

	dq: formats.Gpu_Mesh_Dequant
	if len(view.dequants) > 0 {
		index := sub_index
		if index < 0 || index >= len(view.dequants) do index = len(view.dequants) - 1
		dq = view.dequants[index]
	} else if view.has_dequant {
		dq = view.dequant
	} else {
		return {}, false
	}

	pos_count := len(view.gpu_positions) / size_of(formats.Gpu_Vertex_Position)
	attr_count := len(view.gpu_attributes) / size_of(formats.Gpu_Vertex_Attributes)
	start := int(sub.vertex_offset)
	count := int(sub.vertex_count)
	if start < 0 || count < 0 || start + count > pos_count || start + count > attr_count {
		return {}, false
	}
	pos_all := cast([^]formats.Gpu_Vertex_Position)raw_data(view.gpu_positions)
	attr_all := cast([^]formats.Gpu_Vertex_Attributes)raw_data(view.gpu_attributes)
	group.records = make([]cook.Vertex_Record, count, allocator)
	for i in 0 ..< count {
		pcg_bake_decode_values(
			&group.records[i], pos_all[start + i], attr_all[start + i], dq,
		)
	}

	stride := int(formats.bmesh_index_stride(view))
	index_count := int(sub.index_count)
	if stride <= 0 || int(sub.index_offset) + index_count * stride > len(view.indices) {
		delete(group.records, allocator)
		group.records = nil
		return {}, false
	}
	index_bytes := view.indices[int(sub.index_offset):]
	group.indices = make([]u32, index_count, allocator)
	for i in 0 ..< index_count {
		global: u32
		if stride == 2 {
			values := cast([^]u16)raw_data(index_bytes)
			global = u32(values[i])
		} else {
			values := cast([^]u32)raw_data(index_bytes)
			global = values[i]
		}
		if global < sub.vertex_offset || global >= sub.vertex_offset + sub.vertex_count {
			delete(group.records, allocator)
			delete(group.indices, allocator)
			group.records = nil
			group.indices = nil
			return {}, false
		}
		group.indices[i] = global - sub.vertex_offset
	}

	material := fallback_material
	if len(view.submeshes) > 0 {
		index := sub_index
		if index < 0 || index >= len(view.submeshes) do index = 0
		if name := formats.bmesh_string(view, view.submeshes[index].material_name_offset);
		   len(name) > 0 {
			material = name
		}
	}
	if len(material) == 0 do material = "default"
	group.material = strings.clone(material, allocator)
	return group, true
}

@(private)
pcg_bake_resolve_path :: proc(
	root, source: string,
	allocator: mem.Allocator,
) -> (path: string, ok: bool) {
	if len(source) == 0 do return "", false
	if filepath.is_abs(source) do return strings.clone(source, allocator), true
	if len(root) == 0 do return "", false
	joined, err := filepath.join({root, source}, allocator)
	if err != nil do return "", false
	return joined, true
}

@(private)
pcg_bake_append_mesh_groups :: proc(
	source: ^PCG_BAKE_SOURCE,
	view: ^formats.Bmesh_View,
	sub_index: int,
	fallback_material: string,
	allocator: mem.Allocator,
) -> bool {
	group, ok := pcg_bake_decode_submesh(view, sub_index, fallback_material, allocator)
	if !ok {
		pcg_bake_source_fail(source, "baked source submesh is invalid", allocator)
		return false
	}
	append(&source.groups, group)
	return true
}

@(private)
pcg_bake_decode_source :: proc(
	root, source_path: string,
	allocator: mem.Allocator,
) -> (source: PCG_BAKE_SOURCE) {
	resolved, path_ok := pcg_bake_resolve_path(root, source_path, allocator)
	if !path_ok {
		source.error = strings.clone(
			fmt.tprintf("could not resolve model source '%s'", source_path), allocator,
		)
		return source
	}
	defer delete(resolved, allocator)

	data, read_err := os.read_entire_file(resolved, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		source.error = strings.clone(
			fmt.tprintf("could not read model source '%s'", source_path), allocator,
		)
		return source
	}
	defer delete(data, allocator)

	source.groups = make([dynamic]PCG_BAKE_SOURCE_GROUP, 0, 4, allocator)

	if model_view, parsed := formats.bmodel_view_parse(data, allocator); parsed {
		defer formats.bmodel_view_destroy(&model_view)
		if len(model_view.models) == 0 {
			pcg_bake_source_fail(&source, "model has no groups", allocator)
			return source
		}
		model := model_view.models[0]
		mesh_start := int(model.mesh_offset)
		mesh_count := int(model.mesh_count)
		if mesh_start < 0 || mesh_count <= 0 || mesh_start + mesh_count > len(model_view.meshes) {
			pcg_bake_source_fail(&source, "model has no meshes", allocator)
			return source
		}
		for entry in model_view.meshes[mesh_start:][:mesh_count] {
			mesh_source := formats.bmodel_mesh_source(&model_view, entry)
			mesh_path, mesh_path_ok := pcg_bake_resolve_path(root, mesh_source, allocator)
			if !mesh_path_ok {
				pcg_bake_source_fail(
					&source,
					fmt.tprintf("could not resolve mesh source '%s'", mesh_source),
					allocator,
				)
				return source
			}
			mesh_data, mesh_err := os.read_entire_file(mesh_path, allocator)
			delete(mesh_path, allocator)
			if mesh_err != nil || len(mesh_data) == 0 {
				if mesh_data != nil do delete(mesh_data, allocator)
				pcg_bake_source_fail(
					&source,
					fmt.tprintf("could not read mesh source '%s'", mesh_source),
					allocator,
				)
				return source
			}
			mesh_view, mesh_ok := formats.bmesh_view_parse(mesh_data, allocator)
			if !mesh_ok {
				delete(mesh_data, allocator)
				pcg_bake_source_fail(
					&source,
					fmt.tprintf("invalid mesh payload '%s'", mesh_source),
					allocator,
				)
				return source
			}
			fallback_material := formats.bmodel_material_source(&model_view, entry)
			decoded := pcg_bake_append_mesh_groups(
				&source, &mesh_view, int(entry.slot), fallback_material, allocator,
			)
			formats.bmesh_view_destroy(&mesh_view)
			delete(mesh_data, allocator)
			if !decoded do return source
		}
		source.ok = len(source.groups) > 0
		if !source.ok do pcg_bake_source_fail(&source, "model has no usable submeshes", allocator)
		return source
	}

	// Legacy `.bmesh` model source (matches the runtime loader fallback).
	mesh_view, mesh_ok := formats.bmesh_view_parse(data, allocator)
	if !mesh_ok {
		pcg_bake_source_fail(&source, "invalid model payload", allocator)
		return source
	}
	defer formats.bmesh_view_destroy(&mesh_view)
	count := len(mesh_view.submeshes)
	if count == 0 do count = 1
	for index in 0 ..< count {
		if !pcg_bake_append_mesh_groups(&source, &mesh_view, index, "", allocator) {
			return source
		}
	}
	source.ok = len(source.groups) > 0
	if !source.ok do pcg_bake_source_fail(&source, "mesh has no usable submeshes", allocator)
	return source
}

@(private)
PCG_BAKE_OUTPUT_GROUP :: struct {
	material: string, // owned
	records:  [dynamic]cook.Vertex_Record,
	indices:  [dynamic]u32,
}

@(private)
pcg_bake_transform_point :: proc(
	point: LEVEL_PCG_POINT,
	record: cook.Vertex_Record,
	output: ^cook.Vertex_Record,
) {
	q := level_brush_quat_normalize(point.rotation)
	sx := point.scale[0]
	sy := point.scale[1]
	sz := point.scale[2]
	if sx == 0 do sx = 1
	if sy == 0 do sy = 1
	if sz == 0 do sz = 1

	local_pos := [3]f32{
		record.position[0] * sx,
		record.position[1] * sy,
		record.position[2] * sz,
	}
	rotated := brush_quat_rotate(q, local_pos)
	output^ = record
	output.position = {
		point.position[0] + rotated[0],
		point.position[1] + rotated[1],
		point.position[2] + rotated[2],
	}

	normal_local := [3]f32{
		record.normal[0] / sx,
		record.normal[1] / sy,
		record.normal[2] / sz,
	}
	normal_world := brush_quat_rotate(q, normal_local)
	if mth.vec3_len(normal_world) > 1e-6 {
		normal_world = mth.vec3_norm(normal_world)
	} else {
		normal_world = record.normal
	}
	output.normal = normal_world

	tangent_local := [3]f32{
		record.tangent[0] * sx,
		record.tangent[1] * sy,
		record.tangent[2] * sz,
	}
	tangent_world := brush_quat_rotate(q, tangent_local)
	if mth.vec3_len(tangent_world) > 1e-6 {
		tangent_world = mth.vec3_norm(tangent_world)
	} else {
		tangent_world = {record.tangent[0], record.tangent[1], record.tangent[2]}
	}
	handedness := record.tangent[3]
	if sx * sy * sz < 0 do handedness = -handedness
	output.tangent = {tangent_world[0], tangent_world[1], tangent_world[2], handedness}
	output.uv = record.uv
}

// level_pcg_bake_to_paths merges `points` instances of the selected `assets`
// models into one cooked mesh/model pair. `asset_root` resolves relative source
// paths; `mesh_source` is written into the generated `.bmodel` mesh entries.
@(private)
level_pcg_bake_to_paths :: proc(
	points: []LEVEL_PCG_POINT,
	assets: []LEVEL_PCG_ASSET,
	asset_root: string,
	model_path: string,
	mesh_path: string,
	mesh_source: string,
	model_name: string,
	allocator := context.allocator,
) -> (result: LEVEL_PCG_BAKE_RESULT) {
	result.point_count = len(points)
	if len(points) == 0 {
		pcg_bake_set_error(&result, "no points to bake", allocator)
		return result
	}
	if len(points) > LEVEL_PCG_BAKE_CAP {
		pcg_bake_set_error(
			&result,
			fmt.tprintf(
				"point count %d exceeds the %d point bake budget",
				len(points), LEVEL_PCG_BAKE_CAP,
			),
			allocator,
		)
		return result
	}
	if len(assets) == 0 {
		pcg_bake_set_error(&result, "bake needs at least one model asset", allocator)
		return result
	}
	if len(model_path) == 0 || len(mesh_path) == 0 || len(mesh_source) == 0 {
		pcg_bake_set_error(&result, "bake output paths are incomplete", allocator)
		return result
	}
	for point in points {
		if int(point.asset_slot) >= len(assets) {
			pcg_bake_set_error(
				&result,
				fmt.tprintf(
					"point references missing asset slot %d; bind an Asset Selection asset",
					point.asset_slot,
				),
				allocator,
			)
			return result
		}
	}

	sources := make([]PCG_BAKE_SOURCE, len(assets), allocator)
	defer {
		for &source in sources do pcg_bake_source_free(&source, allocator)
		delete(sources, allocator)
	}
	for &asset, index in assets {
		sources[index] = pcg_bake_decode_source(asset_root, asset.source, allocator)
		if !sources[index].ok {
			message := sources[index].error
			if len(message) == 0 do message = "could not load model asset"
			pcg_bake_set_error(
				&result,
				fmt.tprintf("asset %s: %s", asset.source, message),
				allocator,
			)
			return result
		}
	}

	outputs := make([dynamic]PCG_BAKE_OUTPUT_GROUP, 0, 4, allocator)
	defer {
		for &group in outputs {
			if len(group.material) > 0 do delete(group.material, allocator)
			delete(group.records)
			delete(group.indices)
		}
		delete(outputs)
	}

	for point in points {
		source := &sources[int(point.asset_slot)]
		for &source_group in source.groups {
			dest_index := -1
			for &group, index in outputs {
				if group.material == source_group.material {
					dest_index = index
					break
				}
			}
			if dest_index < 0 {
				append(&outputs, PCG_BAKE_OUTPUT_GROUP {
					material = strings.clone(source_group.material, allocator),
					records  = make([dynamic]cook.Vertex_Record, 0, len(source_group.records), allocator),
					indices  = make([dynamic]u32, 0, len(source_group.indices), allocator),
				})
				dest_index = len(outputs) - 1
			}
			dest := &outputs[dest_index]
			base := u32(len(dest.records))
			for record in source_group.records {
				transformed: cook.Vertex_Record
				pcg_bake_transform_point(point, record, &transformed)
				append(&dest.records, transformed)
			}
			for index in source_group.indices {
				append(&dest.indices, index + base)
			}
		}
		result.instance_count += 1
	}

	for &group in outputs {
		if len(group.records) == 0 || len(group.indices) < 3 {
			pcg_bake_set_error(&result, "baked output has an empty material group", allocator)
			return result
		}
		result.vertex_count += len(group.records)
		result.triangle_count += len(group.indices) / 3
	}
	result.material_count = len(outputs)
	if len(outputs) == 0 || result.vertex_count == 0 {
		pcg_bake_set_error(&result, "baked output has no geometry", allocator)
		return result
	}

	group_count := len(outputs)
	submeshes := make([]cook.Cook_Submesh, group_count, allocator)
	defer delete(submeshes, allocator)
	model_meshes := make([]cook.Cook_Model_Mesh, group_count, allocator)
	defer delete(model_meshes, allocator)
	lod_slots := make([][1][]u32, group_count, allocator)
	defer delete(lod_slots, allocator)
	lod_errors := make([][1]f32, group_count, allocator)
	defer delete(lod_errors, allocator)
	bounds_min := [3]f32{1e30, 1e30, 1e30}
	bounds_max := [3]f32{-1e30, -1e30, -1e30}

	for &group, index in outputs {
		bounds := cook.compute_mesh_bounds_records(group.records[:])
		for axis in 0 ..< 3 {
			bounds_min[axis] = min(bounds_min[axis], bounds.pos_min[axis])
			bounds_max[axis] = max(bounds_max[axis], bounds.pos_max[axis])
		}
		lod_slots[index][0] = group.indices[:]
		lod_errors[index][0] = 0
		submeshes[index] = cook.Cook_Submesh {
			records       = group.records[:],
			lod_indices   = lod_slots[index][:],
			lod_errors    = lod_errors[index][:],
			bounds        = bounds,
			material_name = group.material,
		}
		model_meshes[index] = cook.Cook_Model_Mesh {
			bmesh_source    = mesh_source,
			material_source = "",
			slot            = u32(index),
			lod_count       = 1,
			bounds_min      = bounds.pos_min,
			bounds_max      = bounds.pos_max,
			skin            = false,
			material_index  = cook.MATERIAL_INDEX_INVALID,
		}
	}

	ap_local: Core.Asset_Pipeline_Settings
	ap: ^Core.Asset_Pipeline_Settings
	if live := Core.asset_pipeline_settings_get(); live != nil && live.schema_version != 0 {
		ap = live
	} else {
		ap_local = Core.DEFAULT_ASSET_PIPELINE_SETTINGS
		ap = &ap_local
	}
	write := cook.cook_write_bmesh(mesh_path, submeshes[:], ap, false)
	if !write.ok {
		pcg_bake_set_error(&result, write.message, allocator)
		return result
	}
	effective_name := len(model_name) > 0 ? model_name : "PCG Baked"
	model_ok, model_message := cook.cook_write_bmodel(
		model_path, effective_name, bounds_min, bounds_max, model_meshes[:], "", "", nil,
	)
	if !model_ok {
		_ = os.remove(mesh_path)
		pcg_bake_set_error(&result, model_message, allocator)
		return result
	}

	result.ok = true
	result.message = strings.clone(
		fmt.tprintf(
			"Baked %d point(s), %d material group(s), %d vertex(es), %d triangle(s)",
			result.instance_count, result.material_count, result.vertex_count, result.triangle_count,
		),
		allocator,
	)
	result.model_path = strings.clone(model_path, allocator)
	result.mesh_path = strings.clone(mesh_path, allocator)
	return result
}

@(private)
level_pcg_bake_root :: proc(allocator: mem.Allocator) -> (string, bool) {
	if EXT.settings != nil && len(EXT.settings.asset_root_absolute) > 0 {
		cleaned, err := filepath.clean(EXT.settings.asset_root_absolute, allocator)
		if err == nil do return cleaned, true
		return strings.clone(EXT.settings.asset_root_absolute, allocator), true
	}
	root, ok := level_project_root(allocator)
	if !ok do return "", false
	defer delete(root, allocator)
	asset_root := "import"
	if EXT.settings != nil && len(EXT.settings.asset_root) > 0 {
		asset_root = EXT.settings.asset_root
	}
	joined, err := filepath.join({root, asset_root}, allocator)
	if err != nil do return "", false
	return joined, true
}

// level_pcg_bake_generator evaluates the generator synchronously and bakes its
// instanced points into the deterministic asset pair
// `pcg/{meshes,models}/pcg_<generator_id>`.
@(private)
level_pcg_bake_generator :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	if !level_doc_open() do return false
	index := level_pcg_generator_index_by_id(id)
	if index < 0 do return false
	generator := &LEVEL_DOC_VALUE.generators[index]
	if generator.output_policy != .Bake_Assets {
		level_pcg_generator_set_status(
			generator, .Error,
			"Set the output policy to Bake Assets before baking",
		)
		return false
	}
	if len(generator.assets) == 0 {
		level_pcg_generator_set_status(
			generator, .Error,
			"Bake needs at least one model asset; add one in the PCG section",
		)
		return false
	}
	for &asset in generator.assets do _ = level_pcg_resolve_asset_id(&asset)

	if !level_pcg_evaluate_generator(id, false) do return false
	preview_index := level_pcg_preview_find(id)
	if preview_index < 0 {
		level_pcg_generator_set_status(generator, .Error, "PCG bake failed: no preview was produced")
		return false
	}
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	bake_cap := LEVEL_PCG_BAKE_CAP
	if preview.output_cap > 0 do bake_cap = min(preview.output_cap, LEVEL_PCG_BAKE_CAP)
	points := preview.points
	if len(points) > bake_cap {
		level_pcg_generator_set_status(
			generator, .Error,
			fmt.tprintf(
				"Bake would process %d points, above the %d point budget",
				len(points), bake_cap,
			),
		)
		return false
	}

	root, root_ok := level_pcg_bake_root(EXT.allocator)
	if !root_ok {
		level_pcg_generator_set_status(generator, .Error, "Could not resolve the asset root for baking")
		return false
	}
	defer delete(root, EXT.allocator)

	stem := fmt.aprintf("pcg_%v", u64(generator.id), allocator = EXT.allocator)
	defer delete(stem, EXT.allocator)
	meshes_dir, meshes_err := filepath.join({root, "pcg", "meshes"}, EXT.allocator)
	if meshes_err != nil {
		level_pcg_generator_set_status(generator, .Error, "Could not build the baked mesh directory")
		return false
	}
	defer delete(meshes_dir, EXT.allocator)
	models_dir, models_err := filepath.join({root, "pcg", "models"}, EXT.allocator)
	if models_err != nil {
		level_pcg_generator_set_status(generator, .Error, "Could not build the baked model directory")
		return false
	}
	defer delete(models_dir, EXT.allocator)
	for dir in ([]string{meshes_dir, models_dir}) {
		if err := os.make_directory_all(dir); err != nil {
			level_pcg_generator_set_status(
				generator, .Error, fmt.tprintf("Could not create %s", dir),
			)
			return false
		}
	}
	mesh_file := fmt.aprintf("%s.bmesh", stem, allocator = EXT.allocator)
	defer delete(mesh_file, EXT.allocator)
	model_file := fmt.aprintf("%s.bmodel", stem, allocator = EXT.allocator)
	defer delete(model_file, EXT.allocator)
	mesh_path, mesh_err := filepath.join({meshes_dir, mesh_file}, EXT.allocator)
	if mesh_err != nil {
		level_pcg_generator_set_status(generator, .Error, "Could not build the baked mesh path")
		return false
	}
	defer delete(mesh_path, EXT.allocator)
	model_path, model_err := filepath.join({models_dir, model_file}, EXT.allocator)
	if model_err != nil {
		level_pcg_generator_set_status(generator, .Error, "Could not build the baked model path")
		return false
	}
	defer delete(model_path, EXT.allocator)
	mesh_source := fmt.aprintf("pcg/meshes/%s.bmesh", mesh_file, allocator = EXT.allocator)
	defer delete(mesh_source, EXT.allocator)
	model_source := fmt.aprintf("pcg/models/%s.bmodel", model_file, allocator = EXT.allocator)
	defer delete(model_source, EXT.allocator)
	model_name := len(preview.output_label) > 0 ? preview.output_label : (len(generator.name) > 0 ? generator.name : "PCG Baked")
	if generator.partition_cell_size > 0 {
		partitioned := level_pcg_bake_partitioned(
			points, generator.assets[:], root, models_dir, meshes_dir,
			fmt.tprintf("pcg_%v", u64(generator.id)), model_name,
			generator.partition_cell_size, EXT.allocator,
		)
		defer level_pcg_bake_partition_result_free(&partitioned, EXT.allocator)
		if !partitioned.ok {
			message := len(partitioned.message) > 0 ? partitioned.message : "partitioned bake failed"
			level_pcg_generator_set_status(generator, .Error, message)
			return false
		}
		level_pcg_generator_set_status(
			generator, .Ok,
			fmt.tprintf("%s (runtime policy: %s)", partitioned.message, level_pcg_runtime_policy_name(generator.runtime_policy)),
		)
		level_touch_authoring()
		return true
	}

	result := level_pcg_bake_to_paths(
		points, generator.assets[:], root, model_path, mesh_path, mesh_source, model_name,
		EXT.allocator,
	)
	defer level_pcg_bake_result_free(&result, EXT.allocator)
	if !result.ok {
		message := len(result.message) > 0 ? result.message : "bake failed"
		level_pcg_generator_set_status(generator, .Error, message)
		return false
	}
	level_pcg_generator_set_status(
		generator, .Ok,
		fmt.tprintf("%s -> %s", result.message, model_source),
	)
	level_touch_authoring()
	return true
}
