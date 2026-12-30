import CodeMapCore
import Foundation
import Testing

@Suite("RangeDelta (Two-Ref Timeline Compare)")
struct RangeDeltaTests {
    /// Builds a multi-commit synthetic repository covering every RangeDeltaStatus classification:
    /// - c0: creates `unchanged.swift` (20), `grew.swift` (10), `shrank.swift` (30),
    ///       `same_loc.swift` (15), `to_delete.swift` (12), `old_name.swift` (25),
    ///       `pure_old.swift` (8)
    /// - c1: grows `grew.swift` (+8/-2 => 16), shrinks `shrank.swift` (+1/-11 => 20),
    ///       edits `same_loc.swift` (+4/-4 => 15), adds `ephemeral.swift` (+9),
    ///       adds `added_mid.swift` (+14), renames `pure_old.swift` -> `pure_new.swift` (+0/-0 => 8)
    /// - c2: grows `grew.swift` (+4/-0 => 20), removes `to_delete.swift` (-12 => 0),
    ///       removes `ephemeral.swift` (-9 => 0), renames `old_name.swift` -> `renamed_grew.swift` (+5/-0 => 30)
    /// - c3: adds `future.swift` (+18)
    /// - WT: `wt_dirty.swift` is modified in working tree (created in c0, clean through c3),
    ///       `wt_untracked.swift` is untracked in working tree (11 LOC).
    private func makeFixtureModel(truncated: Bool = false) -> CodeMapModel {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Joel",
                date: "2026-01-01T00:00:00Z",
                subject: "c0 initial",
                files: [
                    CommitFileRecord(path: "src/unchanged.swift", add: 20, del: 0, status: "added"),
                    CommitFileRecord(path: "src/grew.swift", add: 10, del: 0, status: "added"),
                    CommitFileRecord(path: "src/shrank.swift", add: 30, del: 0, status: "added"),
                    CommitFileRecord(path: "src/same_loc.swift", add: 15, del: 0, status: "added"),
                    CommitFileRecord(path: "src/to_delete.swift", add: 12, del: 0, status: "added"),
                    CommitFileRecord(path: "src/old_name.swift", add: 25, del: 0, status: "added"),
                    CommitFileRecord(path: "src/pure_old.swift", add: 8, del: 0, status: "added"),
                    CommitFileRecord(path: "src/wt_dirty.swift", add: 10, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Joel",
                date: "2026-01-02T00:00:00Z",
                subject: "c1 edits and adds",
                files: [
                    CommitFileRecord(path: "src/grew.swift", add: 8, del: 2, status: "modified"),
                    CommitFileRecord(path: "src/shrank.swift", add: 1, del: 11, status: "modified"),
                    CommitFileRecord(path: "src/same_loc.swift", add: 4, del: 4, status: "modified"),
                    CommitFileRecord(path: "src/ephemeral.swift", add: 9, del: 0, status: "added"),
                    CommitFileRecord(path: "src/added_mid.swift", add: 14, del: 0, status: "added"),
                    CommitFileRecord(path: "src/pure_new.swift", old: "src/pure_old.swift", add: 0, del: 0, status: "renamed"),
                ]
            ),
            CommitRecord(
                sha: "3333333333333333333333333333333333333333",
                short: "3333333",
                author: "Joel",
                date: "2026-01-03T00:00:00Z",
                subject: "c2 deletes and rename",
                files: [
                    CommitFileRecord(path: "src/grew.swift", add: 4, del: 0, status: "modified"),
                    CommitFileRecord(path: "src/to_delete.swift", add: 0, del: 12, status: "removed"),
                    CommitFileRecord(path: "src/ephemeral.swift", add: 0, del: 9, status: "removed"),
                    CommitFileRecord(path: "src/renamed_grew.swift", old: "src/old_name.swift", add: 5, del: 0, status: "renamed"),
                ]
            ),
            CommitRecord(
                sha: "4444444444444444444444444444444444444444",
                short: "4444444",
                author: "Joel",
                date: "2026-01-04T00:00:00Z",
                subject: "c3 future file",
                files: [
                    CommitFileRecord(path: "src/future.swift", add: 18, del: 0, status: "added"),
                ]
            ),
        ]

        let files = [
            FileRecord(path: "src/unchanged.swift", lang: "swift", loc: 20, bytes: 200, text: "// unchanged", status: "clean"),
            FileRecord(path: "src/grew.swift", lang: "swift", loc: 20, bytes: 200, text: "// grew", status: "clean"),
            FileRecord(path: "src/shrank.swift", lang: "swift", loc: 20, bytes: 200, text: "// shrank", status: "clean"),
            FileRecord(path: "src/same_loc.swift", lang: "swift", loc: 15, bytes: 150, text: "// same", status: "clean"),
            FileRecord(path: "src/added_mid.swift", lang: "swift", loc: 14, bytes: 140, text: "// added", status: "clean"),
            FileRecord(path: "src/renamed_grew.swift", lang: "swift", loc: 30, bytes: 300, text: "// renamed", status: "clean"),
            FileRecord(path: "src/pure_new.swift", lang: "swift", loc: 8, bytes: 80, text: "// pure", status: "clean"),
            FileRecord(path: "src/future.swift", lang: "swift", loc: 18, bytes: 180, text: "// future", status: "clean"),
            FileRecord(path: "src/wt_dirty.swift", lang: "swift", loc: 10, bytes: 100, text: "// dirty", status: "modified", dirtyLines: [2, 5]),
            FileRecord(path: "src/wt_untracked.swift", lang: "swift", loc: 11, bytes: 110, text: "// untracked", tracked: false, status: "untracked"),
        ]

        let doc = MapDocument(
            repo: "delta-fixture",
            head: "4444444",
            branch: "main",
            generated: "2026-01-04T00:00:00Z",
            truncated: truncated,
            commits: commits,
            files: files
        )
        return CodeMapModel(document: doc)
    }

