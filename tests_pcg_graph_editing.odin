// PCG graph editing quality-of-life tests: `.bgraph` metadata read/write,
// graph info summaries, node documentation/live preview text and validation
// issue labels used by the graph panel's report browser.
package BF_Editor_Level

import "core:fmt"
import "core:strings"
import "core:testing"

import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(test)
test_pcg_graph_info_metadata_round_trip :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	_ = NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	_ = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})

	version, err := level_pcg_graph_metadata_write(
		&graph, "  Forest Scatter  ", "  Places trees  ", " 3 ",
	)
	testing.expect_value(t, err, LEVEL_PCG_GRAPH_INFO_EDIT_ERROR.Ok)
	testing.expect_value(t, version, u32(3))
	info := level_pcg_graph_metadata_read(&graph)
	testing.expect_value(t, info.display_name, "Forest Scatter")
	testing.expect_value(t, info.description, "Places trees")
	testing.expect(t, info.have_version)
	testing.expect_value(t, info.version, u32(3))

	text := NG.Graph_Save(&graph, false)
	defer delete(text, context.allocator)
	meta := formats.pcg_graph_metadata_parse(text, context.allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.allocator)
	testing.expect(t, meta.is_pcg)
	testing.expect_value(t, meta.display_name, "Forest Scatter")
	testing.expect_value(t, meta.description, "Places trees")
	testing.expect_value(t, meta.version, u32(3))

	_, bad_version := level_pcg_graph_metadata_write(&graph, "Changed", "Changed", "1.5")
	testing.expect_value(t, bad_version, LEVEL_PCG_GRAPH_INFO_EDIT_ERROR.Invalid_Version)
	unchanged := level_pcg_graph_metadata_read(&graph)
	testing.expect_value(t, unchanged.display_name, "Forest Scatter")
	testing.expect_value(t, unchanged.description, "Places trees")

	long_name: [LEVEL_PCG_GRAPH_INFO_NAME_MAX + 1]u8
	for i in 0 ..< len(long_name) do long_name[i] = 'a'
	_, too_long := level_pcg_graph_metadata_write(&graph, string(long_name[:]), "", "1")
	testing.expect_value(t, too_long, LEVEL_PCG_GRAPH_INFO_EDIT_ERROR.Name_Too_Long)
}

@(test)
test_pcg_graph_info_metadata_updates_existing_alias :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	NG.Graph_Metadata_Set(&graph, "name", "Legacy Name")

	version, err := level_pcg_graph_metadata_write(&graph, "Renamed", "Desc", "2")
	testing.expect_value(t, err, LEVEL_PCG_GRAPH_INFO_EDIT_ERROR.Ok)
	testing.expect_value(t, version, u32(2))
	value, has_name := NG.Graph_Metadata_Get(&graph, "name")
	testing.expect(t, has_name)
	testing.expect_value(t, value, "Renamed")
	_, has_display_name := NG.Graph_Metadata_Get(&graph, "display_name")
	testing.expect(t, !has_display_name, "existing alias is updated instead of duplicated")
	info := level_pcg_graph_metadata_read(&graph)
	testing.expect_value(t, info.display_name, "Renamed")
	testing.expect_value(t, info.description, "Desc")
	testing.expect_value(t, info.version, u32(2))
}

@(test)
test_pcg_graph_info_summary_docs_and_live_preview :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	NG.Graph_Metadata_Set(&graph, "display_name", "Forest Scatter")
	NG.Graph_Metadata_Set(&graph, "description", "Places trees")
	NG.Graph_Metadata_Set(&graph, "version", "2")
	NG.Graph_Metadata_Set(&graph, "parameter:Spacing", "4")

	summary := level_pcg_graph_metadata_summary(&graph, context.temp_allocator)
	testing.expect(t, strings.contains(summary, "Forest Scatter"))
	testing.expect(t, strings.contains(summary, "v2"))
	testing.expect(t, strings.contains(summary, "Places trees"))
	testing.expect(t, strings.contains(summary, "nodes 2, wires 1, params 1"))

	node := NG.Node_Graph_Node_Of(&graph, grid)
	testing.expect(t, node != nil)
	docs := level_pcg_graph_node_docs(&graph, node, context.temp_allocator)
	testing.expect(t, strings.contains(docs, "Terrain Grid"))
	testing.expect(t, strings.contains(docs, "Sampling"))
	testing.expect(t, strings.contains(docs, "Deterministic grid"))

	no_selection := level_pcg_graph_node_live_text(&graph, nil, context.temp_allocator)
	testing.expect(t, strings.contains(no_selection, "Graph: Forest Scatter"))

	node.selected = true
	stats := [1]LEVEL_PCG_NODE_STAT {
		{
			node_index     = grid.index,
			type_name      = "Terrain Grid",
			output_count   = 7,
			elapsed_ms     = 0.5,
			attribute_text = "attrs: Height=1",
		},
	}
	diags := [1]LEVEL_PCG_DIAGNOSTIC {
		{node_index = grid.index, message = "sample warning"},
	}
	preview := LEVEL_PCG_PREVIEW{}
	preview.node_stats = stats[:]
	preview.diagnostics = diags[:]
	live := level_pcg_graph_node_live_text(&graph, &preview, context.temp_allocator)
	testing.expect(t, strings.contains(live, "Node: Terrain Grid [Sampling]"))
	testing.expect(t, strings.contains(live, "7 out, 0.50 ms"))
	testing.expect(t, strings.contains(live, "attrs: Height=1"))
	testing.expect(t, strings.contains(live, "sample warning"))

	empty_preview := LEVEL_PCG_PREVIEW{}
	no_stats := level_pcg_graph_node_live_text(&graph, &empty_preview, context.temp_allocator)
	testing.expect(t, strings.contains(no_stats, "preview: no stats"))
}

@(test)
test_pcg_graph_info_validation_issue_labels :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	spline := NG.Graph_Add_Typed_Node(&graph, "Spline Points", {0, 160})
	NG.Graph_Set_Config_Value(&graph, spline, "Mode", NG.Graph_Value("Bogus"))
	report := level_pcg_graph_validate(&graph, context.allocator)
	defer level_pcg_graph_validation_free(&report, context.allocator)

	issue_index := -1
	for issue, i in report.issues {
		if issue.node_index == spline.index &&
		   strings.contains(issue.message, "unknown mode") {
			issue_index = i
			break
		}
	}
	testing.expect(t, issue_index >= 0, "Spline Points mode issue is reported")
	if issue_index >= 0 {
		label := level_pcg_validation_issue_label(
			&graph, &report, issue_index, context.temp_allocator,
		)
		testing.expect(t, strings.contains(label, "Error"))
		testing.expect(t, strings.contains(label, "Spline Points"))
		testing.expect(t, strings.contains(
			label, fmt.tprintf("(%d/%d)", issue_index + 1, len(report.issues)),
		))
		testing.expect(t, strings.contains(label, "unknown mode"))
	}
	testing.expect_value(
		t, level_pcg_validation_issue_label(&graph, &report, 999, context.temp_allocator), "",
	)

	empty := pcg_test_model()
	defer NG.Graph_Free_Storage(&empty)
	empty_report := level_pcg_graph_validate(&empty, context.allocator)
	defer level_pcg_graph_validation_free(&empty_report, context.allocator)
	for issue, i in empty_report.issues {
		if issue.node_index != 0 do continue
		label := level_pcg_validation_issue_label(
			&empty, &empty_report, i, context.temp_allocator,
		)
		testing.expect(t, strings.contains(label, "Error:"))
		testing.expect(t, strings.contains(label, "PCG Output"))
		break
	}
}
