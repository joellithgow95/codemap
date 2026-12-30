import CodeMapCore
import Foundation

public struct LoadedGuideFile: Sendable, Equatable, Hashable, Identifiable {
    public let name: String
    public let path: String
    public let rawYAML: String
    public let author: String?
    public let isPRComment: Bool

    public var id: String { path }

    public init(
        name: String,
        path: String,
        rawYAML: String,
        author: String? = nil,
        isPRComment: Bool = false
    ) {
        self.name = name
        self.path = path
        self.rawYAML = rawYAML
        self.author = author
        self.isPRComment = isPRComment
    }
}

public struct LocalScanResult: Sendable, Equatable {
    public let rootURL: URL
    public let document: MapDocument
    public let guides: [LoadedGuideFile]

    public init(rootURL: URL, document: MapDocument, guides: [LoadedGuideFile]) {
        self.rootURL = rootURL
        self.document = document
        self.guides = guides
    }
}

public struct LocalGitScanner: Sendable {
    public let git: GitRunner

    public init(git: GitRunner = GitRunner()) {
        self.git = git
    }

    public func resolveRepositoryRoot(at url: URL) async throws -> URL {
        let output = try await git.run(in: url, arguments: ["rev-parse", "--show-toplevel"])
        guard output.exitCode == 0 else {
            throw GitRunnerError.notAGitRepository(url)
        }
        let path = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            throw GitRunnerError.notAGitRepository(url)
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public func scan(
        repositoryURL: URL,
        commitLimit: Int = 100,
        includePatches: Bool = true
    ) async throws -> LocalScanResult {
        let rootURL = try await resolveRepositoryRoot(at: repositoryURL)
        let effectiveLimit = max(1, commitLimit)

        // Check whether HEAD exists (a freshly initialized repo may have zero commits).
        let headOutput = try await git.run(in: rootURL, arguments: ["rev-parse", "--short", "HEAD"])
        let hasHead = headOutput.exitCode == 0
        let headShort = hasHead ? headOutput.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let branchOutput = try await git.run(in: rootURL, arguments: ["branch", "--show-current"])
        var branch = branchOutput.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        if branch.isEmpty {
            branch = hasHead ? "HEAD" : "main"
        }

        // Collect tracked and untracked non-ignored files in parallel.
        async let trackedDataTask = git.runChecked(in: rootURL, arguments: ["ls-files", "-z"])
        async let untrackedDataTask = git.runChecked(
            in: rootURL,
            arguments: ["ls-files", "--others", "--exclude-standard", "-z"]
        )
        async let statusDataTask = git.runChecked(in: rootURL, arguments: ["status", "--porcelain=v1", "-z"])

        let trackedRaw = try await trackedDataTask.stdoutString
        let untrackedRaw = try await untrackedDataTask.stdoutString
        let statusRaw = try await statusDataTask.stdoutString

        let trackedSet = Set(trackedRaw.split(separator: "\0").map(String.init).filter { !$0.isEmpty })
        let untrackedList = untrackedRaw.split(separator: "\0").map(String.init).filter { !$0.isEmpty }

        let fm = FileManager.default
        let allCandidatePaths = trackedSet.union(untrackedList).sorted()
        var paths: [String] = []
        paths.reserveCapacity(allCandidatePaths.count)
        for relPath in allCandidatePaths {
            let fileURL = rootURL.appendingPathComponent(relPath)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue {
                paths.append(relPath)
            }
        }

        // Parse commit history (oldest-first), statuses, patches, and working-tree diff.
        var commits: [CommitRecord] = []
        var truncated = false
        var dirtyDiff = ""

        if hasHead {
            async let logNumstatTask = git.runChecked(
                in: rootURL,
                arguments: [
                    "log",
                    "-n", "\(effectiveLimit + 1)",
                    "-M",
                    "-z",
                    "--numstat",
                    "--format=\u{1e}%H%x00%h%x00%an%x00%aI%x00%s",
                ]
            )
            async let logNameStatusTask = git.runChecked(
                in: rootURL,
                arguments: [
                    "log",
                    "-n", "\(effectiveLimit)",
                    "-M",
                    "-z",
                    "--name-status",
                    "--format=\u{1e}%H",
                ]
            )
            async let diffTask = git.run(in: rootURL, arguments: ["diff", "--unified=0", "--no-color", "HEAD"])
            async let patchesTask: GitOutput? = includePatches
                ? try await git.run(
                    in: rootURL,
                    arguments: [
                        "log",
                        "-n", "\(effectiveLimit)",
                        "-M",
                        "--format=\u{1e}%H",
                        "--no-color",
                        "-U3",
                        "-p",
                    ]
                )
                : nil

            let numstatOut = try await logNumstatTask.stdoutString
            let nameStatusOut = try await logNameStatusTask.stdoutString
            let diffOut = try await diffTask
            let patchesOut = try await patchesTask

            if diffOut.exitCode == 0 {
                dirtyDiff = diffOut.stdoutString
            }

            let statusByCommitAndPath = Self.parseNameStatus(nameStatusOut)
            let patchesByCommitAndPath = patchesOut.map { Self.parseBatchedPatches($0.stdoutString) } ?? [:]

            let parsedNewestFirst = Self.parseNumstatLog(
                numstatOut,
                statusByCommit: statusByCommitAndPath,
                patchesByCommit: patchesByCommitAndPath
            )
            if parsedNewestFirst.count > effectiveLimit {
                truncated = true
                commits = Array(parsedNewestFirst.prefix(effectiveLimit).reversed())
            } else {
                commits = Array(parsedNewestFirst.reversed())
            }
        }

        let changes = Self.parseWorktreeChanges(statusOutput: statusRaw, diffOutput: dirtyDiff)

        // Aggregate per-file commit history across renames.
        struct FileHistory {
            var commits: [Int] = []
            var added: Int = 0
            var deleted: Int = 0
            var authors: Set<String> = []
        }
        var history: [String: FileHistory] = [:]
        for (idx, commit) in commits.enumerated() {
            for cf in commit.files {
                var h = history[cf.path] ?? FileHistory()
                if let old = cf.old, let prior = history.removeValue(forKey: old) {
                    h.commits.insert(contentsOf: prior.commits, at: 0)
                    h.added += prior.added
                    h.deleted += prior.deleted
                    h.authors.formUnion(prior.authors)
                }
                h.commits.append(idx)
                h.added += cf.add
                h.deleted += cf.del
                h.authors.insert(commit.author)
                history[cf.path] = h
            }
        }

        let resolver = Parse.ImportResolver(paths: paths)
        var fileRecords: [FileRecord] = []
        fileRecords.reserveCapacity(paths.count)

        for relPath in paths {
            let fileURL = rootURL.appendingPathComponent(relPath)
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let byteCount = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let lang = Parse.langOf(path: relPath)
            let (text, isBinary) = Self.readFileText(at: fileURL, relativePath: relPath, byteCount: byteCount)

            let symbols = text.map { Parse.extractSymbols(text: $0, lang: lang) } ?? []
            let imports = text.map { Parse.extractImports(text: $0, lang: lang, path: relPath, resolver: resolver) } ?? []
            let loc: Int
            if let text {
                loc = Parse.countLines(text)
            } else {
                loc = 0
            }

            let h = history[relPath] ?? FileHistory()
            let change = changes[relPath]
            fileRecords.append(
                FileRecord(
                    path: relPath,
                    lang: lang,
                    loc: loc,
                    bytes: byteCount,
                    text: text,
                    symbols: symbols,
                    imports: imports,
                    commits: h.commits,
                    added: h.added,
                    deleted: h.deleted,
                    authors: h.authors.sorted(),
                    tracked: trackedSet.contains(relPath),
                    status: change?.status ?? "clean",
                    dirtyLines: change?.lines ?? [],
                    blame: [],
                    sha: nil,
                    binary: isBinary,
                    remote: false
                )
            )
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let doc = MapDocument(
            repo: rootURL.lastPathComponent,
            head: headShort,
            branch: branch,
            generated: formatter.string(from: Date()),
            source: "local",
            owner: nil,
            truncated: truncated,
            treeTruncated: false,
            pull: nil,
            commits: commits,
            files: fileRecords
        )

        let guides = discoverGuides(in: rootURL)
        return LocalScanResult(rootURL: rootURL, document: doc, guides: guides)
    }

    /// On-demand per-file blame returning 1 commit index per source line (-1 if commit is outside history).
    public func blame(
        repoURL: URL,
        relativePath: String,
        commitIndexBySHA: [String: Int]
    ) async throws -> [Int] {
        let output = try await git.run(
            in: repoURL,
            arguments: ["blame", "--porcelain", "-w", "HEAD", "--", relativePath]
        )
        guard output.exitCode == 0 else {
            return []
        }
        return Self.parseBlamePorcelain(output.stdoutString, commitIndexBySHA: commitIndexBySHA)
    }

    /// Discovers `.codemap/guides/*.yaml` and `.codemap/guides/*.yml` files in the repository.
    public func discoverGuides(in rootURL: URL) -> [LoadedGuideFile] {
        let guidesDir = rootURL.appendingPathComponent(GuideParser.guideDirectory, isDirectory: true)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: guidesDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let maxReadBytes = 1024 * 1024 // Cap raw read at 1 MiB; GuideParser enforces 64 KiB schema cap.
        var results: [LoadedGuideFile] = []

        for fileURL in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "yaml" || ext == "yml" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true
            else {
                continue
            }
            if let size = values.fileSize, size > maxReadBytes {
                continue
            }
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8)
            else {
                continue
            }
            let name = fileURL.deletingPathExtension().lastPathComponent
            let relPath = "\(GuideParser.guideDirectory)/\(fileURL.lastPathComponent)"
            results.append(LoadedGuideFile(name: name, path: relPath, rawYAML: text))
        }

        return results
    }

