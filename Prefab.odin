// Editor-only `.bprefab` authoring prefabs. A prefab is a small entity subtree
// with stable node IDs, model references (Asset_ID plus the persistent source),
// lights and nested prefab references, plus sparse per-node overrides.
//
// The file uses the shared asset container envelope and the same writer/reader
// helpers as `.blevel`. Instantiation flattens the subtree (expanding nested
// prefabs, detecting cycles and applying overrides) and then creates ordinary
// MapDB entities through a caller-supplied spawn callback, so "unpack" is the
// same operation used to place a prefab instance.
package BF_Editor_Level

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strings"

import Core "../../Core"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

PREFAB_FILE_MAGIC :: [4]u8{'B', 'P', 'R', 'E'}
PREFAB_FILE_VERSION_MAJOR :: u32(1)
PREFAB_FILE_VERSION :: u32(PREFAB_FILE_VERSION_MAJOR << 24)

PREFAB_SECTION_DOC       :: u32(1)
PREFAB_SECTION_NODES     :: u32(2)
PREFAB_SECTION_OVERRIDES :: u32(3)
// Additive physics authoring section (node headers + flat shape/point arrays).
PREFAB_SECTION_PHYSICS   :: u32(4)

PREFAB_SCHEMA_VERSION :: u32(1)
PREFAB_NODE_ROOT :: u32(0xFFFF_FFFF)
PREFAB_MAX_NODES :: u32(1 << 16)
PREFAB_MAX_OVERRIDES :: u32(1 << 16)
PREFAB_MAX_DEPTH :: 32
PREFAB_MAX_PHYSICS_SHAPES :: u32(1 << 16)
PREFAB_MAX_PHYSICS_POINTS :: u32(1 << 20)

PREFAB_NODE_KIND :: enum u8 {
	Node,
	Mesh,
	Light,
	Prefab_Ref,
}

PREFAB_NODE :: struct {
	id:            u128,
	parent:        u32, // index into the prefab's node list, or PREFAB_NODE_ROOT
	kind:          PREFAB_NODE_KIND,
	name:          string, // owned
	has_transform: bool,
	transform:     Core.Map_DB_Transform,
	// asset_id is session metadata; asset_source is the persistent identity.
	asset_id:      Core.Asset_ID,
	asset_source:  string, // owned
	has_bounds:    bool,
	bounds:        mth.AABB,
	prefab_source: string, // owned; nested prefab path, relative to this file
	has_light:     bool,
	light:         Core.Map_DB_Light,
	has_physics:   bool,
	physics:       Core.Map_DB_Physics,
}

PREFAB_OVERRIDE_KIND :: enum u8 {
	Transform,
	Name,
	Asset,
	Bounds,
	Light,
}

PREFAB_OVERRIDE :: struct {
	node_id:       u128,
	kind:          PREFAB_OVERRIDE_KIND,
	has_transform: bool,
	transform:     Core.Map_DB_Transform,
	name:          string, // owned
	has_asset:     bool,
	asset_id:      Core.Asset_ID,
	asset_source:  string, // owned
	has_bounds:    bool,
	bounds:        mth.AABB,
	has_light:     bool,
	light:         Core.Map_DB_Light,
}

PREFAB :: struct {
	id:           u128,
	name:         string, // owned
	next_node_id: u64,
	nodes:        [dynamic]PREFAB_NODE,
	overrides:    [dynamic]PREFAB_OVERRIDE,
	// Flat physics authoring arrays referenced by node headers.
	physics_shapes: [dynamic]Core.Map_DB_Physics_Shape,
	physics_points: [dynamic][3]f32,
	allocator:    runtime.Allocator,
}

PREFAB_ERROR :: enum u8 {
	None,
	Invalid_Argument,
	Bad_File,
	Cycle,
	Depth,
	Missing_Nested,
	Spawn_Failed,
}

// Prefab_Spawn creates one entity and returns its index. `desc` borrows its
// strings for the call only. Prefab_Spawn_Via_Mapdb is the unpack path.
PREFAB_SPAWN :: proc(user: rawptr, desc: Core.Map_DB_Entity_Desc) -> (Core.Map_DB_Service_Result, u32)

PREFAB_SPAWN_VIA_MAPDB :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	_ = user
	return Core.engine_mapdb_add_entity(desc)
}

// A flattened node is one entity to create, before entity indices exist.
// parent_slot >= 0 indexes the flattened list; PREFAB_PARENT_INSTANCE means the
// caller's instance entity; PREFAB_PARENT_NONE means a root.
PREFAB_PARENT_INSTANCE :: i32(-1)
PREFAB_PARENT_NONE :: i32(-2)

PREFAB_FLAT_NODE :: struct {
	name:          string, // borrowed from the prefab(s) alive during unpack
	parent_slot:   i32,
	kind:          PREFAB_NODE_KIND,
	has_transform: bool,
	transform:     Core.Map_DB_Transform,
	asset_id:      Core.Asset_ID,
	asset_source:  string, // borrowed
	has_bounds:    bool,
	bounds:        mth.AABB,
	has_light:     bool,
	light:         Core.Map_DB_Light,
	has_physics:   bool,
	physics:       Core.Map_DB_Physics,
	// Borrowed from the prefab(s) alive during unpack.
	physics_shapes: []Core.Map_DB_Physics_Shape,
	physics_points: [][3]f32,
}

@(private)
PREFAB_FLATTEN_CONTEXT :: struct {
	flat:      ^[dynamic]PREFAB_FLAT_NODE,
	loaded:    ^[dynamic]^PREFAB,
	stack:     ^[dynamic]string,
	allocator: runtime.Allocator,
}

	prefab_create :: proc(name: string, allocator := context.allocator) -> PREFAB {
	return PREFAB {
		id = u128(level_id_next()),
		name = strings.clone(name, allocator),
		next_node_id = 1,
		nodes = make([dynamic]PREFAB_NODE, 0, 8, allocator),
		overrides = make([dynamic]PREFAB_OVERRIDE, 0, 4, allocator),
		physics_shapes = make([dynamic]Core.Map_DB_Physics_Shape, 0, 4, allocator),
		physics_points = make([dynamic][3]f32, 0, 4, allocator),
		allocator = allocator,
	}
}