    private func deltaFor(_ path: String, in delta: RangeDelta) -> FileRangeDelta? {
        delta.files.first { $0.path == path }
    }

    @Test("Classifies added, deleted, renamed, grew, shrank, modified-same-LOC, unchanged, and absent")
    func coreClassificationsAcrossRange() throws {
        let model = makeFixtureModel()
        let delta = computeRangeDelta(model: model, fromIndex: 0, toIndex: 2)

        #expect(delta.fromIndex == 0)
        #expect(delta.toIndex == 2)

        // Added
        let added = try #require(deltaFor("src/added_mid.swift", in: delta))
        #expect(added.status == .added)
        #expect(added.locA == 0)
        #expect(added.locB == 14)
        #expect(added.deltaLoc == 14)
        #expect(added.addedLines == 14)
        #expect(added.deletedLines == 0)
        #expect(added.touchingCommits == [1])

        // Deleted
        let deleted = try #require(deltaFor("src/to_delete.swift", in: delta))
        #expect(deleted.status == .deleted)
        #expect(deleted.locA == 12)
        #expect(deleted.locB == 0)
        #expect(deleted.deltaLoc == -12)
        #expect(deleted.addedLines == 0)
        #expect(deleted.deletedLines == 12)
        #expect(deleted.touchingCommits == [2])

        // Grew across multiple commits (c1 and c2)
        let grew = try #require(deltaFor("src/grew.swift", in: delta))
        #expect(grew.status == .grew)
        #expect(grew.locA == 10)
        #expect(grew.locB == 20)
        #expect(grew.deltaLoc == 10)
        #expect(grew.addedLines == 12)
        #expect(grew.deletedLines == 2)
        #expect(grew.touchingCommits == [1, 2])

        // Shrank
        let shrank = try #require(deltaFor("src/shrank.swift", in: delta))
        #expect(shrank.status == .shrank)
        #expect(shrank.locA == 30)
        #expect(shrank.locB == 20)
        #expect(shrank.deltaLoc == -10)
        #expect(shrank.addedLines == 1)
        #expect(shrank.deletedLines == 11)
        #expect(shrank.touchingCommits == [1])

        // Modified with same LOC
        let sameLoc = try #require(deltaFor("src/same_loc.swift", in: delta))
        #expect(sameLoc.status == .modified)
        #expect(sameLoc.locA == 15)
        #expect(sameLoc.locB == 15)
        #expect(sameLoc.deltaLoc == 0)
        #expect(sameLoc.addedLines == 4)
        #expect(sameLoc.deletedLines == 4)
        #expect(sameLoc.touchingCommits == [1])

        // Renamed + grew (continuous across rename old_name -> renamed_grew)
        let renamedGrew = try #require(deltaFor("src/renamed_grew.swift", in: delta))
        #expect(renamedGrew.status == .grew)
        #expect(renamedGrew.locA == 25)
        #expect(renamedGrew.locB == 30)
        #expect(renamedGrew.deltaLoc == 5)
        #expect(renamedGrew.addedLines == 5)
        #expect(renamedGrew.deletedLines == 0)
        #expect(renamedGrew.touchingCommits == [2])

        // Pure rename with 0 line delta -> modified (touched in range, locB == locA)
        let pureRename = try #require(deltaFor("src/pure_new.swift", in: delta))
        #expect(pureRename.status == .modified)
        #expect(pureRename.locA == 8)
        #expect(pureRename.locB == 8)
        #expect(pureRename.deltaLoc == 0)
        #expect(pureRename.touchingCommits == [1])

        // Unchanged
        let unchanged = try #require(deltaFor("src/unchanged.swift", in: delta))
        #expect(unchanged.status == .unchanged)
        #expect(unchanged.locA == 20)
        #expect(unchanged.locB == 20)
        #expect(unchanged.deltaLoc == 0)
        #expect(unchanged.touchingCommits.isEmpty)

        // Absent (created & deleted strictly within (0, 2])
        let ephemeral = try #require(deltaFor("src/ephemeral.swift", in: delta))
        #expect(ephemeral.status == .absent)
        #expect(ephemeral.locA == 0)
        #expect(ephemeral.locB == 0)
        #expect(ephemeral.deltaLoc == 0)
        #expect(ephemeral.touchingCommits == [1, 2])

        // Absent (not created until c3)
        let future = try #require(deltaFor("src/future.swift", in: delta))
        #expect(future.status == .absent)
        #expect(future.locA == 0)
        #expect(future.locB == 0)
        #expect(future.touchingCommits.isEmpty)

        // Summary counts across 0 -> 2:
        // added: added_mid (1)
        // deleted: to_delete (1)
        // grew: grew, renamed_grew (2)
        // shrank: shrank (1)
        // modified: same_loc, pure_new (2)
        // unchanged: unchanged, wt_dirty (2)
        // absent: ephemeral, future, wt_untracked (3)
        #expect(delta.summary.added == 1)
        #expect(delta.summary.deleted == 1)
        #expect(delta.summary.grew == 2)
        #expect(delta.summary.shrank == 1)
        #expect(delta.summary.modified == 2)
        #expect(delta.summary.unchanged == 2)
        #expect(delta.summary.absent == 3)
        #expect(delta.summary.changedCount == 7)
        // Net LOC: +14 -12 +10 -10 +0 +5 +0 = +7
        #expect(delta.summary.totalDeltaLoc == 7)
    }

