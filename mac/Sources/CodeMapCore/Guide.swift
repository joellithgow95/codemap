import Foundation

// MARK: - Guide Model

public struct GuideAnchor: Sendable, Equatable, Hashable {
    public let raw: String
    public let path: String
    public let symbol: String?

    public init(raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { $0 == "/" }
        let normalized = String(trimmed)
        self.raw = normalized
        if let hash = normalized.firstIndex(of: "#") {
            self.path = String(normalized[..<hash])
            let sym = String(normalized[normalized.index(after: hash)...])
            self.symbol = sym.isEmpty ? nil : sym
        } else {
            self.path = normalized
            self.symbol = nil
        }
    }
}

public struct GuideStep: Sendable, Equatable, Hashable, Identifiable {
    public let index: Int
    public let title: String
    public let note: String?
    public let focus: [GuideAnchor]
    public let folder: String?
    public let view: CodeMapViewMode?
    public let lens: CodeMapLens?
    public let camera: CameraPreset?
    public let commit: String?

    public var id: Int { index }

    public init(
        index: Int,
        title: String,
        note: String? = nil,
        focus: [GuideAnchor] = [],
        folder: String? = nil,
        view: CodeMapViewMode? = nil,
        lens: CodeMapLens? = nil,
        camera: CameraPreset? = nil,
        commit: String? = nil
    ) {
        self.index = index
        self.title = title
        self.note = note
        self.focus = focus
        self.folder = folder
        self.view = view
        self.lens = lens
        self.camera = camera
        self.commit = commit
    }
}

public struct GuideDocument: Sendable, Equatable, Hashable {
    public let version: Int
    public let title: String
    public let summary: String?
    public let steps: [GuideStep]

    public init(version: Int = 1, title: String, summary: String? = nil, steps: [GuideStep]) {
        self.version = version
        self.title = title
        self.summary = summary
        self.steps = steps
    }
}

public struct GuideParseResult: Sendable, Equatable {
    public let guide: GuideDocument?
    public let errors: [String]
    public let warnings: [String]

    public init(guide: GuideDocument?, errors: [String], warnings: [String]) {
        self.guide = guide
        self.errors = errors
        self.warnings = warnings
    }
}

public struct ResolvedAnchor: Sendable, Equatable {
    public let anchor: GuideAnchor
    public let ok: Bool
    public let line: Int?
    public let unchecked: Bool
    public let reason: String?

    public init(
        anchor: GuideAnchor,
        ok: Bool,
        line: Int? = nil,
        unchecked: Bool = false,
        reason: String? = nil
    ) {
        self.anchor = anchor
        self.ok = ok
        self.line = line
        self.unchecked = unchecked
        self.reason = reason
    }
}

public struct GuideValidationProblem: Sendable, Equatable {
    public let stepIndex: Int
    public let message: String

    public init(stepIndex: Int, message: String) {
        self.stepIndex = stepIndex
        self.message = message
    }
}

public struct GuideValidationResult: Sendable, Equatable {
    public let resolvedAnchorsByStep: [[ResolvedAnchor]]
    public let problems: [GuideValidationProblem]

    public init(resolvedAnchorsByStep: [[ResolvedAnchor]], problems: [GuideValidationProblem]) {
        self.resolvedAnchorsByStep = resolvedAnchorsByStep
        self.problems = problems
    }
}

public struct EffectiveGuideStepState: Sendable, Equatable {
    public let step: GuideStep
    public let view: CodeMapViewMode
    public let lens: CodeMapLens
    public let camera: CameraPreset?
    public let commitIndex: Int?
    public let folder: String
    public let focus: [GuideAnchor]

    public init(
        step: GuideStep,
        view: CodeMapViewMode,
        lens: CodeMapLens,
        camera: CameraPreset?,
        commitIndex: Int?,
        folder: String,
        focus: [GuideAnchor]
    ) {
        self.step = step
        self.view = view
        self.lens = lens
        self.camera = camera
        self.commitIndex = commitIndex
        self.folder = folder
        self.focus = focus
    }
}