    // MARK: - Internal Parsers

    private static func readFileText(
        at fileURL: URL,
        relativePath: String,
        byteCount: Int
    ) -> (text: String?, isBinary: Bool) {
        if Parse.isBinaryExtension(path: relativePath) {
            return (nil, true)
        }
        let limit = Parse.byteLimit(for: relativePath)
        if byteCount > limit {
            return (nil, false)
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return (nil, false)
        }
        if data.count > limit {
            return (nil, false)
        }
        if Parse.isBinaryData(data) {
            return (nil, true)
        }
        return (String(decoding: data, as: UTF8.self), false)
    }

    private struct WorktreeChange {
        var status: String
        var lines: [Int]
    }

    private static func parseWorktreeChanges(
        statusOutput: String,
        diffOutput: String
    ) -> [String: WorktreeChange] {
        var state: [String: WorktreeChange] = [:]
        let tokens = statusOutput.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < tokens.count {
            let entry = tokens[i]
            i += 1
            guard entry.count >= 4 else { continue }
            let chars = Array(entry)
            let x = chars[0]
            let y = chars[1]
            let path = String(chars[3...])
            if x == "R" || x == "C" || y == "R" || y == "C" {
                // Skip the trailing original path token in `-z` porcelain rename entries.
                i += 1
            }
            let label: String
            if x == "?" {
                label = "untracked"
            } else if y == " " {
                label = "staged"
            } else {
                label = "modified"
            }
            state[path] = WorktreeChange(status: label, lines: [])
        }

        if !diffOutput.isEmpty {
            let hunkRegex = try? NSRegularExpression(pattern: #"\+(\d+)(?:,(\d+))?"#)
            var currentPath: String?
            for rawLine in diffOutput.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = String(rawLine)
                if line.hasPrefix("+++ b/") {
                    currentPath = String(line.dropFirst(6))
                } else if line.hasPrefix("@@"), let path = currentPath, state[path] != nil {
                    let nsLine = line as NSString
                    if let match = hunkRegex?.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                       match.numberOfRanges >= 2
                    {
                        let start = Int(nsLine.substring(with: match.range(at: 1))) ?? 0
                        let count: Int
                        if match.numberOfRanges >= 3 && match.range(at: 2).location != NSNotFound {
                            count = Int(nsLine.substring(with: match.range(at: 2))) ?? 1
                        } else {
                            count = 1
                        }
                        if count > 0 {
                            state[path]?.lines.append(contentsOf: start..<(start + count))
                        }
                    }
                }
            }
        }
        return state
    }

