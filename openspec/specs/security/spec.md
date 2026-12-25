# security Specification

## Purpose
CodeMap renders file paths, source text, commit messages, and YAML guides from
arbitrary repositories while a GitHub token may be active in the browser tab or
native Keychain. These security invariants apply to every change.

## Requirements

### Requirement: Escape all untrusted repository and guide text
Every string originating from a repository or guide (file paths, file text,
symbols, commit subjects, authors, dates, PR titles, guide titles/notes/anchors)
SHALL pass through `esc()` (which escapes `&`, `<`, `>`, `"`, and `'`) or the
dedicated escaping in `highlight.js` / `markdown.js` before reaching `innerHTML`.
Markdown rendering SHALL disallow raw HTML, strip images, and allow only
`http:` / `https:` links.

#### Scenario: Repository file path with HTML quotes
- **WHEN** a repository contains a file path with `"`, `<`, or `>` characters
- **THEN** rendering the file tree, tooltip, panel header, or search results escapes all special characters safely in both text and attribute contexts

### Requirement: Strict Content-Security-Policy contract
`netlify.toml` SHALL enforce a strict `Content-Security-Policy`:
`default-src 'none'`, `script-src 'self'` (NO `'unsafe-inline'`), `style-src 'self'`,
`style-src-attr 'unsafe-inline'` (for layout custom properties), `font-src 'self'`
(for bundled self-hosted web fonts), `img-src 'self'`, `connect-src 'self'
https://api.github.com https://raw.githubusercontent.com`, `base-uri 'none'`,
`form-action 'none'`, and `frame-ancestors 'none'`, paired with
`Referrer-Policy: no-referrer`, `X-Content-Type-Options: nosniff`, and
`Cross-Origin-Opener-Policy: same-origin`. Any new network host, script, worker,
or font source requires a deliberate CSP update.

#### Scenario: Pre-paint theme script under strict CSP
- **WHEN** the page loads `/scheme-init.js` before first paint
- **THEN** it executes via an external same-origin `<script src="/scheme-init.js">` without requiring `'unsafe-inline'` in `script-src`

### Requirement: Private scans never ship
Local repository scans in `web/local-maps/` hold full source code and SHALL
remain git-ignored and served only by the Vite dev server bound to `127.0.0.1`
(using `basename()` against path traversal and `execFile` without a shell for
rescan). `web/dist/` SHALL contain only static application assets and public
demos from `web/public/demo/`, each with a verified redistributable license
recorded in `THIRD_PARTY_NOTICES.md`.

#### Scenario: Production build verification
- **WHEN** `npm run build` produces `web/dist/`
- **THEN** `web/dist/` contains zero files from `web/local-maps/` and only bundled public demos under `web/dist/demo/`

### Requirement: Token and local-folder isolation
On the web, GitHub OAuth or pasted tokens SHALL be stored only in
`sessionStorage`, sent exclusively to `https://api.github.com`, and never logged
or persisted across browser sessions. On native macOS, tokens SHALL be stored
only in the macOS Keychain. Local folders opened via `web/src/local.js` SHALL be
read strictly in-tab with zero network requests.

#### Scenario: Opening a local folder
- **WHEN** a user maps a private local folder via the browser folder picker
- **THEN** `local.js` and `git.js` read files and `.git` objects locally and make zero network calls

### Requirement: Feedback never leaks private repositories
The FEEDBACK control SHALL be a plain external anchor (`target="_blank"
rel="noopener noreferrer"`) that opens a prefilled GitHub issue URL—never a form
or background request. The prefilled URL SHALL name the loaded repository ONLY
for bundled public demos or token-less public GitHub loads, and SHALL omit the
repository name for local scans, picked folders, and token-authenticated loads.

#### Scenario: Filing feedback while viewing a private scan
- **WHEN** a user clicks FEEDBACK while viewing a local scan or token-authenticated GitHub repo
- **THEN** the generated GitHub issue URL includes app version, view, camera, and lens, and omits the repository name

### Requirement: Permissive dependency licenses only
Runtime and font dependencies SHALL use permissive licenses only (MIT,
Apache-2.0, BSD, ISC, or SIL OFL for fonts) and be verified before adding to
`web/package.json`.

#### Scenario: Adding design system and font packages
- **WHEN** `joellithgow-design-system` (MIT) and `@fontsource-variable/*` (OFL-1.1 / MIT) are added
- **THEN** all direct dependencies comply with the permissive license policy
