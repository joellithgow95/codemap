import CodeMapCore
import CodeMapData
import Foundation
import Testing

@Suite("LocalGitScanner & DemoLoader")
struct LocalGitScannerTests {
    private func makeTempRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codemap-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ content: String, to base: URL, relPath: String) throws {
        let url = base.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: url)
    }

    private func writeData(_ data: Data, to base: URL, relPath: String) throws {
        let url = base.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    @Test("Scans a real git repository with commits, renames, dirty lines, binary files, blame, and guides")
    func fullLocalGitScan() async throws {
        let repoURL = try makeTempRepo()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let git = GitRunner()
        _ = try await git.runChecked(in: repoURL, arguments: ["init", "-b", "main"])
        _ = try await git.runChecked(in: repoURL, arguments: ["config", "user.name", "Test User"])
        _ = try await git.runChecked(in: repoURL, arguments: ["config", "user.email", "test@example.com"])

        // Commit 1: initial files including Python, Swift, and binary data.
        try write(
            "from .util import greet\n\ndef main():\n    return greet()\n",
            to: repoURL,
            relPath: "src/app.py"
        )
        try write(
            "def greet():\n    return 'hello'\n",
            to: repoURL,
            relPath: "src/util.py"
        )
        try write(
            "public struct Engine {\n    public func boot() {}\n}\n",
            to: repoURL,
            relPath: "Sources/Engine/Engine.swift"
        )
        try writeData(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]), to: repoURL, relPath: "assets/icon.bin")

        _ = try await git.runChecked(in: repoURL, arguments: ["add", "."])
        _ = try await git.runChecked(in: repoURL, arguments: ["commit", "-m", "Initial commit"])

        // Commit 2: rename src/util.py -> src/helpers.py and update src/app.py.
        _ = try await git.runChecked(in: repoURL, arguments: ["mv", "src/util.py", "src/helpers.py"])
        try write(
            "from .helpers import greet\n\ndef main():\n    msg = greet()\n    return msg.upper()\n",
            to: repoURL,
            relPath: "src/app.py"
        )
        _ = try await git.runChecked(in: repoURL, arguments: ["add", "."])
        _ = try await git.runChecked(in: repoURL, arguments: ["commit", "-m", "Rename util to helpers"])

        // Commit 3: add a guide file under .codemap/guides/.
        try write(
            """
            version: 1
            title: Repo Tour
            steps:
              - title: Entry point
                view: city
                lens: language
                focus:
                  - src/app.py#main
                  - Sources/Engine/Engine.swift#Engine
                note: >
                  Starts in main and boots Engine.
            """,
            to: repoURL,
            relPath: ".codemap/guides/tour.yaml"
        )
        _ = try await git.runChecked(in: repoURL, arguments: ["add", "."])
        _ = try await git.runChecked(in: repoURL, arguments: ["commit", "-m", "Add guide"])

        // Working tree changes: modify src/app.py, stage staged.swift, leave notes.txt untracked.
        try write(
            "from .helpers import greet\n\ndef main():\n    msg = greet()\n    print(msg)\n    return msg.upper()\n",
            to: repoURL,
            relPath: "src/app.py"
        )
        try write("public struct Staged {}\n", to: repoURL, relPath: "Sources/Engine/Staged.swift")
        _ = try await git.runChecked(in: repoURL, arguments: ["add", "Sources/Engine/Staged.swift"])
        try write("scratch notes\n", to: repoURL, relPath: "notes.txt")

        let scanner = LocalGitScanner(git: git)
        // Also test scanning from a subdirectory resolves to repository root.
        let subDir = repoURL.appendingPathComponent("src", isDirectory: true)
        let result = try await scanner.scan(repositoryURL: subDir)

        #expect(result.rootURL.standardizedFileURL.path == repoURL.resolvingSymlinksInPath().path)
        #expect(result.document.branch == "main")
        #expect(result.document.source == "local")
        #expect(result.document.commits.count == 3)
        #expect(result.document.commits[0].subject == "Initial commit")
        #expect(result.document.commits[1].subject == "Rename util to helpers")
        #expect(result.document.commits[2].subject == "Add guide")

        // Verify rename detection in commit 1.
        let renameEntry = result.document.commits[1].files.first { $0.path == "src/helpers.py" }
        #expect(renameEntry?.old == "src/util.py")
        #expect(renameEntry?.status == "renamed")

        // Verify file records, symbols, imports, binary handling, and working tree status.
        let byPath = Dictionary(uniqueKeysWithValues: result.document.files.map { ($0.path, $0) })
        let appFile = try #require(byPath["src/app.py"])
        #expect(appFile.lang == "python")
        #expect(appFile.status == "modified")
        #expect(appFile.dirtyLines.contains(5))
        #expect(appFile.imports == ["src/helpers.py"])
        #expect(appFile.symbols.contains { $0.name == "main" })
        #expect(appFile.blame.isEmpty) // Lazy blame on initial scan.

        let engineFile = try #require(byPath["Sources/Engine/Engine.swift"])
        #expect(engineFile.lang == "swift")
        #expect(engineFile.status == "clean")
        #expect(engineFile.symbols.contains { $0.name == "Engine" && $0.kind == "struct" })
        #expect(engineFile.symbols.contains { $0.name == "boot" && $0.parent == "Engine" })

        let binFile = try #require(byPath["assets/icon.bin"])
        #expect(binFile.text == nil)
        #expect(binFile.binary == true)

        let stagedFile = try #require(byPath["Sources/Engine/Staged.swift"])
        #expect(stagedFile.status == "staged")

        let untrackedFile = try #require(byPath["notes.txt"])
        #expect(untrackedFile.status == "untracked")
        #expect(untrackedFile.tracked == false)

        // On-demand blame on src/app.py (HEAD has 5 lines: commits 0 and 1).
        let shaIndex = Dictionary(
            uniqueKeysWithValues: result.document.commits.enumerated().map { ($1.sha, $0) }
        )
        let blameLines = try await scanner.blame(
            repoURL: result.rootURL,
            relativePath: "src/app.py",
            commitIndexBySHA: shaIndex
        )
        #expect(blameLines.count == 5)
        #expect(blameLines.contains(0))
        #expect(blameLines.contains(1))

        // Discovered guide parses and validates against CodeMapModel with zero errors/problems.
        #expect(result.guides.count == 1)
        #expect(result.guides[0].name == "tour")
        let parseResult = GuideParser.parse(result.guides[0].rawYAML)
        #expect(parseResult.errors.isEmpty)
        let guide = try #require(parseResult.guide)
        let model = CodeMapModel(document: result.document)
        let validation = GuideParser.validate(guide, against: model)
        #expect(validation.problems.isEmpty)
    }

    @Test("DemoLoader decodes bundled joellithgow95-codemap.json")
    func demoLoaderDecodesRealDemo() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let demoURL = root.appendingPathComponent("web/public/demo/joellithgow95-codemap.json")
        guard FileManager.default.fileExists(atPath: demoURL.path) else { return }

        let doc = try DemoLoader.load(from: demoURL)
        #expect(doc.repo == "codemap")
        #expect(doc.commits.count > 0)
        #expect(doc.files.count > 0)
    }
}
