import Foundation

public struct FileEvent: Sendable, Equatable, Hashable {
    public let commit: Int
    public let add: Int
    public let del: Int
    public let isNew: Bool
    public let patch: CommitFileRecord

    public init(commit: Int, add: Int, del: Int, isNew: Bool, patch: CommitFileRecord) {
        self.commit = commit
        self.add = add
        self.del = del
        self.isNew = isNew
        self.patch = patch
    }
}

public struct ModelFile: Sendable, Equatable, Hashable, Identifiable {
    public let index: Int
    public let path: String
    public let dir: String
    public let name: String
    public let lang: String
    public let cur: FileRecord?
    public let events: [FileEvent]
    public let deleted: Bool
    public let binary: Bool
    public let firstCommit: Int
    public let locAt: [Int]
    public let maxLoc: Int
    public let totalChurn: Int
    public let ownership: FileOwnership

    public var id: String { path }

    public init(
        index: Int,
        path: String,
        dir: String,
        name: String,
        lang: String,
        cur: FileRecord?,
        events: [FileEvent],
        deleted: Bool,
        binary: Bool,
        firstCommit: Int,
        locAt: [Int],
        maxLoc: Int,
        totalChurn: Int,
        ownership: FileOwnership = .empty
    ) {
        self.index = index
        self.path = path
        self.dir = dir
        self.name = name
        self.lang = lang
        self.cur = cur
        self.events = events
        self.deleted = deleted
        self.binary = binary
        self.firstCommit = firstCommit
        self.locAt = locAt
        self.maxLoc = maxLoc
        self.totalChurn = totalChurn
        self.ownership = ownership
    }
}

public struct DirectoryNode: Sendable, Equatable, Hashable, Identifiable {
    public let name: String
    public let path: String
    public let depth: Int
    public let children: [DirectoryNode]
    public let fileIndices: [Int]

    public var id: String { path }

    public init(
        name: String,
        path: String,
        depth: Int,
        children: [DirectoryNode],
        fileIndices: [Int]
    ) {
        self.name = name
        self.path = path
        self.depth = depth
        self.children = children
        self.fileIndices = fileIndices
    }
}

public struct CodeMapModel: Sendable, Equatable {
    public let document: MapDocument
    public let files: [ModelFile]
    public let commits: [CommitRecord]
    public let commitCount: Int
    public let byPath: [String: Int]
    public let maxChurn: Int
    public let maxLocRepo: Int
    public let authors: [AuthorSummary]
    public let authorByName: [String: AuthorSummary]
    public let tree: DirectoryNode
    public let folders: Set<String>
    public let cycles: ImportCyclesResult

    private let outgoingByIndex: [[Int]]
    private let incomingByIndex: [[Int]]
    private let couplingByIndex: [[TemporalCouplingNeighbor]]

    public init(document: MapDocument) {
        self.document = document
        self.commits = document.commits
        self.commitCount = document.commits.count

        // Resolve rename chains: old -> path (up to 20 hops, matching web/src/data.js).
        var alias: [String: String] = [:]
        for commit in document.commits {
            for file in commit.files {
                if let old = file.old, !old.isEmpty {
                    alias[old] = file.path
                }
            }
        }
        func resolve(_ rawPath: String) -> String {
            var current = rawPath
            for _ in 0..<20 {
                guard let next = alias[current] else { break }
                current = next
            }
            return current
        }

        final class Builder {
            let path: String
            var cur: FileRecord?
            var events: [FileEvent] = []
            init(path: String) { self.path = path }
        }

        var entries: [String: Builder] = [:]
        func ensure(_ path: String) -> Builder {
            if let existing = entries[path] {
                return existing
            }
            let created = Builder(path: path)
            entries[path] = created
            return created
        }

        for file in document.files {
            ensure(file.path).cur = file
        }
        for (idx, commit) in document.commits.enumerated() {
            for cf in commit.files {
                let target = resolve(cf.path)
                let isNew = cf.status == "added"
                ensure(target).events.append(
                    FileEvent(commit: idx, add: cf.add, del: cf.del, isNew: isNew, patch: cf)
                )
            }
        }

        let count = document.commits.count
        let isTruncated = document.truncated ?? false

        let sortedBuilders = entries.values.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
                || ($0.path.localizedStandardCompare($1.path) == .orderedSame && $0.path < $1.path)
        }
        // Match JS localeCompare ordering deterministically using standard lexical comparison.
        let orderedBuilders = entries.values.sorted { $0.path < $1.path }
        _ = sortedBuilders

