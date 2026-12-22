// Partitioned PCG bake output for streaming/runtime consumption. Points are
// grouped into deterministic XZ cells and each cell is cooked as its own
// merged mesh/model pair with a compact `.bpcg` text manifest listing the
// batches. Editor-only evaluation remains the default; `runtime_policy` on a
// bounds record marks whether baked output is intended for runtime loading.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_PCG_RUNTIME_POLICY :: enum u8 {
	Editor_Only,
	Bake_For_Runtime,
	Runtime_Opt_In,
}

level_pcg_runtime_policy_name :: proc(policy: LEVEL_PCG_RUNTIME_POLICY) -> string {
	switch policy {
	case .Editor_Only:      return "Editor only"
	case .Bake_For_Runtime: return "Bake for runtime"
	case .Runtime_Opt_In:   return "Runtime opt-in"
	}
	return "Editor only"
}

LEVEL_PCG_BAKE_PARTITION_CELL :: struct {
	ix, iz: i32,
}

LEVEL_PCG_BAKE_BATCH :: struct {
	ix:           i32,
	iz:           i32,
	point_count:  int,
	vertex_count: int,
	triangle_count: int,
	bounds:       mth.AABB,
	model_path:   string, // owned
	mesh_path:    string, // owned
	model_source: string, // owned
	mesh_source:  string, // owned
}

LEVEL_PCG_BAKE_PARTITION_RESULT :: struct {
	ok:       bool,
	message:  string, // owned
	batches:  [dynamic]LEVEL_PCG_BAKE_BATCH,
	manifest_path: string, // owned
	point_count: int,
}

level_pcg_bake_partition_result_free :: proc(
	result: ^LEVEL_PCG_BAKE_PARTITION_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	if len(result.message) > 0 do delete(result.message, allocator)
	if len(result.manifest_path) > 0 do delete(result.manifest_path, allocator)
	for &batch in result.batches {
		if len(batch.model_path) > 0 do delete(batch.model_path, allocator)
		if len(batch.mesh_path) > 0 do delete(batch.mesh_path, allocator)
		if len(batch.model_source) > 0 do delete(batch.model_source, allocator)
		if len(batch.mesh_source) > 0 do delete(batch.mesh_source, allocator)
	}
	if result.batches != nil do delete(result.batches)
	result^ = {}
}

@(private)
level_pcg_partition_result_error :: proc(
	result: ^LEVEL_PCG_BAKE_PARTITION_RESULT,
	message: string,
	allocator: mem.Allocator,
) {
	if len(result.message) > 0 do delete(result.message, allocator)
	result.message = strings.clone(message, allocator)
	result.ok = false
}

// level_pcg_partition_manifest_text serializes the deterministic runtime batch
// manifest. Bounds and paths are relative asset-root sources for streaming.
level_pcg_partition_manifest_text :: proc(
	stem: string,
	cell_size: f32,
	batches: []LEVEL_PCG_BAKE_BATCH,
	allocator := context.allocator,
) -> string {
	builder := strings.builder_make(allocator)
	strings.write_string(&builder, "bpcg version=1 stem=")
	strings.write_string(&builder, stem)
	strings.write_string(&builder, " cell_size=")
	strings.write_float(&builder, f64(cell_size), 'g', 6, 32)
	strings.write_byte(&builder, '\n')
	for &batch in batches {
		fmt.sbprintf(
			&builder,
			"batch ix=%d iz=%d points=%d vertices=%d triangles=%d model=%s mesh=%s min=%.3f,%.3f,%.3f max=%.3f,%.3f,%.3f\n",
			batch.ix, batch.iz, batch.point_count, batch.vertex_count, batch.triangle_count,
			batch.model_source, batch.mesh_source,
			batch.bounds.min.x, batch.bounds.min.y, batch.bounds.min.z,
			batch.bounds.max.x, batch.bounds.max.y, batch.bounds.max.z,
		)
	}
	return strings.to_string(builder)
}

