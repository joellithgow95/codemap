import CodeMapCore
import Foundation

// MARK: - Models & Errors

public struct GitHubRepoSpec: Sendable, Equatable, Hashable {
    public let owner: String
    public let repo: String
    public let ref: String?
    public let pull: Int?

    public var fullName: String { "\(owner)/\(repo)" }

    public var displaySpec: String {
        if let pull {
            return "\(owner)/\(repo)#\(pull)"
        }
        if let ref, !ref.isEmpty {
            return "\(owner)/\(repo)@\(ref)"
        }
        return "\(owner)/\(repo)"
    }

    public init(owner: String, repo: String, ref: String? = nil, pull: Int? = nil) {
        self.owner = owner
        self.repo = repo
        self.ref = ref
        self.pull = pull
    }

    /// Faithfully ports `parseRepoSpec` from `web/src/github.js`:
    /// accepts `owner/name`, `owner/name@ref`, `owner/name#123`,
    /// `https://github.com/owner/name[/tree/<ref>|/pull/<n>]`, or `git@github.com:owner/name.git`.
    public static func parse(_ input: String) throws -> GitHubRepoSpec {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".git") {
            text = String(text.dropLast(4))
        }
        while text.hasSuffix("/") {
            text = String(text.dropLast())
        }

        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        if let urlRe = try? NSRegularExpression(
            pattern: #"github\.com[/:]([^/\s]+)\/([^/\s#?]+)(?:\/tree\/([^\s#?]+)|\/pull\/(\d+))?"#
        ),
           let match = urlRe.firstMatch(in: text, range: fullRange)
        {
            let owner = nsText.substring(with: match.range(at: 1))
            var repo = nsText.substring(with: match.range(at: 2))
            if repo.hasSuffix(".git") {
                repo = String(repo.dropLast(4))
            }
            let ref = match.range(at: 3).location != NSNotFound
                ? nsText.substring(with: match.range(at: 3))
                : nil
            let pull = match.range(at: 4).location != NSNotFound
                ? Int(nsText.substring(with: match.range(at: 4)))
                : nil
            return GitHubRepoSpec(owner: owner, repo: repo, ref: ref, pull: pull)
        }

        if let shortRe = try? NSRegularExpression(
            pattern: #"^([\w.-]+)\/([\w.-]+?)(?:@(.+)|#(\d+))?$"#
        ),
           let match = shortRe.firstMatch(in: text, range: fullRange)
        {
            let owner = nsText.substring(with: match.range(at: 1))
            let repo = nsText.substring(with: match.range(at: 2))
            let ref = match.range(at: 3).location != NSNotFound
                ? nsText.substring(with: match.range(at: 3))
                : nil
            let pull = match.range(at: 4).location != NSNotFound
                ? Int(nsText.substring(with: match.range(at: 4)))
                : nil
            return GitHubRepoSpec(owner: owner, repo: repo, ref: ref, pull: pull)
        }

        throw GitHubClientError.invalidRepoSpec(input)
    }
}

public struct GitHubPullSummary: Sendable, Equatable, Hashable, Identifiable {
    public let number: Int
    public let title: String
    public let author: String
    public let draft: Bool
    public let updatedAt: String

    public var id: Int { number }

    public init(number: Int, title: String, author: String, draft: Bool, updatedAt: String) {
        self.number = number
        self.title = title
        self.author = author
        self.draft = draft
        self.updatedAt = updatedAt
    }
}

public struct GitHubPullGuide: Sendable, Equatable, Hashable {
    public let rawYAML: String
    public let author: String

    public init(rawYAML: String, author: String) {
        self.rawYAML = rawYAML
        self.author = author
    }
}

/// Safe metadata describing a loaded GitHub repository without ever exposing or logging tokens.
public struct GitHubLoadContext: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let owner: String
    public let repo: String
    public let commitSHA: String
    public let pullNumber: Int?
    public let authenticated: Bool

    public var description: String {
        "GitHubLoadContext(\(owner)/\(repo)@\(String(commitSHA.prefix(7))), pr=\(pullNumber.map(String.init) ?? "none"), auth=\(authenticated))"
    }

    public var debugDescription: String { description }

    public init(
        owner: String,
        repo: String,
        commitSHA: String,
        pullNumber: Int? = nil,
        authenticated: Bool = false
    ) {
        self.owner = owner
        self.repo = repo
        self.commitSHA = commitSHA
        self.pullNumber = pullNumber
        self.authenticated = authenticated
    }
}