// MARK: - Guide Parser & Validator

public enum GuideParser: Sendable {
    public static let guideDirectory = ".codemap/guides"
    public static let prCommentMarker = "<!-- codemap-guide -->"

    public static let maxBytes = 64 * 1024
    public static let maxSteps = 50
    public static let maxFocusPerStep = 12
    public static let maxTitleLength = 120
    public static let maxSummaryLength = 400
    public static let maxStepTitleLength = 100
    public static let maxNoteLength = 1200
    public static let maxPathLength = 300

    private static let guideKeys: Set<String> = ["version", "title", "summary", "steps"]
    private static let stepKeys: Set<String> = ["title", "note", "focus", "folder", "view", "lens", "camera", "commit"]
    private static let reservedKeys: Set<String> = ["overlays"]

    /// Extracts the fenced YAML block from a PR comment containing `<!-- codemap-guide -->`.
    public static func extractFromPRComment(_ body: String) -> String? {
        guard body.contains(prCommentMarker) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"```ya?ml[^\n]*\n([\s\S]*?)\n```"#) else {
            return nil
        }
        let ns = body as NSString
        guard let match = regex.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2
        else {
            return nil
        }
        return ns.substring(with: match.range(at: 1))
    }

    public static func parse(_ text: String) -> GuideParseResult {
        var errors: [String] = []
        var warnings: [String] = []

        if text.utf8.count > maxBytes {
            return GuideParseResult(
                guide: nil,
                errors: ["guide is larger than \(maxBytes / 1024) KB"],
                warnings: []
            )
        }

        let parsed: YAMLValue
        do {
            parsed = try StrictYAMLParser.parse(text)
        } catch let err as YAMLParseError {
            return GuideParseResult(
                guide: nil,
                errors: ["not valid YAML: \(err.message)"],
                warnings: []
            )
        } catch {
            return GuideParseResult(
                guide: nil,
                errors: ["not valid YAML: \(error.localizedDescription)"],
                warnings: []
            )
        }

        guard case .mapping(let root) = parsed else {
            return GuideParseResult(
                guide: nil,
                errors: ["top level must be a mapping with title and steps"],
                warnings: []
            )
        }

        func requireText(_ where_: String, value: YAMLValue?, max: Int, required: Bool) -> String? {
            guard let value, value != .null else {
                if required { errors.append("\(where_): required") }
                return nil
            }
            guard case .scalar(let str) = value else {
                errors.append("\(where_): must be non-empty text")
                return nil
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                errors.append("\(where_): must be non-empty text")
                return nil
            }
            if trimmed.count > max {
                errors.append("\(where_): longer than \(max) characters")
                return nil
            }
            return trimmed
        }

        for key in root.keys.sorted() where !guideKeys.contains(key) {
            warnings.append("unknown key \"\(key)\" ignored")
        }

        var version = 1
        if let rawVersion = root["version"], rawVersion != .null {
            if case .int(let v) = rawVersion, v == 1 {
                version = 1
            } else {
                errors.append("version: only version 1 is supported")
            }
        }

        let title = requireText("title", value: root["title"], max: maxTitleLength, required: true) ?? ""
        let summary = requireText("summary", value: root["summary"], max: maxSummaryLength, required: false)

        var steps: [GuideStep] = []
        if let rawSteps = root["steps"] {
            if case .sequence(let list) = rawSteps, !list.isEmpty {
                if list.count > maxSteps {
                    errors.append("steps: at most \(maxSteps) steps")
                } else {
                    for (idx, item) in list.enumerated() {
                        let where_ = "steps[\(idx)]"
                        guard case .mapping(let rawStep) = item else {
                            errors.append("\(where_): must be a mapping")
                            continue
                        }
                        for k in rawStep.keys.sorted() {
                            if reservedKeys.contains(k) {
                                warnings.append("\(where_).\(k) is reserved and ignored for now")
                            } else if !stepKeys.contains(k) {
                                warnings.append("\(where_): unknown key \"\(k)\" ignored")
                            }
                        }

                        let stepTitle = requireText(
                            "\(where_).title",
                            value: rawStep["title"],
                            max: maxStepTitleLength,
                            required: true
                        ) ?? ""
                        let note = requireText(
                            "\(where_).note",
                            value: rawStep["note"],
                            max: maxNoteLength,
                            required: false
                        )
                        let folder = requireText(
                            "\(where_).folder",
                            value: rawStep["folder"],
                            max: maxPathLength,
                            required: false
                        )?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

                        var focusAnchors: [GuideAnchor] = []
                        if let rawFocus = rawStep["focus"], rawFocus != .null {
                            let rawItems: [YAMLValue]?
                            switch rawFocus {
                            case .scalar:
                                rawItems = [rawFocus]
                            case .sequence(let seq):
                                rawItems = seq
                            default:
                                rawItems = nil
                            }
                            if let rawItems {
                                if rawItems.count > maxFocusPerStep {
                                    errors.append("\(where_).focus: at most \(maxFocusPerStep) entries")
                                } else {
                                    var valid = true
                                    var collected: [GuideAnchor] = []
                                    for entry in rawItems {
                                        guard case .scalar(let s) = entry else {
                                            valid = false
                                            break
                                        }
                                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if trimmed.isEmpty || trimmed.count > maxPathLength {
                                            valid = false
                                            break
                                        }
                                        collected.append(GuideAnchor(raw: trimmed))
                                    }
                                    if valid {
                                        focusAnchors = collected
                                    } else {
                                        errors.append(
                                            "\(where_).focus: must be a path or a list of paths (path or path#symbol)"
                                        )
                                    }
                                }
                            } else {
                                errors.append(
                                    "\(where_).focus: must be a path or a list of paths (path or path#symbol)"
                                )
                            }
                        }

                        var viewMode: CodeMapViewMode?
                        if let rawView = rawStep["view"], rawView != .null {
                            if case .scalar(let v) = rawView, let parsedView = CodeMapViewMode(rawValue: v) {
                                viewMode = parsedView
                            } else {
                                errors.append("\(where_).view: must be one of city, graph, strata")
                            }
                        }

                        var lens: CodeMapLens?
                        if let rawLens = rawStep["lens"], rawLens != .null {
                            if case .scalar(let v) = rawLens, let parsedLens = CodeMapLens(rawValue: v) {
                                lens = parsedLens
                            } else {
                                errors.append("\(where_).lens: must be one of change, language, churn, age, ownership, busfactor")
                            }
                        }

                        var camera: CameraPreset?
                        if let rawCamera = rawStep["camera"], rawCamera != .null {
                            if case .scalar(let v) = rawCamera, let parsedCam = CameraPreset(rawValue: v) {
                                camera = parsedCam
                            } else {
                                errors.append("\(where_).camera: must be one of iso, top, front, side")
                            }
                        }

                        var commit: String?
                        if let rawCommit = rawStep["commit"], rawCommit != .null {
                            let c: String
                            switch rawCommit {
                            case .scalar(let s): c = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            case .int(let n): c = String(n)
                            default: c = ""
                            }
                            if isValidCommitSpec(c) {
                                commit = c.lowercased()
                            } else {
                                errors.append(
                                    "\(where_).commit: must be latest, first, working, or a commit sha prefix (4+ hex characters)"
                                )
                            }
                        }

                        steps.append(
                            GuideStep(
                                index: idx,
                                title: stepTitle,
                                note: note,
                                focus: focusAnchors,
                                folder: folder?.isEmpty == true ? nil : folder,
                                view: viewMode,
                                lens: lens,
                                camera: camera,
                                commit: commit
                            )
                        )
                    }
                }
            } else {
                errors.append("steps: must be a non-empty list")
            }
        } else {
            errors.append("steps: must be a non-empty list")
        }

        if !errors.isEmpty {
            return GuideParseResult(guide: nil, errors: errors, warnings: warnings)
        }
        return GuideParseResult(
            guide: GuideDocument(version: version, title: title, summary: summary, steps: steps),
            errors: [],
            warnings: warnings
        )
    }

    private static func isValidCommitSpec(_ value: String) -> Bool {
        if value == "latest" || value == "first" || value == "working" {
            return true
        }
        let count = value.count
        guard count >= 4 && count <= 40 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 70) // A-F
                || (scalar.value >= 97 && scalar.value <= 102) // a-f
        }
    }

    // MARK: - Anchor & Guide Validation

    public static func resolveAnchor(_ anchor: GuideAnchor, in model: CodeMapModel) -> ResolvedAnchor {
        guard let file = model.file(atPath: anchor.path) else {
            return ResolvedAnchor(anchor: anchor, ok: false, reason: "no file \"\(anchor.path)\"")
        }
        guard let symbol = anchor.symbol else {
            return ResolvedAnchor(anchor: anchor, ok: true)
        }
        guard let cur = file.cur else {
            return ResolvedAnchor(anchor: anchor, ok: false, reason: "no symbol \"\(symbol)\" in \(anchor.path)")
        }
        // Lazily unloaded remote file with no text: mark unchecked rather than failed.
        if cur.text == nil && cur.symbols.isEmpty && (cur.remote ?? false) {
            return ResolvedAnchor(anchor: anchor, ok: true, line: nil, unchecked: true)
        }
        if let hit = cur.symbols.first(where: { s in
            s.name == symbol || (s.parent.map { "\($0).\(s.name)" == symbol } ?? false)
        }) {
            return ResolvedAnchor(anchor: anchor, ok: true, line: hit.line)
        }
        return ResolvedAnchor(anchor: anchor, ok: false, reason: "no symbol \"\(symbol)\" in \(anchor.path)")
    }

    public static func validate(_ guide: GuideDocument, against model: CodeMapModel) -> GuideValidationResult {
        var resolvedByStep: [[ResolvedAnchor]] = []
        var problems: [GuideValidationProblem] = []
        let shas = model.commits.map { $0.sha.lowercased() }

        for step in guide.steps {
            var stepAnchors: [ResolvedAnchor] = []
            for anchor in step.focus {
                let resolved = resolveAnchor(anchor, in: model)
                stepAnchors.append(resolved)
                if !resolved.ok, let reason = resolved.reason {
                    problems.append(GuideValidationProblem(stepIndex: step.index, message: reason))
                }
            }
            resolvedByStep.append(stepAnchors)

            if let folder = step.folder, !folder.isEmpty, !model.folders.contains(folder) {
                problems.append(GuideValidationProblem(stepIndex: step.index, message: "no folder \"\(folder)\""))
            }
            if let commit = step.commit,
               commit != "latest", commit != "first", commit != "working"
            {
                if !shas.contains(where: { $0.hasPrefix(commit) }) {
                    problems.append(
                        GuideValidationProblem(
                            stepIndex: step.index,
                            message: "no commit \(commit) in this history"
                        )
                    )
                }
            }
        }

        return GuideValidationResult(resolvedAnchorsByStep: resolvedByStep, problems: problems)
    }

    public static func resolveCommitIndex(_ spec: String?, in model: CodeMapModel) -> Int? {
        guard let spec, !spec.isEmpty else { return nil }
        switch spec {
        case "latest":
            return max(0, model.commitCount - 1)
        case "first":
            return 0
        case "working":
            return model.commitCount
        default:
            let lowered = spec.lowercased()
            return model.commits.firstIndex { $0.sha.lowercased().hasPrefix(lowered) }
        }
    }

    /// Computes effective carried-over step state for every step in a guide:
    /// `view`, `lens`, and `commit` carry over; `folder` and `focus` reset each step.
    public static func effectiveStates(
        for guide: GuideDocument,
        in model: CodeMapModel,
        initialView: CodeMapViewMode = .city,
        initialLens: CodeMapLens = .change,
        initialCommitIndex: Int? = nil
    ) -> [EffectiveGuideStepState] {
        var currentView = initialView
        var currentLens = initialLens
        var currentCommit = initialCommitIndex
        var states: [EffectiveGuideStepState] = []
        states.reserveCapacity(guide.steps.count)

        for step in guide.steps {
            if let v = step.view { currentView = v }
            if let l = step.lens { currentLens = l }
            if let c = step.commit, let resolved = resolveCommitIndex(c, in: model) {
                currentCommit = resolved
            }
            states.append(
                EffectiveGuideStepState(
                    step: step,
                    view: currentView,
                    lens: currentLens,
                    camera: step.camera,
                    commitIndex: currentCommit,
                    folder: step.folder ?? "",
                    focus: step.focus
                )
            )
        }
        return states
    }
}

