// Level build pipeline: validate the open document, cook authored brushes to
// mesh/model and collision hulls, bake the nav grid, and write a deterministic
// manifest of every artifact under `levels/<level>/` in the asset root.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

import Core "../../Core"
import formats "../../Shared/Asset_Formats"
import cook "../../Tools/asset_cook"

LEVEL_BUILD_OPTIONS :: struct {
	output_root: string, // optional; empty resolves the project asset root
	level_name:  string, // optional; empty derives the name from the map path
	skip_brushes: bool,
	skip_nav:     bool,
}

LEVEL_BUILD_RESULT :: struct {
	ok:                  bool,
	message:             string, // owned
	output_dir:          string, // owned
	manifest_path:       string, // owned
	brush_mesh_path:     string, // owned
	brush_model_path:    string, // owned
	collider_path:       string, // owned
	nav_path:            string, // owned
	brush_count:         int,
	brush_vertex_count:  int,
	brush_triangle_count: int,
	collider_hull_count: int,
	nav_grid_width:      int,
	nav_grid_height:     int,
	nav_walkable_count:  int,
	artifact_count:      int,
	validation_errors:   int,
	validation_warnings: int,
}

level_build_result_free :: proc(
	result: ^LEVEL_BUILD_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	strings_to_free := [?]string{
		result.message,
		result.output_dir,
		result.manifest_path,
		result.brush_mesh_path,
		result.brush_model_path,
		result.collider_path,
		result.nav_path,
	}
	for value in strings_to_free {
		if len(value) > 0 do delete(value, allocator)
	}
	result^ = {}
}

LEVEL_BUILD_MANIFEST_MAGIC :: [4]u8{'B', 'B', 'L', 'D'}
LEVEL_BUILD_MANIFEST_VERSION :: u32(1) << 24

LEVEL_BUILD_SECTION_HEADER    :: u32(1)
LEVEL_BUILD_SECTION_ARTIFACTS :: u32(2)
LEVEL_BUILD_SECTION_STRINGS   :: u32(3)

LEVEL_BUILD_ARTIFACT_KIND :: enum u32 {
	Brush_Mesh  = 1,
	Brush_Model = 2,
	Collision   = 3,
	Nav         = 4,
}

LEVEL_BUILD_ARTIFACT :: struct {
	kind:      LEVEL_BUILD_ARTIFACT_KIND,
	path:      string, // relative to the build output directory
	byte_size: u64,
}

LEVEL_BUILD_MANIFEST_HEADER :: struct #packed {
	level_name_offset:    u32,
	artifact_count:       u32,
	brush_count:          u32,
	brush_vertex_count:   u32,
	brush_triangle_count: u32,
	collider_hull_count:  u32,
	nav_grid_width:       u32,
	nav_grid_height:      u32,
	nav_walkable_count:   u32,
	nav_cell_size:        f32,
	terrain_region_count: u32,
	entity_count:         u32,
	spline_count:         u32,
	prefab_count:         u32,
	socket_count:         u32,
	layer_count:          u32,
}

LEVEL_BUILD_ARTIFACT_RECORD :: struct #packed {
	kind:        u32,
	path_offset: u32,
	byte_size:   u64,
}

LEVEL_BUILD_MANIFEST :: struct {
	level_name:           string,
	brush_count:          int,
	brush_vertex_count:   int,
	brush_triangle_count: int,
	collider_hull_count:  int,
	nav_grid_width:       int,
	nav_grid_height:      int,
	nav_walkable_count:   int,
	nav_cell_size:        f32,
	terrain_region_count: int,
	entity_count:         int,
	spline_count:         int,
	prefab_count:         int,
	socket_count:         int,
	layer_count:          int,
	artifacts:            []LEVEL_BUILD_ARTIFACT,
}

@(private)
LEVEL_BUILD_STRING_TABLE :: struct {
	bytes:   [dynamic]u8,
	offsets: [dynamic]u32,
}

@(private)
level_build_string_table_init :: proc(table: ^LEVEL_BUILD_STRING_TABLE, allocator: mem.Allocator) {
	table.bytes = make([dynamic]u8, 0, 128, allocator)
	table.offsets = make([dynamic]u32, 0, 8, allocator)
	// Offset 0 is always the empty string.
	append(&table.bytes, 0)
	append(&table.offsets, 0)
}

@(private)
level_build_string_table_destroy :: proc(table: ^LEVEL_BUILD_STRING_TABLE, allocator: mem.Allocator) {
	delete(table.bytes)
	delete(table.offsets)
	table^ = {}
}