public struct GitHubLoadResult: Sendable, Equatable {
    public let document: MapDocument
    public let guides: [LoadedGuideFile]
    public let pullGuide: GitHubPullGuide?
    public let context: GitHubLoadContext
    public let rateLimitRemaining: Int?

    public init(
        document: MapDocument,
        guides: [LoadedGuideFile],
        pullGuide: GitHubPullGuide?,
        context: GitHubLoadContext,
        rateLimitRemaining: Int?
    ) {
        self.document = document
        self.guides = guides
        self.pullGuide = pullGuide
        self.context = context
        self.rateLimitRemaining = rateLimitRemaining
    }
}

public enum GitHubClientError: Error, Sendable, LocalizedError, Equatable {
    case invalidRepoSpec(String)
    case disallowedHost(String)
    case unauthorized
    case rateLimited(resetTime: String?)
    case notFound(owner: String, repo: String, hasToken: Bool)
    case emptyHistory(String)
    case httpError(status: Int, path: String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepoSpec(let input):
            return "Can't read \"\(input)\" as a GitHub repo. Use owner/name, owner/name#123, or a github.com URL."
        case .disallowedHost(let host):
            return "Blocked network request to disallowed host: \(host)"
        case .unauthorized:
            return "GitHub rejected that token (401). Update or clear your token in GitHub Auth."
        case .rateLimited(let resetTime):
            let suffix = resetTime.map { " (resets \($0))" } ?? ""
            return "GitHub API rate limit hit\(suffix). Add a Keychain token or enable `gh auth token` for 5,000 requests/hour."
        case .notFound(let owner, let repo, let hasToken):
            return hasToken
                ? "\(owner)/\(repo) not found, or your token can't read it."
                : "\(owner)/\(repo) not found. Private repo? Add a token in GitHub Auth."
        case .emptyHistory(let message):
            return message
        case .httpError(let status, let path):
            return "GitHub API returned HTTP \(status) for \(path)."
        case .decodingFailed(let detail):
            return "Could not decode GitHub API response: \(detail)"
        }
    }
}

// MARK: - Transport Abstraction

public protocol GitHubHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionGitHubTransport: GitHubHTTPTransport {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            // Ephemeral session avoids caching authenticated GitHub responses to disk.
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 120
            self.session = URLSession(configuration: config)
        }
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubClientError.httpError(status: 0, path: request.url?.path ?? "")
        }
        return (data, http)
    }
}

// MARK: - GitHub REST Client

/// Native GitHub REST API client producing the exact canonical `MapDocument` shape as `web/src/github.js`.
/// Security guarantees:
/// - Requests are strictly limited to `https://api.github.com` and `https://raw.githubusercontent.com`.
/// - Bearer tokens are ONLY sent to `https://api.github.com`, never to `raw.githubusercontent.com` or other hosts.
/// - Tokens are never logged or written to disk.
public struct GitHubClient: Sendable {
    public static let apiHost = "api.github.com"
    public static let rawHost = "raw.githubusercontent.com"
    public static let maxTextFiles = 500
    public static let maxCommitDetailConcurrency = 6
    public static let maxFileTextConcurrency = 8

    private let transport: any GitHubHTTPTransport

    public init(transport: any GitHubHTTPTransport = URLSessionGitHubTransport()) {
        self.transport = transport
    }

    // MARK: - Open Pull Requests

