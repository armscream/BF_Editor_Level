// Tiled terrain generation. A world larger than TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS
// cannot be held as a flat f32 field (heights + base + deltas), so it is sampled
// tile by tile straight into the .bmap TERRAIN_TILES section instead. The renderer
// pages that section, so this is the only path needed to author up to the .bmap
// tiled limit. Authoring tools that need a full field (sculpt/raycast/paint) stay
// disabled for these regions, exactly like a tiled map loaded from disk.
//
// The build runs on a MapDB worker thread (bounded RAM, progress reported) and the
// finished tiles are installed by the main thread, so generating a huge world
// never blocks the editor and never races the renderer or a save.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

// LEVEL_TILES_TMP_SEQ names each generated tile scratch file uniquely within a
// session so regenerating never reuses a path the renderer may still be reading.
@(private)
LEVEL_TILES_TMP_SEQ: u64

// LEVEL_TILED_SAMPLE is the height source a tiled build samples: either a node
// graph or a decoded heightmap image, plus the target grid. Ownership of `image`
// transfers to LEVEL_TILED_PENDING_VALUE at build start, and `graph` points at a
// heap snapshot of the live graph owned by the pending build (so the worker never
// reads the GUI model).
@(private)
LEVEL_TILED_SAMPLE :: struct {
	graph:        ^NG.Node_Graph, // non-nil = procedural graph source
	image:        ^image.Image,   // non-nil = heightmap image source
	curve:        LEVEL_TERRAIN_HEIGHT_CURVE,
	cells:        u32,
	cell_size:    f32,
	origin_x:     f32,
	origin_y:     f32,
	origin_z:     f32,
	height_scale: f32,
}

// LEVEL_TILED_PENDING is the in-flight generation the editor owns. It holds the
// sample state (stable address handed to MapDB), the source kept alive until the
// build finishes, and the metadata applied to the region on install.
@(private)
LEVEL_TILED_PENDING :: struct {
	active:  bool,
	discard: bool,
	sample:  LEVEL_TILED_SAMPLE,
	graph:   ^NG.Node_Graph, // owned snapshot (heap) when the source is a graph
	image:   ^image.Image, // owned until cleanup when set
	source:  string,       // owned
	material: string,      // owned carry
	material_graph: string, // owned carry
	region_name: string, // owned carry
	base_color: [4]f32,
	region_id: u64,
	method: LEVEL_TERRAIN_METHOD,
	auto_lod: bool,
	lod_distance: f32,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
	cells: u32,
	cell_size: f32,
	height_scale: f32,
	origin: [3]f32,
	tmp_path: string, // owned
	pct_last: int,
}

@(private)
LEVEL_TILED_PENDING_VALUE: LEVEL_TILED_PENDING

// level_tiled_graph_snapshot copies a live node graph into a standalone model on
// the heap. The worker samples only this copy, so the GUI thread may keep owning
// (and even mutate) the live model without racing the build.
@(private)
level_tiled_graph_snapshot :: proc(source: ^NG.Node_Graph) -> (^NG.Node_Graph, bool) {
	if source == nil do return nil, false
	text := NG.graph_save_snapshot(source)
	if len(text) == 0 do return nil, false
	defer delete(text)

	alloc := runtime.heap_allocator()
	saved := context
	context = runtime.default_context()
	context.allocator = alloc
	defer context = saved

	snap := new(NG.Node_Graph, alloc)
	NG.Graph_Defaults(snap)
	if !NG.Graph_Load_Into(snap, text, false) {
		NG.Graph_Free_Storage(snap)
		free(snap, alloc)
		return nil, false
	}
	return snap, true
}

@(private)
level_tiled_graph_free :: proc(graph: ^NG.Node_Graph) {
	if graph == nil do return
	alloc := runtime.heap_allocator()
	saved := context
	context = runtime.default_context()
	context.allocator = alloc
	defer context = saved
	NG.Graph_Free_Storage(graph)
	free(graph, alloc)
}

