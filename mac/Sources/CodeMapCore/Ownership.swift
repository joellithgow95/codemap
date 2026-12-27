import Foundation

public enum OwnershipSource: String, Codable, Sendable, Equatable, Hashable {
    case blame
    case commits
}

public struct AuthorShare: Sendable, Equatable, Hashable {
    public let author: String
    public let share: Double
    public let count: Int

    public init(author: String, share: Double, count: Int) {
        self.author = author
        self.share = share
        self.count = count
    }
}

public struct FileOwnership: Sendable, Equatable, Hashable {
    public let primaryAuthor: String?
    public let topShare: Double
    public let authorCount: Int
    public let shares: [AuthorShare]
    public let source: OwnershipSource
    public let busFactorRisk: Double

    public static let empty = FileOwnership(
        primaryAuthor: nil,
        topShare: 0,
        authorCount: 0,
        shares: [],
        source: .commits,
        busFactorRisk: 0
    )

    public init(
        primaryAuthor: String?,
        topShare: Double,
        authorCount: Int,
        shares: [AuthorShare],
        source: OwnershipSource,
        busFactorRisk: Double
    ) {
        self.primaryAuthor = primaryAuthor
        self.topShare = topShare
        self.authorCount = authorCount
        self.shares = shares
        self.source = source
        self.busFactorRisk = busFactorRisk
    }
}

public struct AuthorSummary: Sendable, Equatable, Hashable, Identifiable {
    public let name: String
    public let fileCount: Int
    public let totalWeight: Int
    public let colorIndex: Int

    public var id: String { name }

    public init(name: String, fileCount: Int, totalWeight: Int, colorIndex: Int) {
        self.name = name
        self.fileCount = fileCount
        self.totalWeight = totalWeight
        self.colorIndex = colorIndex
    }
}

public struct OffboardingImpact: Sendable, Equatable, Hashable {
    public let lostShare: Double
    public let exposed: Bool

    public static let none = OffboardingImpact(lostShare: 0, exposed: false)

    public init(lostShare: Double, exposed: Bool) {
        self.lostShare = lostShare
        self.exposed = exposed
    }
}

/// Pure client-side ownership, bus-factor risk, and offboarding simulation calculations.
/// Matches `web/src/data.js` so Web and macOS clients produce identical metrics and rankings.
public enum OwnershipCalculator: Sendable {
    public static func concentrationScore(topShare: Double, authorCount: Int) -> Double {
        guard authorCount > 0, topShare > 0 else { return 0 }
        if topShare < 0.5 {
            return (topShare / 0.5) * 0.15
        }
        if topShare < 0.75 {
            return 0.15 + ((topShare - 0.5) / 0.25) * 0.40
        }
        return 0.55 + ((min(1.0, topShare) - 0.75) / 0.25) * 0.45
    }