    public func listPulls(
        spec: GitHubRepoSpec,
        token: String? = nil
    ) async throws -> [GitHubPullSummary] {
        let owner = encodeSegment(spec.owner)
        let repo = encodeSegment(spec.repo)
        let path = "/repos/\(owner)/\(repo)/pulls?state=open&sort=updated&per_page=30"
        let (rawPulls, _): ([GHOpenPull], Int?) = try await apiJSON(
            path: path,
            owner: spec.owner,
            repo: spec.repo,
            token: token
        )
        return rawPulls.map { p in
            GitHubPullSummary(
                number: p.number,
                title: p.title,
                author: p.user?.login ?? "unknown",
                draft: p.draft ?? false,
                updatedAt: p.updated_at ?? ""
            )
        }
    }

    // MARK: - Full Repository / PR Load

    public func loadRepository(
        spec: GitHubRepoSpec,
        token: String? = nil,
        commitLimit: Int = 50,
        onProgress: (@Sendable (String, Int, Int) -> Void)? = nil
    ) async throws -> GitHubLoadResult {
        let normalizedToken = normalizedTokenString(token)
        let effectiveLimit = max(1, min(commitLimit, 100))
        let ownerEnc = encodeSegment(spec.owner)
        let repoEnc = encodeSegment(spec.repo)
        var lastRemaining: Int?

        onProgress?("repository", 0, 1)
        let (meta, remMeta): (GHRepoMeta, Int?) = try await apiJSON(
            path: "/repos/\(ownerEnc)/\(repoEnc)",
            owner: spec.owner,
            repo: spec.repo,
            token: normalizedToken
        )
        if let remMeta { lastRemaining = remMeta }

        var ref = spec.ref ?? meta.default_branch ?? "main"
        var pullMeta: PullRequestMetadata?
        var pullGuide: GitHubPullGuide?
        var listedCommits: [GHListedCommit] = []

        if let prNumber = spec.pull {
            onProgress?("pull request", 0, 1)
            let (pr, remPR): (GHPullDetail, Int?) = try await apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/pulls/\(prNumber)",
                owner: spec.owner,
                repo: spec.repo,
                token: normalizedToken
            )
            if let remPR { lastRemaining = remPR }

            let (prCommits, remCommits): ([GHListedCommit], Int?) = try await apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/pulls/\(prNumber)/commits?per_page=100",
                owner: spec.owner,
                repo: spec.repo,
                token: normalizedToken
            )
            if let remCommits { lastRemaining = remCommits }

            // Match web/src/github.js: PR commits endpoint returns oldest-first; reverse and cap.
            listedCommits = Array(prCommits.reversed().prefix(effectiveLimit))
            if listedCommits.isEmpty {
                throw GitHubClientError.emptyHistory("PR #\(prNumber) has no commits.")
            }

            let patches = await fetchPullMarkdownPatches(
                owner: spec.owner,
                repo: spec.repo,
                pullNumber: prNumber,
                token: normalizedToken
            )
            pullGuide = await fetchPullGuide(
                owner: spec.owner,
                repo: spec.repo,
                pullNumber: prNumber,
                token: normalizedToken
            )