        var builtFiles: [ModelFile] = []
        builtFiles.reserveCapacity(orderedBuilders.count)
        var computedMaxChurn = 1
        var computedMaxLocRepo = 1

        for (index, entry) in orderedBuilders.enumerated() {
            let path = entry.path
            let cur = entry.cur
            let deleted = cur == nil
            let lang = cur?.lang ?? "text"
            let dir: String
            let name: String
            if let slash = path.lastIndex(of: "/") {
                dir = String(path[..<slash])
                name = String(path[path.index(after: slash)...])
            } else {
                dir = ""
                name = path
            }
            let binary: Bool
            if let cur {
                binary = cur.binary ?? (cur.text == nil)
            } else {
                binary = false
            }

            let addedEvent = entry.events.first { $0.isNew }
            let fallback: Int
            if isTruncated {
                fallback = -1
            } else if let firstEvent = entry.events.first {
                fallback = firstEvent.commit
            } else {
                fallback = count
            }
            let firstCommit = addedEvent?.commit ?? fallback

            var deltasByCommit: [Int: Int] = [:]
            var totalChurn = 0
            for ev in entry.events {
                deltasByCommit[ev.commit, default: 0] += ev.add - ev.del
                totalChurn += ev.add + ev.del
            }
            if totalChurn > computedMaxChurn {
                computedMaxChurn = totalChurn
            }

            var locSeries = [Int](repeating: 0, count: count + 1)
            if let cur {
                var loc = cur.loc
                locSeries[count] = loc
                if count > 0 {
                    for k in stride(from: count - 1, through: 0, by: -1) {
                        locSeries[k] = max(0, loc)
                        loc -= deltasByCommit[k, default: 0]
                    }
                }
            } else {
                var running = 0
                for k in 0..<count {
                    running += deltasByCommit[k, default: 0]
                    locSeries[k] = max(0, running)
                }
            }

            let maxLoc = max(1, locSeries.max() ?? 1)
            let repoLocCandidate = cur?.loc ?? maxLoc
            if repoLocCandidate > computedMaxLocRepo {
                computedMaxLocRepo = repoLocCandidate
            }
            builtFiles.append(
                ModelFile(
                    index: index,
                    path: path,
                    dir: dir,
                    name: name,
                    lang: lang,
                    cur: cur,
                    events: entry.events,
                    deleted: deleted,
                    binary: binary,
                    firstCommit: firstCommit,
                    locAt: locSeries,
                    maxLoc: maxLoc,
                    totalChurn: totalChurn
                )
            )
        }

        // Second pass attaches per-file ownership & bus-factor risk normalized against repo maxima.
        let finalizedFiles = builtFiles.map { f in
            let own = OwnershipCalculator.computeFileOwnership(
                cur: f.cur,
                events: f.events,
                maxLoc: f.maxLoc,
                commits: document.commits,
                maxLocRepo: computedMaxLocRepo,
                maxChurnRepo: computedMaxChurn
            )
            return ModelFile(
                index: f.index,
                path: f.path,
                dir: f.dir,
                name: f.name,
                lang: f.lang,
                cur: f.cur,
                events: f.events,
                deleted: f.deleted,
                binary: f.binary,
                firstCommit: f.firstCommit,
                locAt: f.locAt,
                maxLoc: f.maxLoc,
                totalChurn: f.totalChurn,
                ownership: own
            )
        }
        let (computedAuthors, computedAuthorByName) = OwnershipCalculator.computeAuthors(files: finalizedFiles)