@(private)
prefab_node_destroy :: proc(node: ^PREFAB_NODE, allocator: runtime.Allocator) {
	if len(node.name) > 0 do delete(node.name, allocator)
	if len(node.asset_source) > 0 do delete(node.asset_source, allocator)
	if len(node.prefab_source) > 0 do delete(node.prefab_source, allocator)
	node^ = {}
}

@(private)
prefab_override_free :: proc(override: ^PREFAB_OVERRIDE, allocator: runtime.Allocator) {
	if override == nil do return
	if len(override.name) > 0 do delete(override.name, allocator)
	if len(override.asset_source) > 0 do delete(override.asset_source, allocator)
	override^ = {}
}

@(private)
prefab_override_clone :: proc(src: ^PREFAB_OVERRIDE, allocator: runtime.Allocator) -> PREFAB_OVERRIDE {
	out := src^
	out.name = ""
	out.asset_source = ""
	if len(src.name) > 0 do out.name = strings.clone(src.name, allocator)
	if len(src.asset_source) > 0 do out.asset_source = strings.clone(src.asset_source, allocator)
	return out
}

@(private)
prefab_override_assign :: proc(
	dst: ^PREFAB_OVERRIDE,
	src: ^PREFAB_OVERRIDE,
	allocator: runtime.Allocator,
) {
	prefab_override_free(dst, allocator)
	dst^ = prefab_override_clone(src, allocator)
}

@(private)
prefab_override_equal :: proc(a, b: ^PREFAB_OVERRIDE) -> bool {
	if a == nil || b == nil do return a == b
	if a.node_id != b.node_id || a.kind != b.kind do return false
	if a.name != b.name || a.asset_source != b.asset_source do return false
	if a.has_transform != b.has_transform || a.has_asset != b.has_asset ||
	   a.has_bounds != b.has_bounds || a.has_light != b.has_light {
		return false
	}
	if a.has_transform {
		if !level_prefab_transform_equal(a.transform, b.transform) do return false
	}
	if a.has_asset {
		if a.asset_id != b.asset_id || a.asset_source != b.asset_source do return false
	}
	if a.has_bounds {
		if a.bounds != b.bounds do return false
	}
	if a.has_light {
		if a.light != b.light do return false
	}
	return true
}

@(private)
prefab_apply_override :: proc(prefab: ^PREFAB, src: ^PREFAB_OVERRIDE) -> bool {
	if prefab == nil || src == nil do return false
	for &override in prefab.overrides {
		if override.node_id == src.node_id && override.kind == src.kind {
			prefab_override_assign(&override, src, prefab.allocator)
			return true
		}
	}
	if len(prefab.overrides) >= int(PREFAB_MAX_OVERRIDES) do return false
	append(&prefab.overrides, prefab_override_clone(src, prefab.allocator))
	return true
}

@(private)
prefab_destroy :: proc(prefab: ^PREFAB) {
	if prefab == nil do return
	allocator := prefab.allocator
	if len(prefab.name) > 0 do delete(prefab.name, allocator)
	for &node in prefab.nodes do prefab_node_destroy(&node, allocator)
	for &override in prefab.overrides do prefab_override_free(&override, allocator)
	delete(prefab.nodes)
	delete(prefab.overrides)
	delete(prefab.physics_shapes)
	delete(prefab.physics_points)
	prefab^ = {}
}

@(private)
prefab_ensure_physics_arrays :: proc(prefab: ^PREFAB) {
	if prefab.physics_shapes == nil {
		prefab.physics_shapes = make([dynamic]Core.Map_DB_Physics_Shape, 0, 4, prefab.allocator)
	}
	if prefab.physics_points == nil {
		prefab.physics_points = make([dynamic][3]f32, 0, 4, prefab.allocator)
	}
}

// prefab_node_set_physics stores a node's physics authoring header and copies
// its shapes/points into the prefab's flat arrays.
prefab_node_set_physics :: proc(
	prefab: ^PREFAB,
	node_index: int,
	physics: Core.Map_DB_Physics,
	shapes: []Core.Map_DB_Physics_Shape = nil,
	points: [][3]f32 = nil,
) -> bool {
	if prefab == nil || node_index < 0 || node_index >= len(prefab.nodes) do return false
	if len(shapes) > Core.PHYSICS_MAX_SHAPES_PER_BODY do return false
	prefab_ensure_physics_arrays(prefab)
	header := physics
	if len(shapes) > 0 {
		for s in shapes {
			if s.point_count == 0 do continue
			p_start := int(s.point_offset)
			p_count := int(s.point_count)
			if len(points) == 0 || p_start < 0 || p_start + p_count > len(points) do return false
		}
		header.shape_offset = u32(len(prefab.physics_shapes))
		header.shape_count = u16(len(shapes))
		for s in shapes {
			shape_copy := s
			if shape_copy.point_count > 0 {
				p_start := int(shape_copy.point_offset)
				p_count := int(shape_copy.point_count)
				shape_copy.point_offset = u32(len(prefab.physics_points))
				for i in 0 ..< p_count do append(&prefab.physics_points, points[p_start + i])
			}
			append(&prefab.physics_shapes, shape_copy)
		}
	} else if header.shape_count > 0 {
		offset := int(header.shape_offset)
		count := int(header.shape_count)
		if offset < 0 || offset + count > len(prefab.physics_shapes) do return false
	} else {
		header.shape_offset = 0
	}
	prefab.nodes[node_index].has_physics = true
	prefab.nodes[node_index].physics = header
	return true
}

