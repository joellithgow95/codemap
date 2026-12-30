# guides Specification

## Purpose
Guides are ordered, declarative walkthroughs of a codebase that drive CodeMap's
camera, view, lens, timeline, folder focus, and file spotlights step by step.
They are parsed and validated by a pure shared module (`web/src/guide.js`) used
by both the app and CI (`web/scripts/check-guides.mjs`).

## Requirements

### Requirement: Guide discovery and sources
CodeMap SHALL discover guides from three sources:
1. Committed YAML files matching `.codemap/guides/<name>.yaml` (or `.yml`) in the mapped repository.
2. Ephemeral pull-request comments containing the `<!-- codemap-guide -->` marker and a fenced YAML block (newest matching comment wins, author shown).
3. An explicit `?guideurl=` query parameter restricted strictly to `https://raw.githubusercontent.com` (matching CSP `connect-src`, fetched with `credentials: 'omit'`).

#### Scenario: Rejecting an arbitrary guideurl host
- **WHEN** a user opens CodeMap with `?guideurl=https://example.com/guide.yaml`
- **THEN** the app refuses to fetch it and displays an error toast without making a network request

### Requirement: Strict YAML schema and parsing limits
`parseGuide` SHALL parse YAML using the `core` schema with `maxAliasCount: 0`
and `uniqueKeys: true`, enforcing hard limits on byte size (64 KB), step count
(40), anchors per step (12), and string field lengths. Only `version: 1` and
fixed vocabularies for `view` (`city|graph|strata`), `lens`
(`change|language|churn|age|ownership|busfactor`), `camera` (`iso|top|front|side`), and `commit`
(`latest|first|working` or 4–40 hex SHA prefix) SHALL be accepted. The reserved
`overlays` key SHALL be accepted, ignored, and reported as a warning.

#### Scenario: Malicious YAML with alias expansion
- **WHEN** a guide file contains YAML anchors/aliases
- **THEN** `parseGuide` rejects the file with an error before expansion

### Requirement: Plain-text rendering only
Guide titles, summaries, step notes, anchor labels, and warning messages are
untrusted input and SHALL always be escaped with `esc()` as plain text. Guides
SHALL NOT be rendered as HTML or markdown and SHALL NEVER execute code.

#### Scenario: Guide note containing HTML or script tags
- **WHEN** a guide step note contains `<img src=x onerror=alert(1)>`
- **THEN** the literal escaped text is rendered and no HTML element or script is created

### Requirement: Unresolved-anchor tolerance in app, strictness in CI
In the app, a step whose `focus` anchor (`path` or `path#symbol`), `folder`, or
`commit` does not resolve SHALL still run and display an inline warning listing
the unresolved items. Symbol anchors on lazily unloaded GitHub files SHALL be
marked unchecked rather than failed. In CI, `node web/scripts/check-guides.mjs .`
SHALL load full file text and fail on any syntax error or unresolved anchor.

#### Scenario: Stale symbol anchor during interactive walkthrough
- **WHEN** a repository renames a function referenced by `focus: [src/app.js#oldFn]`
- **THEN** the app still opens the step with a warning banner while CI fails until the guide is updated

### Requirement: Step state carry-over
Running a guide step SHALL carry over `view`, `lens`, and `commit` from the
previous step whenever the current step omits them. `folder` and `focus`
(spotlight) SHALL NOT carry over and SHALL reset for each step.

#### Scenario: Step omits view and lens
- **WHEN** step 1 sets `view: city` and `lens: language` and step 2 omits both while omitting `folder`
- **THEN** step 2 remains in `city` view with the `language` lens, while `folder` resets to the repository root
