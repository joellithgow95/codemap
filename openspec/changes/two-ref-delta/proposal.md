# Change Proposal: Two-Ref / Timeline Range Delta Mode (Before → After City)

- **Issue:** #38
- **Status:** Proposed / In Implementation

## Summary

Add a Timeline Range Delta ("Before → After City") compare mode to both the Web and native macOS clients. Users can pin any timeline stop `A` as a base reference and scrub freely to any stop `B` (including the working tree) to inspect the net structural delta across `(A, B]`. When a pull request is loaded (`data.pull`), a one-click **Whole PR** compare button spans the PR's full commit range.

## Impact Assessment (per `openspec/config.yaml`)

- **Map document schema:** **None.** Range deltas are computed purely from existing map document fields (`commits`, `files`, `existsAt`, `locAt`, and rename-resolved `events`). Zero changes are required in `scan/scan.py`, `web/src/github.js`, `web/src/local.js`, or Swift `CodeMapData`.
- **CSP / network surface:** **None.** No new external hosts, scripts, workers, fonts, or network requests are introduced. `netlify.toml` remains unchanged.
- **Untrusted text rendering:** All range labels and inspector delta details (commit short SHAs, commit subjects, authors, dates, file paths) originate from untrusted repository data and MUST pass through `esc()` before reaching `innerHTML` on the web, and `Text(verbatim:)` in SwiftUI on macOS.
- **Web / macOS visual parity:** Both Light ("Drafting Paper") and Dark ("Ink Blueprint") palettes define identical range-delta colors and cap accents in `web/src/theme.js` and `mac/Sources/CodeMapCore/ThemePalette.swift`:
  - `added`: Teal (`#4ecdc4`) rising tower.
  - `deleted`: Low ghosted wireframe footprint (`#c81e1e` light / `#ff6b6b` dark) positioned on its original lot so removed files remain visible and inspectable in place.
  - `grew`: Sage-green (`#7bc96f`) tower with a crisp proportional teal top growth cap (`#14706a` light / `#4ecdc4` dark).
  - `shrank`: Warm amber-coral (`#f28f52`) tower with a crisp proportional crimson/coral top shrink cap (`#c81e1e` light / `#ff6b6b` dark).
  - `modified`: Architectural yellow (`#ffe66d`) tower (touched in range with net-zero LOC change).
  - `unchanged`: Calm clean-tower fill (`#ffffff` light / `#1b1b1b` dark).
  - `absent`: Hidden (did not exist at `A` or `B`).

## Scope

1. **Pure Range-Delta Model (`web/src/data.js`, `mac/Sources/CodeMapCore/RangeDelta.swift`):**
   - `computeRangeDelta(model, fromIndex, toIndex)` normalizing any timeline pair into `0 <= A <= B <= count`.
   - Per-file classification (`added`, `deleted`, `grew`, `shrank`, `modified`, `unchanged`, `absent`) with `locA`, `locB`, `deltaLoc`, `addedLines`, `deletedLines`, `touchingCommits`, and `dirtyInWorktree`.
   - Aggregate summary counts (`added`, `deleted`, `grew`, `shrank`, `modified`, `unchanged`, `absent`, `totalDeltaLoc`, `totalAddedLines`, `totalDeletedLines`).
2. **Web Client (`web/index.html`, `web/src/theme.js`, `web/src/main.js`, `web/src/style.css`):**
   - Timeline bar Pin Base (`A`) / Clear Compare controls, `C` keyboard shortcut, active `<shortA> → <shortB>` badge, visual track highlight, and one-click **Whole PR** compare when `data.pull` is loaded.
   - 3D city/graph/strata range-delta rendering (including low wireframe ghost footprints for deleted files and proportional top delta caps for grew/shrank towers).
   - Folder tree `+A ~M -D` counts and `CHANGED` filter scoped to the full `A..B` range.
   - File inspector `A → B` net delta summary (`locA → locB`, `+add / -del`, and touching commits in `(A, B]`).
   - Styling exclusively via semantic `--jrl-*` tokens and `light-dark()`.
3. **macOS Client (`CodeMapCore`, `CodeMapScene`, `CodeMapApp`):**
   - Matching pure Swift `computeRangeDelta` and `ThemePalette` delta colors (AppKit-free).
   - RealityKit range-delta tower rendering (AppKit-free) with ghosted wireframe footprints for deleted files and proportional top caps for grew/shrank towers.
   - Pin Base (`A`) / Clear Compare / Whole PR controls in `TimelineBarView.swift` & `AppState.swift`, range-scoped `FolderTreeSidebar.swift`, and `A → B` delta summary in `InspectorPanelView.swift`.
4. **Tests (`mac/Tests/CodeMapCoreTests/RangeDeltaTests.swift`):**
   - Unit tests covering added, deleted, renamed, grew, shrank, modified-same-LOC, unchanged, absent, working-tree endpoints, reversed/clamped indices, binary files, and Light/Dark palette parity.