// prefab_add_node appends a node with a fresh prefab-local stable ID. Parent is
// a node index or PREFAB_NODE_ROOT.
prefab_add_node :: proc(
	prefab: ^PREFAB,
	kind: PREFAB_NODE_KIND,
	name: string,
	parent: u32,
) -> (index: int, ok: bool) {
	if prefab == nil || len(prefab.nodes) >= int(PREFAB_MAX_NODES) do return -1, false
	if parent != PREFAB_NODE_ROOT && int(parent) >= len(prefab.nodes) do return -1, false
	id := prefab.next_node_id
	prefab.next_node_id += 1
	append(&prefab.nodes, PREFAB_NODE {
		id = u128(id),
		parent = parent,
		kind = kind,
		name = strings.clone(name, prefab.allocator),
		has_transform = true,
		transform = Core.Map_DB_Transform {
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale = {1, 1, 1},
		},
		asset_id = Core.ASSET_INVALID,
	})
	return len(prefab.nodes) - 1, true
}

prefab_add_override :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	kind: PREFAB_OVERRIDE_KIND,
) -> (index: int, ok: bool) {
	if prefab == nil || len(prefab.overrides) >= int(PREFAB_MAX_OVERRIDES) do return -1, false
	append(&prefab.overrides, PREFAB_OVERRIDE{node_id = node_id, kind = kind})
	return len(prefab.overrides) - 1, true
}

@(private)
prefab_find_override :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	kind: PREFAB_OVERRIDE_KIND,
) -> (^PREFAB_OVERRIDE, bool) {
	for &override in prefab.overrides {
		if override.node_id == node_id && override.kind == kind do return &override, true
	}
	return nil, false
}

@(private)
prefab_ensure_override :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	kind: PREFAB_OVERRIDE_KIND,
) -> (^PREFAB_OVERRIDE, bool) {
	if existing, found := prefab_find_override(prefab, node_id, kind); found {
		return existing, true
	}
	index, ok := prefab_add_override(prefab, node_id, kind)
	if !ok do return nil, false
	return &prefab.overrides[index], true
}

// prefab_set_override_* write sparse per-node component/property overrides.
// Each setter keeps the prefab's owned strings consistent with the new value.
prefab_set_override_transform :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	transform: Core.Map_DB_Transform,
) -> bool {
	override, ok := prefab_ensure_override(prefab, node_id, .Transform)
	if !ok do return false
	override.has_transform = true
	override.transform = transform
	return true
}

prefab_set_override_name :: proc(prefab: ^PREFAB, node_id: u128, name: string) -> bool {
	override, ok := prefab_ensure_override(prefab, node_id, .Name)
	if !ok do return false
	if len(override.name) > 0 do delete(override.name, prefab.allocator)
	override.name = len(name) > 0 ? strings.clone(name, prefab.allocator) : ""
	return true
}

prefab_set_override_asset :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	asset_id: Core.Asset_ID,
	asset_source: string,
) -> bool {
	override, ok := prefab_ensure_override(prefab, node_id, .Asset)
	if !ok do return false
	if len(override.asset_source) > 0 do delete(override.asset_source, prefab.allocator)
	override.has_asset = true
	override.asset_id = asset_id
	override.asset_source = len(asset_source) > 0 ? strings.clone(asset_source, prefab.allocator) : ""
	return true
}

prefab_set_override_bounds :: proc(prefab: ^PREFAB, node_id: u128, bounds: mth.AABB) -> bool {
	override, ok := prefab_ensure_override(prefab, node_id, .Bounds)
	if !ok do return false
	override.has_bounds = true
	override.bounds = bounds
	return true
}

prefab_set_override_light :: proc(
	prefab: ^PREFAB,
	node_id: u128,
	light: Core.Map_DB_Light,
) -> bool {
	override, ok := prefab_ensure_override(prefab, node_id, .Light)
	if !ok do return false
	override.has_light = true
	override.light = light
	return true
}

// prefab_save writes the prefab with the shared container envelope.
prefab_save :: proc(prefab: ^PREFAB, path: string) -> bool {
	if prefab == nil || len(path) == 0 do return false

	sections := make([dynamic]LEVEL_FILE_SECTION, 0, 3, prefab.allocator)
	defer level_file_sections_free(&sections)

	doc: LEVEL_WRITER
	level_writer_u64(&doc, u64(prefab.id))
	level_writer_u64(&doc, u64(prefab.id >> 64))
	level_writer_u32(&doc, PREFAB_SCHEMA_VERSION)
	level_writer_u64(&doc, prefab.next_node_id)
	level_writer_string(&doc, prefab.name)
	level_writer_u32(&doc, u32(len(prefab.nodes)))
	level_writer_u32(&doc, u32(len(prefab.overrides)))
	level_file_push_section(&sections, PREFAB_SECTION_DOC, &doc)

	nodes: LEVEL_WRITER
	for &node in prefab.nodes do prefab_write_node(&nodes, &node)
	level_file_push_section(&sections, PREFAB_SECTION_NODES, &nodes)

	overrides: LEVEL_WRITER
	for &override in prefab.overrides do prefab_write_override(&overrides, &override)
	level_file_push_section(&sections, PREFAB_SECTION_OVERRIDES, &overrides)

	has_physics := len(prefab.physics_shapes) > 0 || len(prefab.physics_points) > 0
	if !has_physics {
		for &node in prefab.nodes {
			if node.has_physics {
				has_physics = true
				break
			}
		}
	}
	if has_physics {
		physics_writer: LEVEL_WRITER
		prefab_write_physics_section(&physics_writer, prefab)
		level_file_push_section(&sections, PREFAB_SECTION_PHYSICS, &physics_writer)
	}

	return prefab_write_container(path, &sections, prefab.allocator)
}

