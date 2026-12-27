import CodeMapCore
import Foundation
import Testing

@Suite("Temporal Coupling")
struct TemporalCouplingTests {
    private static func makeCommit(index: Int, files: [CommitFileRecord]) -> CommitRecord {
        let sha = String(format: "%040x", index + 1)
        return CommitRecord(
            sha: sha,
            short: String(sha.prefix(7)),
            author: "Joel",
            date: "2026-01-\(String(format: "%02d", (index % 28) + 1))T00:00:00Z",
            subject: "Commit \(index)",
            files: files
        )
    }

    private static func makeFile(_ path: String, imports: [String] = []) -> FileRecord {
        FileRecord(
            path: path,
            lang: "swift",
            loc: 20,
            bytes: 400,
            text: "// \(path)",
            imports: imports
        )
    }

    @Test("Preserves temporal coupling continuity across rename chains")
    func renameContinuity() throws {
        let commits: [CommitRecord] = [
            Self.makeCommit(index: 0, files: [
                CommitFileRecord(path: "src/v1.swift", add: 10, del: 0, status: "added"),
                CommitFileRecord(path: "src/partner.swift", add: 10, del: 0, status: "added"),
            ]),
            Self.makeCommit(index: 1, files: [
                CommitFileRecord(path: "src/v2.swift", old: "src/v1.swift", add: 2, del: 1, status: "renamed"),
                CommitFileRecord(path: "src/partner.swift", add: 2, del: 1, status: "modified"),
            ]),
            Self.makeCommit(index: 2, files: [
                CommitFileRecord(path: "src/v3.swift", old: "src/v2.swift", add: 3, del: 1, status: "renamed"),
                CommitFileRecord(path: "src/partner.swift", add: 3, del: 1, status: "modified"),
            ]),
        ]
        let doc = MapDocument(
            repo: "rename-test",
            head: "0000003",
            branch: "main",
            generated: "2026-01-03T00:00:00Z",
            commits: commits,
            files: [
                Self.makeFile("src/v3.swift"),
                Self.makeFile("src/partner.swift"),
            ]
        )
        let model = CodeMapModel(document: doc)

        let v3Coupled = model.temporalCouplings(for: "src/v3.swift")
        #expect(v3Coupled.count == 1)
        let neighbor = try #require(v3Coupled.first)
        #expect(neighbor.path == "src/partner.swift")
        #expect(neighbor.sharedCommits == 3)
        #expect(abs(neighbor.ratio - 1.0) < 1e-9)
        #expect(abs(neighbor.jaccard - 1.0) < 1e-9)
        #expect(neighbor.hasStaticImport == false)

        // Old paths no longer exist in model; symmetric lookup works from partner.
        #expect(model.temporalCouplings(for: "src/v1.swift").isEmpty)
        #expect(model.temporalCouplings(for: "src/partner.swift").first?.path == "src/v3.swift")
    }

    @Test("Excludes bulk commits touching more than 25 files while keeping 25-file commits")
    func bulkCommitExclusion() throws {
        // 3 bulk commits (26 files each) touching a.swift & b.swift -> must all be excluded.
        var commits: [CommitRecord] = []
        for idx in 0..<3 {
            var records = [
                CommitFileRecord(path: "a.swift", add: 1, del: 0, status: "modified"),
                CommitFileRecord(path: "b.swift", add: 1, del: 0, status: "modified"),
            ]
            for extra in 0..<24 {
                records.append(CommitFileRecord(path: "bulk/\(extra).swift", add: 1, del: 0, status: "modified"))
            }
            #expect(records.count == 26)
            commits.append(Self.makeCommit(index: idx, files: records))
        }

        // 3 commits touching exactly 25 files including c.swift & d.swift -> must be included.
        for idx in 3..<6 {
            var records = [
                CommitFileRecord(path: "c.swift", add: 1, del: 0, status: "modified"),
                CommitFileRecord(path: "d.swift", add: 1, del: 0, status: "modified"),
            ]
            for extra in 0..<23 {
                records.append(CommitFileRecord(path: "keep/\(extra).swift", add: 1, del: 0, status: "modified"))
            }
            #expect(records.count == 25)
            commits.append(Self.makeCommit(index: idx, files: records))
        }

        let allFiles = ["a.swift", "b.swift", "c.swift", "d.swift"].map { Self.makeFile($0) }
        let doc = MapDocument(
            repo: "bulk-test",
            head: "0000006",
            branch: "main",
            generated: "2026-01-06T00:00:00Z",
            commits: commits,
            files: allFiles
        )
        let model = CodeMapModel(document: doc)

        #expect(model.temporalCouplings(for: "a.swift").isEmpty)
        #expect(model.temporalCouplings(for: "b.swift").isEmpty)

        let cCoupled = model.temporalCouplings(for: "c.swift")
        let dNeighbor = try #require(cCoupled.first { $0.path == "d.swift" })
        #expect(dNeighbor.sharedCommits == 3)
        #expect(abs(dNeighbor.ratio - 1.0) < 1e-9)
    }

