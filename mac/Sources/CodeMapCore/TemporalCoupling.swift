import Foundation

public enum TemporalCouplingConfig: Sendable {
    public static let maxCommitFiles = 25
    public static let minSharedCommits = 3
    public static let minRatio: Double = 0.4
    public static let maxNeighbors = 12
}

public struct TemporalCouplingNeighbor: Sendable, Equatable, Hashable, Identifiable {
    public let fileIndex: Int
    public let path: String
    public let sharedCommits: Int
    public let ratio: Double
    public let jaccard: Double
    public let hasStaticImport: Bool

    public var id: String { path }

    public var ratioPercent: Int {
        Int((ratio * 100.0).rounded())
    }

    public init(
        fileIndex: Int,
        path: String,
        sharedCommits: Int,
        ratio: Double,
        jaccard: Double,
        hasStaticImport: Bool
    ) {
        self.fileIndex = fileIndex
        self.path = path
        self.sharedCommits = sharedCommits
        self.ratio = ratio
        self.jaccard = jaccard
        self.hasStaticImport = hasStaticImport
    }
}

public enum TemporalCouplingAnalyzer: Sendable {
    private struct PairKey: Hashable {
        let a: Int
        let b: Int

        init(_ first: Int, _ second: Int) {
            if first < second {
                self.a = first
                self.b = second
            } else {
                self.a = second
                self.b = first
            }
        }
    }

    public static func compute(
        files: [ModelFile],
        commits: [CommitRecord],
        byPath: [String: Int],
        resolvePath: (String) -> String,
        outgoingByIndex: [[Int]],
        maxCommitFiles: Int = TemporalCouplingConfig.maxCommitFiles,
        minSharedCommits: Int = TemporalCouplingConfig.minSharedCommits,
        minRatio: Double = TemporalCouplingConfig.minRatio,
        maxNeighbors: Int = TemporalCouplingConfig.maxNeighbors
    ) -> [[TemporalCouplingNeighbor]] {
        guard !files.isEmpty, !commits.isEmpty else {
            return Array(repeating: [], count: files.count)
        }

        var fileCommitCounts = [Int](repeating: 0, count: files.count)
        var pairCounts: [PairKey: Int] = [:]

        for commit in commits {
            if commit.files.count > maxCommitFiles {
                continue
            }
            var uniqueSet = Set<Int>()
            uniqueSet.reserveCapacity(commit.files.count)
            for cf in commit.files {
                let resolved = resolvePath(cf.path)
                if let idx = byPath[resolved] {
                    uniqueSet.insert(idx)
                }
            }
            guard !uniqueSet.isEmpty else { continue }
            let unique = uniqueSet.sorted()
            for idx in unique {
                fileCommitCounts[idx] += 1
            }
            if unique.count >= 2 {
                for i in 0..<(unique.count - 1) {
                    let a = unique[i]
                    for j in (i + 1)..<unique.count {
                        let key = PairKey(a, unique[j])
                        pairCounts[key, default: 0] += 1
                    }
                }
            }
        }

        var staticPairs = Set<PairKey>()
        for (sourceIdx, targets) in outgoingByIndex.enumerated() {
            for targetIdx in targets where sourceIdx != targetIdx {
                staticPairs.insert(PairKey(sourceIdx, targetIdx))
            }
        }

        var buckets = [[TemporalCouplingNeighbor]](repeating: [], count: files.count)
        for (pair, shared) in pairCounts where shared >= minSharedCommits {
            let countA = fileCommitCounts[pair.a]
            let countB = fileCommitCounts[pair.b]
            let minCount = min(countA, countB)
            guard minCount > 0 else { continue }

            let ratio = Double(shared) / Double(minCount)
            guard ratio + 1e-9 >= minRatio else { continue }

            let unionCount = countA + countB - shared
            let jaccard = unionCount > 0 ? Double(shared) / Double(unionCount) : 0.0
            let hasStatic = staticPairs.contains(pair)

            buckets[pair.a].append(
                TemporalCouplingNeighbor(
                    fileIndex: pair.b,
                    path: files[pair.b].path,
                    sharedCommits: shared,
                    ratio: ratio,
                    jaccard: jaccard,
                    hasStaticImport: hasStatic
                )
            )
            buckets[pair.b].append(
                TemporalCouplingNeighbor(
                    fileIndex: pair.a,
                    path: files[pair.a].path,
                    sharedCommits: shared,
                    ratio: ratio,
                    jaccard: jaccard,
                    hasStaticImport: hasStatic
                )
            )
        }

        return buckets.map { list in
            let sorted = list.sorted { lhs, rhs in
                if lhs.sharedCommits != rhs.sharedCommits {
                    return lhs.sharedCommits > rhs.sharedCommits
                }
                if abs(lhs.ratio - rhs.ratio) > 1e-12 {
                    return lhs.ratio > rhs.ratio
                }
                if abs(lhs.jaccard - rhs.jaccard) > 1e-12 {
                    return lhs.jaccard > rhs.jaccard
                }
                return lhs.path < rhs.path
            }
            if sorted.count > maxNeighbors {
                return Array(sorted.prefix(maxNeighbors))
            }
            return sorted
        }
    }
}
