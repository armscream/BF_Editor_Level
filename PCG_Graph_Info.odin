// Graph editing helpers for the PCG graph panel: `.bgraph` metadata
// read/write, graph info summaries, node documentation text and the live
// selected-node preview readout. The widgets that call these live in
// PCG_Graph_Info_UI.odin.
package BF_Editor_Level

import "core:fmt"
import "core:strconv"
import "core:strings"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

LEVEL_PCG_GRAPH_INFO_NAME_MAX :: 128
LEVEL_PCG_GRAPH_INFO_DESC_MAX :: 512

LEVEL_PCG_GRAPH_INFO_EDIT_ERROR :: enum u8 {
	Ok,
	Invalid_Version,
	Name_Too_Long,
	Description_Too_Long,
}

LEVEL_PCG_GRAPH_INFO :: struct {
	display_name: string, // borrowed from graph metadata
	description:  string, // borrowed from graph metadata
	version:      u32,
	have_version: bool,
}

@(private)
LEVEL_PCG_GRAPH_META_NAME_KEYS := [?]string{"display_name", "title", "name"}

@(private)
level_pcg_graph_metadata_lookup :: proc(
	graph: ^NG.Node_Graph,
	aliases: []string,
) -> (string, bool) {
	if graph == nil || graph.metadata == nil do return "", false
	for alias in aliases {
		for key, value in graph.metadata {
			if strings.equal_fold(key, alias) do return value, true
		}
	}
	return "", false
}

// level_pcg_graph_metadata_read reads display name, description and version
// from graph metadata using the same keys the shared `.bgraph` parser accepts.
level_pcg_graph_metadata_read :: proc(graph: ^NG.Node_Graph) -> LEVEL_PCG_GRAPH_INFO {
	info: LEVEL_PCG_GRAPH_INFO
	info.display_name, _ = level_pcg_graph_metadata_lookup(
		graph, LEVEL_PCG_GRAPH_META_NAME_KEYS[:],
	)
	info.description, _ = level_pcg_graph_metadata_lookup(graph, []string{"description"})
	if text, found := level_pcg_graph_metadata_lookup(graph, []string{"version"}); found {
		if parsed, ok := strconv.parse_int(strings.trim_space(text)); ok && parsed >= 0 {
			info.version = u32(parsed)
			info.have_version = true
		}
	}
	return info
}

// level_pcg_graph_metadata_edit_error_text formats a metadata edit error.
level_pcg_graph_metadata_edit_error_text :: proc(err: LEVEL_PCG_GRAPH_INFO_EDIT_ERROR) -> string {
	switch err {
	case .Ok:                  return ""
	case .Invalid_Version:     return "Version must be a non-negative integer."
	case .Name_Too_Long:       return "Name is too long."
	case .Description_Too_Long: return "Description is too long."
	}
	return "Unknown graph info error."
}

@(private)
level_pcg_graph_metadata_write_field :: proc(
	graph: ^NG.Node_Graph,
	aliases: []string,
	canonical, value: string,
) {
	if graph == nil do return
	keys := make([dynamic]string, 0, 3, context.temp_allocator)
	if graph.metadata != nil {
		for alias in aliases {
			for key in graph.metadata {
				if !strings.equal_fold(key, alias) do continue
				duplicate := false
				for existing in keys {
					if existing == key do duplicate = true
				}
				if !duplicate do append(&keys, strings.clone(key, context.temp_allocator))
			}
		}
	}
	if len(keys) == 0 {
		NG.Graph_Metadata_Set(graph, canonical, value)
		return
	}
	for key in keys do NG.Graph_Metadata_Set(graph, key, value)
}

// level_pcg_graph_metadata_write validates and stores the graph's display name,
// description and version metadata. Existing metadata key aliases are updated
// in place so the shared parser cannot read a stale duplicate on reload.
level_pcg_graph_metadata_write :: proc(
	graph: ^NG.Node_Graph,
	display_name, description, version_text: string,
) -> (version: u32, err: LEVEL_PCG_GRAPH_INFO_EDIT_ERROR) {
	if graph == nil do return 0, .Ok
	clean_name := strings.trim_space(display_name)
	clean_desc := strings.trim_space(description)
	clean_version := strings.trim_space(version_text)
	if len(clean_name) > LEVEL_PCG_GRAPH_INFO_NAME_MAX do return 0, .Name_Too_Long
	if len(clean_desc) > LEVEL_PCG_GRAPH_INFO_DESC_MAX do return 0, .Description_Too_Long
	if len(clean_version) > 0 {
		parsed, ok := strconv.parse_int(clean_version)
		if !ok || parsed < 0 || i64(parsed) > i64(0xFFFF_FFFF) {
			return 0, .Invalid_Version
		}
		version = u32(parsed)
	}
	level_pcg_graph_metadata_write_field(
		graph, LEVEL_PCG_GRAPH_META_NAME_KEYS[:], "display_name", clean_name,
	)
	level_pcg_graph_metadata_write_field(
		graph, []string{"description"}, "description", clean_desc,
	)
	level_pcg_graph_metadata_write_field(
		graph, []string{"version"}, "version", fmt.tprintf("%d", version),
	)
	return version, .Ok
}

