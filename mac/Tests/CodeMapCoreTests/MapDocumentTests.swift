import CodeMapCore
import Foundation
import Testing

@Suite("MapDocument & CodeMapModel")
struct CodeMapCoreTests {
    static func repoRootURL(filePath: String = #filePath) -> URL {
        // .../codemap/mac/Tests/CodeMapCoreTests/MapDocumentTests.swift -> .../codemap
        URL(fileURLWithPath: filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Decodes real demo JSON files seamlessly")
    func decodesRealDemos() throws {
        let demoDir = Self.repoRootURL().appendingPathComponent("web/public/demo", isDirectory: true)
        let demoNames = [
            "joellithgow95-codemap.json",
            "simonw-shot-scraper.json",
            "simonw-ttok.json",
        ]
        for name in demoNames {
            let url = demoDir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let data = try Data(contentsOf: url)
            let doc = try JSONDecoder().decode(MapDocument.self, from: data)
            #expect(!doc.repo.isEmpty)
            #expect(!doc.files.isEmpty)
            #expect(!doc.commits.isEmpty)

            let model = CodeMapModel(document: doc)
            #expect(model.files.count >= doc.files.count)
            #expect(model.commitCount == doc.commits.count)
        }
    }

    @Test("Handles flexible symbol and blame JSON shapes")
    func flexibleDecoding() throws {
        let json = """
        {
          "repo": "sample",
          "head": "abc1234",
          "branch": "main",
          "generated": "2026-01-01T00:00:00Z",
          "pull": {
            "number": 42,
            "title": "Add feature",
            "head": "feat",
            "base": "main",
            "patches": { "README.md": "@@ -1 +1 @@\\n-old\\n+new" }
          },
          "commits": [
            {
              "sha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "author": "Joel",
              "date": "2026-01-01T00:00:00Z",
              "subject": "Init",
              "files": [{ "path": "a.swift", "add": 10 }]
            }
          ],
          "files": [
            {
              "path": "a.swift",
              "lang": "swift",
              "loc": 10,
              "bytes": 200,
              "symbols": ["legacySymbol", { "name": "run", "kind": "function", "line": 4 }],
              "blame": [0, null, 0]
            }
          ]
        }
        """
        let doc = try JSONDecoder().decode(MapDocument.self, from: Data(json.utf8))
        #expect(doc.pull?.number == 42)
        #expect(doc.commits[0].short == "aaaaaaa")
        #expect(doc.commits[0].files[0].del == 0)
        #expect(doc.files[0].symbols.count == 2)
        #expect(doc.files[0].symbols[0].name == "legacySymbol")
        #expect(doc.files[0].symbols[1].line == 4)
        #expect(doc.files[0].blame == [0, -1, 0])
    }

    @Test("Model tracks renames, locAt, stateAt, existsAt, churn, imports, and tree")
    func modelHistoryAndRenames() {
        let commits = [
            CommitRecord(
                sha: "1111111111111111111111111111111111111111",
                short: "1111111",
                author: "Joel",
                date: "2026-01-01T00:00:00Z",
                subject: "Initial",
                files: [
                    CommitFileRecord(path: "src/old.swift", old: nil, add: 20, del: 0, status: "added"),
                    CommitFileRecord(path: "src/temp.swift", old: nil, add: 10, del: 0, status: "added"),
                ]
            ),
            CommitRecord(
                sha: "2222222222222222222222222222222222222222",
                short: "2222222",
                author: "Joel",
                date: "2026-01-02T00:00:00Z",
                subject: "Rename and edit",
                files: [
                    CommitFileRecord(path: "src/new.swift", old: "src/old.swift", add: 5, del: 2, status: "renamed"),
                    CommitFileRecord(path: "src/temp.swift", old: nil, add: 0, del: 10, status: "removed"),
                    CommitFileRecord(path: "src/main.swift", old: nil, add: 15, del: 0, status: "added"),
                ]
            ),
        ]
        let files = [
            FileRecord(
                path: "src/new.swift",
                lang: "swift",
                loc: 23,
                bytes: 400,
                text: "struct New {}",
                imports: [],
                commits: [0, 1],
                added: 25,
                deleted: 2,
                authors: ["Joel"],
                tracked: true,
                status: "clean"
            ),
            FileRecord(
                path: "src/main.swift",
                lang: "swift",
                loc: 15,
                bytes: 300,
                text: "import New",
                imports: ["src/new.swift"],
                commits: [1],
                added: 15,
                deleted: 0,
                authors: ["Joel"],
                tracked: true,
                status: "modified",
                dirtyLines: [3]
            ),
        ]
        let doc = MapDocument(
            repo: "demo",
            head: "2222222",
            branch: "main",
            generated: "2026-01-02T00:00:00Z",
            commits: commits,
            files: files
        )
        let model = CodeMapModel(document: doc)

        // Renamed file keeps continuous history under `src/new.swift`.
        #expect(model.byPath["src/old.swift"] == nil)
        let newIdx = try! #require(model.byPath["src/new.swift"])
        let mainIdx = try! #require(model.byPath["src/main.swift"])
        let tempIdx = try! #require(model.byPath["src/temp.swift"])

        #expect(model.files[newIdx].firstCommit == 0)
        #expect(model.locAt(fileIndex: newIdx, commit: 0) == 20)
        #expect(model.locAt(fileIndex: newIdx, commit: 1) == 23)
        #expect(model.stateAt(fileIndex: newIdx, commit: 0) == .added)
        #expect(model.stateAt(fileIndex: newIdx, commit: 1) == .modified)
        #expect(model.stateAt(fileIndex: newIdx, commit: 2) == .clean)

        // Deleted file existed at commit 0, deleted at commit 1, gone at working tree.
        #expect(model.existsAt(fileIndex: tempIdx, commit: 0) == true)
        #expect(model.stateAt(fileIndex: tempIdx, commit: 1) == .deleted)
        #expect(model.stateAt(fileIndex: tempIdx, commit: 2) == .gone)

        // Main file has working tree dirty state -> defaultCommitIndex == commitCount.
        #expect(model.existsAt(fileIndex: mainIdx, commit: 0) == false)
        #expect(model.stateAt(fileIndex: mainIdx, commit: 1) == .added)
        #expect(model.stateAt(fileIndex: mainIdx, commit: 2) == .modified)
        #expect(model.defaultCommitIndex() == 2)

        // Churn & Age
        #expect(model.churnAt(fileIndex: newIdx, commit: 0) == 20)
        #expect(model.churnAt(fileIndex: newIdx, commit: 1) == 27)
        #expect(model.ageNormalized(fileIndex: newIdx, commit: 1) == 1.0)

        // Imports
        #expect(model.outgoingImports(for: "src/main.swift") == [newIdx])
        #expect(model.incomingImports(for: "src/new.swift") == [mainIdx])

        // Tree
        #expect(model.folders.contains("src"))
        #expect(model.tree.children.count == 1)
        #expect(model.tree.children[0].name == "src")
    }
}
