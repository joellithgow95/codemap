# map-document Specification

## Purpose
CodeMap separates repository ingestion from 3D visualization through a single JSON
map document. All producers—`scan/scan.py` (local checkout), `web/src/github.js`
(GitHub API), `web/src/local.js` (browser folder picker), and the native Swift
`CodeMapData` producer—emit the same document shape so every client renders any
source identically.

## Requirements

### Requirement: Producer parity on top-level document shape
Every map document producer SHALL emit a JSON object with `repo`, `head`,
`branch`, `generated`, `commits`, and `files`. Optional producer metadata fields
(`source`, `owner`, `truncated`, `treeTruncated`, `pull`) SHALL use identical
names and semantics across producers.

#### Scenario: Adding a new field to the map document
- **WHEN** a change adds a field to the map document schema
- **THEN** `scan/scan.py`, `web/src/github.js`, `web/src/local.js`, and Swift `CodeMapData` all emit or handle that field compatibly

### Requirement: Chronological commit history
`commits` SHALL be ordered oldest-first. Each commit entry SHALL contain `sha`,
`short`, `author`, `date`, `subject`, and `files`, where each changed file record
contains `path`, `old` (previous path on rename, or `null`), `add`, `del`,
`status`, `patch`, and `truncated`.

#### Scenario: Renaming a file across commits
- **WHEN** a commit renames a file from `old` to `path`
- **THEN** the consumer resolves the rename chain so the file's tower and line-count history remain continuous

### Requirement: File records and lazy or omitted text
Each entry in `files` SHALL contain `path`, `lang`, `loc`, `bytes`, `text`,
`symbols`, `imports`, `commits`, `added`, `deleted`, `authors`, `tracked`,
`status`, `dirtyLines`, and `blame`, with optional `sha`, `binary`, and `remote`
fields. `text` SHALL be `null` when a file is binary, exceeds producer size
limits, or is fetched lazily from a remote host.

#### Scenario: Binary or oversized file
- **WHEN** a producer encounters a binary file or a file exceeding text/data byte limits
- **THEN** it sets `text` to `null` and records metadata so the file still appears as a tower without crashing the code panel

#### Scenario: Working tree status
- **WHEN** a local producer maps uncommitted changes
- **THEN** each file's `status` is `clean`, `modified`, `untracked`, or `staged` and `dirtyLines` lists changed 1-indexed line numbers; remote GitHub loads emit `clean`

### Requirement: Consistent language detection, symbols, and imports
Producers SHALL classify file extensions into the shared language vocabulary
(`python`, `javascript`, `typescript`, `swift`, `html`, `css`, `yaml`, `toml`,
`markdown`, `json`, `shell`, `sql`, `text`) and extract intra-repo `imports` and
top-level `symbols` without executing repository code.

#### Scenario: Swift source file mapped
- **WHEN** a repository contains `.swift` files
- **THEN** producers tag them with `lang: "swift"` so the Language lens and code panel recognize them consistently

### Requirement: Pull request metadata
When mapping a pull request, the document SHALL include `pull` metadata
(`number`, `title`, `head`, `base`, and `patches` mapping changed file paths to
whole-PR unified diffs) so clients can render PR-scoped diffs in the timeline and
markdown reader.

#### Scenario: Viewing a changed markdown file in a PR
- **WHEN** a user opens a markdown file modified by a loaded pull request
- **THEN** the READ tab highlights the whole-PR diff by default and allows switching to the selected commit's diff