    private static func parseNameStatus(_ raw: String) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        let blocks = raw.split(separator: "\u{1e}", omittingEmptySubsequences: true)
        for block in blocks {
            let tokens = block.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard let firstToken = tokens.first else { continue }
            let headerLines = firstToken.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let sha = headerLines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard sha.count == 40 else { continue }

            var rest: [String] = []
            if headerLines.count > 1 {
                let trailing = headerLines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !trailing.isEmpty {
                    rest.append(trailing)
                }
            }
            if tokens.count > 1 {
                rest.append(contentsOf: tokens.dropFirst())
            }

            var statuses: [String: String] = [:]
            var i = 0
            while i < rest.count {
                let code = rest[i].trimmingCharacters(in: .whitespacesAndNewlines)
                i += 1
                guard !code.isEmpty else { continue }
                let firstChar = code.first
                if firstChar == "R" || firstChar == "C" {
                    guard i + 1 < rest.count else { break }
                    let newPath = rest[i + 1]
                    i += 2
                    statuses[newPath] = firstChar == "R" ? "renamed" : "added"
                } else {
                    guard i < rest.count else { break }
                    let path = rest[i]
                    i += 1
                    switch firstChar {
                    case "A": statuses[path] = "added"
                    case "D": statuses[path] = "removed"
                    default: statuses[path] = "modified"
                    }
                }
            }
            result[sha] = statuses
        }
        return result
    }

    private static func parseBatchedPatches(_ raw: String) -> [String: [String: (patch: String, truncated: Bool)]] {
        var result: [String: [String: (patch: String, truncated: Bool)]] = [:]
        var currentSHA: String?
        var currentFile: String?
        var currentLines: [String] = []

        func flushFile() {
            guard let sha = currentSHA, let file = currentFile else { return }
            let skip = Parse.isDataExtension(path: file) || Parse.isBinaryExtension(path: file)
            if skip {
                result[sha, default: [:]][file] = ("", false)
            } else {
                let isTruncated = currentLines.count > Parse.maxPatchLines
                let body = currentLines.prefix(Parse.maxPatchLines).joined(separator: "\n")
                result[sha, default: [:]][file] = (body, isTruncated)
            }
            currentFile = nil
            currentLines.removeAll(keepingCapacity: true)
        }

        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("\u{1e}") {
                let candidate = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count == 40 && isHexString(candidate) {
                    flushFile()
                    currentSHA = candidate
                    continue
                }
            }
            guard currentSHA != nil else { continue }
            if line.hasPrefix("diff --git ") {
                flushFile()
                if let bRange = line.range(of: " b/") {
                    currentFile = String(line[bRange.upperBound...])
                }
            } else if currentFile != nil {
                if !line.hasPrefix("index ") && !line.hasPrefix("--- ") && !line.hasPrefix("+++ ") {
                    currentLines.append(line)
                }
            }
        }
        flushFile()
        return result
    }

    private static func parseNumstatLog(
        _ raw: String,
        statusByCommit: [String: [String: String]],
        patchesByCommit: [String: [String: (patch: String, truncated: Bool)]]
    ) -> [CommitRecord] {
        var commits: [CommitRecord] = []
        let blocks = raw.split(separator: "\u{1e}", omittingEmptySubsequences: true)

        for block in blocks {
            let fields = block.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5 else { continue }
            let sha = fields[0]
            let short = fields[1]
            let author = fields[2]
            let date = fields[3]
            let subject = fields[4]
            let rest = Array(fields.dropFirst(5))

            let commitStatuses = statusByCommit[sha] ?? [:]
            let commitPatches = patchesByCommit[sha] ?? [:]

            var files: [CommitFileRecord] = []
            var i = 0
            while i < rest.count {
                let token = rest[i].drop { $0 == "\n" || $0 == "\r" }
                if token.isEmpty {
                    i += 1
                    continue
                }
                let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else {
                    i += 1
                    continue
                }
                let addStr = String(parts[0])
                let delStr = String(parts[1])
                var path = String(parts[2])
                var oldPath: String?

                if path.isEmpty, i + 2 < rest.count {
                    oldPath = rest[i + 1]
                    path = rest[i + 2]
                    i += 2
                }

                let addCount = addStr == "-" ? 0 : (Int(addStr) ?? 0)
                let delCount = delStr == "-" ? 0 : (Int(delStr) ?? 0)
                let patchInfo = commitPatches[path]
                files.append(
                    CommitFileRecord(
                        path: path,
                        old: oldPath,
                        add: addCount,
                        del: delCount,
                        status: commitStatuses[path],
                        patch: patchInfo?.patch ?? "",
                        truncated: patchInfo?.truncated ?? false
                    )
                )
                i += 1
            }

            commits.append(
                CommitRecord(
                    sha: sha,
                    short: short,
                    author: author,
                    date: date,
                    subject: subject,
                    files: files
                )
            )
        }
        return commits
    }

    internal static func parseBlamePorcelain(
        _ output: String,
        commitIndexBySHA: [String: Int]
    ) -> [Int] {
        var lines: [Int] = []
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let parts = rawLine.split(separator: " ", omittingEmptySubsequences: false)
            if parts.count >= 3,
               parts[0].count == 40,
               isHexString(parts[0]),
               Int(parts[1]) != nil,
               Int(parts[2]) != nil
            {
                let sha = String(parts[0])
                lines.append(commitIndexBySHA[sha] ?? -1)
            }
        }
        return lines
    }

    private static func isHexString<S: StringProtocol>(_ s: S) -> Bool {
        s.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 70)
                || (scalar.value >= 97 && scalar.value <= 102)
        }
    }
}
