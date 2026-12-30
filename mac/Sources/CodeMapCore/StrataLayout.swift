import Foundation

/// A single commit-change slab stacked inside a file's Strata column.
/// Matches `web/src/main.js`: `h = 0.2 + sqrt(add + del) * 0.28`, vertical gap `0.04`.
public struct StrataSlab: Sendable, Equatable, Hashable {
    public let fileIndex: Int
    public let eventIndex: Int
    public let commitIndex: Int
    public let add: Int
    public let del: Int
    public let y: Float
    public let height: Float

    public init(
        fileIndex: Int,
        eventIndex: Int,
        commitIndex: Int,
        add: Int,
        del: Int,
        y: Float,
        height: Float
    ) {
        self.fileIndex = fileIndex
        self.eventIndex = eventIndex
        self.commitIndex = commitIndex
        self.add = add
        self.del = del
        self.y = y
        self.height = height
    }
}

/// Ordered stack of commit slabs for one file, indexed identically to `CodeMapModel.files`.
public struct StrataColumn: Sendable, Equatable, Hashable {
    public let fileIndex: Int
    public let slabs: [StrataSlab]
    public let totalHeight: Float

    public init(fileIndex: Int, slabs: [StrataSlab], totalHeight: Float) {
        self.fileIndex = fileIndex
        self.slabs = slabs
        self.totalHeight = totalHeight
    }

    /// Total rendered height of slabs visible at commit `k` (before focus squash).
    public func visibleHeight(atCommit k: Int, commitCount: Int) -> Float {
        let cutoff = min(k, max(0, commitCount - 1))
        var height: Float = 0
        for slab in slabs where slab.commitIndex <= cutoff {
            height += slab.height + StrataLayout.slabGap
        }
        return height
    }

    /// Returns all slabs visible at commit `k`.
    public func visibleSlabs(atCommit k: Int, commitCount: Int) -> [StrataSlab] {
        let cutoff = min(k, max(0, commitCount - 1))
        return slabs.filter { $0.commitIndex <= cutoff }
    }
}

/// Layered commit-history layout matching the Strata view in `web/src/main.js`.
/// Each file's column sits on its `CityLayout` footprint and stacks one slab per commit event.
public struct StrataLayout: Sendable, Equatable {
    public static let slabGap: Float = 0.04

    public let columns: [StrataColumn]
    public let totalSlabs: Int
    public let maxColumnHeight: Float

    public init(columns: [StrataColumn], totalSlabs: Int, maxColumnHeight: Float) {
        self.columns = columns
        self.totalSlabs = totalSlabs
        self.maxColumnHeight = maxColumnHeight
    }

    public static func slabHeight(add: Int, del: Int) -> Float {
        let delta = max(0, add) + max(0, del)
        return 0.2 + sqrt(Float(delta)) * 0.28
    }

    public static func compute(model: CodeMapModel) -> StrataLayout {
        var columns: [StrataColumn] = []
        columns.reserveCapacity(model.files.count)
        var totalSlabs = 0
        var maxHeight: Float = 0

        for file in model.files {
            var y: Float = 0
            var slabs: [StrataSlab] = []
            slabs.reserveCapacity(file.events.count)

            for (evIdx, ev) in file.events.enumerated() {
                let h = slabHeight(add: ev.add, del: ev.del)
                slabs.append(
                    StrataSlab(
                        fileIndex: file.index,
                        eventIndex: evIdx,
                        commitIndex: ev.commit,
                        add: ev.add,
                        del: ev.del,
                        y: y,
                        height: h
                    )
                )
                y += h + slabGap
            }

            totalSlabs += slabs.count
            if y > maxHeight {
                maxHeight = y
            }
            columns.append(StrataColumn(fileIndex: file.index, slabs: slabs, totalHeight: y))
        }

        return StrataLayout(columns: columns, totalSlabs: totalSlabs, maxColumnHeight: maxHeight)
    }

    public func column(forFileIndex index: Int) -> StrataColumn? {
        guard index >= 0, index < columns.count else { return nil }
        return columns[index]
    }
}
