import CodeMapCore
import Foundation
import Testing

@Suite("Ownership, Bus Factor & Offboarding")
struct OwnershipTests {
    @Test("Computes blame-based ownership and gracefully skips out-of-range indices")
    func blameBasedOwnership() throws {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Alice",
                date: "2026-01-01T00:00:00Z",
                subject: "Init",
                files: [CommitFileRecord(path: "src/engine.swift", add: 100, del: 0, status: "added")]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Bob",
                date: "2026-01-02T00:00:00Z",
                subject: "Refactor",
                files: [CommitFileRecord(path: "src/engine.swift", add: 20, del: 5, status: "modified")]
            ),
        ]
        // 3 lines Alice (0), 1 line Bob (1), plus invalid indices (-1, 99) that must be ignored.
        let file = FileRecord(
            path: "src/engine.swift",
            lang: "swift",
            loc: 6,
            bytes: 180,
            text: "a\nb\nc\nd\ne\nf",
            commits: [0, 1],
            added: 120,
            deleted: 5,
            authors: ["Alice", "Bob"],
            blame: [0, 0, -1, 1, 99, 0]
        )
        let doc = MapDocument(
            repo: "test",
            head: "2222222",
            branch: "main",
            generated: "2026-01-02T00:00:00Z",
            commits: commits,
            files: [file]
        )
        let model = CodeMapModel(document: doc)
        let f = try #require(model.file(atPath: "src/engine.swift"))

        #expect(f.ownership.source == .blame)
        #expect(f.ownership.primaryAuthor == "Alice")
        #expect(f.ownership.authorCount == 2)
        #expect(abs(f.ownership.topShare - 0.75) < 1e-9)
        #expect(f.ownership.shares.count == 2)
        #expect(f.ownership.shares[0] == AuthorShare(author: "Alice", share: 0.75, count: 3))
        #expect(f.ownership.shares[1] == AuthorShare(author: "Bob", share: 0.25, count: 1))
    }

    @Test("Falls back to commit event weights and then file authors when blame is empty or invalid")
    func commitAndAuthorsFallback() throws {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Alice",
                date: "2026-01-01T00:00:00Z",
                subject: "Add",
                files: [
                    CommitFileRecord(path: "src/app.js", add: 10, del: 0, status: "added"),
                    CommitFileRecord(path: "src/zero.js", add: 0, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Bob",
                date: "2026-01-02T00:00:00Z",
                subject: "Big edit",
                files: [
                    CommitFileRecord(path: "src/app.js", add: 25, del: 5, status: "modified"),
                ]
            ),
        ]
        let files = [
            // All blame indices invalid -> must fall back to commit weights (Bob=30, Alice=10 -> 75%/25%).
            FileRecord(
                path: "src/app.js",
                lang: "javascript",
                loc: 30,
                bytes: 500,
                commits: [0, 1],
                added: 35,
                deleted: 5,
                authors: ["Alice", "Bob"],
                blame: [-1, 42]
            ),
            // Zero-delta commit gets weight max(1, 0+0) = 1.
            FileRecord(
                path: "src/zero.js",
                lang: "javascript",
                loc: 1,
                bytes: 10,
                commits: [0],
                authors: ["Alice"],
                blame: []
            ),
            // No commit events in window -> falls back to file.authors equally.
            FileRecord(
                path: "src/legacy.js",
                lang: "javascript",
                loc: 40,
                bytes: 800,
                commits: [],
                authors: ["Cara", "Dan"],
                blame: []
            ),
        ]
        let doc = MapDocument(
            repo: "fallback",
            head: "2222222",
            branch: "main",
            generated: "2026-01-02T00:00:00Z",
            commits: commits,
            files: files
        )
        let model = CodeMapModel(document: doc)

        let app = try #require(model.file(atPath: "src/app.js"))
        #expect(app.ownership.source == .commits)
        #expect(app.ownership.primaryAuthor == "Bob")
        #expect(abs(app.ownership.topShare - 0.75) < 1e-9)
        #expect(app.ownership.shares[0].count == 30)
        #expect(app.ownership.shares[1].count == 10)

        let zero = try #require(model.file(atPath: "src/zero.js"))
        #expect(zero.ownership.source == .commits)
        #expect(zero.ownership.primaryAuthor == "Alice")
        #expect(zero.ownership.shares[0].count == 1)

        let legacy = try #require(model.file(atPath: "src/legacy.js"))
        #expect(legacy.ownership.source == .commits)
        #expect(legacy.ownership.authorCount == 2)
        #expect(legacy.ownership.primaryAuthor == "Cara")
        #expect(abs(legacy.ownership.topShare - 0.5) < 1e-9)

        // Contributor ranking: Alice (1 primary file: zero.js), Bob (1 primary file: app.js), Cara (1 primary file: legacy.js), Dan (0 primary files).
        // Tie-breaker between Alice/Bob/Cara is totalWeight descending: Bob (30) > Alice (11) > Cara (1) > Dan (0 primary).
        #expect(model.authors.map(\.name) == ["Bob", "Alice", "Cara", "Dan"])
        #expect(model.authors.map(\.colorIndex) == [0, 1, 2, 3])
    }

    @Test("Ranks bus-factor risk so tall high-churn solo files outrank tiny configs and shared files")
    func busFactorRiskRanking() throws {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Alice",
                date: "2026-01-01T00:00:00Z",
                subject: "Core + config",
                files: [
                    CommitFileRecord(path: "src/core.swift", add: 420, del: 0, status: "added"),
                    CommitFileRecord(path: "src/shared.swift", add: 200, del: 0, status: "added"),
                    CommitFileRecord(path: "config.json", add: 5, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Alice",
                date: "2026-01-02T00:00:00Z",
                subject: "Core churn",
                files: [
                    CommitFileRecord(path: "src/core.swift", add: 120, del: 40, status: "modified"),
                ]
            ),
            CommitRecord(
                sha: "3333333333333333333333333333333333333333",
                short: "3333333",
                author: "Bob",
                date: "2026-01-03T00:00:00Z",
                subject: "Co-author shared",
                files: [
                    CommitFileRecord(path: "src/shared.swift", add: 200, del: 0, status: "modified"),
                ]
            ),
        ]
        let files = [
            FileRecord(path: "src/core.swift", lang: "swift", loc: 500, bytes: 12000, commits: [0, 1], authors: ["Alice"]),
            FileRecord(path: "src/shared.swift", lang: "swift", loc: 400, bytes: 10000, commits: [0, 2], authors: ["Alice", "Bob"]),
            FileRecord(path: "config.json", lang: "json", loc: 5, bytes: 80, commits: [0], authors: ["Alice"]),
            FileRecord(path: "untracked.txt", lang: "text", loc: 50, bytes: 500, commits: [], authors: [], tracked: false, status: "untracked"),
        ]
        let doc = MapDocument(
            repo: "risk",
            head: "3333333",
            branch: "main",
            generated: "2026-01-03T00:00:00Z",
            commits: commits,
            files: files
        )
        let model = CodeMapModel(document: doc)

        let core = try #require(model.file(atPath: "src/core.swift"))
        let shared = try #require(model.file(atPath: "src/shared.swift"))
        let config = try #require(model.file(atPath: "config.json"))
        let untracked = try #require(model.file(atPath: "untracked.txt"))

        #expect(core.ownership.busFactorRisk > 0.85)
        #expect(config.ownership.busFactorRisk < 0.25)
        #expect(shared.ownership.busFactorRisk < 0.25)
        #expect(untracked.ownership.busFactorRisk == 0.0)
        #expect(core.ownership.busFactorRisk > config.ownership.busFactorRisk)
        #expect(core.ownership.busFactorRisk > shared.ownership.busFactorRisk)
    }

    @Test("Calculates offboarding exposure for primary, majority, combined, and minority departures")
    func offboardingExposure() throws {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Alice",
                date: "2026-01-01T00:00:00Z",
                subject: "Alice",
                files: [
                    CommitFileRecord(path: "solo.swift", add: 50, del: 0, status: "added"),
                    CommitFileRecord(path: "trio.swift", add: 40, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Bob",
                date: "2026-01-02T00:00:00Z",
                subject: "Bob",
                files: [
                    CommitFileRecord(path: "trio.swift", add: 30, del: 0, status: "modified"),
                ]
            ),
            CommitRecord(
                sha: "3333333333333333333333333333333333333333",
                short: "3333333",
                author: "Cara",
                date: "2026-01-03T00:00:00Z",
                subject: "Cara",
                files: [
                    CommitFileRecord(path: "trio.swift", add: 30, del: 0, status: "modified"),
                ]
            ),
        ]
        let files = [
            FileRecord(path: "solo.swift", lang: "swift", loc: 50, bytes: 1000, commits: [0], authors: ["Alice"]),
            FileRecord(path: "trio.swift", lang: "swift", loc: 100, bytes: 2000, commits: [0, 1, 2], authors: ["Alice", "Bob", "Cara"]),
        ]
        let model = CodeMapModel(
            document: MapDocument(
                repo: "offboard",
                head: "3333333",
                branch: "main",
                generated: "2026-01-03T00:00:00Z",
                commits: commits,
                files: files
            )
        )

        let soloIdx = try #require(model.byPath["solo.swift"])
        let trioIdx = try #require(model.byPath["trio.swift"])

        // No muted authors -> nothing exposed.
        #expect(model.offboardingImpact(fileIndex: soloIdx, mutedAuthors: []) == .none)
        #expect(model.exposedFileCount(atCommit: 2, mutedAuthors: []) == 0)

        // Muting Alice exposes solo (100% lost) AND trio (primary author muted even though 40% < 50%).
        let aliceSolo = model.offboardingImpact(fileIndex: soloIdx, mutedAuthors: ["Alice"])
        #expect(aliceSolo.exposed == true)
        #expect(abs(aliceSolo.lostShare - 1.0) < 1e-9)

        let aliceTrio = model.offboardingImpact(fileIndex: trioIdx, mutedAuthors: ["Alice"])
        #expect(aliceTrio.exposed == true)
        #expect(abs(aliceTrio.lostShare - 0.4) < 1e-9)
        #expect(model.exposedFileCount(atCommit: 2, mutedAuthors: ["Alice"]) == 2)

        // Muting only Bob (30% secondary) does NOT expose trio or solo.
        let bobTrio = model.offboardingImpact(fileIndex: trioIdx, mutedAuthors: ["Bob"])
        #expect(bobTrio.exposed == false)
        #expect(abs(bobTrio.lostShare - 0.3) < 1e-9)
        #expect(model.exposedFileCount(atCommit: 2, mutedAuthors: ["Bob"]) == 0)

        // Muting Bob + Cara combined = 60% lost -> exposes trio (>= 0.5).
        let bobCaraTrio = model.offboardingImpact(fileIndex: trioIdx, mutedAuthors: ["Bob", "Cara"])
        #expect(bobCaraTrio.exposed == true)
        #expect(abs(bobCaraTrio.lostShare - 0.6) < 1e-9)
        #expect(model.exposedFileCount(atCommit: 2, mutedAuthors: ["Bob", "Cara"]) == 1)

        // ThemePalette returns coral offboarding highlight when exposed in ownership lens.
        let exposedColor = ThemePalette.lensColor(
            model: model,
            fileIndex: soloIdx,
            commit: 2,
            lens: .ownership,
            scheme: .light,
            mutedAuthors: ["Alice"]
        )
        #expect(exposedColor == ThemePalette.light.offboardingExposed)
    }

    @Test("Guide parser accepts ownership and busfactor lenses")
    func guideAcceptsNewLenses() throws {
        let yaml = """
        version: 1
        title: Ownership tour
        steps:
          - title: Authors
            lens: ownership
          - title: Risk hotspots
            lens: busfactor
        """
        let parsed = GuideParser.parse(yaml)
        #expect(parsed.errors.isEmpty)
        let guide = try #require(parsed.guide)
        #expect(guide.steps[0].lens == .ownership)
        #expect(guide.steps[1].lens == .busFactor)
    }
}
