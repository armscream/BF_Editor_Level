// Editor-only `.blevel` sidecar: terrain, splat, brush and stable-ID state that
// belongs to a `.bmap` but must not travel with the runtime document. The file
// uses the shared asset container envelope so readers can skip future sections.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

LEVEL_FILE_MAGIC :: [4]u8{'B', 'L', 'E', 'V'}
LEVEL_FILE_VERSION_MAJOR :: u32(1)
LEVEL_FILE_VERSION :: u32(LEVEL_FILE_VERSION_MAJOR << 24)

LEVEL_FILE_SECTION_DOC     :: u32(1)
LEVEL_FILE_SECTION_TERRAIN :: u32(2)
LEVEL_FILE_SECTION_SPLAT   :: u32(3)
LEVEL_FILE_SECTION_BRUSHES :: u32(4)
// Additional terrain regions beyond the active one. The legacy TERRAIN/SPLAT
// sections still describe the active region, so older readers keep working.
LEVEL_FILE_SECTION_REGIONS :: u32(5)
// Editor-only terrain state that must not change the legacy TERRAIN/REGIONS
// layout: the stable region id, brush sequence, per-layer surface rules and the
// undeformed base heightfield. `heights` still holds the rendered surface; the
// base lets the deformation layer (`deltas = heights - base`) survive a load.
LEVEL_FILE_SECTION_TERRAIN_EXTRA :: u32(6)
// Per-level post-processing/effects settings (exposure, tonemap, bloom, AO, AA,
// fog, colour grading). Absent when the level uses project defaults.
LEVEL_FILE_SECTION_POST :: u32(7)
// Editor metadata for a paged tiled region (cells/size/origin/material/source):
// the legacy TERRAIN section only describes a materialized field, so a tiled
// region's title data would otherwise be lost. Absent for materialized levels,
// where TERRAIN already carries everything; old readers skip the section.
LEVEL_FILE_SECTION_TERRAIN_META :: u32(8)
// Per-brush editor-only flags in brush order (currently hidden/visible preview).
LEVEL_FILE_SECTION_BRUSH_FLAGS :: u32(9)
// Cubic Bezier spline authoring records (transform, flags, points/tangents).
LEVEL_FILE_SECTION_SPLINES :: u32(10)
// PCG generator authoring records (graph reference, inputs, seed, bounds,
// output policy and last evaluation status).
LEVEL_FILE_SECTION_PCG_GENERATORS :: u32(11)
// Additive PCG generator extras: model asset references and the stable-ID ↔
// committed MapDB entity mapping, aligned with the PCG_GENERATORS order.
LEVEL_FILE_SECTION_PCG_GENERATOR_EXTRAS :: u32(12)
// Prefab instance authoring records: source path, placement transform and the
// stable-ID ↔ MapDB entity mapping for the unpacked entities.
LEVEL_FILE_SECTION_PREFABS :: u32(13)
// Authored terrain region display names, aligned with the active region followed
// by the additional regions in REGIONS order. Absent when all names are empty.
LEVEL_FILE_SECTION_REGION_META :: u32(14)
// Brush face/vertex authoring records: stable face IDs, materials and planar UV
// data, aligned with the BRUSHES order.
LEVEL_FILE_SECTION_BRUSH_FACES :: u32(15)
// Authored terrain micro-decal records (position, radius, normal push, depth,
// strength and falloff shoulder).
LEVEL_FILE_SECTION_DECALS :: u32(16)
// Additive PCG manual override records keyed by stable point ID, aligned with
// the PCG_GENERATORS order.
LEVEL_FILE_SECTION_PCG_OVERRIDES :: u32(17)
// Owned `.slayer` asset paths for the active region and each additional region
// in REGIONS order. Legends are no longer embedded in the splat section.
LEVEL_FILE_SECTION_SPLAT_LAYERS :: u32(18)
// Authored named socket frames and their connection rules.
LEVEL_FILE_SECTION_SOCKETS :: u32(19)
// Editor-only layers (visibility/lock flags and authoring-object membership).
LEVEL_FILE_SECTION_LAYERS :: u32(20)
// Additive per-instance sparse prefab overrides, aligned with PREFABS order.
LEVEL_FILE_SECTION_PREFAB_OVERRIDES :: u32(21)
// Spline branch links: stable branch IDs and the two connected spline/point
// anchors that weld connected spline networks.
LEVEL_FILE_SECTION_SPLINE_BRANCHES :: u32(22)
// Additive PCG bounds metadata: shape/local bounds/transform, graph asset
// reference, instance parameters, preview flags and last graph source hash.
LEVEL_FILE_SECTION_PCG_BOUNDS :: u32(23)
// PCG_OVERRIDE_SLOTS stores per-override variant asset slots keyed by stable
// point ID; additive so older records keep transform-only overrides.
LEVEL_FILE_SECTION_PCG_OVERRIDE_SLOTS :: u32(24)
// Additive decal extras aligned with DECALS: owning terrain region ID, textured
// albedo rotation and the optional texture asset source. Absent when every
// decal uses the active region and no texture.
LEVEL_FILE_SECTION_DECAL_EXTRAS :: u32(25)
// Additive layer entity membership aligned with LAYERS: entity index and name
// snapshot used to detect recycled entity indices.
LEVEL_FILE_SECTION_LAYER_ENTITIES :: u32(26)
// Per-map atmosphere/sky art direction (Hillaire LUT coefficients + cloud deck).
// Absent when the map uses engine defaults.
LEVEL_FILE_SECTION_ATMOSPHERE :: u32(33)
// Per-map froxel volumetric fog configuration. Absent when the map uses defaults.
LEVEL_FILE_SECTION_VOLUMETRIC_FOG :: u32(34)
// Per-map climate geography/season that conditions the weather seed. Absent when
// the map uses the default Temperate climate.
LEVEL_FILE_SECTION_CLIMATE :: u32(35)
// Additive PCG asset variant tags produced by `.bvar` manifest expansion,
// aligned with the PCG_GENERATORS and GENERATOR_EXTRAS asset order.
LEVEL_FILE_SECTION_PCG_ASSET_TAGS :: u32(29)
// Additive PCG bounds runtime fields: editor/runtime evaluation policy and
// partitioned bake cell size, aligned with PCG_GENERATORS order.
LEVEL_FILE_SECTION_PCG_BOUNDS_EXTRA :: u32(30)
// Additive Custom Mesh brush source paths, aligned with BRUSHES order.
LEVEL_FILE_SECTION_BRUSH_SOURCES :: u32(31)

// Owned `.bmodel`/`.bmesh` preview meshes shown at authored sockets, aligned with
// SOCKETS order. Absent when every socket uses the frame overlay only.
LEVEL_FILE_SECTION_SOCKET_PREVIEWS :: u32(32)

LEVEL_FILE_MAX_REGIONS :: u32(256)

LEVEL_FILE_MAX_TERRAIN_SAMPLES :: u32(1 << 22)
LEVEL_FILE_MAX_BRUSHES :: u32(1 << 16)
LEVEL_FILE_MAX_SPLINES :: u32(1 << 12)
LEVEL_FILE_MAX_SPLINE_POINTS :: u32(1 << 16)
LEVEL_FILE_MAX_SPLINE_BRANCHES :: u32(1 << 14)
LEVEL_FILE_MAX_PCG_GENERATORS :: u32(1 << 12)
LEVEL_FILE_MAX_PCG_INPUTS :: u32(64)
LEVEL_FILE_MAX_PCG_ASSETS :: u32(64)
LEVEL_FILE_MAX_PCG_COMMITTED :: u32(4096)
LEVEL_FILE_MAX_PCG_OVERRIDES :: u32(4096)
LEVEL_FILE_MAX_PCG_PARAMETERS :: u32(256)
LEVEL_FILE_MAX_PREFAB_INSTANCES :: u32(1 << 10)
LEVEL_FILE_MAX_PREFAB_ENTITIES :: u32(1 << 16)
LEVEL_FILE_MAX_PREFAB_OVERRIDES :: u32(1 << 16)
LEVEL_FILE_MAX_BRUSH_FACES :: u32(1 << 10)
LEVEL_FILE_MAX_BRUSH_FACE_VERTICES :: u32(1 << 20)
LEVEL_FILE_MAX_DECALS :: u32(1 << 16)
LEVEL_FILE_MAX_SOCKETS :: u32(1 << 12)
LEVEL_FILE_MAX_LAYERS :: u32(1 << 10)
LEVEL_FILE_MAX_LAYER_MEMBERS :: u32(1 << 16)
LEVEL_FILE_MAX_STRING :: u32(1 << 20)

@(private)
LEVEL_FILE_SECTION :: struct {
	id:   u32,
	data: [dynamic]u8,
}

@(private)
LEVEL_WRITER :: struct {
	buf: [dynamic]u8,
}

@(private)
LEVEL_READER :: struct {
	data:   []u8,
	offset: int,
}

@(private)
level_file_section_free :: proc(section: ^LEVEL_FILE_SECTION) {
	delete(section.data)
	section.data = nil
}

@(private)
level_file_sections_free :: proc(sections: ^[dynamic]LEVEL_FILE_SECTION) {
	for &section in sections^ do level_file_section_free(&section)
	delete(sections^)
	sections^ = nil
}

@(private)
level_file_push_section :: proc(
	sections: ^[dynamic]LEVEL_FILE_SECTION,
	id: u32,
	writer: ^LEVEL_WRITER,
) {
	append(sections, LEVEL_FILE_SECTION{id = id, data = writer.buf})
	writer.buf = nil
}

@(private)
level_writer_u8 :: proc(w: ^LEVEL_WRITER, value: u8) {
	append(&w.buf, value)
}

@(private)
level_writer_u32 :: proc(w: ^LEVEL_WRITER, value: u32) {
	for shift in 0 ..< 4 do append(&w.buf, u8(value >> u32(shift * 8)))
}

@(private)
level_writer_u64 :: proc(w: ^LEVEL_WRITER, value: u64) {
	for shift in 0 ..< 8 do append(&w.buf, u8(value >> u32(shift * 8)))
}

@(private)
level_writer_f32 :: proc(w: ^LEVEL_WRITER, value: f32) {
	level_writer_u32(w, transmute(u32)value)
}

@(private)
level_writer_string :: proc(w: ^LEVEL_WRITER, value: string) {
	level_writer_u32(w, u32(len(value)))
	for i in 0 ..< len(value) do append(&w.buf, value[i])
}

@(private)
level_writer_bytes :: proc(w: ^LEVEL_WRITER, data: []u8) {
	append(&w.buf, ..data)
}

@(private)
level_writer_brush :: proc(w: ^LEVEL_WRITER, brush: ^LEVEL_BRUSH) {
	level_writer_u64(w, u64(brush.id))
	level_writer_u64(w, u64(brush.id >> 64))
	level_writer_u8(w, u8(brush.kind))
	for v in brush.position do level_writer_f32(w, v)
	level_writer_f32(w, brush.rotation.x)
	level_writer_f32(w, brush.rotation.y)
	level_writer_f32(w, brush.rotation.z)
	level_writer_f32(w, brush.rotation.w)
	for v in brush.size do level_writer_f32(w, v)
	level_writer_u32(w, brush.param)
	level_writer_string(w, brush.texture)
	level_writer_u32(w, u32(len(brush.planes)))
	for plane in brush.planes {
		for v in plane.normal do level_writer_f32(w, v)
		level_writer_f32(w, plane.distance)
	}
}

@(private)
level_writer_brush_faces :: proc(w: ^LEVEL_WRITER, brush: ^LEVEL_BRUSH) {
	level_writer_u32(w, u32(len(brush.faces)))
	for face in brush.faces {
		level_writer_u32(w, face.id)
		level_writer_string(w, face.material)
		for v in face.uv_u do level_writer_f32(w, v)
		for v in face.uv_v do level_writer_f32(w, v)
		for v in face.uv_scale do level_writer_f32(w, v)
		for v in face.uv_offset do level_writer_f32(w, v)
		level_writer_f32(w, face.uv_rotation)
		level_writer_u32(w, face.flags)
		level_writer_u32(w, face.count)
		for i in 0 ..< int(face.count) {
			index := int(face.first) + i
			vertex: [3]f32
			if index >= 0 && index < len(brush.face_vertices) do vertex = brush.face_vertices[index]
			for v in vertex do level_writer_f32(w, v)
		}
	}
}

