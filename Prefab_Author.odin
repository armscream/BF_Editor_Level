// Prefab authoring helpers used by the Level Tools Prefabs section. The file
// format and unpack path live in Prefab.odin; these helpers only assemble a
// draft from UI fields without touching MapDB or the file system.
package BF_Editor_Level

import "core:strings"
import Core "../../Core"

// prefab_author_create starts a draft with one root node.
prefab_author_create :: proc(name: string, allocator := context.allocator) -> PREFAB {
	prefab_name := len(name) > 0 ? name : "Prefab"
	prefab := prefab_create(prefab_name, allocator)
	_, _ = prefab_add_node(&prefab, .Node, "Root", PREFAB_NODE_ROOT)
	return prefab
}

// prefab_author_add_node appends a node from the authoring fields. A negative
// or out-of-range parent falls back to the root. Mesh sources become the
// persistent asset_source; Prefab_Ref sources become prefab_source; Light nodes
// carry a default point light.
prefab_author_add_node :: proc(
	prefab: ^PREFAB,
	kind: PREFAB_NODE_KIND,
	name: string,
	parent_index: int,
	source: string,
) -> (index: int, ok: bool) {
	if prefab == nil do return -1, false
	parent: u32 = PREFAB_NODE_ROOT
	if parent_index >= 0 && parent_index < len(prefab.nodes) {
		parent = u32(parent_index)
	}
	node_name := name
	if len(node_name) == 0 {
		switch kind {
		case .Node:       node_name = "Node"
		case .Mesh:       node_name = "Mesh"
		case .Light:      node_name = "Light"
		case .Prefab_Ref: node_name = "Prefab"
		}
	}
	idx, added := prefab_add_node(prefab, kind, node_name, parent)
	if !added do return -1, false
	node := &prefab.nodes[idx]
	switch kind {
	case .Mesh:
		if len(source) > 0 {
			node.asset_source = strings.clone(source, prefab.allocator)
			node.asset_id = Core.ASSET_INVALID
		}
	case .Prefab_Ref:
		if len(source) > 0 {
			node.prefab_source = strings.clone(source, prefab.allocator)
		}
	case .Light:
		node.has_light = true
		node.light = Core.Map_DB_Light {
			kind      = .Point,
			color     = {1, 1, 1},
			intensity = 1,
			range     = 10,
		}
	case .Node:
	}
	return idx, true
}