        var pathLookup: [String: Int] = [:]
        pathLookup.reserveCapacity(finalizedFiles.count)
        for file in finalizedFiles {
            pathLookup[file.path] = file.index
        }

        // Build outgoing and incoming intra-repo import indices.
        var outgoing = [[Int]](repeating: [], count: finalizedFiles.count)
        var incoming = [[Int]](repeating: [], count: finalizedFiles.count)
        for file in finalizedFiles {
            guard let imports = file.cur?.imports, !imports.isEmpty else { continue }
            var seen = Set<Int>()
            var targets: [Int] = []
            for importedPath in imports {
                guard let targetIdx = pathLookup[importedPath], targetIdx != file.index else { continue }
                if seen.insert(targetIdx).inserted {
                    targets.append(targetIdx)
                    incoming[targetIdx].append(file.index)
                }
            }
            outgoing[file.index] = targets
        }

        let coupling = TemporalCouplingAnalyzer.compute(
            files: finalizedFiles,
            commits: document.commits,
            byPath: pathLookup,
            resolvePath: resolve,
            outgoingByIndex: outgoing
        )

        let (rootTree, folderSet) = Self.buildTree(files: finalizedFiles)
        let computedCycles = GraphAnalysis.computeImportCycles(files: finalizedFiles, byPath: pathLookup)

