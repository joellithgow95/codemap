# Proposal: Ownership, Bus Factor, and Offboarding Simulation Lenses

- **Issue:** joellithgow95/codemap#37
- **Status:** Proposed / In Implementation

## Summary

Add two analytical lenses—**Ownership** and **Bus Factor**—plus interactive **Offboarding Simulation** to both the Web (`web/`) and native macOS (`mac/`) clients, computed entirely from existing map document fields (`files[].blame`, `commits[].author`, `commits[].files[].add/del`, and `files[].authors`).

## Impact Checklist

- **Map document schema:** **None.** All ownership shares, contributor rankings, bus-factor risk scores, and offboarding exposure metrics are derived purely on the client side in `web/src/data.js` and `mac/Sources/CodeMapCore/Ownership.swift`. No fields are added or altered in `scan/scan.py`, `web/src/github.js`, `web/src/local.js`, or `CodeMapData`.
- **CSP / network surface:** **None.** No new network hosts, API calls, inline scripts, workers, font sources, or external dependencies are introduced.
- **Untrusted text rendering:** Author names originate from arbitrary git repositories and are untrusted input.
  - On the Web, every author name interpolated into `innerHTML` (legend buttons, offboarding summary, hover tooltip, inspector ownership breakdown) and into HTML attributes (`data-author`, `title`) passes through `esc()`.
  - On macOS, SwiftUI renders author names strictly via `Text(verbatim:)`.
- **Guides lens vocabulary:** Adds `ownership` and `busfactor` to the fixed `lens` vocabulary in `openspec/specs/guides/spec.md`, `web/src/guide.js`, and `mac/Sources/CodeMapCore/Guide.swift`. Guide steps using `lens: ownership` or `lens: busfactor` parse, validate, and carry over identically across Web, CI (`web/scripts/check-guides.mjs`), and macOS.
- **Web / macOS visual parity:** Both clients share:
  - The same 12-color Architectural Maquette categorical author palette (`authorColors`) plus neutral overflow (`authorOverflow`) and unknown (`authorUnknown`) colors in Light (Drafting Paper) and Dark (Ink Blueprint) themes.
  - The same 5-stop Bus Factor risk ramp (`busFactorStops`), combining single-author concentration with normalized file size and churn so trivial small files remain quiet while large, high-churn solo towers highlight cleanly.
  - The same interactive Offboarding Simulation in the Ownership legend: clicking contributor rows toggles them as departed/muted, dims unaffected towers, highlights exposed towers (`lostShare >= 0.5` or primary author muted) in coral (`offboardingExposed`), displays the exposed file count, and provides a `Clear` control.
  - The same Ownership breakdown bar and contributor list in the file inspector, indicating whether shares are derived from line-level `blame` or commit-weighted `commits`.

## Ownership & Bus-Factor Model

1. **Author Shares (`source: "blame" | "commits"`):**
   - If `files[].blame` contains valid in-range commit indices (`0 <= idx < commits.length`), count blamed lines per `commits[idx].author`, ignoring out-of-range indices (`-1`, etc.), and tag `source = "blame"`.
   - Otherwise, aggregate per-file commit events weighted by `max(1, ev.add + ev.del)` per `commits[ev.commit].author` (falling back to equal weights across `files[].authors` when events are empty), and tag `source = "commits"`.
   - Sort shares descending by weight with deterministic ascending author-name tie-breaking.
2. **Bus Factor Risk (`0..1`):**
   - Combines a piecewise concentration score from `topShare` (steep ramp above `0.75`, reaching `1.0` for solo ownership) with a log-normalized size/churn impact factor dampened for tiny files, preventing 5-line config files from triggering false-positive high risk.
3. **Repo Contributor Ranking (`authors`):**
   - Ranks contributors across active files by primary-owned `fileCount` descending, then `totalWeight` descending, then name ascending, assigning stable `colorIndex` values.
4. **Offboarding Simulation:**
   - Given a set of muted/departed authors, computes each file's `lostShare` (sum of muted authors' shares) and marks the file `exposed` when `lostShare >= 0.5` or its `primaryAuthor` is muted.