// level_pcg_graph_metadata_summary formats the graph's metadata (or a clear
// placeholder when unset) plus current node, wire and parameter counts.
level_pcg_graph_metadata_summary :: proc(
	graph: ^NG.Node_Graph,
	allocator := context.temp_allocator,
) -> string {
	builder := strings.builder_make(allocator)
	info := level_pcg_graph_metadata_read(graph)
	name := len(info.display_name) > 0 ? info.display_name : "(unnamed)"
	fmt.sbprintf(&builder, "Graph: %s", name)
	if info.have_version {
		fmt.sbprintf(&builder, " v%d", info.version)
	}
	if len(info.description) > 0 {
		fmt.sbprintf(&builder, " - %s", info.description)
	}
	nodes := 0
	wires := 0
	if graph != nil {
		for &node in graph.nodes {
			if node.alive do nodes += 1
		}
		for &wire in graph.wires {
			if wire.alive do wires += 1
		}
	}
	defs := level_pcg_graph_parameters_read(graph, context.temp_allocator)
	defer level_pcg_parameter_defs_free(&defs, context.temp_allocator)
	fmt.sbprintf(
		&builder, " | nodes %d, wires %d, params %d", nodes, wires, len(defs),
	)
	return strings.to_string(builder)
}

@(private)
level_pcg_graph_node_docs_write :: proc(
	builder: ^strings.Builder,
	graph: ^NG.Node_Graph,
	node: ^NG.Graph_Node,
) {
	title := node.title
	if len(title) == 0 do title = node.type_name
	if len(title) == 0 do title = "(node)"
	strings.write_string(builder, title)
	node_type := NG.Graph_Node_Type_Of(graph, node)
	switch {
	case node_type != nil:
		if len(node_type.category) > 0 {
			fmt.sbprintf(builder, " [%s]", node_type.category)
		}
		if len(node_type.description) > 0 {
			fmt.sbprintf(builder, " - %s", node_type.description)
		}
	case len(node.type_name) > 0:
		fmt.sbprintf(builder, " - unknown node type '%s'", node.type_name)
	}
}

// level_pcg_graph_node_docs formats a node's title, category and description
// from the registered catalog for the graph panel's documentation readout.
level_pcg_graph_node_docs :: proc(
	graph: ^NG.Node_Graph,
	node: ^NG.Graph_Node,
	allocator := context.temp_allocator,
) -> string {
	if node == nil do return ""
	builder := strings.builder_make(allocator)
	level_pcg_graph_node_docs_write(&builder, graph, node)
	return strings.to_string(builder)
}

// level_pcg_graph_node_live_text combines the selected node's documentation
// with its last preview stat and diagnostics, or shows the graph metadata
// summary when no node is selected.
level_pcg_graph_node_live_text :: proc(
	graph: ^NG.Node_Graph,
	preview: ^LEVEL_PCG_PREVIEW,
	allocator := context.temp_allocator,
) -> string {
	node := NG.Graph_Selected_Node(graph)
	if node == nil do return level_pcg_graph_metadata_summary(graph, allocator)
	builder := strings.builder_make(allocator)
	strings.write_string(&builder, "Node: ")
	level_pcg_graph_node_docs_write(&builder, graph, node)
	if preview == nil {
		strings.write_string(&builder, " | preview: none")
	} else {
		if stat, found := level_pcg_preview_node_stat_find(
			preview.node_stats[:], node.id.index,
		); found {
			fmt.sbprintf(&builder, " | %d out, %.2f ms", stat.output_count, stat.elapsed_ms)
			if len(stat.attribute_text) > 0 {
				fmt.sbprintf(&builder, " | %s", stat.attribute_text)
			}
		} else {
			strings.write_string(&builder, " | preview: no stats")
		}
		for diag in preview.diagnostics {
			if diag.node_index != node.id.index do continue
			fmt.sbprintf(&builder, " | ! %s", diag.message)
			break
		}
	}
	return strings.to_string(builder)
}
