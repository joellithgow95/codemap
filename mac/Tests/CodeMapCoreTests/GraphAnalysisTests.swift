import CodeMapCore
import Foundation
import Testing

@Suite("GraphAnalysis: Blast Radius & Import Cycles")
struct GraphAnalysisTests {
    private func makeModel(_ specs: [(path: String, imports: [String])]) -> CodeMapModel {
        let files = specs.map { spec in
            FileRecord(
                path: spec.path,
                lang: "swift",
                loc: 40,
                bytes: 800,
                text: "// \(spec.path)",
                imports: spec.imports
            )
        }
        let doc = MapDocument(
            repo: "graph-test",
            head: "abcdef1",
            branch: "main",
            generated: "2026-01-01T00:00:00Z",
            commits: [],
            files: files
        )
        return CodeMapModel(document: doc)
    }

    @Test("Bounded BFS computes exact hop distances and district counts for depths 1, 2, 3, and All")
    func boundedBFSChain() {
        // Chain: e -> d -> c -> b -> a (reverse blast from a reaches b(1), c(2), d(3), e(4))
        let model = makeModel([
            ("core/a.swift", []),
            ("data/b.swift", ["core/a.swift"]),
            ("scene/c.swift", ["data/b.swift"]),
            ("app/d.swift", ["scene/c.swift"]),
            ("app/e.swift", ["app/d.swift"]),
            ("isolated/z.swift", []),
        ])

        let d1 = model.computeBlastRadius(from: "core/a.swift", maxDepth: .one)
        #expect(d1.distances == ["data/b.swift": 1])
        #expect(d1.fileCount == 1)
        #expect(d1.districtCount == 1)
        #expect(d1.districts == ["data"])

        let d2 = model.computeBlastRadius(from: "core/a.swift", maxDepth: .two)
        #expect(d2.distances == [
            "data/b.swift": 1,
            "scene/c.swift": 2,
        ])
        #expect(d2.fileCount == 2)
        #expect(d2.districtCount == 2)

        let d3 = model.computeBlastRadius(from: "core/a.swift", maxDepth: .three)
        #expect(d3.distances == [
            "data/b.swift": 1,
            "scene/c.swift": 2,
            "app/d.swift": 3,
        ])
        #expect(d3.fileCount == 3)
        #expect(d3.districtCount == 3)

        let all = model.computeBlastRadius(from: "core/a.swift", maxDepth: .all)
        #expect(all.distances == [
            "data/b.swift": 1,
            "scene/c.swift": 2,
            "app/d.swift": 3,
            "app/e.swift": 4,
        ])
        #expect(all.fileCount == 4)
        // app/d.swift and app/e.swift share the `app` district -> 3 unique districts total.
        #expect(all.districtCount == 3)
        #expect(all.districts == ["data", "scene", "app"])
        #expect(all.distances["isolated/z.swift"] == nil)
        #expect(all.distances["core/a.swift"] == nil)
    }

    @Test("Diamond graph assigns shortest hop distance without duplicating nodes")
    func diamondShortestHopWins() {
        // left -> base (hop 1)
        // right -> base (hop 1)
        // top -> left, right (hop 2 via either branch)
        // shortcut -> base, top (hop 1 directly from base, NOT hop 3 via top!)
        let model = makeModel([
            ("base/core.swift", []),
            ("mid/left.swift", ["base/core.swift"]),
            ("mid/right.swift", ["base/core.swift"]),
            ("ui/top.swift", ["mid/left.swift", "mid/right.swift"]),
            ("ui/shortcut.swift", ["base/core.swift", "ui/top.swift"]),
        ])

        let result = model.computeBlastRadius(from: "base/core.swift", maxDepth: .all)
        #expect(result.distances["mid/left.swift"] == 1)
        #expect(result.distances["mid/right.swift"] == 1)
        #expect(result.distances["ui/shortcut.swift"] == 1)
        #expect(result.distances["ui/top.swift"] == 2)
        #expect(result.fileCount == 4)
        #expect(result.districtCount == 2)
        // Spanning BFS tree has one incoming edge per reached file.
        #expect(result.edges.count == 4)
    }

    @Test("Disconnected nodes and unknown paths produce empty blast radius")
    func disconnectedAndUnknownNodes() {
        let model = makeModel([
            ("a/one.swift", []),
            ("b/two.swift", []),
            ("c/three.swift", ["b/two.swift"]),
        ])

        let disconnected = model.computeBlastRadius(from: "a/one.swift", maxDepth: .all)
        #expect(disconnected.fileCount == 0)
        #expect(disconnected.districtCount == 0)
        #expect(disconnected.distances.isEmpty)
        #expect(disconnected.edges.isEmpty)

        // Leaf importer has no downstream dependents of its own.
        let leaf = model.computeBlastRadius(from: "c/three.swift", maxDepth: .all)
        #expect(leaf.fileCount == 0)
        #expect(leaf.districtCount == 0)

        let missing = model.computeBlastRadius(from: "does/not/exist.swift", maxDepth: .all)
        #expect(missing.fileCount == 0)
        #expect(missing.districtCount == 0)
    }

    @Test("Tarjan SCC detects multiple multi-node cycles and excludes inter-SCC bridge edges")
    func multiNodeCyclesAndBridgeExclusion() {
        // 3-node cycle: c/a -> c/b -> c/c -> c/a
        // 2-node cycle: x/1 -> x/2 -> x/1
        // One-way bridge from cycle 1 to cycle 2: c/a -> x/1 (NOT a cyclic edge!)
        // Acyclic tail: tail/leaf -> c/a
        let model = makeModel([
            ("c/a.swift", ["c/b.swift", "x/1.swift"]),
            ("c/b.swift", ["c/c.swift"]),
            ("c/c.swift", ["c/a.swift"]),
            ("x/1.swift", ["x/2.swift"]),
            ("x/2.swift", ["x/1.swift"]),
            ("tail/leaf.swift", ["c/a.swift"]),
        ])

        let cycles = model.cycles
        #expect(cycles == GraphAnalysis.computeImportCycles(model: model))
        #expect(!cycles.isEmpty)
        #expect(cycles.groups.count == 2)
        // Deterministic ordering: largest group first, members sorted lexicographically.
        #expect(cycles.groups[0] == ["c/a.swift", "c/b.swift", "c/c.swift"])
        #expect(cycles.groups[1] == ["x/1.swift", "x/2.swift"])
        #expect(cycles.files == ["c/a.swift", "c/b.swift", "c/c.swift", "x/1.swift", "x/2.swift"])
        #expect(!cycles.files.contains("tail/leaf.swift"))

        // Only intra-SCC edges are included (3 edges in group 0 + 2 edges in group 1 = 5 edges).
        #expect(cycles.edges.count == 5)
        #expect(!cycles.edges.contains(CycleEdge(from: "c/a.swift", to: "x/1.swift")))
        #expect(cycles.edges.contains(CycleEdge(from: "c/a.swift", to: "c/b.swift")))
        #expect(cycles.edges.contains(CycleEdge(from: "x/2.swift", to: "x/1.swift")))
    }

    @Test("Detects explicit self-loops without polluting blast radius with the origin node")
    func selfLoopDetection() {
        let model = makeModel([
            ("self/loop.swift", ["self/loop.swift"]),
            ("caller/app.swift", ["self/loop.swift"]),
        ])

        let cycles = model.cycles
        #expect(cycles.groups == [["self/loop.swift"]])
        #expect(cycles.files == ["self/loop.swift"])
        #expect(cycles.edges == [CycleEdge(from: "self/loop.swift", to: "self/loop.swift")])

        let blast = model.computeBlastRadius(from: "self/loop.swift", maxDepth: .all)
        #expect(blast.distances == ["caller/app.swift": 1])
        #expect(blast.distances["self/loop.swift"] == nil)
    }

    @Test("Acyclic DAG reports zero cycles")
    func acyclicGraphHasNoCycles() {
        let model = makeModel([
            ("a.swift", []),
            ("b.swift", ["a.swift"]),
            ("c.swift", ["a.swift", "b.swift"]),
            ("d.swift", ["c.swift"]),
        ])

        let cycles = model.cycles
        #expect(cycles.isEmpty)
        #expect(cycles.groups.isEmpty)
        #expect(cycles.files.isEmpty)
        #expect(cycles.edges.isEmpty)
    }

    @Test("ThemePalette provides canonical blast-radius and cycle colors in Light and Dark modes")
    func blastAndCyclePaletteParity() {
        #expect(ThemePalette.light.cycleFill.hexUInt32 == 0xC81E1E)
        #expect(ThemePalette.light.cycleArc.hexUInt32 == 0xC81E1E)
        #expect(ThemePalette.dark.cycleFill.hexUInt32 == 0xFF6B6B)
        #expect(ThemePalette.dark.cycleArc.hexUInt32 == 0xFF6B6B)

        #expect(ThemePalette.light.blastStops.count == 4)
        #expect(ThemePalette.dark.blastStops.count == 4)
        #expect(ThemePalette.light.blastColor(forHop: 1) == ThemePalette.light.blastStops[0])
        #expect(ThemePalette.light.blastColor(forHop: 10) == ThemePalette.light.blastStops[3])
        #expect(ThemePalette.dark.blastArcColor(forHop: 1) == ThemePalette.dark.blastArcStops[0])
    }
}
