import Foundation

/// Per-file net classification across a timeline range `[fromIndex, toIndex]`.
public enum RangeDeltaStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case added
    case deleted
    case grew
    case shrank
    case modified
    case unchanged
    case absent

    public var isChanged: Bool {
        switch self {
        case .added, .deleted, .grew, .shrank, .modified:
            return true
        case .unchanged, .absent:
            return false
        }
    }
}

/// Net delta for a single file across a timeline range `[fromIndex, toIndex]`.
public struct FileRangeDelta: Sendable, Equatable, Hashable, Identifiable {
    public let fileIndex: Int
    public let path: String
    public let status: RangeDeltaStatus
    public let locA: Int
    public let locB: Int
    public let deltaLoc: Int
    public let addedLines: Int
    public let deletedLines: Int
    public let touchingCommits: [Int]
    public let dirtyInWorktree: Bool

    public var id: String { path }

    public init(
        fileIndex: Int,
        path: String,
        status: RangeDeltaStatus,
        locA: Int,
        locB: Int,
        deltaLoc: Int,
        addedLines: Int,
        deletedLines: Int,
        touchingCommits: [Int],
        dirtyInWorktree: Bool = false
    ) {
        self.fileIndex = fileIndex
        self.path = path
        self.status = status
        self.locA = locA
        self.locB = locB
        self.deltaLoc = deltaLoc
        self.addedLines = addedLines
        self.deletedLines = deletedLines
        self.touchingCommits = touchingCommits
        self.dirtyInWorktree = dirtyInWorktree
    }
}

/// Aggregate file and line-count statistics across a timeline range `[fromIndex, toIndex]`.
public struct RangeDeltaSummary: Sendable, Equatable, Hashable {
    public let added: Int
    public let deleted: Int
    public let grew: Int
    public let shrank: Int
    public let modified: Int
    public let unchanged: Int
    public let absent: Int
    public let totalDeltaLoc: Int
    public let totalAddedLines: Int
    public let totalDeletedLines: Int

    public var changedCount: Int {
        added + deleted + grew + shrank + modified
    }

    public init(
        added: Int,
        deleted: Int,
        grew: Int,
        shrank: Int,
        modified: Int,
        unchanged: Int,
        absent: Int,
        totalDeltaLoc: Int,
        totalAddedLines: Int,
        totalDeletedLines: Int
    ) {
        self.added = added
        self.deleted = deleted
        self.grew = grew
        self.shrank = shrank
        self.modified = modified
        self.unchanged = unchanged
        self.absent = absent
        self.totalDeltaLoc = totalDeltaLoc
        self.totalAddedLines = totalAddedLines
        self.totalDeletedLines = totalDeletedLines
    }
}

/// Pure net delta between two timeline indices (`0 <= fromIndex <= toIndex <= commitCount`).
public struct RangeDelta: Sendable, Equatable {
    public let fromIndex: Int
    public let toIndex: Int
    public let files: [FileRangeDelta]
    public let summary: RangeDeltaSummary

    public init(
        fromIndex: Int,
        toIndex: Int,
        files: [FileRangeDelta],
        summary: RangeDeltaSummary
    ) {
        self.fromIndex = fromIndex
        self.toIndex = toIndex
        self.files = files
        self.summary = summary
    }

    public func fileDelta(at fileIndex: Int) -> FileRangeDelta? {
        guard fileIndex >= 0, fileIndex < files.count else { return nil }
        return files[fileIndex]
    }
}

public func computeRangeDelta(
    model: CodeMapModel,
    fromIndex: Int,
    toIndex: Int
) -> RangeDelta {
    model.computeRangeDelta(from: fromIndex, to: toIndex)
}

extension CodeMapModel {
    /// Computes the pure net delta across any two timeline indices (`0 <= A <= B <= commitCount`).
    /// If `fromIndex > toIndex`, the endpoints are normalized so `fromIndex <= toIndex`.
    public func computeRangeDelta(from fromIndex: Int, to toIndex: Int) -> RangeDelta {
        let count = commitCount
        let clampedFrom = max(0, min(count, fromIndex))
        let clampedTo = max(0, min(count, toIndex))
        let a = min(clampedFrom, clampedTo)
        let b = max(clampedFrom, clampedTo)

        let includeWorktree = (b == count && a < count)
        let maxCommit = min(b, count - 1)

        var fileDeltas: [FileRangeDelta] = []
        fileDeltas.reserveCapacity(files.count)

        var addedCount = 0
        var deletedCount = 0
        var grewCount = 0
        var shrankCount = 0
        var modifiedCount = 0
        var unchangedCount = 0
        var absentCount = 0
        var totalDeltaLoc = 0
        var totalAddedLines = 0
        var totalDeletedLines = 0

        for file in files {
            // Untracked files with no commit events exist only in the working tree even if history is truncated.
            let untrackedOnly = (file.cur?.status == "untracked") && file.events.isEmpty
            let existsA = (a < count && untrackedOnly) ? false : existsAt(fileIndex: file.index, commit: a)
            let existsB = (b < count && untrackedOnly) ? false : existsAt(fileIndex: file.index, commit: b)
            let locA = existsA ? locAt(fileIndex: file.index, commit: a) : 0
            let locB = existsB ? locAt(fileIndex: file.index, commit: b) : 0
            let deltaLoc = locB - locA

            var addedLines = 0
            var deletedLines = 0
            var touchingSet = Set<Int>()
            if a < b {
                for ev in file.events where ev.commit > a && ev.commit <= maxCommit {
                    addedLines += ev.add
                    deletedLines += ev.del
                    touchingSet.insert(ev.commit)
                }
            }
            let touchingCommits = touchingSet.sorted()
            let dirtyInWorktree = includeWorktree && (file.cur != nil) && (file.cur?.status != "clean")
            let touched = !touchingCommits.isEmpty || dirtyInWorktree

            let status: RangeDeltaStatus
            if !existsA && !existsB {
                status = .absent
                absentCount += 1
            } else if !existsA && existsB {
                status = .added
                addedCount += 1
            } else if existsA && !existsB {
                status = .deleted
                deletedCount += 1
            } else if !touched {
                status = .unchanged
                unchangedCount += 1
            } else if locB > locA {
                status = .grew
                grewCount += 1
            } else if locB < locA {
                status = .shrank
                shrankCount += 1
            } else {
                status = .modified
                modifiedCount += 1
            }

            totalDeltaLoc += deltaLoc
            totalAddedLines += addedLines
            totalDeletedLines += deletedLines

            fileDeltas.append(
                FileRangeDelta(
                    fileIndex: file.index,
                    path: file.path,
                    status: status,
                    locA: locA,
                    locB: locB,
                    deltaLoc: deltaLoc,
                    addedLines: addedLines,
                    deletedLines: deletedLines,
                    touchingCommits: touchingCommits,
                    dirtyInWorktree: dirtyInWorktree
                )
            )
        }

        let summary = RangeDeltaSummary(
            added: addedCount,
            deleted: deletedCount,
            grew: grewCount,
            shrank: shrankCount,
            modified: modifiedCount,
            unchanged: unchangedCount,
            absent: absentCount,
            totalDeltaLoc: totalDeltaLoc,
            totalAddedLines: totalAddedLines,
            totalDeletedLines: totalDeletedLines
        )

        return RangeDelta(fromIndex: a, toIndex: b, files: fileDeltas, summary: summary)
    }
}
