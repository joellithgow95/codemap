# Proposal: Native macOS App V2 — Graph & Strata Views, GitHub API + Auth, and Live Repo Watching

- **Issue:** #31
- **Change ID:** `mac-app-v2`
- **Status:** Proposed / In Implementation

## Summary

Upgrade the native macOS SwiftUI + RealityKit application (`mac/`) from V1 (City view + local git scanning) to V2 parity with the browser client (`web/`):

1. **Graph & Strata 3D Views (`CodeMapCore`, `CodeMapScene`, `CodeMapApp`):**
   - Add layered `StrataLayout` in `CodeMapCore` alongside the existing treemap `CityLayout` and force-directed `GraphLayout`.
   - Render all three views (`City`, `Graph`, `Strata`) in `CodeMapScene` using the canonical Light ("Drafting Paper") and Dark ("Ink Blueprint") `ThemePalette` with matte shaded geometry, crisp ink edges, and zero bloom. Keep batched meshes and analytical picking responsive on large repositories.
   - Wire view switching (`City` / `Graph` / `Strata`) via floating toolbar chips, bare keyboard shortcuts (`1`/`2`/`3`), menu commands (`⌘1`/`⌘2`/`⌘3`), and `.codemap/guides/` `view:` steps (with step carry-over).
2. **Native GitHub API Client & Authentication (`CodeMapData`, `CodeMapApp`):**
   - Implement `GitHubClient` in `CodeMapData` using `URLSession` to produce the canonical map document for any public or private GitHub repository (`owner/name`, `owner/name@ref`, `owner/name#123`, or GitHub URL), including repo tree, commit history + patches, lazy remote file fetching, open PR listing, whole-PR markdown diffs (`pull.patches`), and PR comment guides (`<!-- codemap-guide -->`).
   - Implement `GitHubAuthStore` in `CodeMapData` supporting macOS Keychain PAT storage (Security framework) and optional on-demand `gh auth token` lookup via `Process` argument arrays only (never a shell).
   - Add remote GitHub/PR loading UI, open PR picker, Keychain / `gh` auth controls, PR comment guide playback with author attribution, and whole-PR vs selected-commit markdown diff toggle in `CodeMapApp`.
3. **Live Local Repository Watching (`CodeMapData`, `CodeMapApp`):**
   - Implement `LocalRepoWatcher` in `CodeMapData` monitoring `.git/HEAD`, `.git/index`, `.git/refs`, and working-tree file changes (including worktree `gitdir` resolution) with debounced background rescans.
   - Apply rescans in `AppState` and `CitySceneController` without resetting camera framing or losing selection/navigation state unnecessarily.

## Required Impact Assessment

### Map Document Schema
- **Backward-compatible addition:** `PullRequestMetadata` in `CodeMapCore` gains an optional `state: String?` field (`"open"`, `"closed"`, `"merged"`) to match `web/src/github.js`.
- **Producer parity:** Native `CodeMapData.GitHubClient` emits the exact canonical map document shape (`repo`, `head`, `branch`, `generated`, `source: "github"`, `owner`, `truncated`, `treeTruncated`, `pull` with `patches`, `commits`, and `files` with `sha`, `binary`, `remote: true`, lazy `text: nil`, `status: "clean"`), staying in lockstep with `scan/scan.py`, `web/src/github.js`, and `web/src/local.js`.

### CSP / Network Surface
- **Web CSP (`netlify.toml`):** Unchanged. No web files or network hosts are added.
- **Native macOS network surface:** `CodeMapData.GitHubClient` communicates strictly over HTTPS with `https://api.github.com` (carrying optional `Authorization: Bearer <token>`) and `https://raw.githubusercontent.com` (unauthenticated raw file fetches only; tokens are strictly forbidden on non-`api.github.com` hosts).
- **Token isolation:** Personal access tokens are stored exclusively in the macOS Keychain (`com.joellithgow.codemap.github`) or held transiently in memory when sourced from `gh auth token`. Tokens are never logged, never persisted to `UserDefaults` or disk, and never bundled.
- **Subprocess safety:** `/usr/bin/git` and `gh` (`["auth", "token"]`) are invoked exclusively via `Process` with explicit argument arrays — never `/bin/sh -c`.

### Untrusted Text Rendering
- All strings from remote GitHub repos, PR titles, PR authors, commit subjects, file paths, file contents, and PR comment guides (`<!-- codemap-guide -->`) are treated as untrusted input.
- PR comment guides pass through `GuideParser` with strict limits (64 KB, no YAML aliases/anchors, unique keys, fixed vocabulary) and are rendered verbatim as plain text (`Text(verbatim:)`) alongside the comment author's handle.
- Markdown rendering in `MarkdownDiffView` renders safe inline syntax without executing HTML or scripts.

### Web / macOS Visual Parity
- **Views:** `City` (treemap towers + district borders), `Graph` (3D force-directed octahedron nodes + directional quiet/hot import edges, floor/districts hidden), and `Strata` (commit-layered slabs stacked by commit chronology and colored via canonical `COMMIT_STOPS` over city footprints) match `web/src/data.js` and `web/src/main.js`.
- **Palette:** Both Light ("Drafting Paper") and Dark ("Ink Blueprint") `ThemePalette` tokens remain locked to `web/src/theme.js` and `joellithgow-design-system` (`JRLDesktop`), with matte shading, crisp ink edges, and zero bloom.
- **Interactions:** Shortcuts `1`/`2`/`3` switch views (`City`/`Graph`/`Strata`), `L` cycles lenses, double-click focuses folder in City/Strata or frames node in Graph, and markdown files in PRs default to whole-PR diff with a toggle to selected commit diff.