// level_terrain_tiles_tmp_path returns a fresh scratch path for the packed tile
// payload. The file lives in the OS temp directory and is owned by the pending
// build / region (deleted when the region is freed or regenerated).
@(private)
level_terrain_tiles_tmp_path :: proc(allocator := context.allocator) -> (string, bool) {
	dir, dir_err := os.temp_directory(allocator)
	if dir_err != nil {
		if len(dir) > 0 do delete(dir, allocator)
		return "", false
	}
	LEVEL_TILES_TMP_SEQ += 1
	name := fmt.tprintf("bifrost_terrain_tiles_%d.tiles", LEVEL_TILES_TMP_SEQ)
	path, join_err := filepath.join({dir, name}, allocator)
	delete(dir, allocator)
	if join_err != nil do return "", false
	return path, true
}

// level_terrain_tiled_sample is the Core.Terrain_Tile_Sample callback. It runs on
// the MapDB build worker, so it re-establishes the editor's thread context before
// evaluating the source. It fills one (axis)^2 block of absolute world-Y samples
// for the tile at authored cell (x0, z0) with spacing `step`, clamping the far
// edge to `cells` so every mip reproduces the authored grid exactly.
@(private)
level_terrain_tiled_sample :: proc(
	user: rawptr,
	cells: u32,
	x0, z0, step, axis: u32,
	out: [^]f32,
) -> bool {
	if user == nil || out == nil || cells == 0 do return false
	saved_context := context
	context = runtime.default_context()
	defer context = saved_context

	st := cast(^LEVEL_TILED_SAMPLE)user
	if st.graph == nil && st.image == nil do return false

	sides := int(cells)
	a := int(axis)
	stp := int(step)
	inv := 1 / f32(cells)
	for lz in 0 ..< a {
		wz_cell := min(int(z0) + lz * stp, sides)
		vz := f32(wz_cell) * inv
		for lx in 0 ..< a {
			wx_cell := min(int(x0) + lx * stp, sides)
			vx := f32(wx_cell) * inv

			value: f32
			if st.graph != nil {
				wx := st.origin_x + f32(wx_cell) * st.cell_size
				wz := st.origin_z + f32(wz_cell) * st.cell_size
				v, ok := level_graph_sample(st.graph, vx, vz, wx, wz)
				if !ok do return false
				value = v
			} else {
				bytes_per := st.image.depth / 8
				pixel_stride := st.image.channels * bytes_per
				value = level_image_sample(
					st.image.pixels[:], st.image.width, st.image.height,
					pixel_stride, bytes_per, vx, vz, st.curve,
				)
			}
			value = level_height_curve_value(st.curve, value)
			out[lz * a + lx] = st.origin_y + value * st.height_scale
		}
	}
	return true
}