            let prState = (pr.merged == true) ? "merged" : (pr.state ?? "open")
            pullMeta = PullRequestMetadata(
                number: pr.number,
                title: pr.title,
                state: prState,
                head: pr.head?.label,
                base: pr.base?.ref,
                patches: patches.isEmpty ? nil : patches
            )
            ref = "PR #\(pr.number)"
        } else {
            onProgress?("commit list", 0, 1)
            let refQuery = encodeQueryValue(ref)
            let (commitsPage, remCommits): ([GHListedCommit], Int?) = try await apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/commits?sha=\(refQuery)&per_page=\(effectiveLimit)",
                owner: spec.owner,
                repo: spec.repo,
                token: normalizedToken
            )
            if let remCommits { lastRemaining = remCommits }
            listedCommits = commitsPage
            if listedCommits.isEmpty {
                throw GitHubClientError.emptyHistory("\(spec.owner)/\(spec.repo) has no commits on \(ref).")
            }
        }

        let headSHA = listedCommits[0].sha

        onProgress?("file tree", 0, 1)
        let (treeResp, remTree): (GHTreeResponse, Int?) = try await apiJSON(
            path: "/repos/\(ownerEnc)/\(repoEnc)/git/trees/\(encodeSegment(headSHA))?recursive=1",
            owner: spec.owner,
            repo: spec.repo,
            token: normalizedToken
        )
        if let remTree { lastRemaining = remTree }

        let allBlobs = treeResp.tree
            .filter { $0.type == "blob" }
            .map { BlobEntry(path: $0.path, size: $0.size ?? 0, sha: $0.sha ?? "") }
        let keptBlobs = Array(allBlobs.prefix(Parse.maxTreeFiles))

        // Chronological commits (oldest-first).
        var commits = listedCommits.map(Self.toCommitRecord).reversed().map { $0 }

        // Fetch per-commit diffs with bounded concurrency.
        let totalCommits = commits.count
        let completedCommits = AtomicCounter()
        let commitFilesByIndex = try await Self.concurrentMap(
            items: Array(commits.enumerated()),
            maxConcurrent: Self.maxCommitDetailConcurrency
        ) { entry -> [CommitFileRecord] in
            let (_, commit) = entry
            let (detail, _): (GHCommitDetail, Int?) = try await self.apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/commits/\(encodeSegment(commit.sha))",
                owner: spec.owner,
                repo: spec.repo,
                token: normalizedToken
            )
            let done = completedCommits.increment()
            onProgress?("commit diffs", done, totalCommits)
            return (detail.files ?? []).map(Self.toCommitFileRecord)
        }
        for i in commits.indices {
            commits[i].files = commitFilesByIndex[i]
        }

        // Select top-priority text files up to maxTextFiles (prioritizing guides & symbol-parseable source).
        let textTargets = keptBlobs
            .filter { Parse.wantsRemoteText(path: $0.path, size: $0.size) }
            .sorted { Self.textPriority($0) < Self.textPriority($1) }
            .prefix(Self.maxTextFiles)
        let targetArray = Array(textTargets)
        let completedFiles = AtomicCounter()
        let totalTargets = targetArray.count

        let fetchedTexts = try await Self.concurrentMap(
            items: targetArray,
            maxConcurrent: Self.maxFileTextConcurrency
        ) { blob -> (String, String?) in
            let text: String?
            do {
                text = try await self.fetchFileText(
                    owner: spec.owner,
                    repo: spec.repo,
                    commitSHA: headSHA,
                    path: blob.path,
                    blobSHA: blob.sha,
                    token: normalizedToken
                )
            } catch {
                text = nil
            }
            let done = completedFiles.increment()
            onProgress?("file contents", done, totalTargets)
            return (blob.path, text)
        }

        var textByPath: [String: String] = [:]
        textByPath.reserveCapacity(fetchedTexts.count)
        for (path, text) in fetchedTexts {
            if let text {
                textByPath[path] = text
            }
        }

        let resolver = Parse.ImportResolver(paths: keptBlobs.map(\.path))
        var touchedCommits: [String: [Int]] = [:]
        var touchedAuthors: [String: Set<String>] = [:]
        for (idx, commit) in commits.enumerated() {
            for cf in commit.files {
                touchedCommits[cf.path, default: []].append(idx)
                touchedAuthors[cf.path, default: []].insert(commit.author)
            }
        }

        let files: [FileRecord] = keptBlobs.map { blob in
            let lang = Parse.langOf(path: blob.path)
            let text = textByPath[blob.path]
            let wants = Parse.wantsRemoteText(path: blob.path, size: blob.size)
            let isBinary = Parse.isBinaryExtension(path: blob.path)
                || (!wants && blob.size > Parse.remoteMaxTextBytes)
                || (text == nil && Parse.isDataExtension(path: blob.path))
            let loc: Int
            if let text {
                loc = Parse.countLines(text)
            } else if isBinary {
                loc = 0
            } else {
                loc = max(1, Int(ceil(Double(blob.size) / 36.0)))
            }
            let symbols = (text != nil && Parse.parsesSymbols(lang: lang))
                ? Parse.extractSymbols(text: text!, lang: lang)
                : []
            let imports = text.map {
                Parse.extractImports(text: $0, lang: lang, path: blob.path, resolver: resolver)
            } ?? []

            return FileRecord(
                path: blob.path,
                lang: lang,
                loc: loc,
                bytes: blob.size,
                text: text,
                symbols: symbols,
                imports: imports,
                commits: touchedCommits[blob.path] ?? [],
                added: 0,
                deleted: 0,
                authors: (touchedAuthors[blob.path] ?? []).sorted(),
                tracked: true,
                status: "clean",
                dirtyLines: [],
                blame: [],
                sha: blob.sha,
                binary: isBinary,
                remote: true
            )
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let doc = MapDocument(
            repo: spec.repo,
            head: String(headSHA.prefix(7)),
            branch: ref,
            generated: formatter.string(from: Date()),
            source: "github",
            owner: spec.owner,
            truncated: pullMeta == nil && listedCommits.count >= effectiveLimit,
            treeTruncated: (treeResp.truncated ?? false) || allBlobs.count > Parse.maxTreeFiles,
            pull: pullMeta,
            commits: commits,
            files: files
        )

        // Extract committed `.codemap/guides/*.yaml` files + ephemeral PR comment guide.
        let guidePrefix = "\(GuideParser.guideDirectory)/"
        var discoveredGuides: [LoadedGuideFile] = files.compactMap { file in
            guard file.path.hasPrefix(guidePrefix),
                  let text = file.text
            else { return nil }
            let lower = file.path.lowercased()
            guard lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") else { return nil }
            let name = URL(fileURLWithPath: file.path).deletingPathExtension().lastPathComponent
            return LoadedGuideFile(name: name, path: file.path, rawYAML: text)
        }
        if let pullGuide, let prNum = pullMeta?.number {
            discoveredGuides.insert(
                LoadedGuideFile(
                    name: "pr-\(prNum)",
                    path: "pr-comment:\(prNum)",
                    rawYAML: pullGuide.rawYAML,
                    author: pullGuide.author,
                    isPRComment: true
                ),
                at: 0
            )
        }

        let context = GitHubLoadContext(
            owner: spec.owner,
            repo: spec.repo,
            commitSHA: headSHA,
            pullNumber: pullMeta?.number,
            authenticated: normalizedToken != nil
        )

        return GitHubLoadResult(
            document: doc,
            guides: discoveredGuides,
            pullGuide: pullGuide,
            context: context,
            rateLimitRemaining: lastRemaining
        )
    }

    // MARK: - Lazy File Text Fetch

    /// Fetches text content for a single file in a GitHub repository.
    /// Uses `/git/blobs/{sha}` when a token is present (for private repo support & higher rate limits),
    /// or `raw.githubusercontent.com` without any auth header when unauthenticated.
    public func fetchFileText(
        owner: String,
        repo: String,
        commitSHA: String,
        path: String,
        blobSHA: String?,
        token: String? = nil
    ) async throws -> String {
        let normalizedToken = normalizedTokenString(token)
        if let normalizedToken, let blobSHA, !blobSHA.isEmpty {
            let ownerEnc = encodeSegment(owner)
            let repoEnc = encodeSegment(repo)
            let (blob, _): (GHBlobResponse, Int?) = try await apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/git/blobs/\(encodeSegment(blobSHA))",
                owner: owner,
                repo: repo,
                token: normalizedToken
            )
            let cleaned = blob.content.replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            guard let decoded = Data(base64Encoded: cleaned) else {
                throw GitHubClientError.decodingFailed("Invalid base64 blob content for \(path)")
            }
            return String(decoding: decoded, as: UTF8.self)
        }

        let encodedPath = path
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { encodeSegment(String($0)) }
            .joined(separator: "/")
        let rawURLString = "https://\(Self.rawHost)/\(encodeSegment(owner))/\(encodeSegment(repo))/\(encodeSegment(commitSHA))/\(encodedPath)"
        guard let url = URL(string: rawURLString),
              url.scheme == "https",
              url.host == Self.rawHost
        else {
            throw GitHubClientError.disallowedHost(rawURLString)
        }

        // Security rule: NEVER attach Authorization header to raw.githubusercontent.com.
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            throw GitHubClientError.httpError(status: response.statusCode, path: path)
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - PR Markdown Patches & PR Comment Guide

    /// Best-effort fetch of whole-PR markdown diffs (`pulls/N/files`, up to 3 pages of 100 files).
    public func fetchPullMarkdownPatches(
        owner: String,
        repo: String,
        pullNumber: Int,
        token: String? = nil
    ) async -> [String: String] {
        let ownerEnc = encodeSegment(owner)
        let repoEnc = encodeSegment(repo)
        var patches: [String: String] = [:]
        do {
            for page in 1...3 {
                let (files, _): ([GHCommitFile], Int?) = try await apiJSON(
                    path: "/repos/\(ownerEnc)/\(repoEnc)/pulls/\(pullNumber)/files?per_page=100&page=\(page)",
                    owner: owner,
                    repo: repo,
                    token: token
                )
                for f in files where Parse.isMarkdownPath(f.filename) {
                    if let patch = f.patch, !patch.isEmpty {
                        patches[f.filename] = patch
                    }
                }
                if files.count < 100 { break }
            }
        } catch {
            // Best-effort: per-commit patches still work if this endpoint fails.
        }
        return patches
    }

    /// Best-effort fetch of the newest PR comment carrying `<!-- codemap-guide -->`.
    public func fetchPullGuide(
        owner: String,
        repo: String,
        pullNumber: Int,
        token: String? = nil
    ) async -> GitHubPullGuide? {
        let ownerEnc = encodeSegment(owner)
        let repoEnc = encodeSegment(repo)
        do {
            let (comments, _): ([GHIssueComment], Int?) = try await apiJSON(
                path: "/repos/\(ownerEnc)/\(repoEnc)/issues/\(pullNumber)/comments?per_page=100",
                owner: owner,
                repo: repo,
                token: token
            )
            for comment in comments.reversed() {
                if let body = comment.body,
                   let yaml = GuideParser.extractFromPRComment(body)
                {
                    return GitHubPullGuide(
                        rawYAML: yaml,
                        author: comment.user?.login ?? "unknown"
                    )
                }
            }
        } catch {
            // Non-fatal: the PR still loads without a comment guide.
        }
        return nil
    }

    // MARK: - Internal API Plumbing

    private func apiJSON<T: Decodable>(
        path: String,
        owner: String,
        repo: String,
        token: String?
    ) async throws -> (T, Int?) {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: "https://\(Self.apiHost)\(normalizedPath)"),
              url.scheme == "https",
              url.host == Self.apiHost
        else {
            throw GitHubClientError.disallowedHost(normalizedPath)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("CodeMap-macOS/2.0", forHTTPHeaderField: "User-Agent")

        let cleanToken = normalizedTokenString(token)
        if let cleanToken {
            request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await transport.data(for: request)
        let remaining = response.value(forHTTPHeaderField: "x-ratelimit-remaining").flatMap(Int.init)

        if (200..<300).contains(response.statusCode) {
            do {
                let decoded = try JSONDecoder().decode(T.self, from: data)
                return (decoded, remaining)
            } catch {
                throw GitHubClientError.decodingFailed(error.localizedDescription)
            }
        }

        if (response.statusCode == 403 || response.statusCode == 429) && remaining == 0 {
            let resetString: String?
            if let resetEpoch = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init) {
                let date = Date(timeIntervalSince1970: resetEpoch)
                let fmt = DateFormatter()
                fmt.timeStyle = .short
                fmt.dateStyle = .none
                resetString = fmt.string(from: date)
            } else {
                resetString = nil
            }
            throw GitHubClientError.rateLimited(resetTime: resetString)
        }
        if response.statusCode == 404 {
            throw GitHubClientError.notFound(owner: owner, repo: repo, hasToken: cleanToken != nil)
        }
        if response.statusCode == 401 {
            throw GitHubClientError.unauthorized
        }
        throw GitHubClientError.httpError(status: response.statusCode, path: normalizedPath)
    }

    private func normalizedTokenString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func encodeSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    private func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?+#%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func textPriority(_ entry: BlobEntry) -> Int64 {
        if entry.path.hasPrefix("\(GuideParser.guideDirectory)/") {
            return Int64(entry.size)
        }
        let lang = Parse.langOf(path: entry.path)
        let tier: Int64
        if Parse.parsesSymbols(lang: lang) {
            tier = 1
        } else if lang == "text" {
            tier = 4
        } else {
            tier = 2
        }
        return tier * 10_000_000 + Int64(entry.size)
    }

    private static func toCommitRecord(_ raw: GHListedCommit) -> CommitRecord {
        let firstLine = raw.commit.message
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
        return CommitRecord(
            sha: raw.sha,
            short: String(raw.sha.prefix(7)),
            author: raw.commit.author?.name ?? raw.author?.login ?? "unknown",
            date: raw.commit.author?.date ?? "",
            subject: firstLine,
            files: []
        )
    }

    private static func toCommitFileRecord(_ f: GHCommitFile) -> CommitFileRecord {
        let rawPatch = f.patch ?? ""
        let lines = rawPatch.split(separator: "\n", omittingEmptySubsequences: false)
        let isTruncated = lines.count > Parse.maxPatchLines
        let patchBody = lines.prefix(Parse.maxPatchLines).joined(separator: "\n")
        return CommitFileRecord(
            path: f.filename,
            old: f.status == "renamed" ? f.previous_filename : nil,
            add: f.additions ?? 0,
            del: f.deletions ?? 0,
            status: f.status,
            patch: patchBody,
            truncated: isTruncated
        )
    }

    private static func concurrentMap<Input: Sendable, Output: Sendable>(
        items: [Input],
        maxConcurrent: Int,
        transform: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrent, items.count))
        var results = [Output?](repeating: nil, count: items.count)

        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var nextIndex = 0
            for _ in 0..<limit {
                let idx = nextIndex
                nextIndex += 1
                let item = items[idx]
                group.addTask {
                    let output = try await transform(item)
                    return (idx, output)
                }
            }

            while let (idx, output) = try await group.next() {
                results[idx] = output
                if nextIndex < items.count {
                    let submitIdx = nextIndex
                    nextIndex += 1
                    let item = items[submitIdx]
                    group.addTask {
                        let out = try await transform(item)
                        return (submitIdx, out)
                    }
                }
            }
        }

        return results.compactMap { $0 }
    }
}

