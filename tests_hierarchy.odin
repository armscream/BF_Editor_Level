// Engine/src/Extensions/BF_Editor_Level/tests_hierarchy.odin
//
// Scene Hierarchy row labels for authored components and system attachments.
package BF_Editor_Level

import "core:testing"
import Core "../../Core"

import CoreSchema "../../Core/Schema"

@(private)
hier_add_test_find :: proc(entries: []LEVEL_HIER_ADD_ENTRY, label: string) -> int {
	for entry, i in entries {
		if entry.depth == 0 && entry.label == label do return i
	}
	return -1
}

@(private)
hier_add_test_child_count :: proc(entries: []LEVEL_HIER_ADD_ENTRY, folder: int) -> int {
	count := 0
	for entry in entries {
		if entry.parent == folder do count += 1
	}
	return count
}

@(private)
hier_add_test_expect_child :: proc(
	t: ^testing.T,
	entries: []LEVEL_HIER_ADD_ENTRY,
	folder: int,
	label: string,
	kind: LEVEL_HIER_ADD_KIND,
) -> int {
	for entry, i in entries {
		if entry.parent != folder || entry.label != label do continue
		if !testing.expect_value(t, entry.kind, kind) do return -1
		return i
	}
	testing.expectf(t, false, "missing child '%s' under folder %d", label, folder)
	return -1
}

@(test)
test_hierarchy_add_entries_catalog :: proc(t: ^testing.T) {
	schemas: CoreSchema.Schema_Registry
	testing.expect(t, CoreSchema.schema_registry_init(&schemas, context.allocator), "registry init")
	defer CoreSchema.schema_registry_destroy(&schemas)
	testing.expect(
		t,
		CoreSchema.archetype_register(&schemas.archetypes, CoreSchema.Archetype_Desc {
			key          = "custom-test",
			display_name = "Custom Test",
		}),
		"register custom archetype",
	)

	entries := level_hierarchy_add_entries_build(&schemas, context.allocator)
	defer level_hierarchy_add_entries_free(&entries, context.allocator)

	top_labels := [?]string{
		"Empty Entity", "Entity Types", "Primitives", "Lights", "GUI", "Objects", "Volumes",
	}
	top_index := 0
	for entry in entries {
		if entry.depth != 0 do continue
		if testing.expect(t, top_index < len(top_labels), "unexpected top-level entry") {
			testing.expect_value(t, entry.label, top_labels[top_index])
		}
		top_index += 1
	}
	testing.expect_value(t, top_index, len(top_labels))

	empty_index := hier_add_test_find(entries[:], "Empty Entity")
	if testing.expect(t, empty_index >= 0, "Empty Entity") {
		testing.expect_value(t, entries[empty_index].kind, LEVEL_HIER_ADD_KIND.Empty_Entity)
	}

	types_index := hier_add_test_find(entries[:], "Entity Types")
	if testing.expect(t, types_index >= 0, "Entity Types folder") {
		testing.expect_value(t, entries[types_index].kind, LEVEL_HIER_ADD_KIND.Folder)
		testing.expect_value(
			t, hier_add_test_child_count(entries[:], types_index),
			CoreSchema.archetype_count(&schemas.archetypes),
		)
		archetype_labels := [?]string{"Human Character", "Entity Spawn", "Custom Test"}
		archetype_keys := [?]string{"human-character", "entity-spawn", "custom-test"}
		for i in 0 ..< len(archetype_labels) {
			index := hier_add_test_expect_child(
				t, entries[:], types_index, archetype_labels[i], LEVEL_HIER_ADD_KIND.Archetype,
			)
			if index >= 0 do testing.expect_value(t, entries[index].key, archetype_keys[i])
		}
	}

	primitives_index := hier_add_test_find(entries[:], "Primitives")
	if testing.expect(t, primitives_index >= 0, "Primitives folder") {
		testing.expect_value(t, hier_add_test_child_count(entries[:], primitives_index), 17)
		primitive_labels := [?]string{
			"Cube", "Sphere", "Capsule", "Cylinder", "Cone",
			"Plane", "Quad", "Wedge / Ramp", "Stairs", "Convex",
			"Torus", "Arch", "Pipe", "Rounded Box", "Chamfer Box",
			"Half-Cylinder", "Custom Mesh",
		}
		for label in primitive_labels {
			_ = hier_add_test_expect_child(
				t, entries[:], primitives_index, label, LEVEL_HIER_ADD_KIND.Brush,
			)
		}
		checks := [?]struct {
			label: string,
			kind:  LEVEL_BRUSH_KIND,
		}{
			{"Sphere", .Sphere},
			{"Capsule", .Capsule},
			{"Cone", .Cone},
			{"Wedge / Ramp", .Wedge},
			{"Quad", .Quad},
			{"Torus", .Torus},
			{"Arch", .Arch},
			{"Pipe", .Pipe},
			{"Rounded Box", .Rounded_Box},
			{"Chamfer Box", .Chamfer_Box},
			{"Half-Cylinder", .Half_Cylinder},
			{"Custom Mesh", .Custom_Mesh},
		}
		for check in checks {
			index := hier_add_test_expect_child(
				t, entries[:], primitives_index, check.label, LEVEL_HIER_ADD_KIND.Brush,
			)
			if index >= 0 do testing.expect_value(
				t, entries[index].param, int(check.kind),
			)
		}
	}

	lights_index := hier_add_test_find(entries[:], "Lights")
	if testing.expect(t, lights_index >= 0, "Lights folder") {
		testing.expect_value(t, hier_add_test_child_count(entries[:], lights_index), 4)
		light_labels := [?]string{
			"Directional Light", "Point Light", "Spot Light", "Area Light",
		}
		for label in light_labels {
			_ = hier_add_test_expect_child(
				t, entries[:], lights_index, label, LEVEL_HIER_ADD_KIND.Light,
			)
		}
	}

	gui_index := hier_add_test_find(entries[:], "GUI")
	if testing.expect(t, gui_index >= 0, "GUI folder") {
		testing.expect_value(t, hier_add_test_child_count(entries[:], gui_index), 1)
		_ = hier_add_test_expect_child(
			t, entries[:], gui_index, "GUI Layer", LEVEL_HIER_ADD_KIND.GUI_Layer,
		)
	}

	objects_index := hier_add_test_find(entries[:], "Objects")
	if testing.expect(t, objects_index >= 0, "Objects folder") {
		testing.expect_value(t, hier_add_test_child_count(entries[:], objects_index), 7)
		object_labels := [?]string{
			"Camera", "Audio Source", "Particle Emitter", "Player Start",
			"Decal", "Reflection Probe", "Script",
		}
		for label in object_labels {
			_ = hier_add_test_expect_child(
				t, entries[:], objects_index, label, LEVEL_HIER_ADD_KIND.Object,
			)
		}
	}

	volumes_index := hier_add_test_find(entries[:], "Volumes")
	if testing.expect(t, volumes_index >= 0, "Volumes folder") {
		testing.expect_value(t, hier_add_test_child_count(entries[:], volumes_index), 15)
		volume_labels := [?]string{
			"Trigger Volume (Box)", "Trigger Volume (Sphere)",
			"Trigger Volume (Capsule)", "Kill Volume", "Audio Volume",
			"Post-Process Volume", "Fog Volume", "Nav Mesh Bounds",
			"Light Probe Volume", "Reflection Probe Volume", "Occlusion Volume",
			"Streaming Volume", "Spawn Volume", "Culling Portal",
		}
		for label in volume_labels {
			_ = hier_add_test_expect_child(
				t, entries[:], volumes_index, label, LEVEL_HIER_ADD_KIND.Volume,
			)
		}
		_ = hier_add_test_expect_child(
			t, entries[:], volumes_index, "PCG Bounds", LEVEL_HIER_ADD_KIND.PCG_Bounds,
		)
	}
}

