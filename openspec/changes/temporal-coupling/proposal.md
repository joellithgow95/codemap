# Temporal Coupling (Hidden Co-Change Bridges)

Tracks GitHub issue #36: "Show temporal coupling (hidden co-change bridges) between files".

## Motivation

Static imports capture explicit code dependencies, but many architectural dependencies are
implicit: pairs of files that repeatedly change together in git history (e.g. a schema and a
client parser, a REST route and its test/fixture, or twin Web and macOS modules) without
importing each other. Highlighting these temporal coupling bridges helps readers spot hidden
contracts and fragile co-change hotspots directly in the 3D maquette and file inspector.

## Specification Summary

1. **Pure model computation (Web `web/src/data.js` and macOS `CodeMapCore`):**
   - Computed strictly from `commits[].files` after rename resolution (`old -> path`, up to 20 hops).
   - Bulk/formatting commits touching `> 25` files are excluded before counting.
   - Over the remaining commits, count per-file commit touches (`fileCommitCount`) and unordered
     file-pair co-changes (`sharedCommits`).
   - Retain pairs with `sharedCommits >= 3` and co-change ratio
     `sharedCommits / min(countA, countB) >= 0.4`.
   - Record `jaccard = sharedCommits / (countA + countB - sharedCommits)` and
     `hasStaticImport` (true if either file statically imports the other) so truly hidden bridges
     are clearly distinguished from explicit imports.
   - Sort each file's coupled neighbors by `sharedCommits` descending, then `ratio` descending,
     then `jaccard` descending, then `path` ascending, capped at the top 12 neighbors per file.

2. **3D scene & HUD presentation (Web & macOS):**
   - When a file is selected and coupling bridges are enabled, draw dashed/segmented quadratic
     Bézier coupling arcs (`arcCoupling`) to each existing coupled neighbor, elevated slightly
     above solid static import arcs to avoid overlap when a pair has both.
   - Add a HUD / toolbar toggle (`BRIDGES` / `Bridges`, shortcut `B`) to show or hide coupling
     arcs cleanly without rebuilding scene towers.
   - Add a collapsible **Coupled Files** section in the file inspector listing each coupled file's
     path, shared-commit count, co-change percentage, and a subtle `HIDDEN` badge when
     `hasStaticImport` is false; clicking a row selects and frames that file.

## Contract & Policy Impact

- **Map document schema:** None. Temporal coupling is derived entirely from existing
  `commits[].files` and `files[].imports` data; no producer (`scan/scan.py`, `web/src/github.js`,
  `web/src/local.js`, `CodeMapData`) changes are required.
- **CSP / network surface:** None. No new network hosts, scripts, workers, or dependencies are
  introduced.
- **Untrusted text rendering:** All coupled file paths rendered in the Web inspector and HUD pass
  through `esc()` before reaching `innerHTML` (and in SwiftUI use `Text(verbatim:)`).
- **Web / macOS visual parity:** Canonical Light ("Drafting Paper", `#9a5600`) and Dark
  ("Ink Blueprint", `#f5b841`) `arcCoupling` colors are defined in lockstep in `web/src/theme.js`
  and `mac/Sources/CodeMapCore/ThemePalette.swift`. Web CSS uses semantic `--jrl-*` tokens and
  `light-dark()` exclusively (no `--jrl-palette-*` or `@media (prefers-color-scheme)`). Both
  clients render dashed/segmented coupling arcs, expose the `BRIDGES` toggle, and provide a
  clickable **Coupled Files** inspector section.