        self.files = finalizedFiles
        self.byPath = pathLookup
        self.maxChurn = computedMaxChurn
        self.maxLocRepo = computedMaxLocRepo
        self.authors = computedAuthors
        self.authorByName = computedAuthorByName
        self.tree = rootTree
        self.folders = folderSet
        self.cycles = computedCycles
        self.outgoingByIndex = outgoing
        self.incomingByIndex = incoming
        self.couplingByIndex = coupling
    }

    // MARK: - Tree Construction

    private static func buildTree(files: [ModelFile]) -> (DirectoryNode, Set<String>) {
        final class MutableNode {
            let name: String
            let path: String
            let depth: Int
            var children: [String: MutableNode] = [:]
            var fileIndices: [Int] = []

            init(name: String, path: String, depth: Int) {
                self.name = name
                self.path = path
                self.depth = depth
            }

            func freeze(folders: inout Set<String>) -> DirectoryNode {
                if !path.isEmpty {
                    folders.insert(path)
                }
                let sortedChildren = children.values
                    .sorted { $0.name < $1.name }
                    .map { $0.freeze(folders: &folders) }
                return DirectoryNode(
                    name: name,
                    path: path,
                    depth: depth,
                    children: sortedChildren,
                    fileIndices: fileIndices
                )
            }
        }

        let root = MutableNode(name: "", path: "", depth: 0)
        for file in files {
            var current = root
            if !file.dir.isEmpty {
                for part in file.dir.split(separator: "/").map(String.init) {
                    if let existing = current.children[part] {
                        current = existing
                    } else {
                        let nextPath = current.path.isEmpty ? part : "\(current.path)/\(part)"
                        let next = MutableNode(name: part, path: nextPath, depth: current.depth + 1)
                        current.children[part] = next
                        current = next
                    }
                }
            }
            current.fileIndices.append(file.index)
        }

        var folders = Set<String>()
        let frozen = root.freeze(folders: &folders)
        return (frozen, folders)
    }

    // MARK: - Queries

    public func file(atPath path: String) -> ModelFile? {
        guard let idx = byPath[path] else { return nil }
        return files[idx]
    }

    public func existsAt(fileIndex: Int, commit k: Int) -> Bool {
        let f = files[fileIndex]
        if k >= commitCount {
            return f.cur != nil
        }
        if k < 0 || f.firstCommit > k {
            return false
        }
        return f.locAt[k] > 0 || f.binary
    }

    public func stateAt(fileIndex: Int, commit k: Int) -> FileState {
        let f = files[fileIndex]
        if k >= commitCount {
            guard let cur = f.cur else { return .gone }
            if cur.status == "clean" { return .clean }
            return FileState(rawValue: cur.status) ?? .modified
        }
        let hasHit = f.events.contains { $0.commit == k }
        if !hasHit {
            return existsAt(fileIndex: fileIndex, commit: k) ? .clean : .gone
        }
        if f.firstCommit == k {
            return .added
        }
        if k >= 0, k < f.locAt.count, f.locAt[k] == 0, !f.binary {
            return .deleted
        }
        return .modified
    }

    public func locAt(fileIndex: Int, commit k: Int) -> Int {
        let f = files[fileIndex]
        let clamped = max(0, min(k, commitCount))
        let loc = f.locAt[clamped]
        return f.binary ? 1 : loc
    }

    public func churnAt(fileIndex: Int, commit k: Int) -> Int {
        let f = files[fileIndex]
        let cutoff = min(k, max(0, commitCount - 1))
        var sum = 0
        for ev in f.events where ev.commit <= cutoff {
            sum += ev.add + ev.del
        }
        return sum
    }

    /// Returns 0.0 for the oldest / untouched files and 1.0 for files touched at commit `k`.
    public func ageNormalized(fileIndex: Int, commit k: Int) -> Float {
        let f = files[fileIndex]
        let clampedK = min(k, max(0, commitCount - 1))
        let lastEvent = f.events.last { $0.commit <= clampedK }
        let age: Int
        if let lastEvent {
            age = max(0, clampedK - lastEvent.commit)
        } else {
            age = commitCount
        }
        let denom = Float(max(1, commitCount - 1))
        return 1.0 - min(1.0, Float(age) / denom)
    }

    public func incomingImports(for path: String) -> [Int] {
        guard let idx = byPath[path] else { return [] }
        return incomingByIndex[idx]
    }

    public func outgoingImports(for path: String) -> [Int] {
        guard let idx = byPath[path] else { return [] }
        return outgoingByIndex[idx]
    }

    public func temporalCouplings(for path: String) -> [TemporalCouplingNeighbor] {
        guard let idx = byPath[path] else { return [] }
        return couplingByIndex[idx]
    }

    public func temporalCouplings(forFileIndex index: Int) -> [TemporalCouplingNeighbor] {
        guard index >= 0, index < couplingByIndex.count else { return [] }
        return couplingByIndex[index]
    }

    public var hasWorkingTreeChanges: Bool {
        files.contains { file in
            guard let cur = file.cur else { return false }
            return cur.status != "clean"
        }
    }

    public func defaultCommitIndex() -> Int {
        if hasWorkingTreeChanges {
            return commitCount
        }
        return max(0, commitCount - 1)
    }

    // MARK: - Ownership & Offboarding Queries

    public func ownership(forFileIndex index: Int, blameOverride: [Int]? = nil) -> FileOwnership {
        let f = files[index]
        guard let blameOverride, !blameOverride.isEmpty else {
            return f.ownership
        }
        return OwnershipCalculator.computeFileOwnership(
            cur: f.cur,
            events: f.events,
            maxLoc: f.maxLoc,
            commits: commits,
            maxLocRepo: maxLocRepo,
            maxChurnRepo: maxChurn,
            blameOverride: blameOverride
        )
    }

    public func authorColorIndex(for name: String?) -> Int? {
        guard let name else { return nil }
        return authorByName[name]?.colorIndex
    }

    public func offboardingImpact(fileIndex: Int, mutedAuthors: Set<String>) -> OffboardingImpact {
        OwnershipCalculator.offboardingImpact(
            ownership: files[fileIndex].ownership,
            mutedAuthors: mutedAuthors
        )
    }

    public func exposedFileCount(atCommit k: Int, mutedAuthors: Set<String>) -> Int {
        guard !mutedAuthors.isEmpty else { return 0 }
        var count = 0
        for file in files {
            let st = stateAt(fileIndex: file.index, commit: k)
            let exists = existsAt(fileIndex: file.index, commit: k) || st == .deleted
            guard exists else { continue }
            if offboardingImpact(fileIndex: file.index, mutedAuthors: mutedAuthors).exposed {
                count += 1
            }
        }
        return count
    }
}