    @Test("Enforces minimum shared commit support (>= 3) and co-change ratio (>= 0.4)")
    func minimumSupportAndRatioThresholds() throws {
        var commits: [CommitRecord] = []
        var nextIdx = 0

        // Pair (low_a, low_b): 2 shared commits (ratio 1.0) -> excluded because shared < 3.
        for _ in 0..<2 {
            commits.append(Self.makeCommit(index: nextIdx, files: [
                CommitFileRecord(path: "low_a.swift", add: 1),
                CommitFileRecord(path: "low_b.swift", add: 1),
            ]))
            nextIdx += 1
        }

        // Pair (weak_a, weak_b): 3 shared commits, both touched 8 times -> ratio 3/8 = 0.375 < 0.4 -> excluded.
        for _ in 0..<3 {
            commits.append(Self.makeCommit(index: nextIdx, files: [
                CommitFileRecord(path: "weak_a.swift", add: 1),
                CommitFileRecord(path: "weak_b.swift", add: 1),
            ]))
            nextIdx += 1
        }
        for _ in 0..<5 {
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "weak_a.swift", add: 1)]))
            nextIdx += 1
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "weak_b.swift", add: 1)]))
            nextIdx += 1
        }

        // Pair (edge_a, edge_b): 4 shared commits, both touched 10 times -> ratio 4/10 = 0.4 exactly -> included.
        for _ in 0..<4 {
            commits.append(Self.makeCommit(index: nextIdx, files: [
                CommitFileRecord(path: "edge_a.swift", add: 1),
                CommitFileRecord(path: "edge_b.swift", add: 1),
            ]))
            nextIdx += 1
        }
        for _ in 0..<6 {
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "edge_a.swift", add: 1)]))
            nextIdx += 1
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "edge_b.swift", add: 1)]))
            nextIdx += 1
        }

        // Pair (asym_hub, asym_leaf): 3 shared commits, hub touched 15 times, leaf touched 5 times.
        // ratio = 3 / min(15, 5) = 0.6 >= 0.4 -> included; jaccard = 3 / (15 + 5 - 3) = 3/17.
        for _ in 0..<3 {
            commits.append(Self.makeCommit(index: nextIdx, files: [
                CommitFileRecord(path: "asym_hub.swift", add: 1),
                CommitFileRecord(path: "asym_leaf.swift", add: 1),
            ]))
            nextIdx += 1
        }
        for _ in 0..<12 {
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "asym_hub.swift", add: 1)]))
            nextIdx += 1
        }
        for _ in 0..<2 {
            commits.append(Self.makeCommit(index: nextIdx, files: [CommitFileRecord(path: "asym_leaf.swift", add: 1)]))
            nextIdx += 1
        }

        let doc = MapDocument(
            repo: "thresholds-test",
            head: "aaaaaaa",
            branch: "main",
            generated: "2026-01-10T00:00:00Z",
            commits: commits,
            files: [
                Self.makeFile("low_a.swift"),
                Self.makeFile("low_b.swift"),
                Self.makeFile("weak_a.swift"),
                Self.makeFile("weak_b.swift"),
                Self.makeFile("edge_a.swift"),
                Self.makeFile("edge_b.swift"),
                Self.makeFile("asym_hub.swift"),
                Self.makeFile("asym_leaf.swift"),
            ]
        )
        let model = CodeMapModel(document: doc)

        #expect(model.temporalCouplings(for: "low_a.swift").isEmpty)
        #expect(model.temporalCouplings(for: "weak_a.swift").isEmpty)

        let edgeNeighbor = try #require(model.temporalCouplings(for: "edge_a.swift").first)
        #expect(edgeNeighbor.path == "edge_b.swift")
        #expect(edgeNeighbor.sharedCommits == 4)
        #expect(abs(edgeNeighbor.ratio - 0.4) < 1e-9)
        #expect(edgeNeighbor.ratioPercent == 40)

        let asymNeighbor = try #require(model.temporalCouplings(for: "asym_hub.swift").first)
        #expect(asymNeighbor.path == "asym_leaf.swift")
        #expect(asymNeighbor.sharedCommits == 3)
        #expect(abs(asymNeighbor.ratio - 0.6) < 1e-9)
        #expect(abs(asymNeighbor.jaccard - (3.0 / 17.0)) < 1e-9)
    }

    @Test("Detects static imports in either direction vs hidden bridges")
    func staticImportDetection() throws {
        let commits: [CommitRecord] = (0..<4).map { idx in
            Self.makeCommit(index: idx, files: [
                CommitFileRecord(path: "core.swift", add: 1),
                CommitFileRecord(path: "out.swift", add: 1),
                CommitFileRecord(path: "in.swift", add: 1),
                CommitFileRecord(path: "hidden.swift", add: 1),
            ])
        }
        let doc = MapDocument(
            repo: "static-import-test",
            head: "0000004",
            branch: "main",
            generated: "2026-01-04T00:00:00Z",
            commits: commits,
            files: [
                Self.makeFile("core.swift", imports: ["out.swift"]),
                Self.makeFile("out.swift"),
                Self.makeFile("in.swift", imports: ["core.swift"]),
                Self.makeFile("hidden.swift"),
            ]
        )
        let model = CodeMapModel(document: doc)
        let coupled = model.temporalCouplings(for: "core.swift")
        let byPath = Dictionary(uniqueKeysWithValues: coupled.map { ($0.path, $0) })

        #expect(byPath["out.swift"]?.hasStaticImport == true)
        #expect(byPath["in.swift"]?.hasStaticImport == true)
        #expect(byPath["hidden.swift"]?.hasStaticImport == false)
    }

    @Test("Orders neighbors by sharedCommits desc, ratio desc, jaccard desc, path asc and caps at 12")
    func orderingAndTopTwelveCap() {
        var commits: [CommitRecord] = []
        var idx = 0

        // Target file "hub.swift" co-changes with 14 neighbors:
        // - "n_strong.swift": 5 shared, ratio 5/5 = 1.0 (rank 1)
        // - "n_four_high.swift": 4 shared, 4 total -> ratio 4/4 = 1.0 (rank 2)
        // - "n_four_low.swift": 4 shared, 8 total -> ratio 4/8 = 0.5 (rank 3)
        // - 11 files "m_01.swift"..."m_11.swift": 3 shared, 3 total -> ratio 1.0, ordered lexically.
        // Total 14 coupled neighbors -> capped to top 12 (m_10 and m_11 dropped).
        for _ in 0..<5 {
            commits.append(Self.makeCommit(index: idx, files: [
                CommitFileRecord(path: "hub.swift", add: 1),
                CommitFileRecord(path: "n_strong.swift", add: 1),
            ]))
            idx += 1
        }
        for _ in 0..<4 {
            commits.append(Self.makeCommit(index: idx, files: [
                CommitFileRecord(path: "hub.swift", add: 1),
                CommitFileRecord(path: "n_four_high.swift", add: 1),
                CommitFileRecord(path: "n_four_low.swift", add: 1),
            ]))
            idx += 1
        }
        for _ in 0..<4 {
            commits.append(Self.makeCommit(index: idx, files: [
                CommitFileRecord(path: "n_four_low.swift", add: 1),
            ]))
            idx += 1
        }
        for _ in 0..<3 {
            var records = [CommitFileRecord(path: "hub.swift", add: 1)]
            for m in 1...11 {
                records.append(CommitFileRecord(path: String(format: "m_%02d.swift", m), add: 1))
            }
            commits.append(Self.makeCommit(index: idx, files: records))
            idx += 1
        }

        var files = [
            Self.makeFile("hub.swift"),
            Self.makeFile("n_strong.swift"),
            Self.makeFile("n_four_high.swift"),
            Self.makeFile("n_four_low.swift"),
        ]
        for m in 1...11 {
            files.append(Self.makeFile(String(format: "m_%02d.swift", m)))
        }

        let doc = MapDocument(
            repo: "order-test",
            head: "fffffff",
            branch: "main",
            generated: "2026-01-20T00:00:00Z",
            commits: commits,
            files: files
        )
        let model = CodeMapModel(document: doc)
        let coupled = model.temporalCouplings(for: "hub.swift")

        #expect(coupled.count == TemporalCouplingConfig.maxNeighbors)
        #expect(coupled[0].path == "n_strong.swift")
        #expect(coupled[1].path == "n_four_high.swift")
        #expect(coupled[2].path == "n_four_low.swift")
        #expect(coupled[3].path == "m_01.swift")
        #expect(coupled[11].path == "m_09.swift")
        #expect(!coupled.contains { $0.path == "m_10.swift" || $0.path == "m_11.swift" })
    }

    @Test("Deduplicates repeated resolved paths within a single commit and matches JS parity on codemap demo")
    func deduplicationAndDemoParity() throws {
        // Duplicate entries in one commit must neither self-couple nor double-count file commits.
        let commits: [CommitRecord] = [
            Self.makeCommit(index: 0, files: [
                CommitFileRecord(path: "old.swift", add: 5),
                CommitFileRecord(path: "new.swift", old: "old.swift", add: 5),
                CommitFileRecord(path: "peer.swift", add: 5),
            ]),
            Self.makeCommit(index: 1, files: [
                CommitFileRecord(path: "new.swift", add: 2),
                CommitFileRecord(path: "peer.swift", add: 2),
            ]),
            Self.makeCommit(index: 2, files: [
                CommitFileRecord(path: "new.swift", add: 2),
                CommitFileRecord(path: "peer.swift", add: 2),
            ]),
        ]
        let doc = MapDocument(
            repo: "dedup-test",
            head: "0000003",
            branch: "main",
            generated: "2026-01-03T00:00:00Z",
            commits: commits,
            files: [Self.makeFile("new.swift"), Self.makeFile("peer.swift")]
        )
        let model = CodeMapModel(document: doc)
        let coupled = model.temporalCouplings(for: "new.swift")
        #expect(coupled.count == 1)
        #expect(coupled[0].path == "peer.swift")
        #expect(coupled[0].sharedCommits == 3)
        #expect(abs(coupled[0].ratio - 1.0) < 1e-9)

        // Cross-check real bundled demo map matches web/src/data.js output.
        let demoURL = CodeMapCoreTests.repoRootURL()
            .appendingPathComponent("web/public/demo/joellithgow95-codemap.json")
        if FileManager.default.fileExists(atPath: demoURL.path) {
            let demoDoc = try JSONDecoder().decode(MapDocument.self, from: Data(contentsOf: demoURL))
            let demoModel = CodeMapModel(document: demoDoc)
            let filesWithCoupling = demoModel.files.filter { !demoModel.temporalCouplings(forFileIndex: $0.index).isEmpty }
            #expect(filesWithCoupling.count == 10)
            let lockCoupled = demoModel.temporalCouplings(for: "web/package-lock.json")
            let pkg = try #require(lockCoupled.first)
            #expect(pkg.path == "web/package.json")
            #expect(pkg.sharedCommits == 4)
            #expect(pkg.ratioPercent == 100)
            #expect(pkg.hasStaticImport == false)
        }
    }
}