@(private)
level_writer_spline :: proc(w: ^LEVEL_WRITER, spline: ^LEVEL_SPLINE) {
	level_writer_u64(w, u64(spline.id))
	level_writer_u64(w, u64(spline.id >> 64))
	level_writer_u8(w, spline.closed ? 1 : 0)
	level_writer_u8(w, u8(spline.space))
	for v in spline.position do level_writer_f32(w, v)
	level_writer_f32(w, spline.rotation.x)
	level_writer_f32(w, spline.rotation.y)
	level_writer_f32(w, spline.rotation.z)
	level_writer_f32(w, spline.rotation.w)
	level_writer_u64(w, u64(spline.parent))
	level_writer_u64(w, u64(spline.parent >> 64))
	level_writer_string(w, spline.label)
	level_writer_string(w, spline.tags)
	level_writer_u32(w, u32(len(spline.points)))
	for point in spline.points {
		for v in point.position do level_writer_f32(w, v)
		for v in point.in_tangent do level_writer_f32(w, v)
		for v in point.out_tangent do level_writer_f32(w, v)
		level_writer_u8(w, u8(point.tangent_mode))
		level_writer_f32(w, point.width)
		level_writer_f32(w, point.roll)
	}
}

@(private)
level_file_write_splines :: proc(w: ^LEVEL_WRITER, splines: []LEVEL_SPLINE) {
	level_writer_u32(w, u32(len(splines)))
	for &spline in splines do level_writer_spline(w, &spline)
}

@(private)
level_file_read_splines :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (splines: [dynamic]LEVEL_SPLINE, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_SPLINES do return nil, false
	if count == 0 do return nil, true
	splines = make([dynamic]LEVEL_SPLINE, 0, int(count), allocator)
	success := false
	defer {
		if !success do level_spline_clear(&splines, allocator)
	}

	for _ in 0 ..< int(count) {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		closed, closed_ok := level_reader_u8(r)
		space, space_ok := level_reader_u8(r)
		if !low_ok || !high_ok || !closed_ok || !space_ok || int(space) > int(LEVEL_SPLINE_SPACE.Local) {
			return nil, false
		}

		position: [3]f32
		for &v in position {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return nil, false
			v = value
		}
		rx, rx_ok := level_reader_f32(r)
		ry, ry_ok := level_reader_f32(r)
		rz, rz_ok := level_reader_f32(r)
		rw, rw_ok := level_reader_f32(r)
		if !rx_ok || !ry_ok || !rz_ok || !rw_ok do return nil, false
		parent_low, parent_low_ok := level_reader_u64(r)
		parent_high, parent_high_ok := level_reader_u64(r)
		if !parent_low_ok || !parent_high_ok do return nil, false
		label, label_ok := level_reader_string(r, allocator)
		if !label_ok do return nil, false
		tags, tags_ok := level_reader_string(r, allocator)
		if !tags_ok {
			if len(label) > 0 do delete(label, allocator)
			return nil, false
		}
		point_count, points_ok := level_reader_u32(r)
		if !points_ok || point_count > LEVEL_FILE_MAX_SPLINE_POINTS {
			if len(label) > 0 do delete(label, allocator)
			if len(tags) > 0 do delete(tags, allocator)
			return nil, false
		}

		points := make([dynamic]LEVEL_SPLINE_POINT, 0, int(point_count), allocator)
		points_valid := true
		for _ in 0 ..< int(point_count) {
			point: LEVEL_SPLINE_POINT
			for &v in point.position {
				value, value_ok := level_reader_f32(r)
				if !value_ok do points_valid = false
				v = value
			}
			for &v in point.in_tangent {
				value, value_ok := level_reader_f32(r)
				if !value_ok do points_valid = false
				v = value
			}
			for &v in point.out_tangent {
				value, value_ok := level_reader_f32(r)
				if !value_ok do points_valid = false
				v = value
			}
			mode, mode_ok := level_reader_u8(r)
			width, width_ok := level_reader_f32(r)
			roll, roll_ok := level_reader_f32(r)
			if !points_valid || !mode_ok || !width_ok || !roll_ok ||
			   int(mode) > int(LEVEL_SPLINE_TANGENT_MODE.Mirrored) {
				points_valid = false
				break
			}
			point.tangent_mode = LEVEL_SPLINE_TANGENT_MODE(mode)
			point.width = width
			point.roll = roll
			append(&points, point)
		}
		if !points_valid {
			delete(points)
			if len(label) > 0 do delete(label, allocator)
			if len(tags) > 0 do delete(tags, allocator)
			return nil, false
		}

		append(&splines, LEVEL_SPLINE {
			id = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			label = label,
			closed = closed != 0,
			space = LEVEL_SPLINE_SPACE(space),
			position = position,
			rotation = quaternion(x = rx, y = ry, z = rz, w = rw),
			parent = CoreEditor.Level_Object_ID((u128(parent_high) << 64) | u128(parent_low)),
			tags = tags,
			points = points,
		})
	}
	success = true
		return splines, true
	}

	@(private)
	level_file_write_spline_branches :: proc(w: ^LEVEL_WRITER, branches: []LEVEL_SPLINE_BRANCH) {
		level_writer_u32(w, u32(len(branches)))
		for branch in branches {
			level_writer_u64(w, u64(branch.id))
			level_writer_u64(w, u64(branch.id >> 64))
			level_writer_u64(w, u64(branch.from_spline))
			level_writer_u64(w, u64(branch.from_spline >> 64))
			level_writer_u32(w, u32(branch.from_point))
			level_writer_u64(w, u64(branch.to_spline))
			level_writer_u64(w, u64(branch.to_spline >> 64))
			level_writer_u32(w, u32(branch.to_point))
		}
	}

	@(private)
	level_file_read_spline_branches :: proc(
		r: ^LEVEL_READER,
		allocator := context.allocator,
	) -> (branches: [dynamic]LEVEL_SPLINE_BRANCH, ok: bool) {
		count, count_ok := level_reader_u32(r)
		if !count_ok || count > LEVEL_FILE_MAX_SPLINE_BRANCHES do return nil, false
		if count == 0 do return nil, true
		branches = make([dynamic]LEVEL_SPLINE_BRANCH, 0, int(count), allocator)
		for _ in 0 ..< int(count) {
			id_low, id_low_ok := level_reader_u64(r)
			id_high, id_high_ok := level_reader_u64(r)
			from_low, from_low_ok := level_reader_u64(r)
			from_high, from_high_ok := level_reader_u64(r)
			from_point, from_point_ok := level_reader_u32(r)
			to_low, to_low_ok := level_reader_u64(r)
			to_high, to_high_ok := level_reader_u64(r)
			to_point, to_point_ok := level_reader_u32(r)
			if !id_low_ok || !id_high_ok || !from_low_ok || !from_high_ok ||
			   !from_point_ok || !to_low_ok || !to_high_ok || !to_point_ok {
				delete(branches)
				return nil, false
			}
			append(&branches, LEVEL_SPLINE_BRANCH{
				id          = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
				from_spline = CoreEditor.Level_Object_ID((u128(from_high) << 64) | u128(from_low)),
				from_point  = int(from_point),
				to_spline   = CoreEditor.Level_Object_ID((u128(to_high) << 64) | u128(to_low)),
				to_point    = int(to_point),
			})
		}
		return branches, true
	}

	@(private)
	level_writer_pcg_generator :: proc(w: ^LEVEL_WRITER, generator: ^LEVEL_PCG_GENERATOR) {
	level_writer_u64(w, u64(generator.id))
	level_writer_u64(w, u64(generator.id >> 64))
	level_writer_string(w, generator.name)
	level_writer_string(w, generator.graph_path)
	level_writer_u32(w, generator.graph_version)
	level_writer_u64(w, generator.seed)
	for value in ([6]f32{
		generator.bounds.min.x, generator.bounds.min.y, generator.bounds.min.z,
		generator.bounds.max.x, generator.bounds.max.y, generator.bounds.max.z,
	}) {
		level_writer_f32(w, value)
	}
	level_writer_u8(w, generator.have_bounds ? 1 : 0)
	level_writer_u8(w, u8(generator.output_policy))
	level_writer_u64(w, generator.last_source_hash)
	level_writer_u8(w, u8(generator.last_status))
	level_writer_string(w, generator.status_message)
	level_writer_u32(w, u32(len(generator.input_refs)))
	for ref in generator.input_refs {
		level_writer_u8(w, u8(ref.kind))
		level_writer_u64(w, u64(ref.object_id))
		level_writer_u64(w, u64(ref.object_id >> 64))
	}
}

@(private)
level_file_write_pcg_generators :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators do level_writer_pcg_generator(w, &generator)
}

@(private)
level_file_write_pcg_generator_extras :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		level_writer_u32(w, u32(len(generator.assets)))
		for &asset in generator.assets {
			level_writer_u32(w, u32(asset.asset_id))
			level_writer_string(w, asset.source)
			level_writer_f32(w, asset.weight)
		}
		level_writer_u32(w, u32(len(generator.committed)))
		for &entry in generator.committed {
			level_writer_u64(w, u64(entry.stable_id))
			level_writer_u64(w, u64(entry.stable_id >> 64))
			level_writer_u32(w, entry.entity_index)
		}
	}
}

@(private)
level_file_read_pcg_generator_extras :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		asset_count, asset_ok := level_reader_u32(r)
		if !asset_ok || asset_count > LEVEL_FILE_MAX_PCG_ASSETS do return false
		if asset_count > 0 {
			generator.assets = make([dynamic]LEVEL_PCG_ASSET, 0, int(asset_count), allocator)
			for _ in 0 ..< int(asset_count) {
				asset_id, id_ok := level_reader_u32(r)
				source, source_ok := level_reader_string(r, allocator)
				weight, weight_ok := level_reader_f32(r)
				if !id_ok || !source_ok || !weight_ok {
					if len(source) > 0 do delete(source, allocator)
					return false
				}
				append(&generator.assets, LEVEL_PCG_ASSET{
					asset_id = Core.Asset_ID(asset_id),
					source   = source,
					weight   = weight > 0 ? weight : f32(1),
				})
			}
		}
		committed_count, committed_ok := level_reader_u32(r)
		if !committed_ok || committed_count > LEVEL_FILE_MAX_PCG_COMMITTED do return false
		if committed_count > 0 {
			generator.committed = make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, int(committed_count), allocator)
			for _ in 0 ..< int(committed_count) {
				low, low_ok := level_reader_u64(r)
				high, high_ok := level_reader_u64(r)
				entity_index, entity_ok := level_reader_u32(r)
				if !low_ok || !high_ok || !entity_ok do return false
				append(&generator.committed, LEVEL_PCG_COMMITTED_ENTITY{
					stable_id    = CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low)),
					entity_index = entity_index,
				})
			}
		}
	}
	return true
}

@(private)
level_file_write_pcg_overrides :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		count := 0
		for &override in generator.overrides {
			if override.has_transform do count += 1
		}
		level_writer_u32(w, u32(count))
		for &override in generator.overrides {
			if !override.has_transform do continue
			level_writer_u64(w, u64(override.stable_id))
			level_writer_u64(w, u64(override.stable_id >> 64))
			for value in override.position do level_writer_f32(w, value)
			level_writer_f32(w, override.rotation.x)
			level_writer_f32(w, override.rotation.y)
			level_writer_f32(w, override.rotation.z)
			level_writer_f32(w, override.rotation.w)
			for value in override.scale do level_writer_f32(w, value)
		}
	}
}

@(private)
level_file_read_pcg_overrides :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		override_count, override_ok := level_reader_u32(r)
		if !override_ok || override_count > LEVEL_FILE_MAX_PCG_OVERRIDES do return false
		if override_count == 0 do continue
		generator.overrides = make([dynamic]LEVEL_PCG_OVERRIDE, 0, int(override_count), allocator)
		for _ in 0 ..< int(override_count) {
			low, low_ok := level_reader_u64(r)
			high, high_ok := level_reader_u64(r)
			if !low_ok || !high_ok do return false
			override: LEVEL_PCG_OVERRIDE
			override.stable_id = CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low))
			override.has_transform = true
			positions := [3]^f32{&override.position.x, &override.position.y, &override.position.z}
			for target in positions {
				value, value_ok := level_reader_f32(r)
				if !value_ok do return false
				target^ = value
			}
			rotation: [4]f32
			for &value in rotation {
				read, read_ok := level_reader_f32(r)
				if !read_ok do return false
				value = read
			}
			override.rotation = quaternion(x = rotation[0], y = rotation[1], z = rotation[2], w = rotation[3])
			scales := [3]^f32{&override.scale.x, &override.scale.y, &override.scale.z}
			for target in scales {
				value, value_ok := level_reader_f32(r)
				if !value_ok do return false
				target^ = value
			}
			append(&generator.overrides, override)
		}
	}
	return true
}

@(private)
level_file_write_pcg_bounds_extra :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		level_writer_u8(w, u8(generator.runtime_policy))
		level_writer_f32(w, generator.partition_cell_size)
	}
}

@(private)
level_file_read_pcg_bounds_extra :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		policy, policy_ok := level_reader_u8(r)
		cells, cells_ok := level_reader_f32(r)
		if !policy_ok || !cells_ok || int(policy) > int(LEVEL_PCG_RUNTIME_POLICY.Runtime_Opt_In) {
			return false
		}
		generator.runtime_policy = LEVEL_PCG_RUNTIME_POLICY(policy)
		generator.partition_cell_size = cells > 0 ? cells : 0
	}
	return true
}