prefab_load :: proc(
	path: string,
	allocator := context.allocator,
) -> (prefab: PREFAB, ok: bool) {
	if len(path) == 0 do return {}, false
	data, read_error := os.read_entire_file(path, allocator)
	if read_error != nil do return {}, false
	defer delete(data, allocator)

	container, parsed := formats.container_parse(data, PREFAB_FILE_MAGIC, allocator)
	if !parsed do return {}, false
	defer formats.container_destroy(&container, allocator)
	if formats.container_version_major(container.header.version) != PREFAB_FILE_VERSION_MAJOR {
		return {}, false
	}

	prefab.allocator = allocator
	prefab.nodes = make([dynamic]PREFAB_NODE, 0, 8, allocator)
	prefab.overrides = make([dynamic]PREFAB_OVERRIDE, 0, 4, allocator)
	prefab.physics_shapes = make([dynamic]Core.Map_DB_Physics_Shape, 0, 4, allocator)
	prefab.physics_points = make([dynamic][3]f32, 0, 4, allocator)
	success := false
	defer if !success do prefab_destroy(&prefab)

	doc_bytes := formats.container_section(&container, PREFAB_SECTION_DOC)
	if doc_bytes == nil do return {}, false
	doc := LEVEL_READER{data = doc_bytes}
	id_low, low_ok := level_reader_u64(&doc)
	id_high, high_ok := level_reader_u64(&doc)
	schema, schema_ok := level_reader_u32(&doc)
	next_node_id, next_ok := level_reader_u64(&doc)
	name, name_ok := level_reader_string(&doc, allocator)
	node_count, node_count_ok := level_reader_u32(&doc)
	override_count, override_count_ok := level_reader_u32(&doc)
	if !low_ok || !high_ok || !schema_ok || !next_ok || !name_ok ||
	   !node_count_ok || !override_count_ok {
		if len(name) > 0 do delete(name, allocator)
		return {}, false
	}
	if schema != PREFAB_SCHEMA_VERSION || node_count > PREFAB_MAX_NODES ||
	   override_count > PREFAB_MAX_OVERRIDES {
		if len(name) > 0 do delete(name, allocator)
		return {}, false
	}
	prefab.id = (u128(id_high) << 64) | u128(id_low)
	prefab.next_node_id = next_node_id
	prefab.name = name

	node_bytes := formats.container_section(&container, PREFAB_SECTION_NODES)
	if node_count > 0 {
		if node_bytes == nil do return {}, false
		nodes := LEVEL_READER{data = node_bytes}
		reserve(&prefab.nodes, int(node_count))
		for _ in 0 ..< int(node_count) {
			node, node_ok := prefab_read_node(&nodes, allocator)
			if !node_ok do return {}, false
			append(&prefab.nodes, node)
		}
	}
	// Parents must precede their children, so flattening can be a single pass.
	for node, index in prefab.nodes {
		if node.parent != PREFAB_NODE_ROOT && int(node.parent) >= index do return {}, false
	}

	override_bytes := formats.container_section(&container, PREFAB_SECTION_OVERRIDES)
	if override_count > 0 {
		if override_bytes == nil do return {}, false
		overrides := LEVEL_READER{data = override_bytes}
		reserve(&prefab.overrides, int(override_count))
		for _ in 0 ..< int(override_count) {
			override, override_ok := prefab_read_override(&overrides, allocator)
			if !override_ok do return {}, false
			append(&prefab.overrides, override)
		}
	}

	if physics_bytes := formats.container_section(&container, PREFAB_SECTION_PHYSICS); physics_bytes != nil {
		physics_reader := LEVEL_READER{data = physics_bytes}
		if !prefab_read_physics_section(&physics_reader, &prefab) do return {}, false
	}

	success = true
	return prefab, true
}

// prefab_unpack flattens the prefab (expanding nested prefabs and applying
// overrides) and creates the entities through `spawn`. `source_path` is used to
// resolve relative nested prefab references. Returns the created entity indices;
// the caller owns the slice.
prefab_unpack :: proc(
	prefab: ^PREFAB,
	source_path: string,
	instance_parent: u32,
	instance_has_parent: bool,
	spawn: PREFAB_SPAWN,
	user: rawptr,
	allocator := context.allocator,
) -> (entities: []u32, root: u32, error: PREFAB_ERROR) {
	if prefab == nil || spawn == nil do return nil, 0, .Invalid_Argument

	flat := make([dynamic]PREFAB_FLAT_NODE, 0, len(prefab.nodes), allocator)
	defer delete(flat)
	loaded := make([dynamic]^PREFAB, 0, 4, allocator)
	defer {
		for nested in loaded {
			prefab_destroy(nested)
			free(nested, allocator)
		}
		delete(loaded)
	}
	stack := make([dynamic]string, 0, 8, allocator)
	defer {
		for path in stack do delete(path, allocator)
		delete(stack)
	}

	base_dir := ""
	if len(source_path) > 0 {
		append(&stack, strings.clone(source_path, allocator))
		base_dir = filepath.dir(source_path)
	}
	context_value := PREFAB_FLATTEN_CONTEXT {
		flat = &flat,
		loaded = &loaded,
		stack = &stack,
		allocator = allocator,
	}
	parent_slot := instance_has_parent ? PREFAB_PARENT_INSTANCE : PREFAB_PARENT_NONE
	if flatten_error := prefab_flatten(prefab, base_dir, parent_slot, 0, &context_value);
	   flatten_error != .None {
		return nil, 0, flatten_error
	}

	entities = make([]u32, len(flat), allocator)
	for node, index in flat {
		desc := Core.Map_DB_Entity_Desc {
			name = node.name,
			has_transform = node.has_transform,
			transform = node.transform,
			has_bounds = node.has_bounds,
			bounds = node.bounds,
			has_light = node.has_light,
			light = node.light,
			has_physics = node.has_physics,
			physics = node.physics,
			physics_shapes = len(node.physics_shapes) > 0 ? raw_data(node.physics_shapes) : nil,
			physics_shape_count = u32(len(node.physics_shapes)),
			physics_points = len(node.physics_points) > 0 ? raw_data(node.physics_points) : nil,
			physics_point_count = u32(len(node.physics_points)),
		}
		if desc.has_physics {
			desc.physics.shape_offset = 0
			desc.physics.shape_count = u16(len(node.physics_shapes))
		}
		if node.kind == .Mesh && len(node.asset_source) > 0 {
			desc.render_model = {source = node.asset_source, has_model = true}
		}
		if len(node.asset_source) > 0 {
			desc.asset_id = node.asset_id
			desc.asset_source = node.asset_source
		}
		switch {
		case node.parent_slot >= 0:
			desc.parent = entities[int(node.parent_slot)]
			desc.has_parent = true
		case node.parent_slot == PREFAB_PARENT_INSTANCE && instance_has_parent:
			desc.parent = instance_parent
			desc.has_parent = true
		}
		result, entity := spawn(user, desc)
		if result.error != .None {
			delete(entities, allocator)
			return nil, 0, .Spawn_Failed
		}
		entities[index] = entity
	}
	root = len(entities) > 0 ? entities[0] : instance_parent
	return entities, root, .None
}