    public static func computeFileOwnership(
        cur: FileRecord?,
        events: [FileEvent],
        maxLoc: Int,
        commits: [CommitRecord],
        maxLocRepo: Int,
        maxChurnRepo: Int,
        blameOverride: [Int]? = nil
    ) -> FileOwnership {
        var weights: [String: Int] = [:]
        var source: OwnershipSource = .commits

        let blameLines: [Int]
        if let blameOverride, !blameOverride.isEmpty {
            blameLines = blameOverride
        } else {
            blameLines = cur?.blame ?? []
        }

        if !blameLines.isEmpty {
            var blamedTotal = 0
            for idx in blameLines {
                guard idx >= 0, idx < commits.count else { continue }
                let author = commits[idx].author.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !author.isEmpty else { continue }
                weights[author, default: 0] += 1
                blamedTotal += 1
            }
            if blamedTotal > 0 {
                source = .blame
            }
        }

        if weights.isEmpty {
            for ev in events {
                guard ev.commit >= 0, ev.commit < commits.count else { continue }
                let author = commits[ev.commit].author.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !author.isEmpty else { continue }
                let w = max(1, ev.add + ev.del)
                weights[author, default: 0] += w
            }
            if weights.isEmpty, let fallbackAuthors = cur?.authors, !fallbackAuthors.isEmpty {
                for raw in fallbackAuthors {
                    let author = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !author.isEmpty, weights[author] == nil {
                        weights[author] = 1
                    }
                }
            }
            source = .commits
        }

        let total = weights.values.reduce(0, +)
        let sortedEntries = weights.sorted { a, b in
            if a.value != b.value { return a.value > b.value }
            return a.key < b.key
        }
        let shares = sortedEntries.map { entry in
            AuthorShare(
                author: entry.key,
                share: total > 0 ? Double(entry.value) / Double(total) : 0,
                count: entry.value
            )
        }

        let primaryAuthor = shares.first?.author
        let topShare = shares.first?.share ?? 0
        let authorCount = shares.count

        let loc = max(0, cur?.loc ?? maxLoc)
        let churn = events.reduce(0) { $0 + $1.add + $1.del }
        let conc = concentrationScore(topShare: topShare, authorCount: authorCount)
        let sizeNorm = log1p(Double(loc)) / log1p(Double(max(maxLocRepo, 250)))
        let churnNorm = log1p(Double(churn)) / log1p(Double(max(maxChurnRepo, 100)))
        let rawImpact = 0.55 * sizeNorm + 0.45 * churnNorm
        let mass = min(1.0, pow(max(0.0, Double(loc) + Double(churn) * 0.5) / 60.0, 0.7))
        let impact = rawImpact * (0.35 + 0.65 * mass)
        let busFactorRisk = min(1.0, max(0.0, conc * impact))

        return FileOwnership(
            primaryAuthor: primaryAuthor,
            topShare: topShare,
            authorCount: authorCount,
            shares: shares,
            source: source,
            busFactorRisk: busFactorRisk
        )
    }

    public static func computeAuthors(
        files: [ModelFile]
    ) -> (authors: [AuthorSummary], byName: [String: AuthorSummary]) {
        struct Accumulator {
            var fileCount: Int = 0
            var totalWeight: Int = 0
        }

        var stats: [String: Accumulator] = [:]
        for file in files where file.cur != nil {
            if let primary = file.ownership.primaryAuthor {
                stats[primary, default: Accumulator()].fileCount += 1
            }
            for share in file.ownership.shares {
                stats[share.author, default: Accumulator()].totalWeight += share.count
            }
        }

        let sorted = stats.sorted { a, b in
            if a.value.fileCount != b.value.fileCount {
                return a.value.fileCount > b.value.fileCount
            }
            if a.value.totalWeight != b.value.totalWeight {
                return a.value.totalWeight > b.value.totalWeight
            }
            return a.key < b.key
        }

        var authors: [AuthorSummary] = []
        authors.reserveCapacity(sorted.count)
        var byName: [String: AuthorSummary] = [:]
        byName.reserveCapacity(sorted.count)

        for (idx, entry) in sorted.enumerated() {
            let summary = AuthorSummary(
                name: entry.key,
                fileCount: entry.value.fileCount,
                totalWeight: entry.value.totalWeight,
                colorIndex: idx
            )
            authors.append(summary)
            byName[entry.key] = summary
        }

        return (authors, byName)
    }

    public static func offboardingImpact(
        ownership: FileOwnership,
        mutedAuthors: Set<String>
    ) -> OffboardingImpact {
        guard !mutedAuthors.isEmpty, !ownership.shares.isEmpty else {
            return .none
        }
        var lost = 0.0
        for share in ownership.shares where mutedAuthors.contains(share.author) {
            lost += share.share
        }
        let clampedLost = min(1.0, max(0.0, lost))
        let primaryMuted = ownership.primaryAuthor.map { mutedAuthors.contains($0) } ?? false
        return OffboardingImpact(
            lostShare: clampedLost,
            exposed: clampedLost >= 0.5 || primaryMuted
        )
    }
}
