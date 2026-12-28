# AGENTS.md: mac/

<!-- KEEP THIS FILE IN SYNC with Package.swift, scripts/bundle-app.sh and the targets below. -->

Native macOS app (macOS 15+, Swift 6.2, SwiftUI + RealityKit) and companion `codemap` CLI. Uses the
same map document JSON contract as the browser app and Python scanner.

## Map

| Path | What |
|------|------|
| `Package.swift` | SwiftPM manifest: 3 library modules (`CodeMapCore`, `CodeMapData`, `CodeMapScene`) + 2 executables (`CodeMapApp`, `codemap`) |
| `Sources/CodeMapCore/` | Map document model, city (`CityLayout`), force-directed import graph (`GraphLayout`), and layered commit strata (`StrataLayout`) engines, themes, guides, and search. Pure Swift — **no AppKit/UIKit** |
| `Sources/CodeMapData/` | Local git checkout scanner (`/usr/bin/git` via argument arrays), native GitHub REST client (`GitHubClient`), Keychain + `gh auth token` auth (`GitHubAuth`), debounced `FSEventStream` live repo watcher (`LocalRepoWatcher`), bundled demo loader, JSON decoding |
| `Sources/CodeMapScene/` | RealityKit 3D scene builders (City, Graph, and Strata renderers + procedural meshes) and camera/interaction primitives. **No AppKit** |
| `Sources/CodeMapApp/` | macOS SwiftUI + AppKit shell, `JRLDesktop` chrome, GitHub repo/PR sheet (`GitHubOpenSheet`), `codemap://` URL handling, folder picker and Finder drag-and-drop |
| `Sources/codemap-cli/` | Zero-dependency `codemap` CLI (`codemap [path]` → `codemap://open?path=...`) |
| `Tests/` | `CodeMapCoreTests` and `CodeMapDataTests` |
| `assets/AppIcon.svg` | 1024×1024 vector app icon rendered to `AppIcon.icns` at bundle time |
| `scripts/bundle-app.sh` | Builds release `build/CodeMap.app` (with `codemap` CLI, `AppIcon.icns`, and public `DemoMaps/`), signs it, and optionally installs to `~/Applications/` and `~/.local/bin/codemap` |

## Why the 4-module split

- `CodeMapCore` (pure Foundation/Swift) and `CodeMapScene` (RealityKit only) stay strictly
  AppKit-free so the map model, layout math, and 3D scene can target visionOS / XR without porting
  desktop UI code.
- `CodeMapData` isolates local process/filesystem I/O (git scanning and demo loading) from pure
  layout logic.
- `CodeMapApp` owns all macOS-specific chrome (`NSWindow`, `NSOpenPanel`, `JRLDesktop`, URL scheme
  and Finder drop handling).

## Commands

All from `mac/`:

```sh
swift build                                   # debug build of all libraries and executables
swift test                                    # run CodeMapCoreTests + CodeMapDataTests
swift run CodeMapApp                          # run the macOS app from SwiftPM
scripts/bundle-app.sh                         # build signed mac/build/CodeMap.app
scripts/bundle-app.sh --install               # also install ~/Applications/CodeMap.app + ~/.local/bin/codemap
```

Set `CODEMAP_SIGN_IDENTITY` to sign with a local certificate instead of ad-hoc (`--sign -`):

```sh
CODEMAP_SIGN_IDENTITY="CodeMap Local Signing" scripts/bundle-app.sh --install
```

## Hard rules

- **Run git and `gh` with argument arrays only.** `CodeMapData` invokes `/usr/bin/git` and `gh`
  via `Process` argument arrays, never a shell string. Repo paths, branch names, and file names are
  untrusted input.
- **Tokens stay in memory or macOS Keychain only.** GitHub tokens go exclusively to
  `https://api.github.com` (never `raw.githubusercontent.com`), are never logged, and are never
  written outside the macOS Keychain.
- **Private scans never ship in the bundle.** `scripts/bundle-app.sh` copies only
  `../web/public/demo/` into `Contents/Resources/DemoMaps/`. Never copy `../web/local-maps/` into
  the app bundle.
- **Keep `CodeMapCore` and `CodeMapScene` AppKit-free.** Never import `AppKit` in either target;
  keep desktop windowing and panels in `CodeMapApp`.
- **Keep map document parity.** Any schema change stays in sync with `web/src/AGENTS.md`,
  `scan/scan.py`, and `openspec/`.