// MARK: - Private JSON DTOs & Concurrency Helpers

private struct BlobEntry: Sendable {
    let path: String
    let size: Int
    let sha: String
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private struct GHRepoMeta: Decodable {
    let default_branch: String?
}

private struct GHUser: Decodable {
    let login: String?
}

private struct GHOpenPull: Decodable {
    let number: Int
    let title: String
    let user: GHUser?
    let draft: Bool?
    let updated_at: String?
}

private struct GHPullRef: Decodable {
    let ref: String?
    let label: String?
}

private struct GHPullDetail: Decodable {
    let number: Int
    let title: String
    let state: String?
    let merged: Bool?
    let base: GHPullRef?
    let head: GHPullRef?
}

private struct GHCommitAuthor: Decodable {
    let name: String?
    let date: String?
}

private struct GHCommitPayload: Decodable {
    let message: String
    let author: GHCommitAuthor?
}

private struct GHListedCommit: Decodable {
    let sha: String
    let commit: GHCommitPayload
    let author: GHUser?
}

private struct GHCommitFile: Decodable {
    let filename: String
    let previous_filename: String?
    let additions: Int?
    let deletions: Int?
    let status: String?
    let patch: String?
}

private struct GHCommitDetail: Decodable {
    let files: [GHCommitFile]?
}

private struct GHTreeNode: Decodable {
    let path: String
    let type: String
    let size: Int?
    let sha: String?
}

private struct GHTreeResponse: Decodable {
    let tree: [GHTreeNode]
    let truncated: Bool?
}

private struct GHBlobResponse: Decodable {
    let content: String
}

private struct GHIssueComment: Decodable {
    let body: String?
    let user: GHUser?
}