@(test)
test_hierarchy_add_object_and_volume_info :: proc(t: ^testing.T) {
	camera_name, camera_component, _ := level_hierarchy_add_object_info(.Camera)
	testing.expect_value(t, camera_name, "Camera")
	testing.expect_value(t, camera_component, "camera")

	portal_name, portal_component, portal_shape, portal_dims := level_hierarchy_add_volume_info(
		.Culling_Portal,
	)
	testing.expect_value(t, portal_name, "Culling Portal")
	testing.expect_value(t, portal_component, "culling_portal")
	testing.expect_value(t, portal_shape, Core.Physics_Shape_Type.Box)
	testing.expect_value(t, portal_dims, [3]f32{1.5, 2, 0.5})
}

@(test)
test_hierarchy_add_component_fields_use_schema_defaults :: proc(t: ^testing.T) {
	old_schemas := EXT.schemas
	old_allocator := EXT.allocator
	defer {
		EXT.schemas = old_schemas
		EXT.allocator = old_allocator
	}

	schemas: CoreSchema.Schema_Registry
	testing.expect(t, CoreSchema.schema_registry_init(&schemas, context.allocator), "registry init")
	defer CoreSchema.schema_registry_destroy(&schemas)
	EXT.schemas = &schemas
	EXT.allocator = context.allocator

	overrides := [1]Core.Component_Field_Value {
		{name = "cull_group", value = Core.component_value_string("indoor")},
	}
	fields := level_hierarchy_add_component_fields(
		"culling_portal", overrides[:], context.allocator,
	)
	defer delete(fields, context.allocator)
	testing.expect(t, len(fields) == 5)
	if group, ok := Core.component_field_values_find(fields, "cull_group"); testing.expect(t, ok) {
		testing.expect_value(t, group.value.string_value, "indoor")
	}
	if cull_list, ok := Core.component_field_values_find(fields, "cull_list"); testing.expect(t, ok) {
		testing.expect_value(t, cull_list.value.type, Core.Component_Field_Type.String_List)
		testing.expect_value(t, len(cull_list.value.string_list), 0)
	}
	if two_sided, ok := Core.component_field_values_find(fields, "two_sided"); testing.expect(t, ok) {
		testing.expect_value(t, two_sided.value.bool_value, true)
	}
}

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