@(private)
level_file_write_pcg_asset_tags :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		level_writer_u32(w, u32(len(generator.assets)))
		for &asset in generator.assets do level_writer_string(w, asset.tags)
	}
}

@(private)
level_file_read_pcg_asset_tags :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		asset_count, asset_ok := level_reader_u32(r)
		if !asset_ok || int(asset_count) != len(generator.assets) do return false
		for &asset in generator.assets {
			tags, tags_ok := level_reader_string(r, allocator)
			if !tags_ok do return false
			if len(asset.tags) > 0 do delete(asset.tags, allocator)
			asset.tags = tags
		}
	}
	return true
}

@(private)
level_file_write_pcg_override_slots :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		count := 0
		for &override in generator.overrides {
			if override.has_asset_slot do count += 1
		}
		level_writer_u32(w, u32(count))
		for &override in generator.overrides {
			if !override.has_asset_slot do continue
			level_writer_u64(w, u64(override.stable_id))
			level_writer_u64(w, u64(override.stable_id >> 64))
			level_writer_u32(w, override.asset_slot)
		}
	}
}

@(private)
level_file_read_pcg_override_slots :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		slot_count, slot_ok := level_reader_u32(r)
		if !slot_ok || slot_count > LEVEL_FILE_MAX_PCG_OVERRIDES do return false
		for _ in 0 ..< int(slot_count) {
			low, low_ok := level_reader_u64(r)
			high, high_ok := level_reader_u64(r)
			slot, slot_ok := level_reader_u32(r)
			if !low_ok || !high_ok || !slot_ok do return false
			id := CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low))
			if index := level_pcg_override_index(&generator, id); index >= 0 {
				generator.overrides[index].has_asset_slot = true
				generator.overrides[index].asset_slot = slot
			} else {
				if generator.overrides == nil {
					generator.overrides = make(
						[dynamic]LEVEL_PCG_OVERRIDE, 0, 4, allocator,
					)
				}
				append(&generator.overrides, LEVEL_PCG_OVERRIDE {
					stable_id      = id,
					rotation       = quaternion(w = 1, x = 0, y = 0, z = 0),
					scale          = {1, 1, 1},
					has_asset_slot = true,
					asset_slot     = slot,
				})
			}
		}
	}
	return true
}

@(private)
level_file_write_pcg_bounds :: proc(w: ^LEVEL_WRITER, generators: []LEVEL_PCG_GENERATOR) {
	level_writer_u32(w, u32(len(generators)))
	for &generator in generators {
		level_writer_u64(w, u64(generator.id))
		level_writer_u64(w, u64(generator.id >> 64))
		level_writer_u8(w, u8(generator.shape))
		for value in ([6]f32{
			generator.local_bounds.min.x, generator.local_bounds.min.y, generator.local_bounds.min.z,
			generator.local_bounds.max.x, generator.local_bounds.max.y, generator.local_bounds.max.z,
		}) {
			level_writer_f32(w, value)
		}
		transform := generator.transform
		level_file_write_map_transform(w, &transform)
		level_writer_u32(w, u32(generator.graph_asset.id))
		level_writer_u8(w, u8(generator.graph_asset.type))
		level_writer_u32(w, u32(len(generator.parameters)))
		for &parameter in generator.parameters {
			level_writer_string(w, parameter.name)
			level_writer_f32(w, parameter.value)
		}
		level_writer_u32(w, u32(transmute(u8)generator.preview_flags))
		for value in generator.shape_params do level_writer_f32(w, value)
		level_writer_u64(w, generator.last_graph_hash)
	}
}

@(private)
level_file_read_pcg_bounds :: proc(
	r: ^LEVEL_READER,
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(generators^) do return false
	for &generator in generators^ {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		if !low_ok || !high_ok do return false
		id := CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low))
		if id != generator.id do return false
		shape, shape_ok := level_reader_u8(r)
		if !shape_ok || int(shape) > int(LEVEL_PCG_BOUNDS_SHAPE.Terrain_Region) do return false
		local_bounds: mth.AABB
		values := [6]^f32{
			&local_bounds.min.x, &local_bounds.min.y, &local_bounds.min.z,
			&local_bounds.max.x, &local_bounds.max.y, &local_bounds.max.z,
		}
		for target in values {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return false
			target^ = value
		}
		transform, transform_ok := level_file_read_map_transform(r)
		if !transform_ok do return false
		asset_id, asset_id_ok := level_reader_u32(r)
		asset_type, asset_type_ok := level_reader_u8(r)
		if !asset_id_ok || !asset_type_ok || int(asset_type) > int(Core.Asset_Type.PCG_Graph) do return false
		parameter_count, parameter_ok := level_reader_u32(r)
		if !parameter_ok || parameter_count > LEVEL_FILE_MAX_PCG_PARAMETERS do return false
		parameters: [dynamic]LEVEL_PCG_PARAMETER_VALUE
		if parameter_count > 0 {
			parameters = make([dynamic]LEVEL_PCG_PARAMETER_VALUE, 0, int(parameter_count), allocator)
			for _ in 0 ..< int(parameter_count) {
				name, name_ok := level_reader_string(r, allocator)
				value, value_ok := level_reader_f32(r)
				if !name_ok || !value_ok {
					if len(name) > 0 do delete(name, allocator)
					for &parameter in parameters {
						if len(parameter.name) > 0 do delete(parameter.name, allocator)
					}
					delete(parameters)
					return false
				}
				append(&parameters, LEVEL_PCG_PARAMETER_VALUE{name = name, value = value})
			}
		}
		preview_flags, flags_ok := level_reader_u32(r)
		if !flags_ok || preview_flags > 0xFF {
			for &parameter in parameters {
				if len(parameter.name) > 0 do delete(parameter.name, allocator)
			}
			delete(parameters)
			return false
		}
		shape_params: [3]f32
		for i in 0 ..< 3 {
			value, value_ok := level_reader_f32(r)
			if !value_ok {
				for &parameter in parameters {
					if len(parameter.name) > 0 do delete(parameter.name, allocator)
				}
				delete(parameters)
				return false
			}
			shape_params[i] = value
		}
		last_graph_hash, hash_ok := level_reader_u64(r)
		if !hash_ok {
			for &parameter in parameters {
				if len(parameter.name) > 0 do delete(parameter.name, allocator)
			}
			delete(parameters)
			return false
		}
		generator.shape = LEVEL_PCG_BOUNDS_SHAPE(shape)
		generator.local_bounds = local_bounds
		generator.transform = transform
		generator.graph_asset = Core.Asset_Ref{
			id   = Core.Asset_ID(asset_id),
			type = Core.Asset_Type(asset_type),
		}
		generator.parameters = parameters
		generator.preview_flags = transmute(bit_set[LEVEL_PCG_PREVIEW_FLAG; u8])u8(preview_flags)
		generator.shape_params = shape_params
		generator.last_graph_hash = last_graph_hash
	}
	return true
}

@(private)
level_file_read_pcg_generators :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (generators: [dynamic]LEVEL_PCG_GENERATOR, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_PCG_GENERATORS do return nil, false
	if count == 0 do return nil, true
	generators = make([dynamic]LEVEL_PCG_GENERATOR, 0, int(count), allocator)
	success := false
	defer if !success do level_pcg_generators_clear(&generators, allocator)

	for _ in 0 ..< int(count) {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		if !low_ok || !high_ok do return nil, false
		name, name_ok := level_reader_string(r, allocator)
		if !name_ok do return nil, false
		graph_path, path_ok := level_reader_string(r, allocator)
		if !path_ok {
			if len(name) > 0 do delete(name, allocator)
			return nil, false
		}
		graph_version, version_ok := level_reader_u32(r)
		seed, seed_ok := level_reader_u64(r)
		if !version_ok || !seed_ok {
			if len(name) > 0 do delete(name, allocator)
			if len(graph_path) > 0 do delete(graph_path, allocator)
			return nil, false
		}
		bounds: mth.AABB
		bounds_values := [6]^f32{
			&bounds.min.x, &bounds.min.y, &bounds.min.z,
			&bounds.max.x, &bounds.max.y, &bounds.max.z,
		}
		bounds_valid := true
		for target in bounds_values {
			value, value_ok := level_reader_f32(r)
			if !value_ok do bounds_valid = false
			target^ = value
		}
		have_bounds, have_bounds_ok := level_reader_u8(r)
		policy, policy_ok := level_reader_u8(r)
		last_source_hash, hash_ok := level_reader_u64(r)
		status, status_ok := level_reader_u8(r)
		if !bounds_valid || !have_bounds_ok || !policy_ok || !hash_ok || !status_ok ||
		   int(policy) > int(LEVEL_PCG_OUTPUT_POLICY.Bake_Assets) ||
		   int(status) > int(LEVEL_PCG_STATUS.Error) {
			if len(name) > 0 do delete(name, allocator)
			if len(graph_path) > 0 do delete(graph_path, allocator)
			return nil, false
		}
		status_message, message_ok := level_reader_string(r, allocator)
		input_count, input_ok := level_reader_u32(r)
		if !message_ok || !input_ok || input_count > LEVEL_FILE_MAX_PCG_INPUTS {
			if len(name) > 0 do delete(name, allocator)
			if len(graph_path) > 0 do delete(graph_path, allocator)
			if len(status_message) > 0 do delete(status_message, allocator)
			return nil, false
		}
		input_refs: [dynamic]LEVEL_PCG_INPUT_REF
		if input_count > 0 {
			input_refs = make([dynamic]LEVEL_PCG_INPUT_REF, 0, int(input_count), allocator)
			for _ in 0 ..< int(input_count) {
				kind, kind_ok := level_reader_u8(r)
				ref_low, ref_low_ok := level_reader_u64(r)
				ref_high, ref_high_ok := level_reader_u64(r)
				if !kind_ok || !ref_low_ok || !ref_high_ok || int(kind) > int(LEVEL_PCG_INPUT_KIND.Terrain_Region) {
					delete(input_refs)
					if len(name) > 0 do delete(name, allocator)
					if len(graph_path) > 0 do delete(graph_path, allocator)
					if len(status_message) > 0 do delete(status_message, allocator)
					return nil, false
				}
				append(&input_refs, LEVEL_PCG_INPUT_REF{
					kind      = LEVEL_PCG_INPUT_KIND(kind),
					object_id = CoreEditor.Level_Object_ID((u128(ref_high) << 64) | u128(ref_low)),
				})
			}
		}
		append(&generators, LEVEL_PCG_GENERATOR{
			id               = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			name             = name,
			graph_path       = graph_path,
			graph_version    = graph_version,
			input_refs       = input_refs,
			seed             = seed,
			bounds           = bounds,
			have_bounds      = have_bounds != 0,
			output_policy    = LEVEL_PCG_OUTPUT_POLICY(policy),
			last_source_hash = last_source_hash,
			last_status      = LEVEL_PCG_STATUS(status),
			status_message   = status_message,
		})
	}
	success = true
	return generators, true
}

@(private)
level_file_write_map_transform :: proc(w: ^LEVEL_WRITER, transform: ^Core.Map_DB_Transform) {
	for v in transform.position do level_writer_f32(w, v)
	level_writer_f32(w, transform.rotation.x)
	level_writer_f32(w, transform.rotation.y)
	level_writer_f32(w, transform.rotation.z)
	level_writer_f32(w, transform.rotation.w)
	for v in transform.scale do level_writer_f32(w, v)
}

@(private)
level_file_read_map_transform :: proc(r: ^LEVEL_READER) -> (transform: Core.Map_DB_Transform, ok: bool) {
	for i in 0 ..< 3 {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		transform.position[i] = value
	}
	rotation: [4]f32
	for i in 0 ..< 4 {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		rotation[i] = value
	}
	transform.rotation = quaternion(x = rotation[0], y = rotation[1], z = rotation[2], w = rotation[3])
	for i in 0 ..< 3 {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		transform.scale[i] = value
	}
	return transform, true
}

@(private)
level_file_write_prefab_instances :: proc(w: ^LEVEL_WRITER, instances: []LEVEL_PREFAB_INSTANCE) {
	level_writer_u32(w, u32(len(instances)))
	for &instance in instances {
		level_writer_u64(w, u64(instance.id))
		level_writer_u64(w, u64(instance.id >> 64))
		level_writer_string(w, instance.name)
		level_writer_string(w, instance.source)
		level_file_write_map_transform(w, &instance.transform)
		level_writer_u32(w, u32(len(instance.entities)))
		for &entry in instance.entities {
			level_writer_u64(w, u64(entry.stable_id))
			level_writer_u64(w, u64(entry.stable_id >> 64))
			level_writer_u32(w, entry.entity_index)
			level_writer_u8(w, entry.is_root ? 1 : 0)
		}
	}
}

