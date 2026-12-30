import CoreServices
import Foundation

/// Watches a local git repository's working tree and `.git` metadata (`HEAD`, `index`, `refs`)
/// using macOS `FSEventStream` and emits debounced change notifications on a background queue.
/// Handles both standard repositories (`.git/` directory) and git worktrees (`.git` file pointing
/// to an external `gitdir:`).
public final class LocalRepoWatcher: @unchecked Sendable {
    public let rootURL: URL
    public let gitDirURL: URL
    public let debounceInterval: TimeInterval

    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private var stream: FSEventStreamRef?
    private var pendingDebounceWork: DispatchWorkItem?
    private var isStarted = false

    public init(
        rootURL: URL,
        gitDirURL: URL? = nil,
        debounceInterval: TimeInterval = 0.45,
        onChange: @escaping @Sendable () -> Void
    ) {
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        self.rootURL = resolvedRoot
        self.gitDirURL = (gitDirURL ?? Self.resolveGitDirectory(for: resolvedRoot))
            .resolvingSymlinksInPath()
            .standardizedFileURL
        self.debounceInterval = max(0.05, debounceInterval)
        self.queue = DispatchQueue(
            label: "com.joellithgow.codemap.repowatcher",
            qos: .utility
        )
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Resolves the repository's `.git` directory, following a `gitdir:` file when inside a worktree.
    public static func resolveGitDirectory(for rootURL: URL) -> URL {
        let dotGit = rootURL.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return dotGit
        }
        if isDir.boolValue {
            return dotGit
        }
        if let content = try? String(contentsOf: dotGit, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("gitdir:") {
                let rawPath = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                if rawPath.hasPrefix("/") {
                    return URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
                }
                return rootURL.appendingPathComponent(rawPath, isDirectory: true).standardizedFileURL
            }
        }
        return dotGit
    }

    /// Pure path filter deciding whether a filesystem event should trigger a debounced rescan.
    /// Triggers on `.git/HEAD`, `.git/index`, `.git/MERGE_HEAD`, `.git/REBASE_HEAD`, `.git/refs/*`,
    /// `.git/packed-refs`, and normal working-tree file changes; ignores noisy build/cache/lock paths.
    public static func shouldTriggerRescan(
        path: String,
        rootPath: String,
        gitDirPath: String
    ) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let cleanRoot = rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath
        let cleanGit = gitDirPath.hasSuffix("/") ? String(gitDirPath.dropLast()) : gitDirPath

        // 1. Check git metadata directory (`.git/` or worktree `gitdir`).
        if normalized == cleanGit || normalized.hasPrefix(cleanGit + "/") {
            let rel = normalized == cleanGit ? "" : String(normalized.dropFirst(cleanGit.count + 1))
            if rel.isEmpty { return false }
            if rel.hasSuffix(".lock") { return false }
            if rel == "HEAD"
                || rel == "index"
                || rel == "MERGE_HEAD"
                || rel == "REBASE_HEAD"
                || rel == "CHERRY_PICK_HEAD"
                || rel == "FETCH_HEAD"
                || rel == "packed-refs"
                || rel == "refs"
                || rel.hasPrefix("refs/")
            {
                return true
            }
            return false
        }

        // 2. Must lie within the repository working tree.
        guard normalized == cleanRoot || normalized.hasPrefix(cleanRoot + "/") else {
            return false
        }
        let rel = normalized == cleanRoot ? "" : String(normalized.dropFirst(cleanRoot.count + 1))
        if rel.isEmpty { return true }

        let components = rel.split(separator: "/").map(String.init)
        guard let last = components.last else { return false }

        if last == ".DS_Store" || last.hasSuffix(".swp") || last.hasSuffix(".tmp") || last.hasSuffix("~") {
            return false
        }

        let ignoredDirs: Set<String> = [
            ".git",
            ".build",
            ".swiftpm",
            "node_modules",
            "DerivedData",
            "__pycache__",
            ".venv",
            "venv",
        ]
        for component in components where ignoredDirs.contains(component) {
            return false
        }

        return true
    }

    public func start() {
        queue.sync {
            guard !isStarted else { return }

            var watchPaths = [rootURL.path]
            if gitDirURL.path != rootURL.path && !gitDirURL.path.hasPrefix(rootURL.path + "/") {
                watchPaths.append(gitDirURL.path)
            }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPaths, _, _ in
                guard let clientInfo, numEvents > 0 else { return }
                let watcher = Unmanaged<LocalRepoWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
                let pathsPointer = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                var paths: [String] = []
                paths.reserveCapacity(numEvents)
                for i in 0..<numEvents {
                    paths.append(String(cString: pathsPointer[i]))
                }
                watcher.handleRawEvents(paths: paths)
            }

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
            )

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                watchPaths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                min(0.1, debounceInterval * 0.5),
                flags
            ) else {
                return
            }

            FSEventStreamSetDispatchQueue(stream, queue)
            if FSEventStreamStart(stream) {
                self.stream = stream
                self.isStarted = true
            } else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
    }

    public func stop() {
        queue.sync {
            pendingDebounceWork?.cancel()
            pendingDebounceWork = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
            isStarted = false
        }
    }

    /// Called on `queue` by `FSEventStreamCallback` (and exposed internally for deterministic unit tests).
    internal func handleRawEvents(paths: [String]) {
        let rootPath = rootURL.path
        let gitPath = gitDirURL.path
        let relevant = paths.contains { path in
            Self.shouldTriggerRescan(path: path, rootPath: rootPath, gitDirPath: gitPath)
        }
        guard relevant else { return }
        scheduleDebouncedFire()
    }

    private func scheduleDebouncedFire() {
        pendingDebounceWork?.cancel()
        let callback = onChange
        let work = DispatchWorkItem {
            callback()
        }
        pendingDebounceWork = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }
}
