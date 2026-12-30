# AGENTS.md: web/src/

<!-- KEEP THIS FILE IN SYNC with the modules below and with the map document producers. -->

| Module | Role |
|--------|------|
| `main.js` | Everything on screen: loads a map, builds the Three.js Architectural Maquette scene (matte `MeshLambertMaterial` + ink edges, direct render without bloom), runs the frame loop, renders the HUD panels, handles input, live-switches themes |
| `theme.js` | Canonical Light (Drafting Paper) and Dark (Ink Blueprint) 3D scene palettes (`THEMES`), `resolveScheme()`, `getTheme()`, and `onSchemeChange()` listener for `jrl-scheme-change` and OS preference changes |
| `data.js` | Pure model code: `buildModel` (per-file history across renames, lines at each commit), `computeTemporalCoupling` (co-change bridges), `buildTree`, `layoutCity` (treemap → tower and district boxes), `layoutGraph` (force layout of imports) |
| `github.js` | Builds a map document in the browser from the GitHub API + raw content host; with `spec.pull` the history is that PR's commits over the tree at its head, and `listPulls` feeds the menu's PR picker |
| `local.js` | Builds a map document from a folder the user picks (`showDirectoryPicker`, or `<input webkitdirectory>`): `.gitignore`-aware walk, last N first-parent commits diffed with jsdiff, working tree vs HEAD by blob hash |
| `git.js` | Read-only `.git` reader for `local.js`: HEAD and refs, loose objects, packfiles and delta chains, inflated with the native `DecompressionStream` |
| `parse.js` | Language detection, symbol and import extraction, and the file-size limits shared by the browser loaders (the scanner has its own in Python) |
| `highlight.js` | Regex syntax highlighter for the code panel; escapes everything it emits |
| `markdown.js` | Pure: renders markdown source to HTML with added lines marked and removed lines shown struck through (`renderMarkdown(text, patch)`). Escapes everything first; no raw HTML, no images, http(s) links only. Feeds the file panel's READ tab (rendered, wrapped, fold sections, CHANGES ONLY, jump between changes). A PR load carries `pull.patches` (whole-PR diff of each changed markdown file, from `pulls/N/files`) so READ marks the whole PR, with a toggle to the selected commit |
| `guide.js` | Pure (no DOM, no network): parses and validates guide YAML, resolves `path#symbol` anchors, maps a step's `commit` to a timeline index. Shared by the app and `scripts/check-guides.mjs` |
| `feedback.js` | Builds the FEEDBACK link: a prefilled new-issue URL on GitHub (`FEEDBACK_REPO` is the one place the tracker is named). No network access: the app only builds a link |
| `style.css` | HUD styling built on `joellithgow-design-system` (`index.css`) and self-hosted `@fontsource-variable` Fraunces + IBM Plex Sans. Uses semantic `--jrl-*` tokens and `light-dark()` (never `--jrl-palette-*` or `@media (prefers-color-scheme)`). The `max-width: 720px` block is the phone layout: a dock of toggles (`setPop` in `main.js`) opens one popover at a time, the guide and file panel are bottom sheets, no hover tooltip, an `↑` button (`renderUpButton`) zooms out of a focused folder, and a guide step's lit blocks get small name tags (`syncSpotTags`); the file sheet has a drag grip that snaps to peek / half / full (`initPanelResize`, `setSheet`) and opens tall for markdown. On desktop the same grip, on the panel's left edge, drags its width (`--panel-w` on `:root`). `.label.name` tags are file names shown over nearby towers (`updateNameTags`: a pool of 40, perspective distance or ortho span, screen-space de-overlap, skipped under HUD boxes) |

## The map document

Produced by `scan/scan.py` (local), `github.js` (`source: 'github'`) and `local.js`
(`source: 'local'`). All three must stay compatible.

```
{ repo, head, branch, generated, [source, owner, truncated, treeTruncated, pull],
  commits: [ { sha, short, author, date, subject,
               files: [ { path, old, add, del, status, patch, truncated } ] } ],   // oldest first
  files:   [ { path, lang, loc, bytes, text, symbols, imports, commits, added, deleted,
               authors, tracked, status, dirtyLines, blame, [sha, binary, remote] } ] }
```