@(private)
level_file_read_prefab_instances :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (instances: [dynamic]LEVEL_PREFAB_INSTANCE, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_PREFAB_INSTANCES do return nil, false
	if count == 0 do return nil, true
	instances = make([dynamic]LEVEL_PREFAB_INSTANCE, 0, int(count), allocator)
	success := false
	defer if !success do level_prefab_instances_clear(&instances, allocator)

	for _ in 0 ..< int(count) {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		if !low_ok || !high_ok do return nil, false
		name, name_ok := level_reader_string(r, allocator)
		if !name_ok do return nil, false
		source, source_ok := level_reader_string(r, allocator)
		if !source_ok {
			if len(name) > 0 do delete(name, allocator)
			return nil, false
		}
		transform, transform_ok := level_file_read_map_transform(r)
		if !transform_ok {
			if len(name) > 0 do delete(name, allocator)
			if len(source) > 0 do delete(source, allocator)
			return nil, false
		}
		entity_count, entity_count_ok := level_reader_u32(r)
		if !entity_count_ok || entity_count > LEVEL_FILE_MAX_PREFAB_ENTITIES {
			if len(name) > 0 do delete(name, allocator)
			if len(source) > 0 do delete(source, allocator)
			return nil, false
		}
		entities: [dynamic]LEVEL_PREFAB_INSTANCE_ENTITY
		if entity_count > 0 {
			entities = make([dynamic]LEVEL_PREFAB_INSTANCE_ENTITY, 0, int(entity_count), allocator)
			for _ in 0 ..< int(entity_count) {
				stable_low, stable_low_ok := level_reader_u64(r)
				stable_high, stable_high_ok := level_reader_u64(r)
				entity_index, entity_ok := level_reader_u32(r)
				root, root_ok := level_reader_u8(r)
				if !stable_low_ok || !stable_high_ok || !entity_ok || !root_ok || root > 1 {
					delete(entities)
					if len(name) > 0 do delete(name, allocator)
					if len(source) > 0 do delete(source, allocator)
					return nil, false
				}
				append(&entities, LEVEL_PREFAB_INSTANCE_ENTITY {
					stable_id    = CoreEditor.Level_Object_ID((u128(stable_high) << 64) | u128(stable_low)),
					entity_index = entity_index,
					is_root      = root != 0,
				})
			}
		}
		append(&instances, LEVEL_PREFAB_INSTANCE {
			id        = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			name      = name,
			source    = source,
			transform = transform,
			entities  = entities,
		})
	}
	success = true
	return instances, true
}

@(private)
level_file_write_prefab_overrides :: proc(w: ^LEVEL_WRITER, instances: []LEVEL_PREFAB_INSTANCE) {
	level_writer_u32(w, u32(len(instances)))
	for &instance in instances {
		level_writer_u32(w, u32(len(instance.overrides)))
		for &override in instance.overrides {
			prefab_write_override(w, &override)
		}
	}
}

@(private)
level_file_read_prefab_overrides :: proc(
	r: ^LEVEL_READER,
	instances: ^[dynamic]LEVEL_PREFAB_INSTANCE,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(instances^) do return false
	for &instance in instances^ {
		override_count, override_count_ok := level_reader_u32(r)
		if !override_count_ok || override_count > LEVEL_FILE_MAX_PREFAB_OVERRIDES {
			return false
		}
		if override_count == 0 do continue
		if instance.overrides == nil {
			instance.overrides = make(
				[dynamic]PREFAB_OVERRIDE, 0, int(override_count), allocator,
			)
		}
		for _ in 0 ..< int(override_count) {
			override, override_ok := prefab_read_override(r, allocator)
			if !override_ok do return false
			append(&instance.overrides, override)
		}
	}
	return true
}

@(private)
level_file_write_terrain_extra :: proc(w: ^LEVEL_WRITER, terrain: ^LEVEL_TERRAIN) {
	level_writer_u64(w, terrain.region_id)
	level_writer_u64(w, terrain.brush_sequence)
	for rule in terrain.surface_rules {
		level_writer_f32(w, rule.softness)
		level_writer_f32(w, rule.max_depth)
	}
	count: u32 = 0
	if terrain.base != nil && len(terrain.base) == len(terrain.heights) {
		count = u32(len(terrain.base))
	}
	level_writer_u32(w, count)
	if count > 0 {
		for height in terrain.base do level_writer_f32(w, height)
	}
}

// level_file_write_region_meta persists the authored region names. The active
// region is written first, then the additional regions in their saved order.
@(private)
level_file_write_region_meta :: proc(
	w: ^LEVEL_WRITER,
	terrain: ^LEVEL_TERRAIN,
	regions: []LEVEL_TERRAIN,
) {
	level_writer_string(w, terrain.name)
	level_writer_u32(w, u32(len(regions)))
	for &region in regions do level_writer_string(w, region.name)
}

@(private)
level_file_read_region_meta :: proc(
	r: ^LEVEL_READER,
	terrain: ^LEVEL_TERRAIN,
	regions: []LEVEL_TERRAIN,
	allocator := context.allocator,
) -> bool {
	active_name, active_ok := level_reader_string(r, allocator)
	if !active_ok do return false
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(regions) {
		if len(active_name) > 0 do delete(active_name, allocator)
		return false
	}
	if len(terrain.name) > 0 do delete(terrain.name, allocator)
	terrain.name = active_name
	for &region in regions {
		name, name_ok := level_reader_string(r, allocator)
		if !name_ok do return false
		if len(region.name) > 0 do delete(region.name, allocator)
		region.name = name
	}
	return true
}

@(private)
level_file_write_decals :: proc(w: ^LEVEL_WRITER, decals: []Terrain_Decal_Desc) {
	level_writer_u32(w, u32(len(decals)))
	for desc in decals {
		for v in desc.position do level_writer_f32(w, v)
		level_writer_f32(w, desc.radius)
		level_writer_f32(w, desc.normal[0])
		level_writer_f32(w, desc.normal[1])
		level_writer_f32(w, desc.depth)
		level_writer_f32(w, desc.strength)
		level_writer_f32(w, desc.shoulder)
	}
}

@(private)
level_file_read_decals :: proc(r: ^LEVEL_READER) -> (decals: [dynamic]Terrain_Decal_Desc, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_DECALS do return nil, false
	decals = make([dynamic]Terrain_Decal_Desc, 0, int(count), EXT.allocator)
	success := false
	defer if !success do delete(decals)
	for _ in 0 ..< int(count) {
		desc: Terrain_Decal_Desc
		for &v in desc.position {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return nil, false
			v = value
		}
		values: [5]f32
		for &v in values {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return nil, false
			v = value
		}
		desc.radius = values[0]
		desc.normal = {values[1], values[2]}
		desc.depth = values[3]
		desc.strength = values[4]
		shoulder, shoulder_ok := level_reader_f32(r)
		if !shoulder_ok do return nil, false
		desc.shoulder = shoulder
		append(&decals, desc)
	}
	success = true
	return decals, true
}

@(private)
level_file_write_decal_extras :: proc(w: ^LEVEL_WRITER, decals: []Terrain_Decal_Desc) {
	level_writer_u32(w, u32(len(decals)))
	for desc in decals {
		level_writer_u64(w, desc.region_id)
		level_writer_f32(w, desc.rotation)
		level_writer_string(w, desc.texture)
	}
}

@(private)
level_file_read_decal_extras :: proc(
	r: ^LEVEL_READER,
	decals: []Terrain_Decal_Desc,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(decals) do return false
	for &desc in decals {
		region_id, id_ok := level_reader_u64(r)
		rotation, rotation_ok := level_reader_f32(r)
		if !id_ok || !rotation_ok do return false
		texture, texture_ok := level_reader_string(r, EXT.allocator)
		if !texture_ok do return false
		desc.region_id = region_id
		desc.rotation = rotation
		desc.texture = texture
	}
	return true
}

// level_file_write_terrain_meta persists the fields the legacy TERRAIN section
// omits for a paged tiled region (which has no heights). New readers apply it on
// load; older readers skip the unknown section and fall back to the .bmap tiles.
@(private)
level_file_write_terrain_meta :: proc(w: ^LEVEL_WRITER, terrain: ^LEVEL_TERRAIN) {
	level_writer_u32(w, terrain.cells)
	level_writer_f32(w, terrain.cell_size)
	level_writer_f32(w, terrain.height_scale)
	for v in terrain.origin do level_writer_f32(w, v)
	for v in terrain.base_color do level_writer_f32(w, v)
	level_writer_u8(w, 0)
	level_writer_u8(w, terrain.auto_lod ? 1 : 0)
	level_writer_u8(w, u8(terrain.height_curve))
	level_writer_u8(w, terrain.source_tiled ? 1 : 0)
	level_writer_f32(w, terrain.lod_distance)
	level_writer_u32(w, terrain.entity)
	level_writer_u8(w, terrain.has_entity ? 1 : 0)
	level_writer_string(w, terrain.source)
	level_writer_string(w, terrain.material)
	level_writer_string(w, terrain.material_graph)
}

@(private)
level_file_write_terrain :: proc(w: ^LEVEL_WRITER, terrain: ^LEVEL_TERRAIN) {
	level_writer_u32(w, terrain.cells)
	level_writer_f32(w, terrain.cell_size)
	level_writer_f32(w, terrain.height_scale)
	for v in terrain.origin do level_writer_f32(w, v)
	for v in terrain.base_color do level_writer_f32(w, v)
	level_writer_u8(w, 0)
	level_writer_u8(w, u8(terrain.auto_lod ? 1 : 0))
	level_writer_u8(w, u8(terrain.height_curve))
	level_writer_u8(w, terrain.source_tiled ? 1 : 0)
	level_writer_f32(w, terrain.lod_distance)
	level_writer_u32(w, terrain.entity)
	level_writer_u8(w, terrain.has_entity ? 1 : 0)
	level_writer_u32(w, u32(len(terrain.heights)))
	for height in terrain.heights do level_writer_f32(w, height)
	level_writer_string(w, terrain.source)
	level_writer_string(w, terrain.material)
	level_writer_string(w, terrain.material_graph)
}

@(private)
level_file_write_region :: proc(w: ^LEVEL_WRITER, region: ^LEVEL_TERRAIN) {
	level_writer_u64(w, region.region_id)
	level_file_write_terrain(w, region)
	has_splat: u8 = region.splat.texels != nil ? 1 : 0
	level_writer_u8(w, has_splat)
	if has_splat != 0 do level_file_write_splat(w, &region.splat)
}

@(private)
level_splat_upgrade :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.splat.texels == nil || terrain.cells == 0 do return
	target := level_splat_target_res(terrain.cells, terrain.cell_size)
	if terrain.splat.width == target && terrain.splat.height == target do return
	if !level_splat_resample(&terrain.splat, target, target, EXT.allocator) do return
	level_log(fmt.tprintf(
		"splat: resampled to %d x %d for %d cells\n", target, target, terrain.cells,
	))
}

@(private)
level_file_write_splat :: proc(w: ^LEVEL_WRITER, splat: ^LEVEL_SPLAT) {
	level_writer_u32(w, splat.width)
	level_writer_u32(w, splat.height)
	level_writer_u32(w, splat.layer_count)
	level_writer_u32(w, u32(len(splat.texels)))
	for texel in splat.texels do level_writer_u8(w, texel)
}

@(private)
level_reader_u8 :: proc(r: ^LEVEL_READER) -> (u8, bool) {
	if r.offset >= len(r.data) do return 0, false
	value := r.data[r.offset]
	r.offset += 1
	return value, true
}

@(private)
level_reader_u32 :: proc(r: ^LEVEL_READER) -> (u32, bool) {
	if r.offset + 4 > len(r.data) do return 0, false
	value: u32
	for shift in 0 ..< 4 do value |= u32(r.data[r.offset + shift]) << u32(shift * 8)
	r.offset += 4
	return value, true
}

@(private)
level_reader_u64 :: proc(r: ^LEVEL_READER) -> (u64, bool) {
	if r.offset + 8 > len(r.data) do return 0, false
	value: u64
	for shift in 0 ..< 8 do value |= u64(r.data[r.offset + shift]) << u32(shift * 8)
	r.offset += 8
	return value, true
}

@(private)
level_reader_f32 :: proc(r: ^LEVEL_READER) -> (f32, bool) {
	bits, ok := level_reader_u32(r)
	if !ok do return 0, false
	return transmute(f32)bits, true
}

@(private)
level_reader_string :: proc(r: ^LEVEL_READER, allocator := context.allocator) -> (string, bool) {
	length, ok := level_reader_u32(r)
	if !ok || length > LEVEL_FILE_MAX_STRING do return "", false
	if int(length) > len(r.data) - r.offset do return "", false
	if length == 0 do return "", true
	value := strings.clone(string(r.data[r.offset:r.offset + int(length)]), allocator)
	r.offset += int(length)
	return value, true
}

