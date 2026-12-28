import CodeMapCore
import Foundation
import Testing

@Suite("GraphLayout & StrataLayout Invariants")
struct GraphStrataLayoutTests {
    private func sampleModelWithHistory() -> CodeMapModel {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Joel",
                date: "2026-01-01T00:00:00Z",
                subject: "Initial core",
                files: [
                    CommitFileRecord(path: "src/core.swift", add: 50, del: 0, status: "added"),
                    CommitFileRecord(path: "src/app.swift", add: 20, del: 0, status: "added"),
                    CommitFileRecord(path: "docs/README.md", add: 10, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Joel",
                date: "2026-01-02T00:00:00Z",
                subject: "Expand core and app",
                files: [
                    CommitFileRecord(path: "src/core.swift", add: 30, del: 6, status: "modified"),
                    CommitFileRecord(path: "src/app.swift", add: 12, del: 4, status: "modified"),
                ]
            ),
            CommitRecord(
                sha: "3333333333333333333333333333333333333333",
                short: "3333333",
                author: "Joel",
                date: "2026-01-03T00:00:00Z",
                subject: "Add helper",
                files: [
                    CommitFileRecord(path: "src/helper.swift", add: 25, del: 0, status: "added"),
                    CommitFileRecord(path: "src/app.swift", add: 5, del: 1, status: "modified"),
                ]
            ),
        ]

        let files = [
            FileRecord(path: "src/core.swift", lang: "swift", loc: 74, bytes: 1800, text: "struct Core {}"),
            FileRecord(
                path: "src/app.swift",
                lang: "swift",
                loc: 32,
                bytes: 900,
                text: "import Core",
                imports: ["src/core.swift", "src/helper.swift"]
            ),
            FileRecord(
                path: "src/helper.swift",
                lang: "swift",
                loc: 25,
                bytes: 600,
                text: "func help() {}",
                imports: ["src/core.swift"]
            ),
            FileRecord(path: "docs/README.md", lang: "markdown", loc: 10, bytes: 200, text: "# Docs"),
        ]

        let doc = MapDocument(
            repo: "graph-strata-test",
            head: "3333333",
            branch: "main",
            generated: "2026-01-03T00:00:00Z",
            commits: commits,
            files: files
        )
        return CodeMapModel(document: doc)
    }

    @Test("GraphLayout is deterministic, finite, preserves all edges, and computes valid bounds")
    func graphLayoutInvariants() throws {
        let model = sampleModelWithHistory()
        let city = CityLayout.compute(model: model)
        let graphA = CityLayout.computeGraph(model: model, cityLayout: city)
        let graphB = CityLayout.computeGraph(model: model, cityLayout: city)

        // Deterministic across identical inputs
        #expect(graphA == graphB)
        #expect(graphA.positions.count == model.files.count)
        #expect(graphA.edges.count == 3)

        // Every position is finite and indexed in order
        for (idx, pos) in graphA.positions.enumerated() {
            #expect(pos.fileIndex == idx)
            #expect(pos.x.isFinite && pos.y.isFinite && pos.z.isFinite)
        }

        // Canonical nodeRadius formula matches web/src/data.js
        let r = CityLayout.nodeRadius(loc: 100)
        #expect(abs(r - (0.6 + sqrt(100.0) * 0.09)) < 0.0001)

        // Bounds enclose all positions with padding
        let bounds = graphA.bounds(padding: 2.0)
        for pos in graphA.positions {
            #expect(pos.x >= bounds.minX && pos.x <= bounds.maxX)
            #expect(pos.y >= bounds.minY && pos.y <= bounds.maxY)
            #expect(pos.z >= bounds.minZ && pos.z <= bounds.maxZ)
        }

        // Sub-bounds for focused folder indices work properly
        let appIdx = try #require(model.byPath["src/app.swift"])
        let singleBounds = graphA.bounds(forFileIndices: [appIdx], padding: 3.0)
        let appPos = try #require(graphA.position(forFileIndex: appIdx))
        #expect(abs(singleBounds.centerX - appPos.x) < 0.001)
        #expect(abs(singleBounds.centerY - appPos.y) < 0.001)
        #expect(abs(singleBounds.centerZ - appPos.z) < 0.001)
        #expect(singleBounds.halfWidth >= 3.0)
    }

    @Test("GraphLayout handles empty models safely")
    func emptyGraphLayout() {
        let emptyModel = CodeMapModel(
            document: MapDocument(repo: "empty", head: "", branch: "main", generated: "")
        )
        let city = CityLayout.compute(model: emptyModel)
        let graph = CityLayout.computeGraph(model: emptyModel, cityLayout: city)
        #expect(graph.positions.isEmpty)
        #expect(graph.edges.isEmpty)
        let bounds = graph.bounds()
        #expect(bounds.halfWidth > 0 && bounds.halfHeight > 0 && bounds.halfDepth > 0)
    }

    @Test("StrataLayout stacks slabs monotonically with canonical heights, gaps, and timeline filtering")
    func strataLayoutInvariants() throws {
        let model = sampleModelWithHistory()
        let strata = StrataLayout.compute(model: model)

        #expect(strata.columns.count == model.files.count)
        #expect(strata.totalSlabs == 7)
        #expect(strata.maxColumnHeight > 0)

        // Canonical slabHeight formula: 0.2 + sqrt(add + del) * 0.28
        let expectedH: Float = 0.2 + sqrt(36.0) * 0.28
        #expect(abs(StrataLayout.slabHeight(add: 30, del: 6) - expectedH) < 0.0001)

        // Verify src/app.swift has 3 slabs (commits 0, 1, 2) stacked monotonically with 0.04 gap
        let appIdx = try #require(model.byPath["src/app.swift"])
        let appCol = try #require(strata.column(forFileIndex: appIdx))
        #expect(appCol.slabs.count == 3)

        var expectedY: Float = 0
        for slab in appCol.slabs {
            #expect(abs(slab.y - expectedY) < 0.0001)
            #expect(slab.height > 0.2)
            expectedY += slab.height + StrataLayout.slabGap
        }
        #expect(abs(appCol.totalHeight - expectedY) < 0.0001)

        // Timeline filtering: at commit 0 only 1 slab visible; at commit 1, 2 slabs; at commit 2+, all 3 slabs.
        #expect(appCol.visibleSlabs(atCommit: 0, commitCount: 3).count == 1)
        #expect(appCol.visibleSlabs(atCommit: 1, commitCount: 3).count == 2)
        #expect(appCol.visibleSlabs(atCommit: 2, commitCount: 3).count == 3)
        #expect(appCol.visibleSlabs(atCommit: 3, commitCount: 3).count == 3)

        let h0 = appCol.visibleHeight(atCommit: 0, commitCount: 3)
        let h1 = appCol.visibleHeight(atCommit: 1, commitCount: 3)
        let h2 = appCol.visibleHeight(atCommit: 2, commitCount: 3)
        #expect(h0 > 0 && h1 > h0 && h2 > h1)
        #expect(abs(h2 - appCol.totalHeight) < 0.0001)

        // Canonical Strata commit colors start at teal (0x4ECDC4) and end at coral (0xFF6B6B)
        #expect(ThemePalette.commitColor(index: 0, commitCount: 5).hexUInt32 == 0x4ECDC4)
        #expect(ThemePalette.commitColor(index: 4, commitCount: 5).hexUInt32 == 0xFF6B6B)
    }
}
