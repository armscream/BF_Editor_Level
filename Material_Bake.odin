// Engine/src/Extensions/BF_Editor_Level/Material_Bake.odin
//
// Rebakes a saved Material `.bgraph` into the shared `materials/materials.bmat`
// container and asks the renderer to refresh the material slots in place. This
// is the bridge between the editable graph and the flat material data the
// geometry shaders still consume.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import formats "../../Shared/Asset_Formats"

@(private)
level_material_file_bake_roots :: proc(
	allocator := context.temp_allocator,
) -> (canonical, live: string, ok: bool) {
	ps := EXT.settings
	asset_root := "import"
	if ps != nil && len(ps.asset_root) > 0 do asset_root = ps.asset_root

	canonical = ""
	if filepath.is_abs(asset_root) {
		canonical = strings.clone(asset_root, allocator)
	} else if root, root_ok := level_project_root(allocator); root_ok {
		defer delete(root, allocator)
		if joined, join_err := filepath.join({root, asset_root}, allocator); join_err == nil {
			canonical = joined
		}
	}

	live = ""
	if ps != nil && len(ps.asset_root_absolute) > 0 {
		live = strings.clone(ps.asset_root_absolute, allocator)
	}
	if len(live) == 0 {
		if len(canonical) == 0 do return "", "", false
		live = strings.clone(canonical, allocator)
	}
	if len(canonical) == 0 || (!os.is_directory(canonical) && !level_material_same_path(canonical, live)) {
		if len(canonical) > 0 do delete(canonical, allocator)
		canonical = strings.clone(live, allocator)
	}
	return canonical, live, true
}

@(private)
level_material_file_bmat_path :: proc(
	asset_root: string,
	allocator := context.temp_allocator,
) -> string {
	path, err := filepath.join({asset_root, "materials", "materials.bmat"}, allocator)
	if err != nil do return ""
	return path
}

// level_material_file_bake_apply reads the saved graph, bakes its PBR output
// into the flat material record, upserts it into `materials.bmat`, and queues a
// renderer material reload so bound meshes pick up the change next frame.
@(private)
level_material_file_bake_apply :: proc(graph_path: string) -> bool {
	if len(graph_path) == 0 do return false
	data, read_err := os.read_entire_file(graph_path, EXT.allocator)
	if read_err != nil {
		level_material_file_set_status("Bake failed: the saved graph could not be read.")
		level_log(
			fmt.tprintf("material graph: could not read %s for baking\n", graph_path),
			reveal = true,
		)
		return false
	}
	defer delete(data, EXT.allocator)

	fallback_name := strings.trim_space(filepath.stem(filepath.base(graph_path)))
	bake := formats.material_graph_bake_text(string(data), fallback_name, EXT.allocator)
	defer formats.material_graph_bake_destroy(&bake, EXT.allocator)
	if !bake.ok {
		level_material_file_set_status(fmt.tprintf("Bake failed: %s", bake.message))
		level_log(
			fmt.tprintf("material graph: bake failed: %s\n", bake.message),
			reveal = true,
		)
		return false
	}

	input := formats.bmat_material_input_from_graph_source(&bake.source)
	canonical, live, roots_ok := level_material_file_bake_roots(context.temp_allocator)
	if !roots_ok {
		level_material_file_set_status("Bake: the asset root is unavailable.")
		level_log("material graph: could not resolve the asset root\n", reveal = true)
		return false
	}

	canonical_bmat := level_material_file_bmat_path(canonical, context.temp_allocator)
	if len(canonical_bmat) == 0 ||
	   !formats.bmat_file_upsert_material(canonical_bmat, input, EXT.allocator) {
		level_material_file_set_status("Bake: materials.bmat could not be written.")
		level_log(
			fmt.tprintf("material graph: could not update %s\n", canonical_bmat),
			reveal = true,
		)
		return false
	}

	mirror_failed := false
	if !level_material_same_path(canonical, live) {
		live_bmat := level_material_file_bmat_path(live, context.temp_allocator)
		if len(live_bmat) == 0 ||
		   !formats.bmat_file_upsert_material(live_bmat, input, EXT.allocator) {
			mirror_failed = true
			level_log(
				fmt.tprintf("material graph: could not mirror materials.bmat into %s\n", live_bmat),
				reveal = true,
			)
		}
	}

	reloaded := false
	if EXT.renderer != nil && EXT.renderer.reload_material != nil {
		source := "materials/materials.bmat"
		reloaded = EXT.renderer.reload_material(raw_data(source), u32(len(source)))
	}
	if mirror_failed {
		level_material_file_set_status(
			"Baked the material, but the live asset copy could not be updated.",
		)
		return true
	}
	if !reloaded {
		level_material_file_set_status(
			fmt.tprintf("Applied %s to materials.bmat; the renderer did not queue a reload.", bake.source.name),
		)
		level_log(
			fmt.tprintf("material graph: rebaked %s; renderer material reload unavailable\n", bake.source.name),
			reveal = true,
		)
		return true
	}
	level_material_file_set_status(fmt.tprintf("Applied %s to materials.bmat.", bake.source.name))
	level_log(fmt.tprintf("material graph: rebaked %s into materials.bmat\n", bake.source.name))
	return true
}