// level_pcg_bake_partitioned groups `points` into XZ cells of `cell_size`,
// cooks each cell through the shared bake path and writes a `.bpcg` manifest.
@(private)
level_pcg_bake_partitioned :: proc(
	points: []LEVEL_PCG_POINT,
	assets: []LEVEL_PCG_ASSET,
	asset_root, models_dir, meshes_dir, stem, model_name: string,
	cell_size: f32,
	allocator := context.allocator,
) -> (result: LEVEL_PCG_BAKE_PARTITION_RESULT) {
	if len(points) == 0 {
		level_pcg_partition_result_error(&result, "no points to bake", allocator)
		return result
	}
	effective_cell := cell_size > 0 ? cell_size : f32(32)
	if len(models_dir) == 0 || len(meshes_dir) == 0 || len(stem) == 0 {
		level_pcg_partition_result_error(&result, "partitioned bake needs output directories and a stem", allocator)
		return result
	}
	for dir in ([]string{models_dir, meshes_dir}) {
		if err := os.make_directory_all(dir); err != nil {
			level_pcg_partition_result_error(&result, fmt.tprintf("could not create %s", dir), allocator)
			return result
		}
	}

	cell_indices := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, 16)
	defer delete(cell_indices)
	cells := make([dynamic]LEVEL_PCG_BAKE_PARTITION_CELL, 0, 16)
	defer delete(cells)
	groups := make([dynamic][dynamic]int, 0, 16)
	defer {
		for &group in groups do delete(group)
		delete(groups)
	}
	for point, index in points {
		key := LEVEL_PCG_BAKE_PARTITION_CELL {
			ix = i32(int(floor_f32(point.position.x / effective_cell))),
			iz = i32(int(floor_f32(point.position.z / effective_cell))),
		}
		group_index, exists := cell_indices[key]
		if !exists {
			group_index = len(cells)
			cell_indices[key] = group_index
			append(&cells, key)
			append(&groups, make([dynamic]int, 0, 4, allocator))
		}
		append(&groups[group_index], index)
	}
	slice.sort_by(cells[:], proc(a, b: LEVEL_PCG_BAKE_PARTITION_CELL) -> bool {
		if a.iz != b.iz do return a.iz < b.iz
		return a.ix < b.ix
	})
	// Rebuild group order to match the sorted cell order.
	ordered_groups := make([dynamic][dynamic]int, 0, len(cells), allocator)
	defer {
		for &group in ordered_groups do delete(group)
		delete(ordered_groups)
	}
	for cell in cells {
		source_group := cell_indices[cell]
		append(&ordered_groups, groups[source_group])
		groups[source_group] = {}
	}

	for cell, batch_index in cells {
		group := &ordered_groups[batch_index]
		batch_points := make([]LEVEL_PCG_POINT, len(group), allocator)
		defer delete(batch_points, allocator)
		for index, i in group do batch_points[i] = points[index]
		mesh_file := fmt.aprintf("%s_c%d_%d.bmesh", stem, cell.ix, cell.iz, allocator = allocator)
		model_file := fmt.aprintf("%s_c%d_%d.bmodel", stem, cell.ix, cell.iz, allocator = allocator)
		defer delete(mesh_file, allocator)
		defer delete(model_file, allocator)
		mesh_path, mesh_err := filepath.join({meshes_dir, mesh_file}, allocator)
		if mesh_err != nil {
			level_pcg_partition_result_error(&result, "could not build batch mesh path", allocator)
			return result
		}
		defer delete(mesh_path, allocator)
		model_path, model_err := filepath.join({models_dir, model_file}, allocator)
		if model_err != nil {
			level_pcg_partition_result_error(&result, "could not build batch model path", allocator)
			return result
		}
		defer delete(model_path, allocator)
		mesh_source := fmt.aprintf("pcg/meshes/%s", mesh_file, allocator = allocator)
		defer delete(mesh_source, allocator)
		model_source := fmt.aprintf("pcg/models/%s", model_file, allocator = allocator)
		defer delete(model_source, allocator)
		baked := level_pcg_bake_to_paths(
			batch_points, assets, asset_root, model_path, mesh_path, mesh_source, model_name, allocator,
		)
		defer level_pcg_bake_result_free(&baked, allocator)
		if !baked.ok {
			message := len(baked.message) > 0 ? baked.message : "batch bake failed"
			level_pcg_partition_result_error(&result, message, allocator)
			return result
		}
		bounds := mth.AABB{min = batch_points[0].position, max = batch_points[0].position}
		for point in batch_points {
			for axis in 0 ..< 3 {
				bounds.min[axis] = min(bounds.min[axis], point.position[axis])
				bounds.max[axis] = max(bounds.max[axis], point.position[axis])
			}
		}
		append(&result.batches, LEVEL_PCG_BAKE_BATCH {
			ix             = cell.ix,
			iz             = cell.iz,
			point_count    = len(batch_points),
			vertex_count   = baked.vertex_count,
			triangle_count = baked.triangle_count,
			bounds         = bounds,
			model_path     = strings.clone(model_path, allocator),
			mesh_path      = strings.clone(mesh_path, allocator),
			model_source   = strings.clone(model_source, allocator),
			mesh_source    = strings.clone(mesh_source, allocator),
		})
		result.point_count += len(batch_points)
	}

	manifest_file := fmt.aprintf("%s.bpcg", stem, allocator = allocator)
	defer delete(manifest_file, allocator)
	manifest_path, manifest_err := filepath.join({models_dir, manifest_file}, allocator)
	if manifest_err != nil {
		level_pcg_partition_result_error(&result, "could not build manifest path", allocator)
		return result
	}
	text := level_pcg_partition_manifest_text(stem, effective_cell, result.batches[:], allocator)
	defer delete(text, allocator)
	if err := os.write_entire_file(manifest_path, transmute([]byte)text); err != nil {
		delete(manifest_path, allocator)
		level_pcg_partition_result_error(&result, fmt.tprintf("could not write manifest: %v", err), allocator)
		return result
	}
	result.manifest_path = manifest_path
	result.ok = true
	result.message = strings.clone(
		fmt.tprintf(
			"Baked %d point(s) into %d cell batch(es) (%s)",
			result.point_count, len(result.batches), manifest_file,
		),
		allocator,
	)
	return result
}