@(private)
level_file_read_terrain :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (terrain: LEVEL_TERRAIN, ok: bool) {
	cells, cells_ok := level_reader_u32(r)
	cell_size, size_ok := level_reader_f32(r)
	height_scale, scale_ok := level_reader_f32(r)
	if !cells_ok || !size_ok || !scale_ok || cells == 0 || !(cell_size > 0) do return {}, false

	expected := (u64(cells) + 1) * (u64(cells) + 1)

	origin: [3]f32
	for &v in origin {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	base_color: [4]f32
	for &v in base_color {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	_, method_ok := level_reader_u8(r)
	auto_lod, auto_ok := level_reader_u8(r)
	curve, curve_ok := level_reader_u8(r)
	tiled, reserved_ok := level_reader_u8(r)
	lod_distance, lod_ok := level_reader_f32(r)
	entity, entity_ok := level_reader_u32(r)
	has_entity, has_entity_ok := level_reader_u8(r)
	if !method_ok || !auto_ok || !curve_ok || !reserved_ok || !lod_ok ||
	   !entity_ok || !has_entity_ok {
		return {}, false
	}

	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_TERRAIN_SAMPLES do return {}, false
	if tiled != 0 {
		if count != 0 do return {}, false
	} else if u64(count) != expected {
		return {}, false
	}

	heights: []f32
	base: []f32
	deltas: []f32
	if tiled == 0 {
		heights = make([]f32, int(count), allocator)
	}
	source := ""
	material := ""
	material_graph := ""
	success := false
	defer {
		if !success {
			if heights != nil do delete(heights, allocator)
			if base != nil do delete(base, allocator)
			if deltas != nil do delete(deltas, allocator)
			if len(source) > 0 do delete(source, allocator)
			if len(material) > 0 do delete(material, allocator)
			if len(material_graph) > 0 do delete(material_graph, allocator)
		}
	}

	if tiled == 0 {
		for i in 0 ..< int(count) {
			height, height_ok := level_reader_f32(r)
			if !height_ok do return {}, false
			heights[i] = height
		}

		// A file without the extra section has no authored deformation layer. Fold
		// its saved surface into the base and start with zero deltas, so sculpting
		// and undo work on every loaded terrain instead of silently doing nothing.
		base = make([]f32, int(count), allocator)
		deltas = make([]f32, int(count), allocator)
		copy(base, heights)
		for &d in deltas do d = 0
	}

	source, ok = level_reader_string(r, allocator)
	if !ok do return {}, false
	material, ok = level_reader_string(r, allocator)
	if !ok do return {}, false
	material_graph, ok = level_reader_string(r, allocator)
	if !ok do return {}, false

	terrain = LEVEL_TERRAIN {
		cells        = cells,
		cell_size    = cell_size,
		height_scale = height_scale,
		origin       = origin,
		heights      = heights,
		base         = base,
		deltas       = deltas,
		source       = source,
		material     = material,
		material_graph = material_graph,
		base_color   = base_color,
		auto_lod     = auto_lod != 0,
		lod_distance = lod_distance,
		height_curve = .Linear,
		revision     = 1,
		entity       = entity,
		has_entity   = has_entity != 0,
		source_tiled = tiled != 0,
		surface_rules = LEVEL_TERRAIN_SURFACE_RULES_DEFAULT,
	}
	if int(curve) <= int(LEVEL_TERRAIN_HEIGHT_CURVE.Cubic) {
		terrain.height_curve = LEVEL_TERRAIN_HEIGHT_CURVE(curve)
	}
	success = true
	return terrain, true
}

// level_file_read_terrain_meta applies a paged tiled region's persisted editor
// metadata (written by level_file_write_terrain_meta) onto `terrain`.
@(private)
level_file_read_terrain_meta :: proc(
	r: ^LEVEL_READER,
	terrain: ^LEVEL_TERRAIN,
	allocator := context.allocator,
) -> bool {
	cells, cells_ok := level_reader_u32(r)
	cell_size, size_ok := level_reader_f32(r)
	height_scale, scale_ok := level_reader_f32(r)
	if !cells_ok || !size_ok || !scale_ok do return false

	origin: [3]f32
	for &v in origin {
		value, ok := level_reader_f32(r)
		if !ok do return false
		v = value
	}
	base_color: [4]f32
	for &v in base_color {
		value, ok := level_reader_f32(r)
		if !ok do return false
		v = value
	}
	_, method_ok := level_reader_u8(r)
	auto_lod, auto_ok := level_reader_u8(r)
	curve, curve_ok := level_reader_u8(r)
	tiled, tiled_ok := level_reader_u8(r)
	lod, lod_ok := level_reader_f32(r)
	entity, entity_ok := level_reader_u32(r)
	has_entity, flag_ok := level_reader_u8(r)
	if !method_ok || !auto_ok || !curve_ok || !tiled_ok || !lod_ok || !entity_ok || !flag_ok {
		return false
	}
	source, source_ok := level_reader_string(r, allocator)
	if !source_ok do return false
	material, material_ok := level_reader_string(r, allocator)
	if !material_ok {
		if len(source) > 0 do delete(source, allocator)
		return false
	}
	material_graph, graph_ok := level_reader_string(r, allocator)
	if !graph_ok {
		if len(source) > 0 do delete(source, allocator)
		if len(material) > 0 do delete(material, allocator)
		return false
	}

	if len(terrain.source) > 0 do delete(terrain.source, allocator)
	if len(terrain.material) > 0 do delete(terrain.material, allocator)
	if len(terrain.material_graph) > 0 do delete(terrain.material_graph, allocator)
	terrain.cells = cells
	terrain.cell_size = cell_size
	terrain.height_scale = height_scale
	terrain.origin = origin
	terrain.base_color = base_color
	terrain.auto_lod = auto_lod != 0
	terrain.height_curve = .Linear
	if int(curve) <= int(LEVEL_TERRAIN_HEIGHT_CURVE.Cubic) {
		terrain.height_curve = LEVEL_TERRAIN_HEIGHT_CURVE(curve)
	}
	terrain.source_tiled = tiled != 0
	terrain.lod_distance = lod
	terrain.entity = entity
	terrain.has_entity = has_entity != 0
	terrain.source = source
	terrain.material = material
	terrain.material_graph = material_graph
	return true
}

@(private)
level_file_read_terrain_extra :: proc(
	r: ^LEVEL_READER,
	terrain: ^LEVEL_TERRAIN,
	allocator := context.allocator,
) -> bool {
	region_id, id_ok := level_reader_u64(r)
	brush_sequence, sequence_ok := level_reader_u64(r)
	if !id_ok || !sequence_ok do return false

	rules: [LEVEL_SPLAT_CHANNELS]Terrain_Surface_Rule
	for &rule in rules {
		softness, softness_ok := level_reader_f32(r)
		max_depth, depth_ok := level_reader_f32(r)
		if !softness_ok || !depth_ok do return false
		rule = {softness = softness, max_depth = max_depth}
	}

	count, count_ok := level_reader_u32(r)
	if !count_ok do return false
	if count > 0 {
		expected := (u64(terrain.cells) + 1) * (u64(terrain.cells) + 1)
		if u64(count) != expected || count > LEVEL_FILE_MAX_TERRAIN_SAMPLES do return false
		base := make([]f32, int(count), allocator)
		for i in 0 ..< int(count) {
			height, height_ok := level_reader_f32(r)
			if !height_ok {
				delete(base, allocator)
				return false
			}
			base[i] = height
		}
		if terrain.base != nil do delete(terrain.base, allocator)
		terrain.base = base
		for i in 0 ..< min(len(terrain.deltas), len(base)) {
			terrain.deltas[i] = terrain.heights[i] - base[i]
		}
	}

	terrain.region_id = region_id
	terrain.brush_sequence = brush_sequence
	terrain.surface_rules = rules
	return true
}

@(private)
level_file_read_region :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (region: LEVEL_TERRAIN, ok: bool) {
	region_id, id_ok := level_reader_u64(r)
	if !id_ok do return {}, false
	terrain, terrain_ok := level_file_read_terrain(r, allocator)
	if !terrain_ok do return {}, false

	success := false
	defer {
		if !success do level_terrain_free(&terrain, allocator)
	}
	has_splat, has_splat_ok := level_reader_u8(r)
	if !has_splat_ok do return {}, false
	if has_splat != 0 {
		splat, splat_ok := level_file_read_splat(r, allocator)
		if !splat_ok do return {}, false
		terrain.splat = splat
		level_splat_upgrade(&terrain)
	}
	terrain.region_id = region_id
	success = true
	return terrain, true
}

@(private)
level_file_read_splat :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (splat: LEVEL_SPLAT, ok: bool) {
	width, width_ok := level_reader_u32(r)
	height, height_ok := level_reader_u32(r)
	third, third_ok := level_reader_u32(r)
	count, count_ok := level_reader_u32(r)
	if !width_ok || !height_ok || !third_ok || !count_ok do return {}, false
	if width == 0 || height == 0 do return {}, false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return {}, false
	texel_count := width * height

	// Legacy section: width, height, 4 channels, count = w*h*4, RGBA bytes.
	if third == LEVEL_SPLAT_CHANNELS && count == texel_count * LEVEL_SPLAT_CHANNELS {
		if int(count) > len(r.data) - r.offset do return {}, false
		src := r.data[r.offset:r.offset + int(count)]
		r.offset += int(count)
		texels := make([]u8, int(texel_count), allocator)
		for i in 0 ..< int(texel_count) {
			best, best_v: u8
			for k in 0 ..< LEVEL_SPLAT_CHANNELS {
				v := src[i * LEVEL_SPLAT_CHANNELS + k]
				if k == 0 || v > best_v {
					best_v = v
					best = u8(k)
				}
			}
			texels[i] = best
		}
		splat := LEVEL_SPLAT{
			width = width, height = height, layer_count = LEVEL_SPLAT_CHANNELS,
			texels = texels, revision = 1,
		}
		level_splat_init_default_names(&splat, 0, LEVEL_SPLAT_CHANNELS)
		return splat, true
	}

	if third == 0 || third > LEVEL_SPLAT_MAX_LAYERS do return {}, false
	if count != texel_count || int(count) > len(r.data) - r.offset do return {}, false
	texels := make([]u8, int(count), allocator)
	copy(texels, r.data[r.offset:r.offset + int(count)])
	r.offset += int(count)
	splat = LEVEL_SPLAT{
		width = width, height = height, layer_count = third,
		texels = texels, revision = 1,
	}
	if r.offset < len(r.data) {
		for i in 0 ..< third {
			length, length_ok := level_reader_u32(r)
			if !length_ok || length > LEVEL_SPLAT_NAME_CAP ||
			   int(length) > len(r.data) - r.offset {
				delete(texels, allocator)
				return {}, false
			}
			entry := &splat.names[i]
			for k in 0 ..< int(length) do entry.buf[k] = r.data[r.offset + k]
			entry.len = u8(length)
			r.offset += int(length)
		}
		if r.offset != len(r.data) {
			delete(texels, allocator)
			return {}, false
		}
	} else {
		level_splat_init_default_names(&splat, 0, third)
	}
	return splat, true
}

@(private)
level_file_read_brushes :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (surface: LEVEL_SURFACE, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_BRUSHES do return {}, false
	level_surface_init(&surface, allocator)
	success := false
	defer {
		if !success do level_surface_clear(&surface, allocator)
	}

	for _ in 0 ..< int(count) {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		kind, kind_ok := level_reader_u8(r)
		if !low_ok || !high_ok || !kind_ok || int(kind) > int(LEVEL_BRUSH_KIND.Mesh) {
			return {}, false
		}

		position: [3]f32
		for &v in position {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return {}, false
			v = value
		}
		rx, rx_ok := level_reader_f32(r)
		ry, ry_ok := level_reader_f32(r)
		rz, rz_ok := level_reader_f32(r)
		rw, rw_ok := level_reader_f32(r)
		if !rx_ok || !ry_ok || !rz_ok || !rw_ok do return {}, false
		size: [3]f32
		for &v in size {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return {}, false
			v = value
		}
		param, param_ok := level_reader_u32(r)
		if !param_ok do return {}, false
		texture, texture_ok := level_reader_string(r, allocator)
		if !texture_ok do return {}, false
		plane_count, planes_ok := level_reader_u32(r)
		if !planes_ok || plane_count > LEVEL_FILE_MAX_BRUSHES {
			if len(texture) > 0 do delete(texture, allocator)
			return {}, false
		}

		planes: []LEVEL_PLANE
		if plane_count > 0 {
			planes = make([]LEVEL_PLANE, int(plane_count), allocator)
			for &plane in planes {
				for &v in plane.normal {
					value, value_ok := level_reader_f32(r)
					if !value_ok {
						delete(planes, allocator)
						if len(texture) > 0 do delete(texture, allocator)
						return {}, false
					}
					v = value
				}
				distance, distance_ok := level_reader_f32(r)
				if !distance_ok {
					delete(planes, allocator)
					if len(texture) > 0 do delete(texture, allocator)
					return {}, false
				}
				plane.distance = distance
			}
		}

		append(&surface.brushes, LEVEL_BRUSH {
			id = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			kind = LEVEL_BRUSH_KIND(kind),
			position = position,
			rotation = quaternion(x = rx, y = ry, z = rz, w = rw),
			size = size,
			param = param,
			texture = texture,
			planes = planes,
		})
	}
	success = true
	return surface, true
}

@(private)
level_file_read_brush_sources :: proc(
	r: ^LEVEL_READER,
	surface: ^LEVEL_SURFACE,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(surface.brushes) do return false
	for &brush in surface.brushes {
		source, source_ok := level_reader_string(r, allocator)
		if !source_ok do return false
		if len(brush.source) > 0 do delete(brush.source, allocator)
		brush.source = source
	}
	return true
}

@(private)
level_file_read_brush_faces :: proc(
	r: ^LEVEL_READER,
	surface: ^LEVEL_SURFACE,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(surface.brushes) do return false

	for &brush in surface.brushes {
		face_count, face_count_ok := level_reader_u32(r)
		if !face_count_ok || face_count > LEVEL_FILE_MAX_BRUSH_FACES do return false
		if face_count == 0 do continue

		faces := make([dynamic]LEVEL_BRUSH_FACE, 0, int(face_count), allocator)
		vertices := make([dynamic][3]f32, 0, int(face_count) * 4, allocator)
		success := false
		defer {
			if !success {
				for &face in faces {
					if len(face.material) > 0 do delete(face.material, allocator)
				}
				delete(faces)
				delete(vertices)
			}
		}

		total_vertices := 0
		for _ in 0 ..< int(face_count) {
			face: LEVEL_BRUSH_FACE
			id, id_ok := level_reader_u32(r)
			material, material_ok := level_reader_string(r, allocator)
			if !id_ok || !material_ok {
				if len(material) > 0 do delete(material, allocator)
				return false
			}
			valid := true
			for &v in face.uv_u {
				value, ok := level_reader_f32(r)
				if !ok do valid = false
				v = value
			}
			for &v in face.uv_v {
				value, ok := level_reader_f32(r)
				if !ok do valid = false
				v = value
			}
			for &v in face.uv_scale {
				value, ok := level_reader_f32(r)
				if !ok do valid = false
				v = value
			}
			for &v in face.uv_offset {
				value, ok := level_reader_f32(r)
				if !ok do valid = false
				v = value
			}
			rotation, rotation_ok := level_reader_f32(r)
			flags, flags_ok := level_reader_u32(r)
			vertex_count, vertex_count_ok := level_reader_u32(r)
			if !valid || !rotation_ok || !flags_ok || !vertex_count_ok ||
			   vertex_count > LEVEL_FILE_MAX_BRUSH_FACE_VERTICES ||
			   total_vertices + int(vertex_count) > int(LEVEL_FILE_MAX_BRUSH_FACE_VERTICES) {
				if len(material) > 0 do delete(material, allocator)
				return false
			}
			face.id = id
			face.material = material
			face.uv_rotation = rotation
			face.flags = flags
			face.first = u32(len(vertices))
			face.count = vertex_count
			total_vertices += int(vertex_count)
			vertex_ok := true
			for _ in 0 ..< int(vertex_count) {
				vertex: [3]f32
				for &axis in vertex {
					value, ok := level_reader_f32(r)
					if !ok {
						vertex_ok = false
						break
					}
					axis = value
				}
				if !vertex_ok do break
				append(&vertices, vertex)
			}
			if !vertex_ok {
				if len(material) > 0 do delete(material, allocator)
				return false
			}
			append(&faces, face)
		}
		level_brush_faces_free(&brush, allocator)
		brush.faces = make([]LEVEL_BRUSH_FACE, len(faces), allocator)
		copy(brush.faces, faces[:])
		delete(faces)
		brush.face_vertices = make([][3]f32, len(vertices), allocator)
		copy(brush.face_vertices, vertices[:])
		delete(vertices)
		success = true
	}
	return true
}

@(private)
level_file_write_sockets :: proc(w: ^LEVEL_WRITER, sockets: []LEVEL_SOCKET) {
	level_writer_u32(w, u32(len(sockets)))
	for &socket in sockets {
		level_writer_u64(w, u64(socket.id))
		level_writer_u64(w, u64(socket.id >> 64))
		level_writer_u64(w, u64(socket.owner))
		level_writer_u64(w, u64(socket.owner >> 64))
		level_writer_string(w, socket.name)
		for v in socket.position do level_writer_f32(w, v)
		for v in ([4]f32{socket.rotation.x, socket.rotation.y, socket.rotation.z, socket.rotation.w}) {
			level_writer_f32(w, v)
		}
		for v in socket.scale do level_writer_f32(w, v)
		level_writer_string(w, socket.category)
		level_writer_string(w, socket.tags)
		level_writer_string(w, socket.accept_tags)
		level_writer_string(w, socket.reject_tags)
		level_writer_u32(w, socket.max_connections)
		level_writer_f32(w, socket.angle_limit_deg)
		level_writer_f32(w, socket.scale_min)
		level_writer_f32(w, socket.scale_max)
	}
}

@(private)
level_file_read_sockets :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (sockets: [dynamic]LEVEL_SOCKET, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_SOCKETS do return nil, false
	if count == 0 do return nil, true
	result := make([dynamic]LEVEL_SOCKET, 0, int(count), allocator)
	success := false
	defer if !success do level_socket_clear(&result, allocator)

	for _ in 0 ..< int(count) {
		id_low, id_low_ok := level_reader_u64(r)
		id_high, id_high_ok := level_reader_u64(r)
		owner_low, owner_low_ok := level_reader_u64(r)
		owner_high, owner_high_ok := level_reader_u64(r)
		if !id_low_ok || !id_high_ok || !owner_low_ok || !owner_high_ok do return nil, false
		name, name_ok := level_reader_string(r, allocator)
		if !name_ok do return nil, false

		socket := LEVEL_SOCKET {
			id    = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			owner = CoreEditor.Level_Object_ID((u128(owner_high) << 64) | u128(owner_low)),
			name  = name,
		}
		valid := true
		for &v in socket.position {
			value, value_ok := level_reader_f32(r)
			if !value_ok do valid = false
			v = value
		}
		rotation: [4]f32
		for &v in rotation {
			value, value_ok := level_reader_f32(r)
			if !value_ok do valid = false
			v = value
		}
		socket.rotation = quaternion(x = rotation[0], y = rotation[1], z = rotation[2], w = rotation[3])
		for &v in socket.scale {
			value, value_ok := level_reader_f32(r)
			if !value_ok do valid = false
			v = value
		}
		category, category_ok := level_reader_string(r, allocator)
		tags, tags_ok := level_reader_string(r, allocator)
		accept_tags, accept_ok := level_reader_string(r, allocator)
		reject_tags, reject_ok := level_reader_string(r, allocator)
		max_connections, max_ok := level_reader_u32(r)
		angle_limit, angle_ok := level_reader_f32(r)
		scale_min, scale_min_ok := level_reader_f32(r)
		scale_max, scale_max_ok := level_reader_f32(r)
		if valid && category_ok && tags_ok && accept_ok && reject_ok && max_ok && angle_ok &&
		   scale_min_ok && scale_max_ok {
			socket.category = category
			socket.tags = tags
			socket.accept_tags = accept_tags
			socket.reject_tags = reject_tags
			socket.max_connections = max_connections
			socket.angle_limit_deg = angle_limit
			socket.scale_min = scale_min
			socket.scale_max = scale_max
			append(&result, socket)
			continue
		}

		level_socket_free(&socket, allocator)
		if category_ok && len(category) > 0 do delete(category, allocator)
		if tags_ok && len(tags) > 0 do delete(tags, allocator)
		if accept_ok && len(accept_tags) > 0 do delete(accept_tags, allocator)
		if reject_ok && len(reject_tags) > 0 do delete(reject_tags, allocator)
		return nil, false
	}
	success = true
	return result, true
}

@(private)
level_file_write_layers :: proc(w: ^LEVEL_WRITER, layers: []LEVEL_LAYER) {
	level_writer_u32(w, u32(len(layers)))
	for &layer in layers {
		level_writer_u64(w, u64(layer.id))
		level_writer_u64(w, u64(layer.id >> 64))
		flags := u8(0)
		if layer.visible do flags |= 1
		if layer.locked do flags |= 2
		level_writer_u8(w, flags)
		level_writer_string(w, layer.name)
		level_writer_u32(w, u32(len(layer.members)))
		for member in layer.members {
			level_writer_u64(w, u64(member))
			level_writer_u64(w, u64(member >> 64))
		}
	}
}

@(private)
level_file_read_layers :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (layers: [dynamic]LEVEL_LAYER, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_LAYERS do return nil, false
	if count == 0 do return nil, true
	result := make([dynamic]LEVEL_LAYER, 0, int(count), allocator)
	success := false
	defer if !success do level_layers_clear(&result, allocator)

	for _ in 0 ..< int(count) {
		id_low, id_low_ok := level_reader_u64(r)
		id_high, id_high_ok := level_reader_u64(r)
		flags, flags_ok := level_reader_u8(r)
		name, name_ok := level_reader_string(r, allocator)
		member_count, member_ok := level_reader_u32(r)
		if !id_low_ok || !id_high_ok || !flags_ok || !name_ok || !member_ok ||
		   member_count > LEVEL_FILE_MAX_LAYER_MEMBERS {
			if name_ok && len(name) > 0 do delete(name, allocator)
			return nil, false
		}
		layer := LEVEL_LAYER {
			id      = CoreEditor.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			name    = name,
			visible = (flags & 1) != 0,
			locked  = (flags & 2) != 0,
		}
		if member_count > 0 {
			layer.members = make([dynamic]CoreEditor.Level_Object_ID, 0, int(member_count), allocator)
			for _ in 0 ..< int(member_count) {
				low, low_ok := level_reader_u64(r)
				high, high_ok := level_reader_u64(r)
				if !low_ok || !high_ok {
					level_layer_free(&layer, allocator)
					return nil, false
				}
				append(&layer.members, CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low)))
			}
		}
		append(&result, layer)
	}
	success = true
	return result, true
}

