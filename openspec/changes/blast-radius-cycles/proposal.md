# Change Proposal: Transitive Dependency Blast Radius & Circular Import Cycles

- **Issue:** #35 ("Show transitive dependency blast radius and circular import cycles")
- **Status:** Proposed / In Implementation

## Why

CodeMap already extracts intra-repo `imports` for every file, and draws 1-hop incoming and outgoing arcs when a file is selected. That shows immediate neighbors, but two common architectural questions remain hard to answer at a glance:

1. **Blast radius:** If I edit this core file, how far does the impact ripple downstream across the codebase and how many districts does it touch?
2. **Circular imports:** Which files form circular dependency tangles (`a -> b -> a`, multi-file strongly connected components, or self-imports)?

## Scope & Impact Assessment

- **Map document schema:** **None.** Reverse import adjacency (`importedBy`), bounded BFS blast radius, and Tarjan's strongly connected components (SCC) cycle detection are derived purely in client model code from the existing `files[].imports` array. No changes are required in `scan/scan.py`, `web/src/github.js`, `web/src/local.js`, or Swift `CodeMapData`.
- **CSP / network surface:** **None.** No new network hosts, scripts, workers, fonts, or external dependencies are introduced.
- **Untrusted text rendering:** All repository file paths and folder names rendered in the blast-radius summary, downstream dependents list, and cyclic file list pass through `esc()` before reaching `innerHTML` on the web client, and render via `Text(verbatim:)` on macOS.
- **Web / macOS visual parity:** Both clients share identical graph-analysis algorithms and canonical Architectural Maquette palettes:
  - Concentric blast-radius depth stops (hops 1, 2, 3, 4+) in both Light ("Drafting Paper") and Dark ("Ink Blueprint") themes, synced between `web/src/theme.js` and `mac/Sources/CodeMapCore/ThemePalette.swift`.
  - Bold coral cycle highlights (`#c81e1e` light / `#ff6b6b` dark) for cyclic towers and cyclic directed import arcs.
  - Matching inspector blast-radius depth controls (`1` / `2` / `3` / `All`), reach readout (`Reaches N files · M districts`), and Cycles toggle with clickable cyclic file navigation.
  - Web CSS uses semantic `--jrl-*` tokens and `light-dark()` exclusively, and `CodeMapCore` / `CodeMapScene` remain strictly AppKit-free.

## What Changes

### 1. Pure Graph Analysis (`web/src/data.js`, `mac/Sources/CodeMapCore/GraphAnalysis.swift`)
- Build reverse import adjacency (`importedBy`: who imports each file) from existing `files[].imports` during model construction.
- `computeBlastRadius(model, filePath, maxDepth)` performs bounded BFS over reverse imports for `maxDepth` in `1`, `2`, `3`, or `Infinity` (`.all` in Swift), returning shortest-hop `distances` (`path -> hopDistance`), shortest-hop spanning `edges` for clean arc rendering, total downstream `fileCount`, and unique affected folder `districtCount`.
- `computeImportCycles(model)` runs iterative Tarjan's SCC once per model load, collecting every SCC with size `> 1` or explicit self-loop (`a -> a`), returning the cyclic file set, deterministically sorted cycle groups, and cyclic directed edges `(from, to)` staying within the same SCC.

### 2. Web Client (`web/index.html`, `web/src/theme.js`, `web/src/main.js`, `web/src/style.css`)
- Add `blastStops`, `blastArcStops`, `cycleFill`, `cycleEdge`, and `cycleArc` to `THEMES.light` and `THEMES.dark`.
- Show a compact blast-radius bar (`BLAST`, `1` / `2` / `3` / `ALL`, and `Reaches N files · M districts`) in the file inspector when a file is selected. At depth `> 1` or when enabled, shade downstream towers in concentric hop tones, draw clean transitive BFS arcs colored by hop, and update the legend.
- Add a **Cycles** toggle (`C` shortcut) in the HUD with cycle count badge and clickable cyclic file popover so users can jump straight to tangled files, highlighting cyclic towers and cyclic import arcs in bold coral across City, Strata, and Graph views.

### 3. Native macOS Client (`CodeMapCore`, `CodeMapScene`, `CodeMapApp`)
- Add `GraphAnalysis.swift` in `CodeMapCore` and store precomputed `cycles` on `CodeMapModel`.
- Add matching blast-radius and cycle colors in `ThemePalette.swift` and render concentric tower shading, hop-tiered transitive arcs, and bold coral cycle highlights/arcs in `CitySceneController`.
- Add blast-radius depth controls, reach summary, and cycle indicator in `InspectorPanelView` / `AppState`, plus a **Cycles** toggle and clickable cycle picker in `MainWorkspaceView`.
- Add unit tests in `mac/Tests/CodeMapCoreTests/` covering depth 1/2/3/All BFS, diamond graphs (shortest hop wins), disconnected nodes, multi-node cycles, self-loops, and acyclic graphs.