// prefab_unpack_file loads, unpacks and destroys the prefab. This is the
// "unpack to entities" path.
prefab_unpack_file :: proc(
	path: string,
	instance_parent: u32,
	instance_has_parent: bool,
	spawn: PREFAB_SPAWN,
	user: rawptr,
	allocator := context.allocator,
) -> (entities: []u32, root: u32, error: PREFAB_ERROR) {
	prefab, loaded := prefab_load(path, allocator)
	if !loaded do return nil, 0, .Bad_File
	defer prefab_destroy(&prefab)
	return prefab_unpack(&prefab, path, instance_parent, instance_has_parent, spawn, user, allocator)
}

prefab_unpack_file_to_entities :: proc(
	path: string,
	instance_parent: u32,
	instance_has_parent: bool,
	allocator := context.allocator,
) -> (entities: []u32, root: u32, error: PREFAB_ERROR) {
	return prefab_unpack_file(path, instance_parent, instance_has_parent, PREFAB_SPAWN_VIA_MAPDB, nil, allocator)
}

@(private)
prefab_flatten :: proc(
	prefab: ^PREFAB,
	base_dir: string,
	parent_slot: i32,
	depth: int,
	ctx: ^PREFAB_FLATTEN_CONTEXT,
) -> PREFAB_ERROR {
	if depth >= PREFAB_MAX_DEPTH do return .Depth

	slot_of := make([]i32, len(prefab.nodes), ctx.allocator)
	defer delete(slot_of, ctx.allocator)
	for &slot in slot_of do slot = PREFAB_PARENT_NONE

	for &node, index in prefab.nodes {
		parent := parent_slot
		if node.parent != PREFAB_NODE_ROOT {
			if int(node.parent) >= index do return .Bad_File
			parent = slot_of[node.parent]
			if parent == PREFAB_PARENT_NONE do return .Bad_File
		}

		name := node.name
		transform := node.transform
		has_transform := node.has_transform
		asset_id := node.asset_id
		asset_source := node.asset_source
		has_bounds := node.has_bounds
		bounds := node.bounds
		has_light := node.has_light
		light := node.light
		if override, found := prefab_find_override(prefab, node.id, .Name); found {
			if len(override.name) > 0 do name = override.name
		}
		if override, found := prefab_find_override(prefab, node.id, .Transform); found {
			if override.has_transform {
				transform = override.transform
				has_transform = true
			}
		}
		if override, found := prefab_find_override(prefab, node.id, .Asset); found {
			if override.has_asset {
				asset_id = override.asset_id
				asset_source = override.asset_source
			}
		}
		if override, found := prefab_find_override(prefab, node.id, .Bounds); found {
			if override.has_bounds {
				bounds = override.bounds
				has_bounds = true
			}
		}
		if override, found := prefab_find_override(prefab, node.id, .Light); found {
			if override.has_light {
				light = override.light
				has_light = true
			}
		}

		flat_has_physics, flat_physics, flat_shapes, flat_points := prefab_flat_physics(prefab, &node)
		if node.kind == .Prefab_Ref {
			if len(node.prefab_source) == 0 do return .Missing_Nested
			// The container keeps the nested prefab node's identity, transform
			// and overrides; nested roots are parented to it.
			container_slot := i32(len(ctx.flat^))
			append(ctx.flat, PREFAB_FLAT_NODE {
				name = name,
				parent_slot = parent,
				kind = .Node,
				has_transform = has_transform,
				transform = transform,
				has_physics = flat_has_physics,
				physics = flat_physics,
				physics_shapes = flat_shapes,
				physics_points = flat_points,
			})
			slot_of[index] = container_slot

			nested_path := node.prefab_source
			if !filepath.is_abs(nested_path) {
				joined, join_error := filepath.join({base_dir, nested_path}, ctx.allocator)
				if join_error != nil do return .Missing_Nested
				nested_path = joined
			} else {
				nested_path = strings.clone(nested_path, ctx.allocator)
			}
			defer delete(nested_path, ctx.allocator)
			if prefab_stack_contains(ctx.stack, nested_path) do return .Cycle

			nested_value, nested_ok := prefab_load(nested_path, ctx.allocator)
			if !nested_ok do return .Missing_Nested
			nested := new(PREFAB, ctx.allocator)
			nested^ = nested_value
			append(ctx.loaded, nested)

			append(ctx.stack, strings.clone(nested_path, ctx.allocator))
			nested_error := prefab_flatten(
				nested, filepath.dir(nested_path), container_slot, depth + 1, ctx,
			)
			popped := pop(ctx.stack)
			delete(popped, ctx.allocator)
			if nested_error != .None do return nested_error
			continue
		}

		slot_of[index] = i32(len(ctx.flat^))
		append(ctx.flat, PREFAB_FLAT_NODE {
			name = name,
			parent_slot = parent,
			kind = node.kind,
			has_transform = has_transform,
			transform = transform,
			asset_id = asset_id,
			asset_source = asset_source,
			has_bounds = has_bounds,
			bounds = bounds,
			has_light = has_light,
			light = light,
			has_physics = flat_has_physics,
			physics = flat_physics,
			physics_shapes = flat_shapes,
			physics_points = flat_points,
		})
	}
	return .None
}