@(private)
level_file_write_layer_entities :: proc(w: ^LEVEL_WRITER, layers: []LEVEL_LAYER) {
	level_writer_u32(w, u32(len(layers)))
	for &layer in layers {
		level_writer_u32(w, u32(len(layer.entity_members)))
		for member in layer.entity_members {
			level_writer_u32(w, member.entity_index)
			level_writer_string(w, member.name)
		}
	}
}

@(private)
level_file_read_layer_entities :: proc(
	r: ^LEVEL_READER,
	layers: ^[dynamic]LEVEL_LAYER,
	allocator := context.allocator,
) -> bool {
	count, count_ok := level_reader_u32(r)
	if !count_ok || int(count) != len(layers^) do return false
	for &layer in layers^ {
		member_count, member_ok := level_reader_u32(r)
		if !member_ok || member_count > LEVEL_FILE_MAX_LAYER_MEMBERS do return false
		if member_count == 0 do continue
		layer.entity_members = make([dynamic]LEVEL_LAYER_ENTITY, 0, int(member_count), allocator)
		for _ in 0 ..< int(member_count) {
			entity_index, index_ok := level_reader_u32(r)
			name, name_ok := level_reader_string(r, allocator)
			if !index_ok || !name_ok {
				if name_ok && len(name) > 0 do delete(name, allocator)
				return false
			}
			append(&layer.entity_members, LEVEL_LAYER_ENTITY {
				entity_index = entity_index,
				name         = name,
			})
		}
	}
	return true
}

@(private)
level_file_save :: proc(path: string) -> bool {
	if len(path) == 0 do return false
	if !level_splat_layers_prepare_save(path, EXT.allocator) do return false
	data, ok := level_file_encode()
	if !ok do return false
	defer delete(data, EXT.allocator)

	tmp := fmt.aprintf("%s.tmp", path, allocator = EXT.allocator)
	defer delete(tmp, EXT.allocator)
	if write_err := os.write_entire_file(tmp, data); write_err != nil {
		_ = os.remove(tmp)
		return false
	}
	// os.rename replaces an existing destination on both Windows and POSIX, so
	// the previous sidecar survives if the rename fails.
	if rename_err := os.rename(tmp, path); rename_err != nil {
		_ = os.remove(tmp)
		return false
	}
	return true
}

