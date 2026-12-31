<p align="center">
  <img src="../../assets/Bifrost_Engine_Emblem.png" alt="Bifrost Engine emblem" width="180">
</p>

# BF_Editor_Level

[![CI](https://github.com/armscream/Ymir-Engine/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/armscream/Ymir-Engine/actions/workflows/ci.yml)
[![Version](https://img.shields.io/badge/BF__Editor__Level-v0.1.0-informational)](BF_Editor_Level.toml)
[![Language](https://img.shields.io/badge/language-Odin-blue)](https://odin-lang.org/)
[![Editor](https://img.shields.io/badge/editor-level%20authoring-blueviolet)](../../../../README.md)
[![License](https://img.shields.io/badge/license-CEL%20%7C%20OCGL-orange)](../../../../LICENSE)
[![Status](https://img.shields.io/badge/status-work%20in%20progress-yellow)](../../../../README.md)

`BF_Editor_Level` is Bifrost Engine’s editor-only level authoring extension for `BF_Editor`, spanning environment and post controls, terrain/sculpt/splat tools, brushes and UV editing, splines, prefabs, sockets, layers, validation/build, and PCG.

It attaches authoring state to the open `BF_MapDB` `.bmap` document through an editor-only `.blevel` sidecar, exposes collapsible Level Tools sections and standalone CalcUI graph panels, drives viewport overlays/picking/gizmos across split panes, and shares one host undo stack with the rest of the editor.

> `BF_Editor_Level` is under active development. Sidecar sections, viewport interactions, and graph catalogs may change between releases.

## Design principles

- **`.bmap` is the runtime document; `.blevel` is the authoring sidecar.** Terrain, splat, brush, spline, PCG, prefab, socket, layer, decal, climate/atmosphere, physics, and stable-ID state live in `.blevel` and are restored when a map opens.
- **Stable authoring IDs.** `Level_Object_ID` values persist across saves and undo, and MapDB mappings are reconciled by stable ID rather than by recycled entity index.
- **GUI-free kernels first.** Brush topology/CSG, terrain deformation, splat, splines, PCG evaluation, material lowering, validation, and build logic are independent of the editor UI and covered by headless tests.
- **Deterministic authoring.** Terrain dabs quantize centers and replay by sequence; PCG derives every random decision from generator/node/source/sample identity; build manifests record sorted artifacts and sizes.
- **One undo stack.** Authoring edits publish commands to `BF_Editor`’s external-command bridge; drags and field sessions coalesce into one command.
- **Editor-only extension.** Runtime evaluation is not added here; the extension edits documents, pushes renderer/project settings, cooks assets, and registers the Core Level Authoring Service for terrain queries.
- **Per-pane viewport routing.** Overlays, picking, gizmo projection, and authoring rays use the host’s pane rects and view-projection so split viewports agree with the active camera.
- **Optional seams stay optional.** Optics integration resolves `BF_GPU_Optics` lazily, and prefab/PCG MapDB hooks are injectable for tests and tooling.

## Architecture

### Document and data flow

```text
.bmap open/save (BF_MapDB) <-> Level document cache (Document.odin) <-> .blevel sidecar
        │                                      │
        ├── Scene Hierarchy / Add / prefab / PCG commit -> MapDB entities
        └── terrain node transform, terrain mesh/splat/decals/colliders -> renderer

Level Tools + graph panels -> authoring data -> host undo stack (BF_Editor)
Terrain/spline/PCG/ghost/brush overlays -> viewport overlay + preview meshes
Validation -> build -> brushes.bmesh/.bmodel + collisions.bcol + nav.bnav + level.bbuild
PCG evaluation -> previews/ghosts -> commit entities | bake .bmodel/.bmesh/.bpcg
```

### Authoring state

| Layer | Owns | Persistence |
| --- | --- | --- |
| `BF_MapDB` | Runtime `.bmap` entities, components, chunks, terrain tiles | `.bmap` |
| Level document cache | Open/path/version, active and extra terrain regions, surface brushes, splines/branches, generators, prefab instances, sockets, layers, decals, environment overrides | Loaded/restored from `.blevel` |
| `.blevel` sidecar | Editor-only authoring sections and stable-ID counters | Shared container envelope, magic `BLEV` |
| Undo | Commands and snapshots over the above | Host `BF_Editor` undo stack |
| Renderer/presentation | Terrain mesh/splat/decals/colliders, overlays, ghosts, preview materials, post/atmosphere/fog/climate/optics/graphics values | Pushed live; project-level fields can patch `project.toml` |

### Subsystem map

| Area | Primary files |
| --- | --- |
| Module lifecycle, tools, workspaces, dialogs, handlers | `Mod.odin` |
| Document cache and authoring data | `Document.odin` |
| `.blevel` format, IO hook, physics records | `File.odin`, `Persistence.odin`, `Physics_Authoring.odin` |
| Undo commands | `Undo.odin` |
| Level Tools panel and all sections | `UI.odin` |
| Scene Hierarchy and Add popup | `Hierarchy.odin`, `Hierarchy_Add.odin` |
| Tool modes, hotkeys, cancel/delete handlers | `Modes.odin`, `Shortcuts.odin` |
| Viewport controls, overlays, pane routing, icons | `Viewport_UI.odin`, `Viewport_Panes.odin`, `Viewport_Icons.odin`, `Preview.odin` |
| Terrain regions, sculpting, tiled generation, decals | `Document.odin`, `Terrain_Deform.odin`, `Terrain_Tiled.odin`, `Terrain_Decal.odin` |
| Splat map and `.slayer` assets | `Splat.odin`, `Slayer.odin` |
| Brushes, CSG, geometry editing, UV | `Brush.odin`, `Brush_Edit.odin`, `Brush_Ops.odin`, `Brush_Mesh.odin`, `Brush_Viewport.odin`, `Brush_Snap.odin`, `Geometry_Operators.odin`, `Geometry_Selection.odin`, `Geometry_Marquee.odin`, `Mesh_Primitive.odin`, `PartUV.odin`, `UV_Editor.odin`, `UV_UI.odin` |
| Splines and spline terrain | `Spline.odin`, `Spline_Terrain.odin` |
| Prefabs and instances | `Prefab.odin`, `Prefab_Author.odin`, `Prefab_Instances.odin` |
| Sockets | `Sockets.odin`, `Socket_UI.odin`, `Socket_Viewport.odin` |
| Layers | `Layers.odin`, `Layers_UI.odin` |
| Validation, build, navigation bake | `Validation.odin`, `Build.odin`, `Nav_Bake.odin` |
| PCG evaluation, catalog, graph panel | `PCG.odin`, `PCG_Graph.odin`, `PCG_Generators.odin`, `PCG_Node_Library.odin`, `PCG_UE5_Nodes.odin`, `PCG_Subgraphs.odin`, `PCG_Control_Flow.odin`, `PCG_Pin_Types.odin`, `PCG_Data_Layer.odin`, `PCG_Variants.odin` |
| PCG inputs, placement, assembly, validation | `PCG_Asset_Pipelines.odin`, `PCG_Mesh_Sampling.odin`, `PCG_Splat_Routing.odin`, `PCG_Spawner_Nav.odin`, `PCG_Assembly.odin`, `PCG_Validation.odin`, `PCG_Spatial.odin` |
| PCG bounds, parameters, attributes, previews, commit, bake, runtime | `PCG_Bounds.odin`, `PCG_Parameters.odin`, `PCG_Attributes.odin`, `PCG_Ghosts.odin`, `PCG_Commit.odin`, `PCG_Bake.odin`, `PCG_Runtime.odin`, `PCG_Graph_Info.odin`, `PCG_Graph_Info_UI.odin`, `PCG_Graph_Parameters_UI.odin` |
| Terrain/material graphs and lowering | `Graph.odin`, `Material_Graph.odin`, `Material_Graph_File.odin`, `Material_Nodes.odin`, `Material_Lowering.odin`, `Material_Bake.odin` |
| Script graph authoring | `Script_Graph.odin` |
| Climate/weather UI and environment sections | `Climate_UI.odin`, `UI.odin` |
| Shared authoring session, service, asset drops | `Shared_Session.odin`, `Service.odin`, `Asset_Drop.odin` |

## Capabilities

### Document cache, sidecar, and undo

- The extension tracks the open MapDB map path and version, restores the matching `.blevel` sidecar on open/boot/API load, and drops authoring layers and undo history when document identity changes.
- `.blevel` is a shared-container file with additive sections covering document/terrain metadata, splat texels, brush records/flags/faces/sources, extra regions and surface rules, splines and branch links, PCG generators/extras/overrides/bounds/tags, prefab instances/overrides, sockets/previews, layers/entity membership, decals/extras, post, atmosphere, volumetric fog, climate, physics, and stable IDs.
- On map save the sidecar is written beside the canonical `.bmap` and mirrored next to the live map; a bound terrain material graph is flushed first so its `.bgraph` path stays valid.
- The terrain is represented by a MapDB node whose transform is mirrored onto every region; the terrain entity is ensured on open and deletion tombstones are restored before sync.
- Undo covers terrain/splat data, terrain document snapshots, brush add/remove/edit/transform/replace groups, splines and branches, PCG generator/commit/override edits, prefab add/delete/override edits, sockets, layers, decals, physics, and project-field patches. Field edits coalesce per focus session.

### Level Tools panel and editor surfaces

- `Level Tools` is a default-on `.Top` tool with collapsible sections for Environment/HDR, Atmosphere, Climate & Weather, Post, Volumetric Fog, Optics, Chunks, Terrain, Splat, Splines, Prefabs, Layers, and Validation; it shares a tab host with the `Scene Hierarchy` page. `PCG` is a separate dock tool, and `Sculpt`, `Culling Portal`, `UV`, and `Sockets` are inspector tabs.
- Tool modes are `Object`, `Terrain`, `Sculpt`, `Splat`, `Geometry`, `Socket`, and `UV` with default hotkeys `1`–`7`. Entering Splat switches the renderer to the `Splatmap` debug view and restores the previous view on exit; entering Geometry/UV refreshes the material palette.
- A viewport-clamped overlay provides the Blender-style mode icon bar and sculpt tool column; the overlay suppresses pointer events from falling through to terrain/pick handlers while active.
- Scene Hierarchy shows MapDB entities plus authoring brushes, splines/spline points, generators, prefab instances, sockets, layers, components, and systems, with search, selection sync, multi-select modifiers, context delete/duplicate, drag-reparent, and a categorized Add popup for folders, entities, archetypes, brushes, lights, GUI layers, objects, volumes, PCG bounds, components, and systems.
- Viewport integration covers per-pane picking/rays, object icons (`S` spline, `G` generator, socket glyphs, host entity icons), gizmo begin/update/end routing for brushes, splines, prefab instances, and PCG bounds, grid/chunk/spline/brush/socket/ghost overlays, and asset drops for `.bprefab` and PCG `.bgraph` files. Right-click opens a geometry context menu (subdivide, loop cut, extrude/inset, bevel, join/subtract/intersect, duplicate, delete, visibility).
- Extra hotkeys adjust terrain brush radius/strength, cycle brushes, toggle the terrain grid, copy/paste PCG bounds, and cancel active strokes/drags on Escape; Delete routes to whichever authoring object is selected before falling back to MapDB selection.
- The panel is hidden-aware: renderer/project state is re-read when shown, and background terrain generation still completes while hidden.

### Terrain and sculpting

- Terrain is a square heightfield over a world XZ footprint with up to 256 regions; the active region is region 0. Materialized regions store `heights = base + deltas`; large worlds can instead be tiled (`source_tiled`), generated tile-by-tile on a MapDB worker with progress and installed on the main thread.
- Terrain sources include heightmap images (linear, smooth, or cubic height curves) and the Terrain Graph; terrain regions support New Blank, Regenerate, Clear Deformation, Delete, Duplicate, Resize, authored display names, base colour/material override, bound material graph, CDLOD auto/manual LOD, and a physics collider toggle/status.
- Sculpting uses 15 tools (`Raise`, `Lower`, `Draw Sharp`, `Clay`, `Clay Strips`, `Layer`, `Inflate`, `Crease`, `Smooth`, `Flatten`, `Scrape`, `Fill`, `Pinch`, `Stamp`, `Squash`) with radius, strength, falloff, noise amplitude/frequency/octaves/seed, squash rim controls, depth cap, and per-splat-layer surface rules (softness/max depth). Deformation writes seeded deterministic deltas and records grouped undo; hard surfaces produce no-op dabs.
- Terrain micro-decals record world-position marks with radius, normal push, depth, strength, shoulder, rotation, optional texture source, and owning region; they persist in `.blevel`, replay into per-region renderer layers, and support single placement, track drag, and clear.
- Terrain generation and edits sync to the renderer and MapDB node, including per-region splat/decal layers, collider generation, and height/normal queries through the Level Authoring Service.

### Splat layers and `.slayer`

- The splat map is a greyscale layer-id texture (0 reserved base, up to 256 layers) stored in the editor sidecar; layers have editable names, can be added/deleted, painted, erased, filled, inverted, reset, and resampled while preserving placement.
- `.slayer` assets store named layer slots in a shared container so multiple levels can share layer definitions; the sidecar stores owned `.slayer` paths per region.
- Painting uses radius/strength/falloff, stroke throttling, and undo; the renderer receives the active splat map and layer configuration.

### Brushes, CSG, geometry, and UV

- Brushes use a hybrid convex plane-set and polygon representation with primitives (box, cylinder, stairs, convex, and generated mesh primitives: torus, arch, pipe, rounded box, custom mesh) and stable face/vertex records with per-face material and planar UV parameters.
- Brush operations include numeric transform/size/parameter editing, duplicate/mirror/array, clip, subtract, hollow, union, intersect, visibility toggle, edge split/bridge, and convex edits (extrude/inset face, constrained vertex move, edge bevel) with grouped undo and diagnostics; Stairs reports unsupported for direct convex edits.
- Blender-style `Subdivide` and `Loop Cut` operators edit the selected brush in place with a live adjustment popup (cuts/slide/flip) and commit as one undo step.
- Viewport Geometry mode supports ray picking, translation drags, grid/vertex/socket snapping, sub-element selection (Object/Pivot/Vertex/Edge/Face), selection methods (Single/Box/Marquee/Loop), vertex/edge handles, shared transform gizmo, and multi-select.
- The UV inspector provides a 2D texture canvas with UV polygon overlays, transform gizmo (translate, scale U/V, rotate), snapping, material drop targeting, and actions: rotate, flip, fit, fit aspect, align, justify, snap to face, and PartUV-style unwrap into a packed atlas.

### Splines

- Cubic Bezier splines support world/local space, free/aligned/mirrored tangents, per-point width/roll, closed loops, labels/tags, parent authoring, sampling frames/distances, and branch links that weld control points into connected networks.
- Authoring covers add/delete/duplicate, add/delete points, close/reverse/split/join, branch add/connect/disconnect/sync, snap to grid/mesh, offset, terrain corridor modification (`Flatten`, `Raise`, `Carve`, `Smooth`, `Restore`), and splat corridor painting/clearing; fields and gizmos edit transforms and points with grouped undo.
- Splines are persisted in `.blevel` sections 10 and 22 and feed PCG spline inputs and viewport overlays.

### Prefabs

- `.bprefab` files store an entity subtree with stable node IDs, node kinds (Node/Mesh/Light/Prefab_Ref), model asset sources, transforms, bounds, nested prefab references, sparse overrides, and physics authoring data; instantiation expands nested prefabs with cycle detection and applies overrides.
- The Prefabs section places instances as MapDB entities, tracks stable-ID to entity mappings, edits instance transforms, deletes instances, and edits instance-local overrides (name, asset, transform, bounds, light) with undo; `.bprefab` asset drops place undoable instances at the viewport cursor.
- A draft authoring flow creates/loads/saves `.bprefab` files, adds nodes from fields and asset pickers, and unpacks drafts into MapDB entities.

### Sockets

- Sockets are named frames attached to brushes, splines, generators, prefab instances, or the world, with transform, preview mesh (`.bmodel`/`.bmesh`), category, tags, accept/reject rules, max connections, angle limit, and scale bounds.
- Compatibility checks return explicit connection results (same socket, self owner, connection limit, rule rejection/acceptance, orientation, scale), and viewport/overlay support picks sockets, draws frames/preview meshes, and edits transforms with the shared gizmo.
- The Sockets inspector edits all socket fields and connections with coalesced undo; sockets persist in `.blevel` sections 19 and 32.

### Layers

- Editor-only layers carry visibility, lock, authoring-object membership, and MapDB entity membership with name snapshots for recycled-index detection; unassigned objects remain visible and editable.
- Layer UI edits names, visibility, lock, assignment/clear assignment, and add/remove with undo; hidden entities are temporarily hidden through MapDB flags and restored when unhidden or cleared.

### PCG graph and evaluation

- The PCG Graph panel is a CalcUI NodeGraph editor saved under `assets/graphs/pcg/` with New/Open/Save, subgraph navigation history, graph info editing, parameter declaration/editing, documentation readout, validation, and node-anchored diagnostics.
- The PCG graph kind uses typed pin labels (including UE5-style point/spline/landscape/texture/volume/spatial/param bitmask aliases), required/optional inputs, config constants, and shared type normalization.
- The node catalog covers terrain-grid, volume-grid, spline-point and level-socket samplers; scatter/cluster/generate/create-points samplers; merge/difference/intersect/union; density, bounds, distance, tag, splat, layer, texture, attribute, and point filters; transforms, project-to-terrain, align/rotate, scale, copy points, spacing guides, debug tags/draw, and math; UE5-named aliases, `Select`, `If`, `Get Point Count`, `Get Graph Parameter`, `Log`.
- Asset Type pipelines support `Asset Type`, `Place on Terrain` scatter/grid/sockets/spline/clusters methods, weighted/round-robin/stable-cell variant picking, variation rules (scale, yaw/pitch/roll, surface alignment, sink, density, seed semantics), `.bvar` foliage manifest expansion, and cooked-model/socket handoff.
- Mesh sampling nodes (`Surface Sampler`, `Mesh to Points`) perform deterministic area-weighted sampling over cooked `.bmodel`/`.bmesh` geometry; nav sampling uses the main-thread nav snapshot.
- Splat routing resolves layer names against the worker terrain snapshot, with `Splat Filter` modes (Any/Base, Selected, Exclude), `Splat Layer Route` fan-out, base wildcard, invert, and missing-layer diagnostics.
- Control flow supports `Branch`, `Switch` (up to four cases plus default), and bounded `For Loop` evaluating a referenced subgraph with per-iteration seed and implicit `Iteration`/`Loop Count` parameters; only selected branches evaluate.
- Subgraphs/Blueprints declare typed interface metadata (`interface:input:*` / `interface:output:*`), support nested evaluation with cycle rejection, and are collected into worker job requests.
- Graph parameters declared in `.bgraph` metadata resolve per-bounds overrides and bind `$Name` node configs; built-in `Scale` and `Variation` parameters are always available.
- Columnar point attributes support `Set Attribute`/`Attribute Filter` over Bool/Int/Float/Vec3 with comparisons; points store row indices so copies through filters/transforms/subgraphs preserve attributes.
- PCG assembly provides a socket catalog, constraint descriptors, and bounded greedy modular assembly with configurable max pieces/depth/candidates/tests and partial-failure reporting.

### PCG authoring, previews, commit, and bake

- PCG bounds/generators are authoring objects with Box/Sphere/Capsule/Spline/Terrain-Region shapes, local bounds + world transform, graph asset reference/metadata, seed, per-bounds parameters/overrides, preview flags, output policy, runtime policy, and partition cell size; the PCG panel edits name/seed/shape/assets/parameters/overrides, duplicates/deletes, binds spline inputs, and commits.
- Bounds/preview flags control overlay layers: bounds envelope, spacing guides, applied output, excluded/rejected points, density heatmap, and splat mask; ghosts report per-pipeline/layer and variant counts, clipped/excluded points, tile counts, and budget truncation, and stay separate from committed entities.
- Evaluation runs as cancellable editor jobs with snapshots of terrain, splat, nav, splines, assets, sockets, parameters, subgraphs, and graph text; preview status reports node stats, diagnostics, sampler hints, rejected points, output type/label, and source/graph hashes.
- Manual overrides keyed by stable point ID survive regeneration and can replace transform, asset slot, or variant; overrides are edited in the PCG panel and persisted in `.blevel`.
- Commit reconciles generated points by stable ID against the generator’s committed mapping, preserves existing entities and manual transforms, spawns model entities (with optional ECS archetype), removes stale entities, records undo snapshots, and reports creates/removals/stale mappings/overrides.
- Bake outputs a merged `.bmesh` + `.bmodel` pair or partitioned XZ cells with per-cell models/meshes and a `.bpcg` text manifest listing batches, bounds, and sources; runtime policies select editor-only, bake-for-runtime, or runtime opt-in.

### Terrain and material graphs

- The Terrain Graph panel is a dataflow graph with a single `Terrain Output` scalar and a Generate action; it saves `terrain.bgraph` and samples the graph on every terrain corner.
- The Terrain Material Graph and generic Material Graph panels share a node catalog covering texture samplers (with preview thumbnails and atlas/virtual-texture options), texture variation modes, split RGBA, constants, parameters, math, coordinate/utility nodes, material attributes, noise, normal map, triplanar/distance-fade/curvature/splat helpers, and terrain or PBR output sinks.
- Material graphs lower to the shared `shader_graph` IR and emit GLSL; the terrain sink bakes PBR slots, POM depth, alpha cutoff, triplanar, and shading-model options, while the PBR sink bakes geometry material data and cull/blend state.
- Saving/applying a material graph rebakes into `materials/materials.bmat` and requests a renderer material reload; the shared Preview panel receives the baked material through the extension preview provider.

### Script graph

- The Script Graph panel is an execution-kind CalcUI NodeGraph catalog with entry/flow/variable/math/logic/vector/input nodes and v1 host effects; it saves under `assets/graphs/script/script.bgraph` with New/Open/Save, type-checked wiring, and an inspector.
- Runtime execution is owned outside this extension by `BF_Graph` and the ECS script system; the panel authors the same `.bgraph` text the runtime loads.

### Validation and build

- Validation is GUI-free and reports bounded Info/Warning/Error issues for terrain dimensions/heights/regions/material graphs, splat data, brushes/faces, splines, PCG generator/graph/asset/override references, prefab sources/overrides/entity mappings, sockets/owners/rules/connections, layers, and empty level state.
- Build requires no validation errors, then cooks visible brushes to `brushes.bmesh`/`brushes.bmodel` and convex `.bcol` hulls, bakes the active terrain plus visible brush obstacles into a `.bnav` grid, and writes a deterministic `level.bbuild` manifest (`BBLD`) under `<asset root>/levels/<level>/` with artifact kinds/sizes and counts for terrain regions, entities, splines, prefabs, sockets, and layers.

### Environment, post, and project settings

- Level Tools edits HDR environment selection (discovered `assets/env` presets plus browse/apply), atmosphere coefficients and cloud layers, climate/weather geography/season and live weather previews, post-processing (exposure, tonemap, bloom, AO, AA/CMAA2, fog, colour grading, vignette, quality/shadow/terrain settings), volumetric fog, and optics scope/NVG/thermal settings plus brush-panel mask binding.
- Chunk/spatial and renderer-quality fields are edited through a validated read-modify-write patch of `project.toml` after confirmation, while per-level post/atmosphere/volumetric fog/climate values persist in `.blevel`.
- Settings are pushed to the renderer service and re-read when the panel becomes visible; per-map values fall back to project/engine defaults when absent.

### Shared authoring session and services

- `Service.odin` registers the Core Level Authoring Service exposing revision, terrain height/normal/splat/surface queries, and shared-session host/join/stop/sync/status calls for other extensions.
- The shared session uses a `BF_REP` dedicated-server/client RPC channel to exchange chunked, hashed snapshots of the active `.blevel` sidecar between host and up to eight peers; start/stop is deferred between frames and snapshot application happens in the level step.
- The extension supplies editor extension-point providers for picking, viewport press/context/pointer-blocked handlers, icons/icon clicks, asset drop/drag/open, preview material, and terrain-graph handlers, and reacts to host cancel/delete/tool-tab hooks by API version.

## Configuration and build

`BF_Editor_Level` is enabled in `Project/config/project.toml` as an extension entry:

```toml
[[extensions]]
name = "BF_Editor_Level"
enabled = true
version = { major = 0, minor = 1, patch = 0 }
```

`BF_Editor_Level.toml` declares an `Editor` extension with `Editor_Only`, capability `Editor`, target `BF_Editor` (minimum 0.2.0), and non-optional dependencies on `BF_Editor` (0.2.0), `BF_GPU` (0.0.1), and `BF_UI` (0.2.0).

Build and run through the Rune project profiles from `Project`:

```sh
cd Project
odin build ./rbs -out:rune.exe
./rune run EDITOR    # editor profile includes this extension
```

Run the extension tests directly:

```sh
odin test Engine/src/Extensions/BF_Editor_Level -define:ODIN_TEST_THREADS=1
odin check Engine/src/Extensions/BF_Editor_Level -no-entry-point
```

The extension is editor-only; headless project profiles disable `BF_Editor` and the editor extensions. Project-level chunk/graphics fields are written to `Project/config/project.toml` through the extension’s validated patch path.

## Planned features

**Now**

- Harden authoring workflows and regression coverage across brushes/CSG, terrain/regions, splines, prefabs, sockets, layers, PCG graphs/bounds/commit/bake, validation, and shared sessions.
- Keep PCG and material/terrain graph catalogs aligned with shared format and shader-graph capabilities, including remaining UE5-style node parity and diagnostics.

**Next**

- Complete PCG completion items: batched `parallel_for` point execution and per-point asset preview thumbnails.
- Connect authored socket rules and catalog data into PCG assembly recipes and remaining distribution paths; expand prefab/physics authoring convenience.
- Bulk instance sources for committed PCG/foliage output where the renderer’s indirect path can consume them.

**Then**

- Continued terrain authoring polish for tiled regions and huge worlds, richer PCG graph content (buildings/room recipes composed from contract APIs), and more complete material/script graph authoring flows.
- Deeper integration between authoring sidecars, cooked build artifacts, and runtime loading policies.

**Later**

- Broader domain content built on the PCG socket/assembly contracts, large-scene authoring validation passes, and additional optional-extension integrations beyond the current optics seam.

## Related documents

| Document | Description |
| --- | --- |
| [`README.md`](../../../../README.md) | Root project overview, module/extension layout, and test commands |
| [`Engine/src/Core/Editor/editor_extension.odin`](../../Core/Editor/editor_extension.odin) | Editor extension point, tool/tab/dialog/undo, pick and viewport hooks |
| [`Engine/src/Core/Editor/level_service.odin`](../../Core/Editor/level_service.odin) | Level Authoring Service ABI and terrain query types |
| [`Engine/src/Core/Editor/editor_selection.odin`](../../Core/Editor/editor_selection.odin) | Shared authoring selection and stable object IDs |
| [`Engine/src/Core/Editor/file_dialog.odin`](../../Core/Editor/file_dialog.odin) | Editor file-dialog service |
| [`Engine/src/Shared/Asset_Formats/container.odin`](../../Shared/Asset_Formats/container.odin) | Shared asset container used by `.blevel`, `.bprefab`, `.slayer`, `.bbuild` |
| [`Engine/src/Shared/Asset_Formats/pcg_graph.odin`](../../Shared/Asset_Formats/pcg_graph.odin) | PCG graph metadata/parameter helpers |
| [`Engine/src/Shared/Asset_Formats/material_graph_bake.odin`](../../Shared/Asset_Formats/material_graph_bake.odin) | Material graph bake into `.bmat` records |
| [`Engine/src/Shared/Asset_Formats/foliage_variants.odin`](../../Shared/Asset_Formats/foliage_variants.odin) | `.bvar` variation manifest format |
| [`Engine/src/Shared/Editor_Graph/Graph_Panel.odin`](../../Shared/Editor_Graph/Graph_Panel.odin) | Shared CalcUI graph panel shell and inspector |
| [`Engine/src/Shared/Shader_Graph/ir.odin`](../../Shared/Shader_Graph/ir.odin) | Shared shader IR consumed by material lowering |
| [`Engine/src/Modules/BF_Graph/BF_Graph.odin`](../../Modules/BF_Graph/BF_Graph.odin) | Runtime graph documents, Script VM, animation catalogs/compiler |
| [`Engine/src/Modules/BF_GPU/README.md`](../../Modules/BF_GPU/README.md) | Terrain, decals, overlays, post, atmosphere, and preview rendering |
| [`Engine/src/Modules/BF_UI/README.md`](../../Modules/BF_UI/README.md) | CalcUI/NodeGraph facade used by the authoring panels |
| [`Docs/Physics.md`](../../../../Docs/Physics.md) | Physics docs, budgets, and benchmarks |
| [`Engine/src/Extensions/BF_Editor_Anim/README.md`](../BF_Editor_Anim/README.md) | Animation and Rig graph authoring panels |
| [`Engine/src/Extensions/BF_GUI_Editor/README.md`](../BF_GUI_Editor/README.md) | CalcUI scene authoring panel |
| [`Engine/src/Extensions/BF_Foliage/README.md`](../BF_Foliage/README.md) | Foliage generation and PCG/foliage handoff |

## License

`BF_Editor_Level` inherits Bifrost Engine’s license selection agreement. See the root [`LICENSE`](../../../../LICENSE) for the **Commercial Engine License (CEL)** and **Open Community Game License (OCGL)** options, with full texts under [`LICENSES/`](../../../../LICENSES).