@(private)
prefab_flat_physics :: proc(
	prefab: ^PREFAB,
	node: ^PREFAB_NODE,
) -> (
	has_physics: bool,
	physics: Core.Map_DB_Physics,
	shapes: []Core.Map_DB_Physics_Shape,
	points: [][3]f32,
) {
	if prefab == nil || node == nil || !node.has_physics do return
	has_physics = true
	physics = node.physics
	offset := int(physics.shape_offset)
	count := int(physics.shape_count)
	if offset >= 0 && count > 0 && offset + count <= len(prefab.physics_shapes) {
		shapes = prefab.physics_shapes[offset:offset + count]
	}
	if len(prefab.physics_points) > 0 do points = prefab.physics_points[:]
	return
}

@(private)
PREFAB_PHYSICS_RECORD :: struct {
	node_index: u32,
	physics:    Core.Map_DB_Physics,
}

@(private)
prefab_write_physics_section :: proc(w: ^LEVEL_WRITER, prefab: ^PREFAB) {
	level_writer_u32(w, 1)
	record_count := 0
	for &node in prefab.nodes do if node.has_physics do record_count += 1
	level_writer_u32(w, u32(record_count))
	for &node, index in prefab.nodes {
		if !node.has_physics do continue
		level_writer_u32(w, u32(index))
		level_writer_u8(w, node.physics.body_type)
		level_writer_u8(w, node.physics.flags)
		level_writer_u32(w, node.physics.profile)
		level_writer_f32(w, node.physics.gravity_scale)
		level_writer_f32(w, node.physics.linear_damping)
		level_writer_f32(w, node.physics.angular_damping)
		level_writer_f32(w, node.physics.mass)
		level_writer_u32(w, u32(node.physics.shape_count))
		level_writer_u32(w, node.physics.shape_offset)
	}
	level_writer_u32(w, u32(len(prefab.physics_shapes)))
	for s in prefab.physics_shapes {
		level_writer_u8(w, s.type)
		for v in s.local_position do level_writer_f32(w, v)
		for v in s.local_rotation do level_writer_f32(w, v)
		for v in s.local_scale do level_writer_f32(w, v)
		for v in s.params do level_writer_f32(w, v)
		for v in s.surface do level_writer_f32(w, v)
		for v in s.filter do level_writer_u64(w, v)
		level_writer_u32(w, s.flags)
		level_writer_u32(w, s.point_offset)
		level_writer_u32(w, s.point_count)
	}
	level_writer_u32(w, u32(len(prefab.physics_points)))
	for p in prefab.physics_points {
		for v in p do level_writer_f32(w, v)
	}
}

