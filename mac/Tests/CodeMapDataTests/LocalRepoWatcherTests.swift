import CodeMapData
import Foundation
import Testing

private final class TriggerCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

@Suite("LocalRepoWatcher")
struct LocalRepoWatcherTests {
    @Test("Filters .git/HEAD, .git/index, refs, and working-tree files while ignoring noisy paths")
    func pathFilteringRules() {
        let root = "/tmp/demo-repo"
        let gitDir = "/tmp/demo-repo/.git"

        // Relevant git metadata events
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/HEAD", rootPath: root, gitDirPath: gitDir))
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/index", rootPath: root, gitDirPath: gitDir))
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/refs/heads/main", rootPath: root, gitDirPath: gitDir))
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/packed-refs", rootPath: root, gitDirPath: gitDir))
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/MERGE_HEAD", rootPath: root, gitDirPath: gitDir))

        // Ignored git internal noise
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/index.lock", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/objects/ab/1234", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/logs/HEAD", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(gitDir)/COMMIT_EDITMSG", rootPath: root, gitDirPath: gitDir))

        // Relevant working-tree edits
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(root)/Sources/App.swift", rootPath: root, gitDirPath: gitDir))
        #expect(LocalRepoWatcher.shouldTriggerRescan(path: "\(root)/README.md", rootPath: root, gitDirPath: gitDir))

        // Ignored working-tree build/editor artifacts & unrelated paths
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(root)/.DS_Store", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(root)/.build/debug/App", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "\(root)/web/node_modules/pkg/index.js", rootPath: root, gitDirPath: gitDir))
        #expect(!LocalRepoWatcher.shouldTriggerRescan(path: "/tmp/other-repo/file.swift", rootPath: root, gitDirPath: gitDir))
    }

    @Test("Resolves gitdir pointer file for git worktrees")
    func worktreeGitDirResolution() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("codemap-wt-test-\(UUID().uuidString)", isDirectory: true)
        let worktree = base.appendingPathComponent("wt", isDirectory: true)
        let realGitDir = base.appendingPathComponent("main/.git/worktrees/wt", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realGitDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let dotGitFile = worktree.appendingPathComponent(".git")
        try Data("gitdir: \(realGitDir.path)\n".utf8).write(to: dotGitFile)

        let resolved = LocalRepoWatcher.resolveGitDirectory(for: worktree)
        #expect(resolved.standardizedFileURL.path == realGitDir.standardizedFileURL.path)
    }

    @Test("Debounces rapid filesystem changes on a real local repository into a single callback")
    func debouncedLiveWatchTriggers() async throws {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("codemap-watch-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let git = GitRunner()
        _ = try await git.runChecked(in: repoURL, arguments: ["init", "-b", "main"])
        _ = try await git.runChecked(in: repoURL, arguments: ["config", "user.name", "Watcher Test"])
        _ = try await git.runChecked(in: repoURL, arguments: ["config", "user.email", "watch@example.com"])

        let trackedFile = repoURL.appendingPathComponent("hello.swift")
        try Data("let x = 1\n".utf8).write(to: trackedFile)
        _ = try await git.runChecked(in: repoURL, arguments: ["add", "."])
        _ = try await git.runChecked(in: repoURL, arguments: ["commit", "-m", "Init"])

        // Let initial git setup FS events settle before starting the watcher.
        try await Task.sleep(for: .milliseconds(150))

        let counter = TriggerCounter()
        let watcher = LocalRepoWatcher(rootURL: repoURL, debounceInterval: 0.12) {
            counter.increment()
        }
        watcher.start()
        defer { watcher.stop() }

        // Burst of 3 rapid edits to a tracked file should coalesce cleanly via debounce.
        try Data("let x = 2\n".utf8).write(to: trackedFile)
        try await Task.sleep(for: .milliseconds(25))
        try Data("let x = 3\n".utf8).write(to: trackedFile)
        try await Task.sleep(for: .milliseconds(25))
        try Data("let x = 4\n".utf8).write(to: trackedFile)

        // Wait up to 2 seconds for FSEventStream + debounce delivery.
        var fired = false
        for _ in 0..<40 {
            if counter.count >= 1 {
                fired = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(fired, "Expected debounced watcher callback to fire after working-tree edits")
        let countAfterBurst = counter.count
        #expect(countAfterBurst <= 2, "Expected rapid edits to coalesce instead of firing per write (got \(countAfterBurst))")

        // Verify stop() prevents further triggers.
        watcher.stop()
        try Data("let x = 5\n".utf8).write(to: trackedFile)
        try await Task.sleep(for: .milliseconds(250))
        #expect(counter.count == countAfterBurst)
    }
}