// level_terrain_generate_tiled starts a background tiled generation for the active
// region. The current terrain stays visible until it finishes; `carry` material is
// captured so a regenerate preserves the look. Ownership of `sample.image`
// transfers here (it is destroyed when the build ends). Returns true when the
// build started.
@(private)
level_terrain_generate_tiled :: proc(
	cells: u32,
	cell_size, height_scale: f32,
	sample: LEVEL_TILED_SAMPLE,
	source: string,
	method: LEVEL_TERRAIN_METHOD,
	auto_lod: bool,
	lod_distance: f32,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
) -> bool {
	p := &LEVEL_TILED_PENDING_VALUE
	if p.active {
		level_log("terrain: a terrain generation is already running\n", reveal = true)
		return false
	}
	if !level_ensure_map() do return false

	tmp, tmp_ok := level_terrain_tiles_tmp_path(EXT.allocator)
	if !tmp_ok {
		level_log("terrain: could not create a tile scratch path\n", reveal = true)
		if sample.image != nil do image.destroy(sample.image, EXT.allocator)
		return false
	}

	span := f32(cells) * cell_size
	origin := [3]f32{-span * 0.5, 0, -span * 0.5}
	cur := &LEVEL_DOC_VALUE.terrain

	p^ = {}
	p.cells = cells
	p.cell_size = cell_size
	p.height_scale = height_scale
	p.origin = origin
	p.method = method
	p.auto_lod = auto_lod
	p.lod_distance = max(lod_distance, 0)
	p.curve = curve
	p.base_color = cur.base_color
	p.region_id = cur.region_id
	p.sample = sample
	p.sample.cells = cells
	p.sample.cell_size = cell_size
	p.sample.origin_x = origin.x
	p.sample.origin_y = origin.y
	p.sample.origin_z = origin.z
	p.sample.height_scale = height_scale
	p.sample.curve = curve
	p.image = sample.image
	if len(source) > 0 do p.source = strings.clone(source, EXT.allocator)
	if len(cur.material) > 0 do p.material = strings.clone(cur.material, EXT.allocator)
	if len(cur.material_graph) > 0 do p.material_graph = strings.clone(cur.material_graph, EXT.allocator)
	if len(cur.name) > 0 do p.region_name = strings.clone(cur.name, EXT.allocator)
	p.tmp_path = tmp
	p.pct_last = -1

	// Snapshot the live graph so the worker never reads the GUI model (which the
	// UI could still reallocate or edit).
	if sample.graph != nil {
		snap, snap_ok := level_tiled_graph_snapshot(sample.graph)
		if !snap_ok {
			level_log("terrain: could not snapshot the terrain graph\n", reveal = true)
			level_tiled_pending_free(false)
			return false
		}
		p.graph = snap
		p.sample.graph = snap
	}

	// Freeze the graph panel for the duration of the build so the visible graph
	// stays what is being generated.
	level_graph_set_frozen(true)

	if !Core.engine_mapdb_begin_terrain_tiles_build(
		cells, cell_size, height_scale, origin,
		level_terrain_tiled_sample, rawptr(&p.sample), p.tmp_path,
	) {
		level_log("terrain: could not start the tiled build\n", reveal = true)
		level_graph_set_frozen(false)
		level_tiled_pending_free(false)
		return false
	}

	p.active = true
	p.discard = false
	level_log(
		fmt.tprintf("terrain: generating %d x %d cells in the background...\n", cells, cells),
		reveal = true,
	)
	return true
}

// level_terrain_generation_step polls the background build, updates the progress
// readout, and on completion installs the terrain (or releases a failed/cancelled
// build). Runs every frame before the panel visibility gate.
@(private)
level_terrain_generation_step :: proc() {
	p := &LEVEL_TILED_PENDING_VALUE
	if !p.active do return

	prog: Core.Terrain_Build_Progress
	if !Core.engine_mapdb_terrain_tiles_build_progress(&prog) {
		level_graph_set_frozen(false)
		level_tiled_pending_free(false)
		return
	}

	if prog.status == .Running {
		pct := prog.tiles_total > 0 ? int(prog.tiles_done * 100 / prog.tiles_total) : 0
		if pct != p.pct_last {
			p.pct_last = pct
			level_set_text(
				LEVEL.terrain_status,
				fmt.tprintf(
					"Generating terrain... %d%% (%d/%d tiles)",
					pct, prog.tiles_done, prog.tiles_total,
				),
			)
		}
		return
	}

	// Terminal (Done / Failed / Cancelled / Idle): release the MapDB job, which
	// installs the tiles only when the build succeeded and was not discarded.
	// Stop this instance's build worker first: finish frees the document's previous
	// tiles, and the worker may still be reading them.
	if EXT.renderer != nil && EXT.renderer.terrain_mesh_clear_at != nil {
		EXT.renderer.terrain_mesh_clear_at(0)
	}
	LEVEL_MESH_REGION0_SOURCE = false
	installed := Core.engine_mapdb_finish_terrain_tiles_build()
	level_graph_set_frozen(false)
	if installed && !p.discard {
		level_terrain_install_tiled(p)
		level_tiled_pending_free(true)
	} else {
		if !p.discard && prog.status == .Failed {
			level_log("terrain: tiled generation failed\n", reveal = true)
		}
		level_tiled_pending_free(false)
	}
	LEVEL.terrain_status_key = ~u64(0)
}

