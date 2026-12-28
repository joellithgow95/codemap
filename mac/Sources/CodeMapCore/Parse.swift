import Foundation

public enum Parse: Sendable {
    public static let maxTextBytes = 256 * 1024
    public static let maxDataBytes = 64 * 1024
    public static let maxPatchLines = 150
    public static let maxTreeFiles = 4000
    public static let remoteMaxTextBytes = 150_000
    public static let remoteMaxDataBytes = 20_000

    private static let extensionLanguages: [String: String] = [
        "py": "python",
        "mako": "python",
        "js": "javascript",
        "mjs": "javascript",
        "cjs": "javascript",
        "jsx": "javascript",
        "ts": "typescript",
        "tsx": "typescript",
        "swift": "swift",
        "html": "html",
        "htm": "html",
        "css": "css",
        "yaml": "yaml",
        "yml": "yaml",
        "toml": "toml",
        "md": "markdown",
        "markdown": "markdown",
        "json": "json",
        "sh": "shell",
        "bash": "shell",
        "zsh": "shell",
        "sql": "sql",
    ]

    private static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "ico", "webp", "woff", "woff2",
        "ttf", "otf", "pdf", "zip", "gz", "tar", "pkl", "xlsx", "lock",
        "mp3", "mp4", "mov", "wasm", "so", "dylib", "bin", "icns",
        "usdz", "reality", "car", "nib", "storyboardc",
    ]

    private static let dataExtensions: Set<String> = [
        "json", "csv", "tsv", "jsonl", "txt", "xml", "svg",
    ]

    private static let scriptLanguages: Set<String> = ["javascript", "typescript"]
    private static let jsExtensions = [".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx"]

    public static func fileName(of path: String) -> String {
        if let idx = path.lastIndex(of: "/") {
            return String(path[path.index(after: idx)...])
        }
        return path
    }

    public static func fileExtension(of path: String) -> String {
        let name = fileName(of: path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return ""
        }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    public static func langOf(path: String) -> String {
        let name = fileName(of: path)
        if name == "Dockerfile" || name == "Justfile" || name == "Makefile" {
            return "shell"
        }
        let ext = fileExtension(of: path)
        return extensionLanguages[ext] ?? "text"
    }

    public static func isBinaryExtension(path: String) -> Bool {
        binaryExtensions.contains(fileExtension(of: path))
    }

    public static func isDataExtension(path: String) -> Bool {
        dataExtensions.contains(fileExtension(of: path))
    }

    public static func isBinaryData(_ data: Data) -> Bool {
        let sampleLength = min(data.count, 8192)
        guard sampleLength > 0 else { return false }
        return data.prefix(sampleLength).contains(0)
    }

    public static func byteLimit(for path: String) -> Int {
        isDataExtension(path: path) ? maxDataBytes : maxTextBytes
    }

    public static func isMarkdownPath(_ path: String) -> Bool {
        let ext = fileExtension(of: path)
        return ext == "md" || ext == "markdown"
    }

    public static func parsesSymbols(lang: String) -> Bool {
        lang == "python" || lang == "swift" || scriptLanguages.contains(lang)
    }

    public static func wantsRemoteText(path: String, size: Int) -> Bool {
        if isBinaryExtension(path: path) { return false }
        let limit = isDataExtension(path: path) ? remoteMaxDataBytes : remoteMaxTextBytes
        return size <= limit
    }

    public static func countLines(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var lines = 0
        for ch in text where ch == "\n" {
            lines += 1
        }
        return text.hasSuffix("\n") ? lines : lines + 1
    }

    // MARK: - Symbol Extraction

    public static func extractSymbols(text: String, lang: String) -> [SymbolRecord] {
        guard !text.isEmpty else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        switch lang {
        case "swift":
            return extractSwiftSymbols(lines: lines)
        case "python":
            return extractPythonSymbols(lines: lines)
        case "javascript", "typescript":
            return extractScriptSymbols(lines: lines)
        default:
            return []
        }
    }

    private static func extractSwiftSymbols(lines: [String]) -> [SymbolRecord] {
        let typePattern = try? NSRegularExpression(
            pattern: #"^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|open|final|indirect|nonisolated|distributed)\s+)*(class|struct|enum|protocol|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)"#
        )
        let funcPattern = try? NSRegularExpression(
            pattern: #"^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|open|final|static|class|override|mutating|nonmutating|nonisolated|convenience|required|async)\s+)*func\s+([A-Za-z_][A-Za-z0-9_]*)"#
        )

        var symbols: [SymbolRecord] = []
        var typeStack: [(name: String, braceDepth: Int)] = []
        var braceDepth = 0

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isComment = trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*")

            if !isComment {
                let nsLine = line as NSString
                let range = NSRange(location: 0, length: nsLine.length)

                if let match = typePattern?.firstMatch(in: line, range: range),
                   match.numberOfRanges >= 4
                {
                    let kind = nsLine.substring(with: match.range(at: 2))
                    let rawName = nsLine.substring(with: match.range(at: 3))
                    let name = rawName.split(separator: ".").last.map(String.init) ?? rawName
                    let parent = typeStack.last?.name
                    symbols.append(
                        SymbolRecord(name: name, kind: kind, line: index + 1, end: nil, parent: parent)
                    )
                    if line.contains("{") {
                        typeStack.append((name: name, braceDepth: braceDepth + 1))
                    } else {
                        typeStack.append((name: name, braceDepth: braceDepth + 1))
                    }
                } else if let match = funcPattern?.firstMatch(in: line, range: range),
                          match.numberOfRanges >= 3
                {
                    let name = nsLine.substring(with: match.range(at: 2))
                    let parent = typeStack.last?.name
                    let kind = parent == nil ? "function" : "method"
                    symbols.append(
                        SymbolRecord(name: name, kind: kind, line: index + 1, end: nil, parent: parent)
                    )
                }
            }

            // Track brace depth approximately (ignoring string/comment edge cases is fine for lightweight scanning).
            if !isComment {
                for ch in line {
                    if ch == "{" {
                        braceDepth += 1
                    } else if ch == "}" {
                        braceDepth = max(0, braceDepth - 1)
                        while let last = typeStack.last, braceDepth < last.braceDepth {
                            typeStack.removeLast()
                        }
                    }
                }
            }
        }

        return symbols
    }

    private static func extractPythonSymbols(lines: [String]) -> [SymbolRecord] {
        guard let regex = try? NSRegularExpression(
            pattern: #"^(\s*)(?:async\s+)?(class|def)\s+(\w+)"#
        ) else {
            return []
        }

        struct RawPy {
            let indent: Int
            let kind: String
            let name: String
            let line: Int
        }

        var found: [RawPy] = []
        for (i, line) in lines.enumerated() {
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            if let match = regex.firstMatch(in: line, range: range), match.numberOfRanges >= 4 {
                let indent = nsLine.substring(with: match.range(at: 1)).count
                let kind = nsLine.substring(with: match.range(at: 2))
                let name = nsLine.substring(with: match.range(at: 3))
                found.append(RawPy(indent: indent, kind: kind, name: name, line: i + 1))
            }
        }

        return found.enumerated().map { idx, sym in
            let next = found[(idx + 1)...].first { $0.indent <= sym.indent }
            let parent: RawPy? = sym.indent > 0
                ? found[..<idx].reversed().first { $0.kind == "class" && $0.indent < sym.indent }
                : nil
            let resolvedKind: String
            if sym.kind == "class" {
                resolvedKind = "class"
            } else if parent != nil {
                resolvedKind = "method"
            } else {
                resolvedKind = "function"
            }
            return SymbolRecord(
                name: sym.name,
                kind: resolvedKind,
                line: sym.line,
                end: next.map { $0.line - 1 } ?? lines.count,
                parent: parent?.name
            )
        }
    }

    private static func extractScriptSymbols(lines: [String]) -> [SymbolRecord] {
        guard let regex = try? NSRegularExpression(
            pattern: #"^(?:export\s+)?(?:default\s+)?(?:async\s+)?(?:function\s*\*?\s+(\w+)|(class)\s+(\w+)|(?:const|let)\s+(\w+)\s*=)"#
        ) else {
            return []
        }

        var symbols: [SymbolRecord] = []
        for (i, line) in lines.enumerated() {
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            guard let match = regex.firstMatch(in: line, range: range) else { continue }

            let fnRange = match.range(at: 1)
            let classKwRange = match.range(at: 2)
            let classNameRange = match.range(at: 3)
            let varNameRange = match.range(at: 4)

            if fnRange.location != NSNotFound {
                symbols.append(
                    SymbolRecord(name: nsLine.substring(with: fnRange), kind: "function", line: i + 1)
                )
            } else if classKwRange.location != NSNotFound && classNameRange.location != NSNotFound {
                symbols.append(
                    SymbolRecord(name: nsLine.substring(with: classNameRange), kind: "class", line: i + 1)
                )
            } else if varNameRange.location != NSNotFound {
                let name = nsLine.substring(with: varNameRange)
                let isArrow = line.contains("=>")
                symbols.append(
                    SymbolRecord(name: name, kind: isArrow ? "function" : "const", line: i + 1)
                )
            }
        }
        return symbols
    }

    // MARK: - Import Resolution

    public struct ImportResolver: Sendable {
        private struct PySuffix: Sendable {
            let path: String
            let depth: Int
            let rooted: Bool
        }

        private let pathSet: Set<String>
        private let pySuffixes: [String: [PySuffix]]
        private let swiftModules: [String: String]

        public init(paths: [String]) {
            self.pathSet = Set(paths)

            var suffixes: [String: [PySuffix]] = [:]
            for p in paths where p.hasSuffix(".py") {
                let stem = String(p.dropLast(3))
                var parts = stem.split(separator: "/").map(String.init)
                if parts.last == "__init__" {
                    parts.removeLast()
                }
                for i in 0..<parts.count {
                    let key = parts[i...].joined(separator: ".")
                    let entry = PySuffix(
                        path: p,
                        depth: parts.count,
                        rooted: i == 0 || (i == 1 && parts[0] == "src")
                    )
                    suffixes[key, default: []].append(entry)
                }
            }
            self.pySuffixes = suffixes

            // Map Swift package targets (`.../Sources/<Module>/...`) to a deterministic primary Swift file.
            var moduleCandidates: [String: [String]] = [:]
            for p in paths where p.hasSuffix(".swift") {
                let parts = p.split(separator: "/").map(String.init)
                if let sourcesIdx = parts.firstIndex(of: "Sources"), sourcesIdx + 1 < parts.count {
                    let moduleName = parts[sourcesIdx + 1]
                    moduleCandidates[moduleName, default: []].append(p)
                }
            }
            var resolvedModules: [String: String] = [:]
            for (module, candidates) in moduleCandidates {
                let sorted = candidates.sorted()
                if let exact = sorted.first(where: { Parse.fileName(of: $0) == "\(module).swift" }) {
                    resolvedModules[module] = exact
                } else if let first = sorted.first {
                    resolvedModules[module] = first
                }
            }
            self.swiftModules = resolvedModules
        }

        public func resolvePythonAbsolute(_ dotted: String) -> String? {
            guard !dotted.isEmpty, let hits = pySuffixes[dotted] else { return nil }
            let multiSegment = dotted.contains(".")
            let eligible = multiSegment ? hits : hits.filter(\.rooted)
            return eligible.min { a, b in
                if a.depth != b.depth { return a.depth < b.depth }
                return a.path < b.path
            }?.path
        }

        public func resolvePythonRelative(inDir dir: String, dotted: String) -> String? {
            var parts: [String] = []
            if !dir.isEmpty { parts.append(dir) }
            parts.append(contentsOf: dotted.split(separator: ".").map(String.init))
            let base = parts.joined(separator: "/")
            guard !base.isEmpty else { return nil }
            for candidate in ["\(base).py", "\(base)/__init__.py"] where pathSet.contains(candidate) {
                return candidate
            }
            return nil
        }

        public func resolveScript(fromDir dir: String, specifier: String) -> String? {
            var parts = dir.split(separator: "/").map(String.init)
            for seg in specifier.split(separator: "/").map(String.init) {
                if seg == ".." {
                    if !parts.isEmpty { parts.removeLast() }
                } else if seg != "." && !seg.isEmpty {
                    parts.append(seg)
                }
            }
            let base = parts.joined(separator: "/")
            guard !base.isEmpty else { return nil }
            var candidates = [base]
            candidates.append(contentsOf: Parse.jsExtensions.map { base + $0 })
            candidates.append(contentsOf: Parse.jsExtensions.map { "\(base)/index\($0)" })
            return candidates.first { pathSet.contains($0) }
        }

        public func resolveSwiftModule(_ moduleName: String) -> String? {
            swiftModules[moduleName]
        }
    }

    public static func extractImports(
        text: String,
        lang: String,
        path: String,
        resolver: ImportResolver
    ) -> [String] {
        guard !text.isEmpty else { return [] }
        let found: [String]
        switch lang {
        case "python":
            found = extractPythonImports(text: text, path: path, resolver: resolver)
        case "javascript", "typescript":
            found = extractScriptImports(text: text, path: path, resolver: resolver)
        case "swift":
            found = extractSwiftImports(text: text, path: path, resolver: resolver)
        default:
            found = []
        }
        return Array(Set(found.filter { !$0.isEmpty && $0 != path })).sorted()
    }

    private static func directoryOf(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    private static func extractPythonImports(
        text: String,
        path: String,
        resolver: ImportResolver
    ) -> [String] {
        let dir = directoryOf(path)
        let plainRe = try? NSRegularExpression(pattern: #"^\s*import\s+([\w.,\s]+?)(?:\s*#.*)?$"#)
        let fromRe = try? NSRegularExpression(pattern: #"^\s*from\s+(\.*)([\w.]*)\s+import\s+\(?([^)#]*)"#)

        var results: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)

            if let match = plainRe?.firstMatch(in: line, range: range), match.numberOfRanges >= 2 {
                let raw = nsLine.substring(with: match.range(at: 1))
                for part in raw.split(separator: ",") {
                    let trimmed = part.trimmingCharacters(in: .whitespaces)
                    let module = trimmed.components(separatedBy: " as ").first?.trimmingCharacters(in: .whitespaces) ?? ""
                    if let resolved = resolver.resolvePythonAbsolute(module) {
                        results.append(resolved)
                    }
                }
                continue
            }

            if let match = fromRe?.firstMatch(in: line, range: range), match.numberOfRanges >= 4 {
                let dots = nsLine.substring(with: match.range(at: 1))
                let module = nsLine.substring(with: match.range(at: 2))
                let names = nsLine.substring(with: match.range(at: 3))
                let members = names
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).components(separatedBy: " as ").first?.trimmingCharacters(in: .whitespaces) ?? "" }
                    .filter { !$0.isEmpty }

                if !dots.isEmpty {
                    let up = dots.count - 1
                    var base = dir.split(separator: "/").map(String.init)
                    if up > 0 {
                        base = Array(base.dropLast(min(up, base.count)))
                    }
                    let target = base.joined(separator: "/")
                    if !module.isEmpty, let r = resolver.resolvePythonRelative(inDir: target, dotted: module) {
                        results.append(r)
                    }
                    let modPath = module.replacingOccurrences(of: ".", with: "/")
                    let memberDir = [target, modPath].filter { !$0.isEmpty }.joined(separator: "/")
                    for member in members {
                        if let r = resolver.resolvePythonRelative(inDir: memberDir, dotted: member) {
                            results.append(r)
                        }
                    }
                    if module.isEmpty, let r = resolver.resolvePythonRelative(inDir: target, dotted: "__init__") {
                        results.append(r)
                    }
                } else {
                    if let r = resolver.resolvePythonAbsolute(module) {
                        results.append(r)
                    }
                    for member in members {
                        if let r = resolver.resolvePythonAbsolute("\(module).\(member)") {
                            results.append(r)
                        }
                    }
                }
            }
        }
        return results
    }

    private static func extractScriptImports(
        text: String,
        path: String,
        resolver: ImportResolver
    ) -> [String] {
        let dir = directoryOf(path)
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:from\s+|import\s*\(\s*|require\s*\(\s*|import\s+)['"](\.{1,2}/[^'"]*)['"]"#
        ) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        return matches.compactMap { match in
            guard match.numberOfRanges >= 2 else { return nil }
            let spec = nsText.substring(with: match.range(at: 1))
            return resolver.resolveScript(fromDir: dir, specifier: spec)
        }
    }

    private static func extractSwiftImports(
        text: String,
        path: String,
        resolver: ImportResolver
    ) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"^\s*(?:@\w+\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_][A-Za-z0-9_]*)"#,
            options: [.anchorsMatchLines]
        ) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        return matches.compactMap { match in
            guard match.numberOfRanges >= 2 else { return nil }
            let moduleName = nsText.substring(with: match.range(at: 1))
            guard let resolved = resolver.resolveSwiftModule(moduleName), resolved != path else {
                return nil
            }
            return resolved
        }
    }
}