// MARK: - Strict Minimal YAML 1.2 Core-Schema Parser (No Aliases, Unique Keys)

private enum YAMLValue: Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case scalar(String)
    case sequence([YAMLValue])
    case mapping([String: YAMLValue])
}

private struct YAMLParseError: Error {
    let message: String
}

private struct StrictYAMLParser {
    private let lines: [String]
    private var idx: Int = 0

    static func parse(_ input: String) throws -> YAMLValue {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parser = StrictYAMLParser(lines: lines)
        parser.skipIgnored()
        if parser.idx >= parser.lines.count {
            return .null
        }
        let indent = parser.indentOf(parser.lines[parser.idx])
        let value = try parser.parseNode(minIndent: indent)
        parser.skipIgnored()
        if parser.idx < parser.lines.count {
            let trimmed = parser.lines[parser.idx].trimmingCharacters(in: .whitespaces)
            if trimmed != "..." {
                throw YAMLParseError(message: "unexpected trailing content at line \(parser.idx + 1)")
            }
        }
        return value
    }

    private func indentOf(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " {
                count += 1
            } else if ch == "\t" {
                return -1 // Tabs in indentation are invalid in YAML.
            } else {
                break
            }
        }
        return count
    }

    private mutating func skipIgnored() {
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed == "---" {
                idx += 1
            } else {
                break
            }
        }
    }

    private mutating func parseNode(minIndent: Int) throws -> YAMLValue {
        skipIgnored()
        guard idx < lines.count else { return .null }
        let line = lines[idx]
        let indent = indentOf(line)
        if indent < 0 {
            throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
        }
        let content = String(line.dropFirst(indent))
        if content == "-" || content.hasPrefix("- ") {
            return try parseSequence(expectedIndent: indent)
        }
        return try parseMapping(expectedIndent: indent)
    }

    private mutating func parseMapping(expectedIndent: Int) throws -> YAMLValue {
        var map: [String: YAMLValue] = [:]

        while idx < lines.count {
            skipIgnored()
            guard idx < lines.count else { break }
            let line = lines[idx]
            let indent = indentOf(line)
            if indent < 0 {
                throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
            }
            if indent < expectedIndent { break }
            if indent > expectedIndent {
                throw YAMLParseError(message: "unexpected indentation at line \(idx + 1)")
            }
            let content = String(line.dropFirst(indent))
            if content == "..." { break }
            if content == "-" || content.hasPrefix("- ") { break }

            let (key, rawValue) = try splitKeyValue(content, lineNumber: idx + 1)
            if key == "<<" {
                throw YAMLParseError(message: "YAML merge keys are not allowed at line \(idx + 1)")
            }
            if map[key] != nil {
                throw YAMLParseError(message: "duplicate key \"\(key)\" at line \(idx + 1)")
            }
            idx += 1
            map[key] = try parseValue(rawValue, parentIndent: indent, lineNumber: idx)
        }

        return .mapping(map)
    }

    private mutating func parseSequence(expectedIndent: Int) throws -> YAMLValue {
        var items: [YAMLValue] = []

        while idx < lines.count {
            skipIgnored()
            guard idx < lines.count else { break }
            let line = lines[idx]
            let indent = indentOf(line)
            if indent < 0 {
                throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
            }
            if indent < expectedIndent { break }
            if indent > expectedIndent {
                throw YAMLParseError(message: "unexpected indentation at line \(idx + 1)")
            }
            let content = String(line.dropFirst(indent))
            guard content == "-" || content.hasPrefix("- ") else { break }

            let lineNumber = idx + 1
            let remainder = content.count > 1 ? String(content.dropFirst(2)) : ""
            let leadingSpaces = remainder.prefix(while: { $0 == " " }).count
            let trimmedRest = String(remainder.dropFirst(leadingSpaces))

            try rejectAliasOrAnchor(trimmedRest, lineNumber: lineNumber)

            if trimmedRest.isEmpty || trimmedRest.hasPrefix("#") {
                idx += 1
                skipIgnored()
                if idx < lines.count && indentOf(lines[idx]) > expectedIndent {
                    items.append(try parseNode(minIndent: indentOf(lines[idx])))
                } else {
                    items.append(.null)
                }
            } else if looksLikeMappingEntry(trimmedRest) {
                // Inline first key of a mapping item inside a sequence: `- title: Foo`
                let itemIndent = expectedIndent + 2 + leadingSpaces
                var map: [String: YAMLValue] = [:]
                let (key, rawValue) = try splitKeyValue(trimmedRest, lineNumber: lineNumber)
                if key == "<<" {
                    throw YAMLParseError(message: "YAML merge keys are not allowed at line \(lineNumber)")
                }
                idx += 1
                map[key] = try parseValue(rawValue, parentIndent: itemIndent, lineNumber: lineNumber)

                // Continue reading sibling keys of this mapping item at `itemIndent`.
                while idx < lines.count {
                    skipIgnored()
                    guard idx < lines.count else { break }
                    let nextLine = lines[idx]
                    let nextIndent = indentOf(nextLine)
                    if nextIndent < 0 {
                        throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
                    }
                    if nextIndent < itemIndent { break }
                    if nextIndent > itemIndent {
                        throw YAMLParseError(message: "unexpected indentation at line \(idx + 1)")
                    }
                    let nextContent = String(nextLine.dropFirst(nextIndent))
                    if nextContent == "-" || nextContent.hasPrefix("- ") { break }
                    let (k, rv) = try splitKeyValue(nextContent, lineNumber: idx + 1)
                    if k == "<<" {
                        throw YAMLParseError(message: "YAML merge keys are not allowed at line \(idx + 1)")
                    }
                    if map[k] != nil {
                        throw YAMLParseError(message: "duplicate key \"\(k)\" at line \(idx + 1)")
                    }
                    idx += 1
                    map[k] = try parseValue(rv, parentIndent: nextIndent, lineNumber: idx)
                }
                items.append(.mapping(map))
            } else {
                idx += 1
                items.append(try parseValue(trimmedRest, parentIndent: expectedIndent, lineNumber: lineNumber))
            }
        }

        return .sequence(items)
    }

    private mutating func parseValue(_ rawValue: String, parentIndent: Int, lineNumber: Int) throws -> YAMLValue {
        let stripped = stripInlineComment(rawValue).trimmingCharacters(in: .whitespaces)
        try rejectAliasOrAnchor(stripped, lineNumber: lineNumber)

        if stripped.isEmpty {
            skipIgnored()
            if idx < lines.count {
                let nextIndent = indentOf(lines[idx])
                if nextIndent < 0 {
                    throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
                }
                if nextIndent > parentIndent {
                    return try parseNode(minIndent: nextIndent)
                }
                // YAML allows sequence dashes at the same indent as the parent mapping key:
                // focus:
                // - a
                if nextIndent == parentIndent {
                    let nextContent = String(lines[idx].dropFirst(nextIndent))
                    if nextContent == "-" || nextContent.hasPrefix("- ") {
                        return try parseSequence(expectedIndent: nextIndent)
                    }
                }
            }
            return .null
        }

        if stripped == "|" || stripped == "|-" || stripped == "|+" ||
           stripped == ">" || stripped == ">-" || stripped == ">+"
        {
            return .scalar(try parseBlockScalar(header: stripped, parentIndent: parentIndent))
        }

        if stripped.hasPrefix("[") {
            return try parseInlineSequence(stripped, lineNumber: lineNumber)
        }

        if stripped.hasPrefix("{") {
            throw YAMLParseError(message: "inline flow mappings are not supported at line \(lineNumber)")
        }

        return try parseScalar(stripped, lineNumber: lineNumber)
    }

    private mutating func parseBlockScalar(header: String, parentIndent: Int) throws -> String {
        let folded = header.hasPrefix(">")
        let chompStrip = header.hasSuffix("-")
        let chompKeep = header.hasSuffix("+")

        var blockIndent: Int?
        var collected: [String] = []

        while idx < lines.count {
            let line = lines[idx]
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                collected.append("")
                idx += 1
                continue
            }
            let indent = indentOf(line)
            if indent < 0 {
                throw YAMLParseError(message: "tabs are not allowed for indentation at line \(idx + 1)")
            }
            if indent <= parentIndent {
                break
            }
            if blockIndent == nil {
                blockIndent = indent
            }
            let effective = blockIndent!
            if indent < effective {
                break
            }
            collected.append(String(line.dropFirst(effective)))
            idx += 1
        }

        // Trim trailing blank lines unless keep (`+`).
        var trailingBlanks = 0
        while !collected.isEmpty && collected.last!.isEmpty {
            collected.removeLast()
            trailingBlanks += 1
        }

        var result: String
        if folded {
            var paragraphs: [String] = []
            var currentLines: [String] = []
            for line in collected {
                if line.isEmpty {
                    if !currentLines.isEmpty {
                        paragraphs.append(currentLines.joined(separator: " "))
                        currentLines.removeAll()
                    }
                    paragraphs.append("")
                } else {
                    currentLines.append(line)
                }
            }
            if !currentLines.isEmpty {
                paragraphs.append(currentLines.joined(separator: " "))
            }
            result = paragraphs.joined(separator: "\n")
        } else {
            result = collected.joined(separator: "\n")
        }

        if chompKeep {
            result += String(repeating: "\n", count: trailingBlanks + 1)
        } else if !chompStrip && !result.isEmpty {
            result += "\n"
        }
        return result
    }

    private func parseInlineSequence(_ text: String, lineNumber: Int) throws -> YAMLValue {
        guard text.hasSuffix("]") else {
            throw YAMLParseError(message: "unterminated inline list at line \(lineNumber)")
        }
        let inner = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        if inner.isEmpty {
            return .sequence([])
        }

        var parts: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in inner {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                current.append(ch)
            } else if inSingle {
                if ch == "'" { inSingle = false }
                current.append(ch)
            } else {
                if ch == "\"" {
                    inDouble = true
                    current.append(ch)
                } else if ch == "'" {
                    inSingle = true
                    current.append(ch)
                } else if ch == "," {
                    parts.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                } else {
                    current.append(ch)
                }
            }
        }
        if inSingle || inDouble {
            throw YAMLParseError(message: "unterminated quote in inline list at line \(lineNumber)")
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))

        var values: [YAMLValue] = []
        for part in parts {
            try rejectAliasOrAnchor(part, lineNumber: lineNumber)
            values.append(try parseScalar(part, lineNumber: lineNumber))
        }
        return .sequence(values)
    }

    private func parseScalar(_ text: String, lineNumber: Int) throws -> YAMLValue {
        if text.hasPrefix("\"") {
            guard text.count >= 2 && text.hasSuffix("\"") else {
                throw YAMLParseError(message: "unterminated double-quoted string at line \(lineNumber)")
            }
            let inner = text.dropFirst().dropLast()
            var out = ""
            var i = inner.startIndex
            while i < inner.endIndex {
                let ch = inner[i]
                if ch == "\\" {
                    let next = inner.index(after: i)
                    guard next < inner.endIndex else {
                        throw YAMLParseError(message: "dangling escape at line \(lineNumber)")
                    }
                    switch inner[next] {
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default: out.append(inner[next])
                    }
                    i = inner.index(after: next)
                } else {
                    out.append(ch)
                    i = inner.index(after: i)
                }
            }
            return .scalar(out)
        }

        if text.hasPrefix("'") {
            guard text.count >= 2 && text.hasSuffix("'") else {
                throw YAMLParseError(message: "unterminated single-quoted string at line \(lineNumber)")
            }
            let inner = String(text.dropFirst().dropLast())
            return .scalar(inner.replacingOccurrences(of: "''", with: "'"))
        }

        // Unquoted Core schema scalars.
        if text == "null" || text == "Null" || text == "NULL" || text == "~" {
            return .null
        }
        if text == "true" || text == "True" || text == "TRUE" {
            return .bool(true)
        }
        if text == "false" || text == "False" || text == "FALSE" {
            return .bool(false)
        }
        if let intVal = Int(text), text.allSatisfy({ $0.isNumber || $0 == "-" || $0 == "+" }), !text.hasPrefix("0") || text == "0" {
            return .int(intVal)
        }
        return .scalar(text)
    }

    private func splitKeyValue(_ content: String, lineNumber: Int) throws -> (String, String) {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var colonIndex: String.Index?

        var i = content.startIndex
        while i < content.endIndex {
            let ch = content[i]
            if escaped {
                escaped = false
            } else if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else {
                if ch == "\"" { inDouble = true }
                else if ch == "'" { inSingle = true }
                else if ch == ":" {
                    let next = content.index(after: i)
                    if next == content.endIndex || content[next] == " " || content[next] == "\t" {
                        colonIndex = i
                        break
                    }
                }
            }
            i = content.index(after: i)
        }

        guard let colon = colonIndex else {
            throw YAMLParseError(message: "expected key: value at line \(lineNumber)")
        }
        let rawKey = String(content[..<colon]).trimmingCharacters(in: .whitespaces)
        let rawVal = String(content[content.index(after: colon)...])

        let key: String
        if (rawKey.hasPrefix("\"") && rawKey.hasSuffix("\"")) || (rawKey.hasPrefix("'") && rawKey.hasSuffix("'")) {
            if case .scalar(let s) = try parseScalar(rawKey, lineNumber: lineNumber) {
                key = s
            } else {
                key = rawKey
            }
        } else {
            try rejectAliasOrAnchor(rawKey, lineNumber: lineNumber)
            key = rawKey
        }
        if key.isEmpty {
            throw YAMLParseError(message: "empty key at line \(lineNumber)")
        }
        return (key, rawVal)
    }

    private func looksLikeMappingEntry(_ text: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if escaped {
                escaped = false
            } else if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else {
                if ch == "\"" { inDouble = true }
                else if ch == "'" { inSingle = true }
                else if ch == ":" {
                    let next = text.index(after: i)
                    return next == text.endIndex || text[next] == " " || text[next] == "\t"
                }
            }
            i = text.index(after: i)
        }
        return false
    }

    private func stripInlineComment(_ text: String) -> String {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var prevWasSpace = true

        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if escaped {
                escaped = false
                prevWasSpace = false
            } else if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                prevWasSpace = false
            } else if inSingle {
                if ch == "'" { inSingle = false }
                prevWasSpace = false
            } else {
                if ch == "\"" {
                    inDouble = true
                    prevWasSpace = false
                } else if ch == "'" {
                    inSingle = true
                    prevWasSpace = false
                } else if ch == "#" && prevWasSpace {
                    return String(text[..<i])
                } else {
                    prevWasSpace = (ch == " " || ch == "\t")
                }
            }
            i = text.index(after: i)
        }
        return text
    }

    private func rejectAliasOrAnchor(_ text: String, lineNumber: Int) throws {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        if trimmed.hasPrefix("\"") || trimmed.hasPrefix("'") { return }
        if trimmed.hasPrefix("&") {
            throw YAMLParseError(message: "YAML anchors (&) are disallowed at line \(lineNumber)")
        }
        if trimmed.hasPrefix("*") {
            throw YAMLParseError(message: "YAML aliases (*) are disallowed at line \(lineNumber)")
        }
    }
}