`text` is `null` when not embedded (binary, oversized, or not fetched yet). GitHub loads fetch it
lazily on open. `blame[i]` is a commit index (empty for both browser loaders). `status` is the
working-tree state (`clean` for GitHub loads; `clean`, `modified` or `untracked` for local ones).

## Guides

A guide is `.codemap/guides/<name>.yaml` in the repo being mapped (durable, committed) or a PR
comment holding the `<!-- codemap-guide -->` marker and a fenced yaml block (ephemeral, newest
wins, author shown). `main.js` loads them after the map (`initGuides`), shows the GUIDE button
when there are any, and runs a step with `showStep`: view, lens and commit carry over when a step
omits them; `folder` and `focus` do not. `?guide=<name>&step=N` opens one (`pr` for the comment, `url` for `?guideurl=`, which fetches one guide from `raw.githubusercontent.com` only, the host the CSP already allows).

```yaml
version: 1
title: How auth works
steps:
  - title: Entry point
    note: Plain text only.
    focus: [src/api/chat.ts, src/auth.ts#verifyToken]   # path or path#symbol
    folder: src/api        # optional: focus this folder
    view: city             # city | graph | strata
    lens: change           # change | language | churn | age | ownership | busfactor
    camera: iso            # iso | top | front | side
    commit: latest         # latest | first | working | sha prefix
```

`overlays` is reserved for later and ignored. Anchors use symbols from `parse.js`, so they are
only checked where the file's text is loaded; CI checks them all.

## main.js layout

Top to bottom: load (OAuth completion, `?local` folder picker / `?gh=` (+ `&pr=`) / `?repo=` / manifests) → model and layouts → scene
objects (towers, nodes, strata slabs, district outlines and labels) → `applyState()` (recolour and
resize for the current commit, lens and focus) → camera (presets, `fitView`, ortho/perspective
swap, map-mode controls) → focus (`computeFocus` pushes sibling folders apart as rigid blocks) →
HUD renderers (`renderTree`, panel views, legend) → menu, keys overlay and search → keyboard →
`frame()`.

## Rules

- **Borders that pan are fat lines.** District outlines use `LineSegments2`/`LineMaterial` (shader-antialiased, width in px), not `LineBasicMaterial`: a GL line is 1px and unsmoothed on many GPUs even with MSAA, so it crawls while panning.
- **Design system tokens only.** In `style.css`, use semantic `--jrl-*` tokens and `light-dark()`; never use `--jrl-palette-*`, never write `@media (prefers-color-scheme)`, and pair accent fills with `--jrl-color-on-accent` text and `--jrl-color-border` outlines. Keep 3D palette updates in `theme.js` synced with `openspec/specs/visual-system/spec.md`.

- **Feedback is a link, never a request.** FEEDBACK opens `feedback.js`'s URL in a new tab
  (`<a target="_blank" rel="noopener noreferrer">`), so there is no token, API call or CSP change.
  Don't turn it into a form (`form-action 'none'`) or a `fetch`. The map's repo name goes into the
  URL only for a bundled demo or a GitHub load made without a token (`source.publicName` in
  `main.js`); scans, picked folders and anything unsure leave it out.

- **Escape everything from a repo.** Paths, names, commit subjects, authors and dates go through
  `esc()` before `innerHTML`. `esc()` covers quotes, so it is safe in quoted attributes too.
  Don't write a new sink that skips it.
- **Network goes through `github.js`.** Only `https://api.github.com` (with the token) and
  `https://raw.githubusercontent.com` (without it). A new host needs a CSP change in `netlify.toml`.
  `local.js` and `git.js` make no requests at all; keep it that way.
- **State drives rendering.** Change `state`, then call the renderer (`applyState`, `renderTree`,
  `renderPanel`). Don't patch DOM fragments ad hoc.
- **Animate, don't jump.** Positions and heights ease toward targets in `frame()` (`vis` = current,
  `focus` / `target` = goal). Camera moves go through `flyTo` / `flyToFit`.
- **Both cameras.** Anything that reads the camera uses the `camera` binding (perspective or
  orthographic). Projection changes go through `applyViewShift()` so the code-panel offset holds.