LEVEL_PCG_RUNTIME_MANIFEST_VERSION :: 1

LEVEL_PCG_RUNTIME_BATCH :: struct {
	ix:             i32,
	iz:             i32,
	point_count:    int,
	vertex_count:   int,
	triangle_count: int,
	bounds:         mth.AABB,
	model_source:   string, // owned
	mesh_source:    string, // owned
}

LEVEL_PCG_RUNTIME_MANIFEST :: struct {
	version:   u32,
	stem:      string, // owned
	cell_size: f32,
	batches:   [dynamic]LEVEL_PCG_RUNTIME_BATCH,
}

level_pcg_runtime_manifest_free :: proc(
	manifest: ^LEVEL_PCG_RUNTIME_MANIFEST,
	allocator := context.allocator,
) {
	if manifest == nil do return
	if len(manifest.stem) > 0 do delete(manifest.stem, allocator)
	for &batch in manifest.batches {
		if len(batch.model_source) > 0 do delete(batch.model_source, allocator)
		if len(batch.mesh_source) > 0 do delete(batch.mesh_source, allocator)
	}
	if manifest.batches != nil do delete(manifest.batches)
	manifest^ = {}
}

@(private)
level_pcg_runtime_manifest_token_value :: proc(token, key: string) -> (string, bool) {
	if len(token) <= len(key) || !strings.has_prefix(token, key) do return "", false
	if token[len(key)] != '=' do return "", false
	return token[len(key) + 1:], true
}

@(private)
level_pcg_runtime_parse_vec3 :: proc(text: string) -> (value: [3]f32, ok: bool) {
	parts := strings.split(text, ",", context.temp_allocator)
	defer delete(parts, context.temp_allocator)
	if len(parts) != 3 do return value, false
	for i in 0 ..< 3 {
		parsed, parsed_ok := strconv.parse_f32(strings.trim_space(parts[i]))
		if !parsed_ok do return value, false
		value[i] = parsed
	}
	return value, true
}