@(private)
level_file_encode :: proc() -> (data: []u8, ok: bool) {
	if !LEVEL_DOC_VALUE.open do return nil, false
	level_surface_sync_faces(&LEVEL_DOC_VALUE.surface, EXT.allocator)

	sections := make([dynamic]LEVEL_FILE_SECTION, 0, 4, EXT.allocator)
	defer level_file_sections_free(&sections)

	doc_writer: LEVEL_WRITER
	level_writer_u64(&doc_writer, LEVEL_NEXT_OBJECT_ID)
	level_file_push_section(&sections, LEVEL_FILE_SECTION_DOC, &doc_writer)

	terrain_writer: LEVEL_WRITER
	if LEVEL_DOC_VALUE.terrain.cells > 0 && LEVEL_DOC_VALUE.terrain.heights != nil {
		level_file_write_terrain(&terrain_writer, &LEVEL_DOC_VALUE.terrain)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_TERRAIN, &terrain_writer)
	}

	if LEVEL_DOC_VALUE.terrain.splat.texels != nil {
		splat_writer: LEVEL_WRITER
		level_file_write_splat(&splat_writer, &LEVEL_DOC_VALUE.terrain.splat)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SPLAT, &splat_writer)
	}

	has_any_splat := LEVEL_DOC_VALUE.terrain.splat.texels != nil
	if !has_any_splat {
		for &region in LEVEL_DOC_VALUE.other_terrains {
			if region.splat.texels != nil {
				has_any_splat = true
				break
			}
		}
	}
	if has_any_splat {
		slayer_writer: LEVEL_WRITER
		level_writer_string(&slayer_writer, LEVEL_DOC_VALUE.terrain.splat_layer_asset)
		level_writer_u32(&slayer_writer, u32(len(LEVEL_DOC_VALUE.other_terrains)))
		for &region in LEVEL_DOC_VALUE.other_terrains {
			level_writer_string(&slayer_writer, region.splat_layer_asset)
		}
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SPLAT_LAYERS, &slayer_writer)
	}

	// A paged tiled region has no heights, so the TERRAIN section above was
	// skipped; carry its grid/material/source so a reload can restore it.
	if LEVEL_DOC_VALUE.terrain.source_tiled {
		meta_writer: LEVEL_WRITER
		level_file_write_terrain_meta(&meta_writer, &LEVEL_DOC_VALUE.terrain)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_TERRAIN_META, &meta_writer)
	}

	if len(LEVEL_DOC_VALUE.other_terrains) > 0 {
		regions_writer: LEVEL_WRITER
		level_writer_u32(&regions_writer, u32(len(LEVEL_DOC_VALUE.other_terrains)))
		for &region in LEVEL_DOC_VALUE.other_terrains {
			level_file_write_region(&regions_writer, &region)
		}
		level_file_push_section(&sections, LEVEL_FILE_SECTION_REGIONS, &regions_writer)
	}

	brushes_writer: LEVEL_WRITER
	level_writer_u32(&brushes_writer, u32(len(LEVEL_DOC_VALUE.surface.brushes)))
	for &brush in LEVEL_DOC_VALUE.surface.brushes do level_writer_brush(&brushes_writer, &brush)
	level_file_push_section(&sections, LEVEL_FILE_SECTION_BRUSHES, &brushes_writer)
	if len(LEVEL_DOC_VALUE.surface.brushes) > 0 {
		flags_writer: LEVEL_WRITER
		level_writer_u32(&flags_writer, u32(len(LEVEL_DOC_VALUE.surface.brushes)))
		for &brush in LEVEL_DOC_VALUE.surface.brushes {
			level_writer_u8(&flags_writer, brush.hidden ? 1 : 0)
		}
		level_file_push_section(&sections, LEVEL_FILE_SECTION_BRUSH_FLAGS, &flags_writer)
	}
	if len(LEVEL_DOC_VALUE.surface.brushes) > 0 {
		has_sources := false
		for &brush in LEVEL_DOC_VALUE.surface.brushes {
			if len(brush.source) > 0 {
				has_sources = true
				break
			}
		}
		if has_sources {
			sources_writer: LEVEL_WRITER
			level_writer_u32(&sources_writer, u32(len(LEVEL_DOC_VALUE.surface.brushes)))
			for &brush in LEVEL_DOC_VALUE.surface.brushes {
				level_writer_string(&sources_writer, brush.source)
			}
			level_file_push_section(&sections, LEVEL_FILE_SECTION_BRUSH_SOURCES, &sources_writer)
		}
	}
	faces_writer: LEVEL_WRITER
	level_writer_u32(&faces_writer, u32(len(LEVEL_DOC_VALUE.surface.brushes)))
	for &brush in LEVEL_DOC_VALUE.surface.brushes {
		level_writer_brush_faces(&faces_writer, &brush)
	}
	level_file_push_section(&sections, LEVEL_FILE_SECTION_BRUSH_FACES, &faces_writer)

	if len(LEVEL_DOC_VALUE.splines) > 0 {
		splines_writer: LEVEL_WRITER
		level_file_write_splines(&splines_writer, LEVEL_DOC_VALUE.splines[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SPLINES, &splines_writer)
	}
	if len(LEVEL_DOC_VALUE.spline_branches) > 0 {
		branches_writer: LEVEL_WRITER
		level_file_write_spline_branches(&branches_writer, LEVEL_DOC_VALUE.spline_branches[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SPLINE_BRANCHES, &branches_writer)
	}

	if len(LEVEL_DOC_VALUE.generators) > 0 {
		pcg_writer: LEVEL_WRITER
		level_file_write_pcg_generators(&pcg_writer, LEVEL_DOC_VALUE.generators[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_GENERATORS, &pcg_writer)
		write_extras := false
		for &generator in LEVEL_DOC_VALUE.generators {
			if len(generator.assets) > 0 || len(generator.committed) > 0 {
				write_extras = true
				break
			}
		}
		if write_extras {
			extras_writer: LEVEL_WRITER
			level_file_write_pcg_generator_extras(&extras_writer, LEVEL_DOC_VALUE.generators[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_GENERATOR_EXTRAS, &extras_writer)
		}
		write_overrides := false
		for &generator in LEVEL_DOC_VALUE.generators {
			if len(generator.overrides) > 0 {
				write_overrides = true
				break
			}
		}
		if write_overrides {
			overrides_writer: LEVEL_WRITER
			level_file_write_pcg_overrides(&overrides_writer, LEVEL_DOC_VALUE.generators[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_OVERRIDES, &overrides_writer)
		}
		bounds_writer: LEVEL_WRITER
		level_file_write_pcg_bounds(&bounds_writer, LEVEL_DOC_VALUE.generators[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_BOUNDS, &bounds_writer)
		write_slots := false
		for &generator in LEVEL_DOC_VALUE.generators {
			for &override in generator.overrides {
				if override.has_asset_slot do write_slots = true
			}
		}
		if write_slots {
			slots_writer: LEVEL_WRITER
			level_file_write_pcg_override_slots(&slots_writer, LEVEL_DOC_VALUE.generators[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_OVERRIDE_SLOTS, &slots_writer)
		}
		write_tags := false
		for &generator in LEVEL_DOC_VALUE.generators {
			for &asset in generator.assets {
				if len(asset.tags) > 0 {
					write_tags = true
					break
				}
			}
			if write_tags do break
		}
		if write_tags {
			tags_writer: LEVEL_WRITER
			level_file_write_pcg_asset_tags(&tags_writer, LEVEL_DOC_VALUE.generators[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_ASSET_TAGS, &tags_writer)
		}
		write_bounds_extra := false
		for &generator in LEVEL_DOC_VALUE.generators {
			if generator.runtime_policy != .Editor_Only || generator.partition_cell_size > 0 {
				write_bounds_extra = true
				break
			}
		}
		if write_bounds_extra {
			extra_writer: LEVEL_WRITER
			level_file_write_pcg_bounds_extra(&extra_writer, LEVEL_DOC_VALUE.generators[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PCG_BOUNDS_EXTRA, &extra_writer)
		}
	}

	if len(LEVEL_DOC_VALUE.prefabs) > 0 {
		prefabs_writer: LEVEL_WRITER
		level_file_write_prefab_instances(&prefabs_writer, LEVEL_DOC_VALUE.prefabs[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_PREFABS, &prefabs_writer)
		any_overrides := false
		for &instance in LEVEL_DOC_VALUE.prefabs {
			if len(instance.overrides) > 0 {
				any_overrides = true
				break
			}
		}
		if any_overrides {
			overrides_writer: LEVEL_WRITER
			level_file_write_prefab_overrides(&overrides_writer, LEVEL_DOC_VALUE.prefabs[:])
			level_file_push_section(
				&sections, LEVEL_FILE_SECTION_PREFAB_OVERRIDES, &overrides_writer,
			)
		}
	}

	if len(LEVEL_DOC_VALUE.decals) > 0 {
		decals_writer: LEVEL_WRITER
		level_file_write_decals(&decals_writer, LEVEL_DOC_VALUE.decals[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_DECALS, &decals_writer)
		has_decal_extras := false
		for desc in LEVEL_DOC_VALUE.decals {
			if desc.region_id != 0 || desc.rotation != 0 || len(desc.texture) > 0 {
				has_decal_extras = true
				break
			}
		}
		if has_decal_extras {
			extras_writer: LEVEL_WRITER
			level_file_write_decal_extras(&extras_writer, LEVEL_DOC_VALUE.decals[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_DECAL_EXTRAS, &extras_writer)
		}
	}

	if len(LEVEL_DOC_VALUE.sockets) > 0 {
		sockets_writer: LEVEL_WRITER
		level_file_write_sockets(&sockets_writer, LEVEL_DOC_VALUE.sockets[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SOCKETS, &sockets_writer)
		has_preview := false
		for &socket in LEVEL_DOC_VALUE.sockets {
			if len(socket.preview_mesh) > 0 {
				has_preview = true
				break
			}
		}
		if has_preview {
			preview_writer: LEVEL_WRITER
			level_writer_u32(&preview_writer, u32(len(LEVEL_DOC_VALUE.sockets)))
			for &socket in LEVEL_DOC_VALUE.sockets {
				level_writer_string(&preview_writer, socket.preview_mesh)
			}
			level_file_push_section(
				&sections, LEVEL_FILE_SECTION_SOCKET_PREVIEWS, &preview_writer,
			)
		}
	}
	if len(LEVEL_DOC_VALUE.layers) > 0 {
		layers_writer: LEVEL_WRITER
		level_file_write_layers(&layers_writer, LEVEL_DOC_VALUE.layers[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_LAYERS, &layers_writer)
		has_layer_entities := false
		for &layer in LEVEL_DOC_VALUE.layers {
			if len(layer.entity_members) > 0 {
				has_layer_entities = true
				break
			}
		}
		if has_layer_entities {
			layer_entities_writer: LEVEL_WRITER
			level_file_write_layer_entities(&layer_entities_writer, LEVEL_DOC_VALUE.layers[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_LAYER_ENTITIES, &layer_entities_writer)
		}
	}

	any_region_name := len(LEVEL_DOC_VALUE.terrain.name) > 0
	if !any_region_name {
		for &region in LEVEL_DOC_VALUE.other_terrains {
			if len(region.name) > 0 {
				any_region_name = true
				break
			}
		}
	}
	if any_region_name {
		region_meta_writer: LEVEL_WRITER
		level_file_write_region_meta(
			&region_meta_writer, &LEVEL_DOC_VALUE.terrain, LEVEL_DOC_VALUE.other_terrains[:],
		)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_REGION_META, &region_meta_writer)
	}

	extra_writer: LEVEL_WRITER
	level_file_write_terrain_extra(&extra_writer, &LEVEL_DOC_VALUE.terrain)
	level_writer_u32(&extra_writer, u32(len(LEVEL_DOC_VALUE.other_terrains)))
	for &region in LEVEL_DOC_VALUE.other_terrains {
		level_file_write_terrain_extra(&extra_writer, &region)
	}
	level_file_push_section(&sections, LEVEL_FILE_SECTION_TERRAIN_EXTRA, &extra_writer)

	if LEVEL_DOC_VALUE.has_post {
		post_writer: LEVEL_WRITER
		encoded := Core.level_post_settings_encode(LEVEL_DOC_VALUE.post)
		level_writer_bytes(&post_writer, encoded[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_POST, &post_writer)
	}

	if LEVEL_DOC_VALUE.has_atmosphere {
		atmo_writer: LEVEL_WRITER
		encoded := Core.atmosphere_settings_encode(LEVEL_DOC_VALUE.atmosphere)
		level_writer_bytes(&atmo_writer, encoded[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_ATMOSPHERE, &atmo_writer)
	}

	if LEVEL_DOC_VALUE.has_volumetric_fog {
		fog_writer: LEVEL_WRITER
		encoded := Core.volumetric_fog_settings_encode(LEVEL_DOC_VALUE.volumetric_fog)
		level_writer_bytes(&fog_writer, encoded[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_VOLUMETRIC_FOG, &fog_writer)
	}

	if LEVEL_DOC_VALUE.has_climate {
		climate_writer: LEVEL_WRITER
		encoded := Core.climate_settings_encode(LEVEL_DOC_VALUE.climate)
		level_writer_bytes(&climate_writer, encoded[:])
		level_file_push_section(&sections, LEVEL_FILE_SECTION_CLIMATE, &climate_writer)
	}

	if mapdb := EXT.mapdb; mapdb != nil && mapdb.has_map != nil && mapdb.has_map() {
		physics_entries := level_physics_collect_mapdb(EXT.allocator)
		defer level_physics_entries_free(&physics_entries, EXT.allocator)
		if len(physics_entries) > 0 {
			physics_writer: LEVEL_WRITER
			level_file_write_physics(&physics_writer, physics_entries[:])
			level_file_push_section(&sections, LEVEL_FILE_SECTION_PHYSICS, &physics_writer)
		}
	}

	container_sections := make([]formats.Container_Section_Data, len(sections), EXT.allocator)
	defer delete(container_sections, EXT.allocator)
	for section, index in sections {
		container_sections[index] = {id = section.id, data = section.data[:]}
	}
	return formats.container_encode(
		LEVEL_FILE_MAGIC,
		LEVEL_FILE_VERSION,
		0,
		container_sections,
		EXT.allocator,
	)
}

@(private)
level_file_load :: proc(path: string) -> bool {
	if len(path) == 0 || !LEVEL_DOC_VALUE.open do return false
	data, err := os.read_entire_file(path, EXT.allocator)
	if err != nil do return false
	defer delete(data, EXT.allocator)
	return level_file_decode(data, path)
}

@(private)
level_file_decode :: proc(data: []u8, base_blevel_path := "") -> bool {
	if len(data) == 0 || !LEVEL_DOC_VALUE.open do return false
	container, parsed := formats.container_parse(data, LEVEL_FILE_MAGIC, EXT.allocator)
	if !parsed do return false
	defer formats.container_destroy(&container, EXT.allocator)
	if formats.container_version_major(container.header.version) != LEVEL_FILE_VERSION_MAJOR {
		return false
	}

	next_id: u64
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_DOC); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_reader_u64(&reader)
		if !ok do return false
		next_id = value
	}

	terrain: LEVEL_TERRAIN
	surface: LEVEL_SURFACE
	splines: [dynamic]LEVEL_SPLINE
	spline_branches: [dynamic]LEVEL_SPLINE_BRANCH
	generators: [dynamic]LEVEL_PCG_GENERATOR
	prefabs: [dynamic]LEVEL_PREFAB_INSTANCE
	sockets: [dynamic]LEVEL_SOCKET
	layers: [dynamic]LEVEL_LAYER
	decals: [dynamic]Terrain_Decal_Desc
	regions: [dynamic]LEVEL_TERRAIN
	post: Core.Level_Post_Settings
	has_post: bool
	atmosphere: Core.Atmosphere_Settings
	has_atmosphere: bool
	volumetric_fog: Core.Volumetric_Fog_Settings
	has_volumetric_fog: bool
	climate: Core.Climate_Settings
	has_climate: bool
	physics_entries: [dynamic]LEVEL_PHYSICS_ENTITY
	defer level_physics_entries_free(&physics_entries, EXT.allocator)
	success := false
	defer {
		if !success {
			level_terrain_free(&terrain, EXT.allocator)
			level_surface_clear(&surface, EXT.allocator)
			level_spline_clear(&splines, EXT.allocator)
			level_spline_branches_clear(&spline_branches)
			level_pcg_generators_clear(&generators, EXT.allocator)
			level_prefab_instances_clear(&prefabs, EXT.allocator)
			level_socket_clear(&sockets, EXT.allocator)
			level_layers_clear(&layers, EXT.allocator)
			level_decals_free_list(decals[:], EXT.allocator)
			for &region in regions do level_terrain_free(&region, EXT.allocator)
			delete(regions)
		}
	}

	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_TERRAIN); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_terrain(&reader, EXT.allocator)
		if !ok do return false
		terrain = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SPLAT); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_splat(&reader, EXT.allocator)
		if !ok do return false
		terrain.splat = value
		level_splat_upgrade(&terrain)
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_BRUSHES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_brushes(&reader, EXT.allocator)
		if !ok do return false
		surface = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_BRUSH_FLAGS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		count, count_ok := level_reader_u32(&reader)
		if !count_ok || int(count) != len(surface.brushes) do return false
		for &brush in surface.brushes {
			hidden, hidden_ok := level_reader_u8(&reader)
			if !hidden_ok do return false
			brush.hidden = hidden != 0
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_BRUSH_SOURCES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_brush_sources(&reader, &surface, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_BRUSH_FACES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_brush_faces(&reader, &surface, EXT.allocator) do return false
	} else {
		level_surface_sync_faces(&surface, EXT.allocator)
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SPLINES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_splines(&reader, EXT.allocator)
		if !ok do return false
		splines = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SPLINE_BRANCHES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_spline_branches(&reader, EXT.allocator)
		if !ok do return false
		spline_branches = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_GENERATORS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_pcg_generators(&reader, EXT.allocator)
		if !ok do return false
		generators = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_GENERATOR_EXTRAS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_generator_extras(&reader, &generators, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_OVERRIDES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_overrides(&reader, &generators, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_BOUNDS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_bounds(&reader, &generators, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_OVERRIDE_SLOTS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_override_slots(&reader, &generators, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_ASSET_TAGS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_asset_tags(&reader, &generators, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PCG_BOUNDS_EXTRA); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_pcg_bounds_extra(&reader, &generators) do return false
	}
	for &generator in generators {
		level_pcg_generator_migrate_legacy(&generator)
		if Core.asset_db_is_valid(Core.engine_asset_db()) && len(generator.graph_path) > 0 {
			info := level_pcg_graph_asset_info_resolve(generator.graph_path, EXT.allocator)
			if info.ok && info.is_pcg {
				level_pcg_graph_asset_register(&generator, &info)
			}
			level_pcg_graph_asset_info_free(&info, EXT.allocator)
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PREFABS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_prefab_instances(&reader, EXT.allocator)
		if !ok do return false
		prefabs = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PREFAB_OVERRIDES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_prefab_overrides(&reader, &prefabs, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_DECALS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_decals(&reader)
		if !ok do return false
		decals = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_DECAL_EXTRAS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_decal_extras(&reader, decals[:]) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SOCKETS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_sockets(&reader, EXT.allocator)
		if !ok do return false
		sockets = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SOCKET_PREVIEWS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		count, count_ok := level_reader_u32(&reader)
		if !count_ok || int(count) != len(sockets) do return false
		for &socket in sockets {
			preview, preview_ok := level_reader_string(&reader, EXT.allocator)
			if !preview_ok do return false
			if len(socket.preview_mesh) > 0 do delete(socket.preview_mesh, EXT.allocator)
			socket.preview_mesh = preview
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_LAYERS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_layers(&reader, EXT.allocator)
		if !ok do return false
		layers = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_LAYER_ENTITIES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_layer_entities(&reader, &layers, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_REGIONS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		count, count_ok := level_reader_u32(&reader)
		if !count_ok || count > LEVEL_FILE_MAX_REGIONS do return false
		regions = make([dynamic]LEVEL_TERRAIN, 0, int(count), EXT.allocator)
		for _ in 0 ..< int(count) {
			region, ok := level_file_read_region(&reader, EXT.allocator)
			if !ok do return false
			append(&regions, region)
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SPLAT_LAYERS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		path, path_ok := level_reader_string(&reader, EXT.allocator)
		if !path_ok do return false
		terrain.splat_layer_asset = path
		count, count_ok := level_reader_u32(&reader)
		if !count_ok || int(count) != len(regions) do return false
		for &region in regions {
			region_path, region_ok := level_reader_string(&reader, EXT.allocator)
			if !region_ok do return false
			region.splat_layer_asset = region_path
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_TERRAIN_EXTRA); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_terrain_extra(&reader, &terrain, EXT.allocator) do return false
		count, count_ok := level_reader_u32(&reader)
		if !count_ok || int(count) != len(regions) do return false
		for &region in regions {
			if !level_file_read_terrain_extra(&reader, &region, EXT.allocator) do return false
		}
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_TERRAIN_META); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_terrain_meta(&reader, &terrain, EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_REGION_META); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		if !level_file_read_region_meta(&reader, &terrain, regions[:], EXT.allocator) do return false
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_POST); bytes != nil {
		value, ok := Core.level_post_settings_decode(bytes)
		if !ok do return false
		post = value
		has_post = true
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_ATMOSPHERE); bytes != nil {
		value, ok := Core.atmosphere_settings_decode(bytes)
		if !ok do return false
		atmosphere = value
		has_atmosphere = true
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_VOLUMETRIC_FOG); bytes != nil {
		value, ok := Core.volumetric_fog_settings_decode(bytes)
		if !ok do return false
		volumetric_fog = value
		has_volumetric_fog = true
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_CLIMATE); bytes != nil {
		value, ok := Core.climate_settings_decode(bytes)
		if !ok do return false
		climate = value
		has_climate = true
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_PHYSICS); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_physics(&reader, EXT.allocator)
		if !ok do return false
		physics_entries = value
	}

	level_splat_layers_prepare_loaded(&terrain, base_blevel_path, EXT.allocator)
	for &region in regions {
		level_splat_layers_prepare_loaded(&region, base_blevel_path, EXT.allocator)
	}
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.terrain = terrain
	LEVEL_DOC_VALUE.surface = surface
	LEVEL_DOC_VALUE.splines = splines
	LEVEL_DOC_VALUE.spline_branches = spline_branches
	LEVEL_DOC_VALUE.generators = generators
	LEVEL_DOC_VALUE.prefabs = prefabs
	LEVEL_DOC_VALUE.sockets = sockets
	LEVEL_DOC_VALUE.layers = layers
	LEVEL_DOC_VALUE.decals = decals
	LEVEL_DOC_VALUE.other_terrains = regions
	LEVEL_DOC_VALUE.post = post
	LEVEL_DOC_VALUE.has_post = has_post
	LEVEL_DOC_VALUE.atmosphere = atmosphere
	LEVEL_DOC_VALUE.has_atmosphere = has_atmosphere
	LEVEL_DOC_VALUE.volumetric_fog = volumetric_fog
	LEVEL_DOC_VALUE.has_volumetric_fog = has_volumetric_fog
	LEVEL_DOC_VALUE.climate = climate
	LEVEL_DOC_VALUE.has_climate = has_climate
	LEVEL_NEXT_OBJECT_ID = next_id
	// A sidecar load replaces the authored layers. Bump the document version so
	// the render mesh republishes and the material graph restore runs even when
	// the same map is reopened without an identity change.
	LEVEL_DOC_VALUE.version += 1
	level_decals_invalidate()
	level_decals_touch()
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if region.region_id == 0 do region.region_id = u64(level_id_next())
	}
	if LEVEL_DOC_VALUE.terrain.has_entity {
		info: Core.Map_DB_Entity_Info
		valid := Core.engine_mapdb_get_entity(LEVEL_DOC_VALUE.terrain.entity, &info).error == .None
		if valid {
			valid = info.name_length == 7 && string(info.name[:info.name_length]) == "Terrain"
		}
		if !valid {
			LEVEL_DOC_VALUE.terrain.entity = 0
			LEVEL_DOC_VALUE.terrain.has_entity = false
		}
	}
	level_terrain_entity_ensure(&LEVEL_DOC_VALUE.terrain)
	_ = level_terrain_entity_bind(&LEVEL_DOC_VALUE.terrain)
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if region.has_entity {
			info: Core.Map_DB_Entity_Info
			valid := Core.engine_mapdb_get_entity(region.entity, &info).error == .None
			if !valid || info.name_length != 7 || string(info.name[:info.name_length]) != "Terrain" {
				region.entity = 0
				region.has_entity = false
			}
		}
		level_terrain_entity_ensure(&region)
		_ = level_terrain_entity_bind(&region)
	}
	if len(physics_entries) > 0 do level_physics_apply_mapdb(physics_entries[:])
	level_touch_authoring()
	success = true
	return true
}

@(private)
level_blevel_path :: proc(
	bmap_path: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(bmap_path) == 0 do return "", false
	stem := filepath.stem(bmap_path)
	if len(stem) == 0 do return "", false
	name := fmt.tprintf("%s.blevel", stem)
	dir := filepath.dir(bmap_path)
	if len(dir) == 0 do return strings.clone(name, allocator), true
	joined, err := filepath.join({dir, name}, allocator)
	if err != nil do return "", false
	return joined, true
}