    @Test("Handles working-tree endpoint (HEAD -> WT, c0 -> WT, and truncated repos)")
    func workingTreeEndpoints() throws {
        // Non-truncated repo: compare HEAD (3) -> WT (4)
        let model = makeFixtureModel(truncated: false)
        let headToWT = model.computeRangeDelta(from: 3, to: 4)

        let dirty = try #require(deltaFor("src/wt_dirty.swift", in: headToWT))
        #expect(dirty.status == .modified)
        #expect(dirty.dirtyInWorktree == true)
        #expect(dirty.touchingCommits.isEmpty)

        let untracked = try #require(deltaFor("src/wt_untracked.swift", in: headToWT))
        #expect(untracked.status == .added)
        #expect(untracked.locA == 0)
        #expect(untracked.locB == 11)
        #expect(untracked.deltaLoc == 11)
        #expect(untracked.dirtyInWorktree == true)

        let clean = try #require(deltaFor("src/unchanged.swift", in: headToWT))
        #expect(clean.status == .unchanged)
        #expect(clean.dirtyInWorktree == false)

        // WT -> WT identity range has zero changes
        let wtToWT = model.computeRangeDelta(from: 4, to: 4)
        #expect(wtToWT.summary.changedCount == 0)
        #expect(try #require(deltaFor("src/wt_dirty.swift", in: wtToWT)).status == .unchanged)
        #expect(try #require(deltaFor("src/wt_untracked.swift", in: wtToWT)).status == .unchanged)

        // Truncated repo: untracked file still classifies as added from HEAD -> WT
        let truncatedModel = makeFixtureModel(truncated: true)
        let truncDelta = truncatedModel.computeRangeDelta(from: 3, to: 4)
        let truncUntracked = try #require(deltaFor("src/wt_untracked.swift", in: truncDelta))
        #expect(truncUntracked.status == .added)
        #expect(truncUntracked.locA == 0)
        #expect(truncUntracked.locB == 11)
    }