@(private)
level_build_string_table_add :: proc(table: ^LEVEL_BUILD_STRING_TABLE, value: string) -> u32 {
	for offset, i in table.offsets {
		next := len(table.bytes)
		if i + 1 < len(table.offsets) do next = int(table.offsets[i + 1])
		if next - int(offset) == len(value) && string(table.bytes[offset:next]) == value {
			return offset
		}
	}
	offset := u32(len(table.bytes))
	append(&table.bytes, value)
	append(&table.bytes, 0)
	append(&table.offsets, offset)
	return offset
}

@(private)
level_build_fail :: proc(result: ^LEVEL_BUILD_RESULT, message: string, allocator: mem.Allocator) {
	if result == nil do return
	result.ok = false
	level_string_own(&result.message, message, allocator)
}

@(private)
level_build_sanitize_name :: proc(text: string, allocator: mem.Allocator) -> string {
	trimmed := strings.trim_space(text)
	builder: strings.Builder
	strings.builder_init(&builder, 0, max(len(trimmed), 8), allocator)
	wrote := false
	for r in trimmed {
		valid := r <= 127 && ((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '_' || r == '-')
		if valid {
			strings.write_byte(&builder, u8(r))
			wrote = true
		} else {
			strings.write_byte(&builder, '_')
		}
	}
	if !wrote do strings.write_string(&builder, "level")
	return strings.to_string(builder)
}

@(private)
level_build_file_size :: proc(path: string, allocator: mem.Allocator) -> (u64, bool) {
	info, stat_error := os.stat(path, allocator)
	if stat_error != nil do return 0, false
	defer os.file_info_delete(info, allocator)
	if info.size < 0 do return 0, false
	return u64(info.size), true
}

@(private)
level_build_count_entities :: proc() -> int {
	svc := EXT.mapdb
	if svc == nil || svc.roots == nil || svc.children == nil || svc.get_entity == nil do return 0
	if svc.has_map != nil && !svc.has_map() do return 0
	root_count := svc.roots(nil, 0)
	if root_count == 0 do return 0
	roots := make([]u32, root_count, context.temp_allocator)
	filled := svc.roots(raw_data(roots), u32(len(roots)))
	if filled < u32(len(roots)) do roots = roots[:filled]

	stack := make([dynamic]u32, 0, 64, context.temp_allocator)
	defer delete(stack)
	append(&stack, ..roots)
	visited := 0
	for len(stack) > 0 && visited < 8192 {
		entity := pop(&stack)
		visited += 1
		info: Core.Map_DB_Entity_Info
		if svc.get_entity(entity, &info).error != .None do continue
		child_count := svc.children(entity, nil, 0)
		if child_count == 0 do continue
		children := make([]u32, min(child_count, u32(1024)), context.temp_allocator)
		filled_children := svc.children(entity, raw_data(children), u32(len(children)))
		if filled_children < u32(len(children)) do children = children[:filled_children]
		append(&stack, ..children)
	}
	return visited
}

@(private)
level_build_terrain_region_count :: proc() -> int {
	count := 0
	for i in 0 ..< level_terrain_region_count() {
		region := level_terrain_region_at(i)
		if region != nil && (region.cells > 0 || region.source_tiled) do count += 1
	}
	return count
}

@(private)
level_build_manifest_write :: proc(
	path: string,
	manifest: ^LEVEL_BUILD_MANIFEST,
	allocator: mem.Allocator,
) -> bool {
	if len(path) == 0 || manifest == nil do return false
	table: LEVEL_BUILD_STRING_TABLE
	level_build_string_table_init(&table, allocator)
	defer level_build_string_table_destroy(&table, allocator)

	records := make([]LEVEL_BUILD_ARTIFACT_RECORD, len(manifest.artifacts), allocator)
	defer delete(records, allocator)
	for artifact, index in manifest.artifacts {
		records[index] = LEVEL_BUILD_ARTIFACT_RECORD {
			kind        = u32(artifact.kind),
			path_offset = level_build_string_table_add(&table, artifact.path),
			byte_size   = artifact.byte_size,
		}
	}
	header := LEVEL_BUILD_MANIFEST_HEADER {
		level_name_offset    = level_build_string_table_add(&table, manifest.level_name),
		artifact_count       = u32(len(records)),
		brush_count          = u32(max(manifest.brush_count, 0)),
		brush_vertex_count   = u32(max(manifest.brush_vertex_count, 0)),
		brush_triangle_count = u32(max(manifest.brush_triangle_count, 0)),
		collider_hull_count  = u32(max(manifest.collider_hull_count, 0)),
		nav_grid_width       = u32(max(manifest.nav_grid_width, 0)),
		nav_grid_height      = u32(max(manifest.nav_grid_height, 0)),
		nav_walkable_count   = u32(max(manifest.nav_walkable_count, 0)),
		nav_cell_size        = manifest.nav_cell_size,
		terrain_region_count = u32(max(manifest.terrain_region_count, 0)),
		entity_count         = u32(max(manifest.entity_count, 0)),
		spline_count         = u32(max(manifest.spline_count, 0)),
		prefab_count         = u32(max(manifest.prefab_count, 0)),
		socket_count         = u32(max(manifest.socket_count, 0)),
		layer_count          = u32(max(manifest.layer_count, 0)),
	}
	header_array := [1]LEVEL_BUILD_MANIFEST_HEADER{header}
	sections := [?]formats.Container_Section_Data {
		{id = LEVEL_BUILD_SECTION_HEADER, data = mem.slice_to_bytes(header_array[:])},
		{id = LEVEL_BUILD_SECTION_ARTIFACTS, data = mem.slice_to_bytes(records)},
		{id = LEVEL_BUILD_SECTION_STRINGS, data = table.bytes[:]},
	}
	return formats.container_write_file(
		path,
		LEVEL_BUILD_MANIFEST_MAGIC,
		LEVEL_BUILD_MANIFEST_VERSION,
		0,
		sections[:],
		allocator,
	)
}

// level_build_document builds the open level: validation must pass with no
// errors, visible brushes become a cooked mesh/model and `.bcol` colliders, the
// active terrain produces a `.bnav` grid, and every output is recorded in the
// deterministic `level.bbuild` manifest.
level_build_document :: proc(
	options := LEVEL_BUILD_OPTIONS{},
	allocator := context.allocator,
) -> LEVEL_BUILD_RESULT {
	result: LEVEL_BUILD_RESULT
	old_allocator := context.allocator
	context.allocator = allocator
	defer context.allocator = old_allocator

	if !level_doc_open() {
		level_build_fail(&result, "no level open", allocator)
		return result
	}

	validation := level_validate_document(allocator)
	defer level_validation_result_free(&validation, allocator)
	result.validation_errors = validation.error_count
	result.validation_warnings = validation.warning_count
	if validation.error_count > 0 {
		level_build_fail(
			&result,
			fmt.tprintf("validation failed with %d error(s)", validation.error_count),
			allocator,
		)
		return result
	}

	name_source := options.level_name
	if len(strings.trim_space(name_source)) == 0 {
		name_source = filepath.stem(filepath.base(LEVEL_DOC_VALUE.path))
	}
	name := level_build_sanitize_name(name_source, allocator)
	defer delete(name, allocator)

	root: string
	root_ok: bool
	if len(options.output_root) > 0 {
		root = strings.clone(options.output_root, allocator)
		root_ok = true
	} else {
		root, root_ok = level_asset_output_root(allocator)
	}
	if !root_ok || len(root) == 0 {
		if root_ok && len(root) == 0 do delete(root, allocator)
		level_build_fail(&result, "could not resolve the asset output root", allocator)
		return result
	}
	defer delete(root, allocator)

	output_dir, join_error := filepath.join({root, "levels", name}, allocator)
	if join_error != nil {
		level_build_fail(&result, "could not resolve the build output directory", allocator)
		return result
	}
	defer delete(output_dir, allocator)
	if mkdir_error := os.make_directory_all(output_dir); mkdir_error != nil {
		level_build_fail(
			&result,
			fmt.tprintf("could not create build directory %s", output_dir),
			allocator,
		)
		return result
	}
	level_string_own(&result.output_dir, output_dir, allocator)

	visible_brushes := make([dynamic]LEVEL_BRUSH, 0, len(LEVEL_DOC_VALUE.surface.brushes), allocator)
	defer delete(visible_brushes)
	for &brush in LEVEL_DOC_VALUE.surface.brushes {
		if brush.hidden do continue
		if !level_layer_object_visible(brush.id) do continue
		append(&visible_brushes, brush)
	}

	artifacts: [4]LEVEL_BUILD_ARTIFACT
	artifact_count := 0

	if !options.skip_brushes && len(visible_brushes) > 0 {
		mesh_path, mesh_join_error := filepath.join({output_dir, "brushes.bmesh"}, allocator)
		if mesh_join_error != nil {
			level_build_fail(&result, "could not resolve the primitive mesh path", allocator)
			return result
		}
		defer delete(mesh_path, allocator)
		model_path, model_join_error := filepath.join({output_dir, "brushes.bmodel"}, allocator)
		if model_join_error != nil {
			level_build_fail(&result, "could not resolve the primitive model path", allocator)
			return result
		}
		defer delete(model_path, allocator)
		collider_path, collider_join_error := filepath.join({output_dir, "collisions.bcol"}, allocator)
		if collider_join_error != nil {
			level_build_fail(&result, "could not resolve the collision path", allocator)
			return result
		}
		defer delete(collider_path, allocator)

		mesh_source := fmt.aprintf("levels/%s/brushes.bmesh", name, allocator = allocator)
		defer delete(mesh_source, allocator)
		bake := level_brush_bake(
			visible_brushes[:], mesh_path, model_path, collider_path,
			name, mesh_source, allocator,
		)
		defer level_brush_bake_result_free(&bake, allocator)
		if !bake.ok {
			level_build_fail(&result, fmt.tprintf("primitive bake failed: %s", bake.message), allocator)
			return result
		}
		result.brush_count = len(visible_brushes)
		result.brush_vertex_count = bake.vertex_count
		result.brush_triangle_count = bake.triangle_count
		result.collider_hull_count = bake.hull_count
		level_string_own(&result.brush_mesh_path, mesh_path, allocator)
		level_string_own(&result.brush_model_path, model_path, allocator)
		level_string_own(&result.collider_path, collider_path, allocator)

		entries := [?]struct {
			path:     string,
			kind:     LEVEL_BUILD_ARTIFACT_KIND,
			relative: string,
		}{
			{mesh_path, .Brush_Mesh, "brushes.bmesh"},
			{model_path, .Brush_Model, "brushes.bmodel"},
			{collider_path, .Collision, "collisions.bcol"},
		}
		for entry in entries {
			size, size_ok := level_build_file_size(entry.path, allocator)
			if !size_ok {
				level_build_fail(&result, fmt.tprintf("could not stat %s", entry.path), allocator)
				return result
			}
			artifacts[artifact_count] = LEVEL_BUILD_ARTIFACT{
				kind = entry.kind, path = entry.relative, byte_size = size,
			}
			artifact_count += 1
		}
	}

	nav_cell_size: f32
	if !options.skip_nav {
		header, cells, nav_error := level_nav_bake(
			&LEVEL_DOC_VALUE.terrain, visible_brushes[:], allocator,
		)
		defer if cells != nil do delete(cells, allocator)
		if len(nav_error) > 0 {
			level_build_fail(&result, nav_error, allocator)
			return result
		}
		if cells != nil {
			nav_path, nav_join_error := filepath.join({output_dir, "nav.bnav"}, allocator)
			if nav_join_error != nil {
				level_build_fail(&result, "could not resolve the nav output path", allocator)
				return result
			}
			defer delete(nav_path, allocator)
			write := cook.cook_write_bnav(nav_path, cook.Cook_Nav_Grid{header = header, cells = cells})
			if !write.ok {
				level_build_fail(
					&result, fmt.tprintf("nav bake failed: %s", write.message), allocator,
				)
				return result
			}
			result.nav_grid_width = int(header.grid_width)
			result.nav_grid_height = int(header.grid_height)
			result.nav_walkable_count = int(header.walkable_count)
			nav_cell_size = header.cell_size
			level_string_own(&result.nav_path, nav_path, allocator)

			size, size_ok := level_build_file_size(nav_path, allocator)
			if !size_ok {
				level_build_fail(&result, fmt.tprintf("could not stat %s", nav_path), allocator)
				return result
			}
			artifacts[artifact_count] = LEVEL_BUILD_ARTIFACT{
				kind = .Nav, path = "nav.bnav", byte_size = size,
			}
			artifact_count += 1
		}
	}

	manifest_path, manifest_join_error := filepath.join({output_dir, "level.bbuild"}, allocator)
	if manifest_join_error != nil {
		level_build_fail(&result, "could not resolve the build manifest path", allocator)
		return result
	}
	defer delete(manifest_path, allocator)
	manifest := LEVEL_BUILD_MANIFEST {
		level_name           = name,
		brush_count          = result.brush_count,
		brush_vertex_count   = result.brush_vertex_count,
		brush_triangle_count = result.brush_triangle_count,
		collider_hull_count  = result.collider_hull_count,
		nav_grid_width       = result.nav_grid_width,
		nav_grid_height      = result.nav_grid_height,
		nav_walkable_count   = result.nav_walkable_count,
		nav_cell_size        = nav_cell_size,
		terrain_region_count = level_build_terrain_region_count(),
		entity_count         = level_build_count_entities(),
		spline_count         = len(LEVEL_DOC_VALUE.splines),
		prefab_count         = len(LEVEL_DOC_VALUE.prefabs),
		socket_count         = len(LEVEL_DOC_VALUE.sockets),
		layer_count          = len(LEVEL_DOC_VALUE.layers),
		artifacts            = artifacts[:artifact_count],
	}
	if !level_build_manifest_write(manifest_path, &manifest, allocator) {
		level_build_fail(
			&result,
			fmt.tprintf("could not write build manifest %s", manifest_path),
			allocator,
		)
		return result
	}
	result.artifact_count = artifact_count
	result.ok = true
	level_string_own(&result.manifest_path, manifest_path, allocator)
	level_string_own(
		&result.message,
		fmt.tprintf(
			"built %d artifact(s) for %s", artifact_count, name,
		),
		allocator,
	)
	return result
}