@(private)
prefab_read_physics_section :: proc(
	r: ^LEVEL_READER,
	prefab: ^PREFAB,
) -> bool {
	version, version_ok := level_reader_u32(r)
	if !version_ok || version != 1 do return false
	record_count, record_ok := level_reader_u32(r)
	if !record_ok || record_count > PREFAB_MAX_NODES do return false
	records := make([]PREFAB_PHYSICS_RECORD, int(record_count), context.temp_allocator)
	defer delete(records, context.temp_allocator)
	for i in 0 ..< int(record_count) {
		node_index, node_ok := level_reader_u32(r)
		body_type, body_ok := level_reader_u8(r)
		flags, flags_ok := level_reader_u8(r)
		profile, profile_ok := level_reader_u32(r)
		gravity, gravity_ok := level_reader_f32(r)
		linear, linear_ok := level_reader_f32(r)
		angular, angular_ok := level_reader_f32(r)
		mass, mass_ok := level_reader_f32(r)
		shape_count, shape_count_ok := level_reader_u32(r)
		shape_offset, shape_offset_ok := level_reader_u32(r)
		if !node_ok || !body_ok || !flags_ok || !profile_ok || !gravity_ok ||
		   !linear_ok || !angular_ok || !mass_ok || !shape_count_ok || !shape_offset_ok {
			return false
		}
		if int(node_index) >= len(prefab.nodes) || body_type > 2 do return false
		if shape_count > Core.PHYSICS_MAX_SHAPES_PER_BODY do return false
		records[i] = PREFAB_PHYSICS_RECORD {
			node_index = node_index,
			physics = Core.Map_DB_Physics{
				body_type       = body_type,
				flags           = flags,
				profile         = profile,
				gravity_scale   = gravity,
				linear_damping  = linear,
				angular_damping = angular,
				mass            = mass,
				shape_count     = u16(shape_count),
				shape_offset    = shape_offset,
			},
		}
	}
	shape_count, shape_count_ok := level_reader_u32(r)
	if !shape_count_ok || shape_count > PREFAB_MAX_PHYSICS_SHAPES do return false
	for _ in 0 ..< int(shape_count) {
		s: Core.Map_DB_Physics_Shape
		type_value, type_ok := level_reader_u8(r)
		if !type_ok do return false
		s.type = type_value
		for &v in s.local_position {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		for &v in s.local_rotation {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		for &v in s.local_scale {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		for &v in s.params {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		for &v in s.surface {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		for &v in s.filter {
			value, ok := level_reader_u64(r)
			if !ok do return false
			v = value
		}
		flags_value, flags_ok := level_reader_u32(r)
		point_offset_value, point_offset_ok := level_reader_u32(r)
		point_count_value, point_count_ok := level_reader_u32(r)
		if !flags_ok || !point_offset_ok || !point_count_ok do return false
		s.flags = flags_value
		s.point_offset = point_offset_value
		s.point_count = point_count_value
		append(&prefab.physics_shapes, s)
	}
	point_count, point_count_ok := level_reader_u32(r)
	if !point_count_ok || point_count > PREFAB_MAX_PHYSICS_POINTS do return false
	for _ in 0 ..< int(point_count) {
		p: [3]f32
		for &v in p {
			value, ok := level_reader_f32(r)
			if !ok do return false
			v = value
		}
		append(&prefab.physics_points, p)
	}
	for rec in records {
		offset := int(rec.physics.shape_offset)
		count := int(rec.physics.shape_count)
		if offset < 0 || offset + count > len(prefab.physics_shapes) do return false
		for i in offset ..< offset + count {
			s := prefab.physics_shapes[i]
			po := int(s.point_offset)
			pc := int(s.point_count)
			if po < 0 || po + pc > len(prefab.physics_points) do return false
		}
		node := &prefab.nodes[int(rec.node_index)]
		node.has_physics = true
		node.physics = rec.physics
	}
	return true
}

@(private)
prefab_stack_contains :: proc(stack: ^[dynamic]string, path: string) -> bool {
	for entry in stack^ {
		if entry == path do return true
	}
	return false
}

@(private)
prefab_write_node :: proc(w: ^LEVEL_WRITER, node: ^PREFAB_NODE) {
	level_writer_u64(w, u64(node.id))
	level_writer_u64(w, u64(node.id >> 64))
	level_writer_u32(w, node.parent)
	level_writer_u8(w, u8(node.kind))
	level_writer_string(w, node.name)
	level_writer_u8(w, node.has_transform ? 1 : 0)
	if node.has_transform do prefab_write_transform(w, node.transform)
	level_writer_u32(w, u32(node.asset_id))
	level_writer_string(w, node.asset_source)
	level_writer_u8(w, node.has_bounds ? 1 : 0)
	if node.has_bounds do prefab_write_bounds(w, node.bounds)
	level_writer_string(w, node.prefab_source)
	level_writer_u8(w, node.has_light ? 1 : 0)
	if node.has_light do prefab_write_light(w, node.light)
}

@(private)
prefab_write_bounds :: proc(w: ^LEVEL_WRITER, bounds: mth.AABB) {
	for v in bounds.min do level_writer_f32(w, v)
	for v in bounds.max do level_writer_f32(w, v)
}

@(private)
prefab_write_light :: proc(w: ^LEVEL_WRITER, light: Core.Map_DB_Light) {
	level_writer_u8(w, u8(light.kind))
	for v in light.color do level_writer_f32(w, v)
	level_writer_f32(w, light.intensity)
	level_writer_f32(w, light.range)
	level_writer_f32(w, light.inner_cone)
	level_writer_f32(w, light.outer_cone)
	level_writer_u8(w, light.casts_shadow ? 1 : 0)
}

@(private)
prefab_write_override :: proc(w: ^LEVEL_WRITER, override: ^PREFAB_OVERRIDE) {
	level_writer_u64(w, u64(override.node_id))
	level_writer_u64(w, u64(override.node_id >> 64))
	level_writer_u8(w, u8(override.kind))
	switch override.kind {
	case .Transform:
		level_writer_u8(w, override.has_transform ? 1 : 0)
		if override.has_transform do prefab_write_transform(w, override.transform)
	case .Name:
		level_writer_string(w, override.name)
	case .Asset:
		level_writer_u8(w, override.has_asset ? 1 : 0)
		if override.has_asset {
			level_writer_u32(w, u32(override.asset_id))
			level_writer_string(w, override.asset_source)
		}
	case .Bounds:
		level_writer_u8(w, override.has_bounds ? 1 : 0)
		if override.has_bounds do prefab_write_bounds(w, override.bounds)
	case .Light:
		level_writer_u8(w, override.has_light ? 1 : 0)
		if override.has_light do prefab_write_light(w, override.light)
	}
}

@(private)
prefab_write_transform :: proc(w: ^LEVEL_WRITER, transform: Core.Map_DB_Transform) {
	for v in transform.position do level_writer_f32(w, v)
	level_writer_f32(w, transform.rotation.x)
	level_writer_f32(w, transform.rotation.y)
	level_writer_f32(w, transform.rotation.z)
	level_writer_f32(w, transform.rotation.w)
	for v in transform.scale do level_writer_f32(w, v)
}

@(private)
prefab_read_node :: proc(
	r: ^LEVEL_READER,
	allocator: runtime.Allocator,
) -> (node: PREFAB_NODE, ok: bool) {
	id_low, low_ok := level_reader_u64(r)
	id_high, high_ok := level_reader_u64(r)
	parent, parent_ok := level_reader_u32(r)
	kind, kind_ok := level_reader_u8(r)
	name, name_ok := level_reader_string(r, allocator)
	has_transform, transform_ok := level_reader_u8(r)
	if !low_ok || !high_ok || !parent_ok || !kind_ok || !name_ok || !transform_ok ||
	   kind > u8(PREFAB_NODE_KIND.Prefab_Ref) {
		if len(name) > 0 do delete(name, allocator)
		return {}, false
	}
	success := false
	defer if !success do prefab_node_destroy(&node, allocator)

	node.id = (u128(id_high) << 64) | u128(id_low)
	node.parent = parent
	node.kind = PREFAB_NODE_KIND(kind)
	node.name = name
	node.has_transform = has_transform != 0
	if node.has_transform {
		transform, transform_read := prefab_read_transform(r)
		if !transform_read do return {}, false
		node.transform = transform
	}
	asset_id, asset_ok := level_reader_u32(r)
	asset_source, source_ok := level_reader_string(r, allocator)
	if !asset_ok || !source_ok {
		if len(asset_source) > 0 do delete(asset_source, allocator)
		return {}, false
	}
	node.asset_id = Core.Asset_ID(asset_id)
	node.asset_source = asset_source

	has_bounds, bounds_ok := level_reader_u8(r)
	if !bounds_ok do return {}, false
	node.has_bounds = has_bounds != 0
	if node.has_bounds {
		bounds, bounds_read := prefab_read_bounds(r)
		if !bounds_read do return {}, false
		node.bounds = bounds
	}

	prefab_source, prefab_ok := level_reader_string(r, allocator)
	if !prefab_ok {
		if len(prefab_source) > 0 do delete(prefab_source, allocator)
		return {}, false
	}
	node.prefab_source = prefab_source

	has_light, light_ok := level_reader_u8(r)
	if !light_ok do return {}, false
	node.has_light = has_light != 0
	if node.has_light {
		light, light_read := prefab_read_light(r)
		if !light_read do return {}, false
		node.light = light
	}

	success = true
	return node, true
}

@(private)
prefab_read_bounds :: proc(r: ^LEVEL_READER) -> (bounds: mth.AABB, ok: bool) {
	for &v in bounds.min {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	for &v in bounds.max {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	return bounds, true
}

@(private)
prefab_read_light :: proc(r: ^LEVEL_READER) -> (light: Core.Map_DB_Light, ok: bool) {
	kind_value, kind_value_ok := level_reader_u8(r)
	if !kind_value_ok do return {}, false
	light.kind = Core.Map_DB_Light_Kind(kind_value)
	for &v in light.color {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	intensity, intensity_ok := level_reader_f32(r)
	range_value, range_ok := level_reader_f32(r)
	inner, inner_ok := level_reader_f32(r)
	outer, outer_ok := level_reader_f32(r)
	casts, casts_ok := level_reader_u8(r)
	if !intensity_ok || !range_ok || !inner_ok || !outer_ok || !casts_ok {
		return {}, false
	}
	light.intensity = intensity
	light.range = range_value
	light.inner_cone = inner
	light.outer_cone = outer
	light.casts_shadow = casts != 0
	return light, true
}

@(private)
prefab_read_override :: proc(
	r: ^LEVEL_READER,
	allocator: runtime.Allocator,
) -> (override: PREFAB_OVERRIDE, ok: bool) {
	id_low, low_ok := level_reader_u64(r)
	id_high, high_ok := level_reader_u64(r)
	kind, kind_ok := level_reader_u8(r)
	if !low_ok || !high_ok || !kind_ok || kind > u8(PREFAB_OVERRIDE_KIND.Light) {
		return {}, false
	}
	override.node_id = (u128(id_high) << 64) | u128(id_low)
	override.kind = PREFAB_OVERRIDE_KIND(kind)
	switch override.kind {
	case .Transform:
		has_transform, transform_ok := level_reader_u8(r)
		if !transform_ok do return {}, false
		override.has_transform = has_transform != 0
		if override.has_transform {
			transform, transform_read := prefab_read_transform(r)
			if !transform_read do return {}, false
			override.transform = transform
		}
	case .Name:
		name, name_ok := level_reader_string(r, allocator)
		if !name_ok do return {}, false
		override.name = name
	case .Asset:
		has_asset, asset_ok := level_reader_u8(r)
		if !asset_ok do return {}, false
		override.has_asset = has_asset != 0
		if override.has_asset {
			asset_id, id_ok := level_reader_u32(r)
			asset_source, source_ok := level_reader_string(r, allocator)
			if !id_ok || !source_ok {
				if len(asset_source) > 0 do delete(asset_source, allocator)
				return {}, false
			}
			override.asset_id = Core.Asset_ID(asset_id)
			override.asset_source = asset_source
		}
	case .Bounds:
		has_bounds, bounds_ok := level_reader_u8(r)
		if !bounds_ok do return {}, false
		override.has_bounds = has_bounds != 0
		if override.has_bounds {
			bounds, bounds_read := prefab_read_bounds(r)
			if !bounds_read do return {}, false
			override.bounds = bounds
		}
	case .Light:
		has_light, light_ok := level_reader_u8(r)
		if !light_ok do return {}, false
		override.has_light = has_light != 0
		if override.has_light {
			light, light_read := prefab_read_light(r)
			if !light_read do return {}, false
			override.light = light
		}
	}
	return override, true
}

@(private)
prefab_read_transform :: proc(r: ^LEVEL_READER) -> (transform: Core.Map_DB_Transform, ok: bool) {
	for &v in transform.position {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	rx, rx_ok := level_reader_f32(r)
	ry, ry_ok := level_reader_f32(r)
	rz, rz_ok := level_reader_f32(r)
	rw, rw_ok := level_reader_f32(r)
	if !rx_ok || !ry_ok || !rz_ok || !rw_ok do return {}, false
	transform.rotation = quaternion(w = rw, x = rx, y = ry, z = rz)
	for &v in transform.scale {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	return transform, true
}

@(private)
prefab_write_container :: proc(
	path: string,
	sections: ^[dynamic]LEVEL_FILE_SECTION,
	allocator: runtime.Allocator,
) -> bool {
	container_sections := make([]formats.Container_Section_Data, len(sections^), allocator)
	defer delete(container_sections, allocator)
	for section, index in sections^ {
		container_sections[index] = {id = section.id, data = section.data[:]}
	}
	return formats.container_write_file(
		path,
		PREFAB_FILE_MAGIC,
		PREFAB_FILE_VERSION,
		0,
		container_sections,
		allocator,
	)
}
