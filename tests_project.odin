// Engine/src/Extensions/BF_Editor_Level/Tests.odin
//
// The panel edits project.toml through a read-modify-write, because a
// whole-file write from the settings the editor booted with reverts a field
// another surface changed (the Project Settings dialog does the same thing).
// These tests pin that contract without a running editor.
package BF_Editor_Level

import "core:os"
import "core:testing"
import Core "../../Core"

@(test)
test_chunk_edge_is_cells_times_cell_size :: proc(t: ^testing.T) {
	// One definition shared by the streamer, the baker and this panel.
	testing.expect_value(t, Core.spatial_chunk_edge(16, 4.0), f32(64))
	testing.expect_value(t, Core.spatial_chunk_edge(32, 0.5), f32(16))
	testing.expect_value(t, Core.spatial_chunk_edge(0, 4.0), f32(0))
	testing.expect_value(t, Core.spatial_chunk_edge(16, 0), f32(0))
	testing.expect_value(t, level_chunk_edge(16, 4.0), f32(64))
}

@(test)
test_project_patch_keeps_unrelated_fields :: proc(t: ^testing.T) {
	path := "bf_editor_level_test_project.toml"
	original := `project_name = "Patch Test"
spatial_settings = { cubic = false, chunk_size = 16, cell_size = 4.0 }
`
	if err := os.write_entire_file(path, transmute([]byte)original); err != nil {
		testing.fail_now(t, "could not create the test project file")
	}
	defer os.remove(path)

	written := level_project_write_file(path, {
		set_chunks = true,
		chunk_size = 32,
		cell_size  = 2.0,
		cubic      = true,
	})
	testing.expect(t, written, "the patch should write the file")

	ps: Core.Project_Settings
	if !level_project_read_file(path, &ps) {
		testing.fail_now(t, "the patched file should load")
	}

	testing.expect_value(t, ps.project_name, "Patch Test")
	testing.expect_value(t, ps.spatial_settings.chunk_size, u32(32))
	testing.expect_value(t, ps.spatial_settings.cell_size, f32(2.0))
	testing.expect_value(t, ps.spatial_settings.cubic, true)
}