// level_terrain_generation_active reports whether a background build is running.
level_terrain_generation_active :: #force_inline proc() -> bool {
	return LEVEL_TILED_PENDING_VALUE.active
}

// level_terrain_generation_cancel asks the running build to stop. The poll cleans
// up once the worker returns.
level_terrain_generation_cancel :: proc() {
	p := &LEVEL_TILED_PENDING_VALUE
	if !p.active do return
	p.discard = true
	Core.engine_mapdb_cancel_terrain_tiles_build()
	level_log("terrain: cancelling generation...\n", reveal = true)
}

// level_terrain_generation_discard drops a running build because the document is
// about to change. MapDB's release joins the worker, so this is a request; the
// poll frees the pending source on the next step.
level_terrain_generation_discard :: proc() {
	p := &LEVEL_TILED_PENDING_VALUE
	if !p.active do return
	p.discard = true
	Core.engine_mapdb_cancel_terrain_tiles_build()
}

// level_terrain_install_tiled replaces the active region with the finished tiled
// source. MapDB has already installed the tiles into the document by this point.
@(private)
level_terrain_install_tiled :: proc(p: ^LEVEL_TILED_PENDING) {
	terrain := &LEVEL_DOC_VALUE.terrain
	level_terrain_clear(terrain, EXT.allocator)
	terrain.cells = p.cells
	terrain.cell_size = p.cell_size
	terrain.height_scale = p.height_scale
	terrain.origin = p.origin
	terrain.source_tiled = true
	terrain.base_color = p.base_color
	terrain.method = p.method
	terrain.auto_lod = p.auto_lod
	terrain.lod_distance = p.lod_distance
	terrain.height_curve = p.curve
	terrain.region_id = p.region_id
	for &rule in terrain.surface_rules do rule = TERRAIN_SURFACE_RULE_DEFAULT
	terrain.revision += 1
	level_string_own(&terrain.tiles_tmp, p.tmp_path, EXT.allocator)
	level_touch_authoring()
	level_terrain_entity_ensure(terrain)
	if len(p.material) > 0 do level_terrain_set_material(terrain, p.material, p.base_color, EXT.allocator)
	if len(p.material_graph) > 0 {
		level_terrain_set_material_graph(terrain, p.material_graph, EXT.allocator)
	}
	if len(p.region_name) > 0 do level_string_own(&terrain.name, p.region_name, EXT.allocator)
	level_terrain_finish(terrain, p.source)
	LEVEL_DOC_VALUE.version += 1
	level_log(
		fmt.tprintf("terrain: generated %d x %d cells (tiled)\n", p.cells, p.cells),
		reveal = true,
	)
}

// level_tiled_pending_free releases the pending build's owned state. `transferred`
// means the scratch file now belongs to the region (its `tiles_tmp`), so it must
// not be removed here.
@(private)
level_tiled_pending_free :: proc(transferred: bool) {
	p := &LEVEL_TILED_PENDING_VALUE
	if p.graph != nil {
		level_tiled_graph_free(p.graph)
		p.graph = nil
	}
	if p.image != nil {
		image.destroy(p.image, EXT.allocator)
		p.image = nil
	}
	if len(p.source) > 0 do delete(p.source, EXT.allocator)
	if len(p.material) > 0 do delete(p.material, EXT.allocator)
	if len(p.material_graph) > 0 do delete(p.material_graph, EXT.allocator)
	if len(p.region_name) > 0 do delete(p.region_name, EXT.allocator)
	if len(p.tmp_path) > 0 {
		if !transferred do os.remove(p.tmp_path)
		delete(p.tmp_path, EXT.allocator)
	}
	p^ = {}
}