    @Test("Normalizes reversed endpoints and clamps out-of-bounds indices")
    func normalizesReversedAndOutOfBounds() {
        let model = makeFixtureModel()
        let forward = model.computeRangeDelta(from: 0, to: 2)
        let reversed = model.computeRangeDelta(from: 2, to: 0)
        #expect(forward == reversed)

        let clamped = model.computeRangeDelta(from: -5, to: 999)
        #expect(clamped.fromIndex == 0)
        #expect(clamped.toIndex == model.commitCount)
    }

    @Test("Binary files report 0 LOC when absent and 1 LOC when present")
    func binaryFilesInRangeDelta() throws {
        let commits = [
            CommitRecord(
                sha: "aaaaaaa111111111111111111111111111111111",
                short: "aaaaaaa",
                author: "Joel",
                date: "2026-01-01T00:00:00Z",
                subject: "init",
                files: [CommitFileRecord(path: "README.md", add: 5, del: 0, status: "added")]
            ),
            CommitRecord(
                sha: "bbbbbbb222222222222222222222222222222222",
                short: "bbbbbbb",
                author: "Joel",
                date: "2026-01-02T00:00:00Z",
                subject: "add logo",
                files: [CommitFileRecord(path: "assets/logo.png", add: 0, del: 0, status: "added")]
            ),
        ]
        let files = [
            FileRecord(path: "README.md", lang: "markdown", loc: 5, bytes: 40, text: "# Hi", status: "clean"),
            FileRecord(path: "assets/logo.png", lang: "text", loc: 0, bytes: 2048, text: nil, status: "clean", binary: true),
        ]
        let doc = MapDocument(
            repo: "bin-test",
            head: "bbbbbbb",
            branch: "main",
            generated: "2026-01-02T00:00:00Z",
            commits: commits,
            files: files
        )
        let model = CodeMapModel(document: doc)
        let delta = model.computeRangeDelta(from: 0, to: 1)

        let bin = try #require(deltaFor("assets/logo.png", in: delta))
        #expect(bin.status == .added)
        #expect(bin.locA == 0)
        #expect(bin.locB == 1)
        #expect(bin.deltaLoc == 1)
        #expect(bin.touchingCommits == [1])
    }

    @Test("Light and Dark theme palettes define every RangeDeltaStatus color")
    func themePaletteRangeDeltaParity() {
        for scheme in [ResolvedScheme.light, ResolvedScheme.dark] {
            let palette = ThemePalette.palette(for: scheme)
            for status in RangeDeltaStatus.allCases {
                #expect(palette.deltaColors[status] != nil)
            }
        }
        #expect(ThemePalette.light.deltaColor(for: .added).hexUInt32 == 0x4ECDC4)
        #expect(ThemePalette.light.deltaColor(for: .deleted).hexUInt32 == 0xC81E1E)
        #expect(ThemePalette.dark.deltaColor(for: .added).hexUInt32 == 0x4ECDC4)
        #expect(ThemePalette.dark.deltaColor(for: .deleted).hexUInt32 == 0xFF6B6B)
    }
}
