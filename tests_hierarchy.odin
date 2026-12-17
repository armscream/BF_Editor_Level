// Engine/src/Extensions/BF_Editor_Level/tests_hierarchy.odin
//
// Scene Hierarchy row labels for authored components and system attachments.
package BF_Editor_Level

import "core:testing"
import Core "../../Core"

import CoreSchema "../../Core/Schema"
@(test)
test_hierarchy_component_row_labels :: proc(t: ^testing.T) {
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	schemas: CoreSchema.Schema_Registry
	testing.expect(t, CoreSchema.schema_registry_init(&schemas, context.allocator), "registry init")
	defer CoreSchema.schema_registry_destroy(&schemas)

	label := level_component_row_label(&schemas, "camera", "ThirdPerson")
	defer delete(label, EXT.allocator)
	testing.expect_value(t, label, "Camera: ThirdPerson")

	label_single := level_component_row_label(&schemas, "character_mover", "")
	defer delete(label_single, EXT.allocator)
	testing.expect_value(t, label_single, "Character Mover")

	label_unknown := level_component_row_label(&schemas, "custom_component", "Instance")
	defer delete(label_unknown, EXT.allocator)
	testing.expect_value(t, label_unknown, "custom_component: Instance")
}

@(test)
test_hierarchy_multi_selection_signature_and_membership :: proc(t: ^testing.T) {
	old_allocator := EXT.allocator
	old_ep := EXT.ep
	old_selected := LEVEL.hierarchy_selected_entities
	EXT.allocator = context.allocator
	EXT.ep = nil
	LEVEL.hierarchy_selected_entities = make([dynamic]u32, 0, 4, context.allocator)
	defer {
		delete(LEVEL.hierarchy_selected_entities)
		LEVEL.hierarchy_selected_entities = old_selected
		EXT.allocator = old_allocator
		EXT.ep = old_ep
	}

	// A single/empty selection keeps signature 0 (no label rebuilds).
	testing.expect_value(t, level_hierarchy_selection_signature(), u64(0))
	append(&LEVEL.hierarchy_selected_entities, 3)
	testing.expect_value(t, level_hierarchy_selection_signature(), u64(0))

	// With no extension selection provider the mirror contains no entities.
	_ = level_hierarchy_sync_selected_entities()
	testing.expect_value(t, len(LEVEL.hierarchy_selected_entities), 0)

	append(&LEVEL.hierarchy_selected_entities, 3)
	append(&LEVEL.hierarchy_selected_entities, 9)
	testing.expect(t, level_hierarchy_entity_multi_selected(3))
	testing.expect(t, level_hierarchy_entity_multi_selected(9))
	testing.expect(t, !level_hierarchy_entity_multi_selected(4))

	// The signature changes when the multi-selection extent changes.
	first := level_hierarchy_selection_signature()
	testing.expect(t, first != 0)
	clear(&LEVEL.hierarchy_selected_entities)
	append(&LEVEL.hierarchy_selected_entities, 3)
	append(&LEVEL.hierarchy_selected_entities, 4)
	second := level_hierarchy_selection_signature()
	testing.expect(t, first != second)
}

@(test)
test_hierarchy_system_row_labels :: proc(t: ^testing.T) {
	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer EXT.allocator = old_allocator

	schemas: CoreSchema.Schema_Registry
	testing.expect(t, CoreSchema.schema_registry_init(&schemas, context.allocator), "registry init")
	defer CoreSchema.schema_registry_destroy(&schemas)

	label := level_system_row_label(&schemas, "ai_wander", true)
	defer delete(label, EXT.allocator)
	testing.expect_value(t, label, "[x] System: AI Wander")

	label_off := level_system_row_label(&schemas, "camera_rig", false)
	defer delete(label_off, EXT.allocator)
	testing.expect_value(t, label_off, "[ ] System: Camera Rig")

	label_unavailable := level_system_row_label(nil, "unknown_ai", false)
	defer delete(label_unavailable, EXT.allocator)
	testing.expect_value(t, label_unavailable, "[ ] System: unknown_ai")
}