// level_pcg_runtime_manifest_parse reads the text `.bpcg` manifest emitted by
// level_pcg_bake_partitioned so runtime/streaming code can enumerate baked cell
// batches without re-evaluating the graph.
level_pcg_runtime_manifest_parse :: proc(
	text: string,
	allocator := context.allocator,
) -> (manifest: LEVEL_PCG_RUNTIME_MANIFEST, ok: bool) {
	manifest.batches = make([dynamic]LEVEL_PCG_RUNTIME_BATCH, 0, 4, allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	defer delete(lines, context.temp_allocator)
	have_header := false
	for line in lines {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		tokens := strings.fields(trimmed, context.temp_allocator)
		defer delete(tokens, context.temp_allocator)
		if len(tokens) == 0 do continue
		if !have_header {
			if tokens[0] != "bpcg" {
				level_pcg_runtime_manifest_free(&manifest, allocator)
				return {}, false
			}
			manifest.version = 1
			header_ok := true
			for token in tokens[1:] {
				if value, found := level_pcg_runtime_manifest_token_value(token, "version"); found {
					parsed, parsed_ok := strconv.parse_u64(strings.trim_space(value), 10)
					if !parsed_ok || parsed == 0 || parsed > u64(LEVEL_PCG_RUNTIME_MANIFEST_VERSION) {
						header_ok = false
						break
					}
					manifest.version = u32(parsed)
				} else if value, found := level_pcg_runtime_manifest_token_value(token, "stem"); found {
					if len(manifest.stem) > 0 do delete(manifest.stem, allocator)
					manifest.stem = strings.clone(value, allocator)
				} else if value, found := level_pcg_runtime_manifest_token_value(token, "cell_size"); found {
					parsed, parsed_ok := strconv.parse_f32(strings.trim_space(value))
					if !parsed_ok || !(parsed > 0) {
						header_ok = false
						break
					}
					manifest.cell_size = parsed
				}
			}
			have_header = header_ok && manifest.version > 0 && manifest.cell_size > 0
			if !have_header {
				level_pcg_runtime_manifest_free(&manifest, allocator)
				return {}, false
			}
			continue
		}
		if tokens[0] != "batch" {
			level_pcg_runtime_manifest_free(&manifest, allocator)
			return {}, false
		}
		batch := LEVEL_PCG_RUNTIME_BATCH{}
		have_batch := false
		batch_ok := true
		for token in tokens[1:] {
			if value, found := level_pcg_runtime_manifest_token_value(token, "ix"); found {
				parsed, parsed_ok := strconv.parse_int(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.ix = i32(parsed)
				have_batch = true
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "iz"); found {
				parsed, parsed_ok := strconv.parse_int(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.iz = i32(parsed)
				have_batch = true
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "points"); found {
				parsed, parsed_ok := strconv.parse_int(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.point_count = int(parsed)
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "vertices"); found {
				parsed, parsed_ok := strconv.parse_int(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.vertex_count = int(parsed)
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "triangles"); found {
				parsed, parsed_ok := strconv.parse_int(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.triangle_count = int(parsed)
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "model"); found {
				if len(batch.model_source) > 0 do delete(batch.model_source, allocator)
				batch.model_source = strings.clone(value, allocator)
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "mesh"); found {
				if len(batch.mesh_source) > 0 do delete(batch.mesh_source, allocator)
				batch.mesh_source = strings.clone(value, allocator)
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "min"); found {
				parsed, parsed_ok := level_pcg_runtime_parse_vec3(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.bounds.min = parsed
			} else if value, found := level_pcg_runtime_manifest_token_value(token, "max"); found {
				parsed, parsed_ok := level_pcg_runtime_parse_vec3(strings.trim_space(value))
				if !parsed_ok { batch_ok = false; break }
				batch.bounds.max = parsed
			}
		}
		if !batch_ok || !have_batch || len(batch.model_source) == 0 || len(batch.mesh_source) == 0 {
			if len(batch.model_source) > 0 do delete(batch.model_source, allocator)
			if len(batch.mesh_source) > 0 do delete(batch.mesh_source, allocator)
			level_pcg_runtime_manifest_free(&manifest, allocator)
			return {}, false
		}
		append(&manifest.batches, batch)
	}
	if !have_header {
		level_pcg_runtime_manifest_free(&manifest, allocator)
		return {}, false
	}
	return manifest, true
}

level_pcg_runtime_manifest_load :: proc(
	path: string,
	allocator := context.allocator,
) -> (manifest: LEVEL_PCG_RUNTIME_MANIFEST, ok: bool) {
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	defer delete(data, context.temp_allocator)
	if read_err != nil || len(data) == 0 do return {}, false
	return level_pcg_runtime_manifest_parse(string(data), allocator)
}

// level_pcg_runtime_manifest_cell_for_position maps a world position to the
// deterministic XZ cell indices used by partitioned bake batches.
level_pcg_runtime_manifest_cell_for_position :: proc(
	manifest: ^LEVEL_PCG_RUNTIME_MANIFEST,
	position: [3]f32,
) -> (LEVEL_PCG_BAKE_PARTITION_CELL, bool) {
	if manifest == nil || !(manifest.cell_size > 0) do return {}, false
	return LEVEL_PCG_BAKE_PARTITION_CELL {
		ix = i32(int(floor_f32(position.x / manifest.cell_size))),
		iz = i32(int(floor_f32(position.z / manifest.cell_size))),
	}, true
}

level_pcg_runtime_manifest_find_batch :: proc(
	manifest: ^LEVEL_PCG_RUNTIME_MANIFEST,
	ix, iz: i32,
) -> (batch: ^LEVEL_PCG_RUNTIME_BATCH, index: int) {
	if manifest == nil do return nil, -1
	for &entry, i in manifest.batches {
		if entry.ix == ix && entry.iz == iz do return &entry, i
	}
	return nil, -1
}

// Entity-less runtime instance batches --------------------------------------------

// LEVEL_PCG_RUNTIME_INSTANCE is one flattened, entity-less placement record
// suitable for a GPU instance buffer or ECS batch component.
LEVEL_PCG_RUNTIME_INSTANCE :: struct {
	id:             CoreEditor.Level_Object_ID,
	position:       [3]f32,
	rotation:       quaternion128,
	scale:          [3]f32,
	density:        f32,
	seed:           u64,
	asset_slot:     u32,
	variant_id:     u32,
	variation_hash: u64,
	pipeline:       u16,
	layer:          u8,
	cell:           LEVEL_PCG_BAKE_PARTITION_CELL,
}

LEVEL_PCG_RUNTIME_INSTANCE_BATCH :: struct {
	cell:   LEVEL_PCG_BAKE_PARTITION_CELL,
	first:  int,
	count:  int,
	bounds: mth.AABB,
}

LEVEL_PCG_RUNTIME_INSTANCES :: struct {
	cell_size: f32,
	have_bounds: bool,
	bounds:      mth.AABB,
	instances:   [dynamic]LEVEL_PCG_RUNTIME_INSTANCE,
	batches:     [dynamic]LEVEL_PCG_RUNTIME_INSTANCE_BATCH,
	index:       map[LEVEL_PCG_BAKE_PARTITION_CELL]int,
	point_count: int,
}

level_pcg_runtime_instances_free :: proc(
	instances: ^LEVEL_PCG_RUNTIME_INSTANCES,
	allocator := context.allocator,
) {
	if instances == nil do return
	if instances.instances != nil do delete(instances.instances)
	if instances.batches != nil do delete(instances.batches)
	if instances.index != nil do delete(instances.index)
	instances^ = {}
}

// level_pcg_runtime_instances_build flattens points into deterministic per-cell
// instance batches ordered by cell (z then x) and original point order.
level_pcg_runtime_instances_build :: proc(
	points: []LEVEL_PCG_POINT,
	cell_size := f32(32),
	allocator := context.allocator,
) -> (result: LEVEL_PCG_RUNTIME_INSTANCES) {
	effective_cell := cell_size > 0 ? cell_size : f32(32)
	result.cell_size = effective_cell
	result.instances = make([dynamic]LEVEL_PCG_RUNTIME_INSTANCE, 0, len(points), allocator)
	result.batches = make([dynamic]LEVEL_PCG_RUNTIME_INSTANCE_BATCH, 0, 4, allocator)
	result.index = make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, 16)
	result.point_count = len(points)
	if len(points) == 0 do return

	cell_indices := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, 16)
	defer delete(cell_indices)
	cells := make([dynamic]LEVEL_PCG_BAKE_PARTITION_CELL, 0, 16)
	defer delete(cells)
	groups := make([dynamic][dynamic]int, 0, 16)
	defer {
		for &group in groups do delete(group)
		delete(groups)
	}
	for point, point_index in points {
		key := LEVEL_PCG_BAKE_PARTITION_CELL {
			ix = i32(int(floor_f32(point.position.x / effective_cell))),
			iz = i32(int(floor_f32(point.position.z / effective_cell))),
		}
		group_index, exists := cell_indices[key]
		if !exists {
			group_index = len(cells)
			cell_indices[key] = group_index
			append(&cells, key)
			append(&groups, make([dynamic]int, 0, 4, allocator))
		}
		append(&groups[group_index], point_index)
	}
	slice.sort_by(cells[:], proc(a, b: LEVEL_PCG_BAKE_PARTITION_CELL) -> bool {
		if a.iz != b.iz do return a.iz < b.iz
		return a.ix < b.ix
	})
	for cell in cells {
		group_index := cell_indices[cell]
		batch_index := len(result.batches)
		first := len(result.instances)
		bounds: mth.AABB
		for point_index in groups[group_index] {
			point := points[point_index]
			if point_index == groups[group_index][0] {
				bounds = mth.AABB{min = point.position, max = point.position}
			} else {
				for axis in 0 ..< 3 {
					bounds.min[axis] = min(bounds.min[axis], point.position[axis])
					bounds.max[axis] = max(bounds.max[axis], point.position[axis])
				}
			}
			append(&result.instances, LEVEL_PCG_RUNTIME_INSTANCE {
				id             = point.id,
				position       = point.position,
				rotation       = point.rotation,
				scale          = point.scale,
				density        = point.density,
				seed           = point.seed,
				asset_slot     = point.asset_slot,
				variant_id     = point.variant_id,
				variation_hash = point.variation_hash,
				pipeline       = point.pipeline,
				layer          = point.layer,
				cell           = cell,
			})
		}
		if len(result.instances) > first {
			result.index[cell] = batch_index
			append(&result.batches, LEVEL_PCG_RUNTIME_INSTANCE_BATCH {
				cell   = cell,
				first  = first,
				count  = len(result.instances) - first,
				bounds = bounds,
			})
			if !result.have_bounds {
				result.bounds = bounds
				result.have_bounds = true
			} else {
				for axis in 0 ..< 3 {
					result.bounds.min[axis] = min(result.bounds.min[axis], bounds.min[axis])
					result.bounds.max[axis] = max(result.bounds.max[axis], bounds.max[axis])
				}
			}
		}
	}
	return
}

level_pcg_runtime_instances_find_batch :: proc(
	instances: ^LEVEL_PCG_RUNTIME_INSTANCES,
	ix, iz: i32,
) -> (batch: ^LEVEL_PCG_RUNTIME_INSTANCE_BATCH, batch_index: int) {
	if instances == nil do return nil, -1
	cell := LEVEL_PCG_BAKE_PARTITION_CELL{ix, iz}
	found_index, found := instances.index[cell]
	if !found || found_index < 0 || found_index >= len(instances.batches) do return nil, -1
	return &instances.batches[found_index], found_index
}

level_pcg_runtime_instances_batch_at_position :: proc(
	instances: ^LEVEL_PCG_RUNTIME_INSTANCES,
	position: [3]f32,
) -> (batch: ^LEVEL_PCG_RUNTIME_INSTANCE_BATCH, batch_index: int) {
	if instances == nil || !(instances.cell_size > 0) do return nil, -1
	cell := level_pcg_spatial_cell_for_position(position, instances.cell_size)
	return level_pcg_runtime_instances_find_batch(instances, cell.ix, cell.iz)
}

@(private)
floor_f32 :: proc(value: f32) -> f32 {
	i := i32(value)
	if f32(i) > value do return f32(i - 1)
	return f32(i)
}
