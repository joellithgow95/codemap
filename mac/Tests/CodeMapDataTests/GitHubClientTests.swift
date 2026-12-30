import CodeMapCore
import CodeMapData
import Foundation
import Testing

/// Deterministic in-memory mock transport for offline `GitHubClient` tests.
private final class MockGitHubTransport: GitHubHTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], Data)

    private let lock = NSLock()
    private let handler: Handler
    private(set) var recordedRequests: [URLRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock {
            recordedRequests.append(request)
        }

        let (status, headers, body) = try handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, response)
    }
}

@Suite("GitHubClient & GitHubAuth")
struct GitHubClientTests {
    @Test("Parses GitHub repo specs (short, @ref, #pr, HTTPS, SSH) and rejects invalid input")
    func parseRepoSpecs() throws {
        let plain = try GitHubRepoSpec.parse("joellithgow95/codemap")
        #expect(plain == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: nil, pull: nil))

        let withRef = try GitHubRepoSpec.parse("joellithgow95/codemap@feat/v2")
        #expect(withRef == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: "feat/v2", pull: nil))

        let withPR = try GitHubRepoSpec.parse("joellithgow95/codemap#31")
        #expect(withPR == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: nil, pull: 31))

        let httpsPR = try GitHubRepoSpec.parse("https://github.com/joellithgow95/codemap/pull/42/")
        #expect(httpsPR == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: nil, pull: 42))

        let httpsTree = try GitHubRepoSpec.parse("https://github.com/joellithgow95/codemap/tree/main")
        #expect(httpsTree == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: "main", pull: nil))

        let ssh = try GitHubRepoSpec.parse("git@github.com:joellithgow95/codemap.git")
        #expect(ssh == GitHubRepoSpec(owner: "joellithgow95", repo: "codemap", ref: nil, pull: nil))

        #expect(throws: GitHubClientError.self) {
            _ = try GitHubRepoSpec.parse("not a valid repo spec")
        }
    }

    @Test("Loads a pull request with commits, whole-PR markdown patches, PR comment guide, and lazy text fetch")
    func loadPullRequestEndToEnd() async throws {
        let readmeText = "# Spec\n\nUpdated line.\n"
        let swiftText = "import Foundation\npublic struct Runner { func go() {} }\n"
        let sha1 = "1111111111111111111111111111111111111111"
        let sha2 = "2222222222222222222222222222222222222222"
        let longPatch = (1...170).map { "+line \($0)" }.joined(separator: "\n")

        let prCommentOlder = """
        <!-- codemap-guide -->
        ```yaml
        version: 1
        title: Old Guide
        steps:
          - title: Old Step
            focus: [README.md]
        ```
        """
        let prCommentNewer = """
        Walkthrough for reviewers:
        <!-- codemap-guide -->
        ```yaml
        version: 1
        title: PR Review Guide
        steps:
          - title: Spec update
            view: graph
            focus: [README.md, src/Runner.swift#Runner]
            note: Plain text review note.
        ```
        """

        let transport = MockGitHubTransport { request in
            let url = request.url!
            let path = url.path
            let query = url.query ?? ""

            if url.host == "raw.githubusercontent.com" {
                // Security invariant: raw host MUST NEVER receive an Authorization header.
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                if path.hasSuffix("/README.md") {
                    return (200, [:], Data(readmeText.utf8))
                }
                if path.hasSuffix("/src/Runner.swift") {
                    return (200, [:], Data(swiftText.utf8))
                }
                return (404, [:], Data())
            }

            let headers = ["x-ratelimit-remaining": "4999"]
            switch (path, query) {
            case ("/repos/acme/demo", _):
                return (200, headers, Data(#"{"default_branch":"main"}"#.utf8))

            case ("/repos/acme/demo/pulls/12", _):
                let json = """
                {
                  "number": 12,
                  "title": "Add Runner",
                  "state": "open",
                  "merged": false,
                  "base": { "ref": "main" },
                  "head": { "label": "acme:feat/runner" }
                }
                """
                return (200, headers, Data(json.utf8))

            case ("/repos/acme/demo/pulls/12/commits", _):
                // GitHub returns PR commits oldest-first.
                let json = """
                [
                  {
                    "sha": "\(sha1)",
                    "commit": { "message": "First PR commit\\nbody", "author": { "name": "Alice", "date": "2026-01-01T10:00:00Z" } }
                  },
                  {
                    "sha": "\(sha2)",
                    "commit": { "message": "Second PR commit", "author": { "name": "Bob", "date": "2026-01-02T10:00:00Z" } }
                  }
                ]
                """
                return (200, headers, Data(json.utf8))

            case ("/repos/acme/demo/pulls/12/files", _):
                let json = """
                [
                  { "filename": "README.md", "additions": 2, "deletions": 1, "status": "modified", "patch": "@@ -1 +1,2 @@\\n-Old\\n+Updated line." },
                  { "filename": "src/Runner.swift", "additions": 2, "deletions": 0, "status": "added", "patch": "@@ -0,0 +1,2 @@\\n+struct Runner {}" }
                ]
                """
                return (200, headers, Data(json.utf8))

            case ("/repos/acme/demo/issues/12/comments", _):
                let encoder = JSONEncoder()
                struct CommentDTO: Encodable {
                    struct UserDTO: Encodable { let login: String }
                    let body: String
                    let user: UserDTO
                }
                let payload = try encoder.encode([
                    CommentDTO(body: "Regular discussion comment", user: .init(login: "carol")),
                    CommentDTO(body: prCommentOlder, user: .init(login: "alice")),
                    CommentDTO(body: prCommentNewer, user: .init(login: "bob-reviewer")),
                ])
                return (200, headers, payload)

            case ("/repos/acme/demo/git/trees/\(sha2)", _):
                let json = """
                {
                  "truncated": false,
                  "tree": [
                    { "path": "README.md", "type": "blob", "size": \(readmeText.utf8.count), "sha": "blob-readme" },
                    { "path": "src/Runner.swift", "type": "blob", "size": \(swiftText.utf8.count), "sha": "blob-runner" },
                    { "path": "assets/logo.png", "type": "blob", "size": 4096, "sha": "blob-png" }
                  ]
                }
                """
                return (200, headers, Data(json.utf8))

            case ("/repos/acme/demo/commits/\(sha1)", _):
                let encoder = JSONEncoder()
                struct FileDTO: Encodable {
                    let filename: String
                    let previous_filename: String?
                    let additions: Int
                    let deletions: Int
                    let status: String
                    let patch: String
                }
                struct DetailDTO: Encodable { let files: [FileDTO] }
                let payload = try encoder.encode(DetailDTO(files: [
                    FileDTO(
                        filename: "src/Runner.swift",
                        previous_filename: "src/OldRunner.swift",
                        additions: 170,
                        deletions: 0,
                        status: "renamed",
                        patch: longPatch
                    ),
                ]))
                return (200, headers, payload)

            case ("/repos/acme/demo/commits/\(sha2)", _):
                let json = """
                {
                  "files": [
                    { "filename": "README.md", "additions": 1, "deletions": 1, "status": "modified", "patch": "@@ -1 +1 @@\\n-old\\n+new" }
                  ]
                }
                """
                return (200, headers, Data(json.utf8))

            default:
                return (404, headers, Data())
            }
        }

        let client = GitHubClient(transport: transport)
        let spec = try GitHubRepoSpec.parse("acme/demo#12")
        let result = try await client.loadRepository(spec: spec, token: nil, commitLimit: 50)

        // Document metadata & pull metadata
        #expect(result.document.source == "github")
        #expect(result.document.owner == "acme")
        #expect(result.document.repo == "demo")
        #expect(result.document.branch == "PR #12")
        #expect(result.document.head == String(sha2.prefix(7)))
        #expect(result.rateLimitRemaining == 4999)

        let pull = try #require(result.document.pull)
        #expect(pull.number == 12)
        #expect(pull.title == "Add Runner")
        #expect(pull.state == "open")
        #expect(pull.head == "acme:feat/runner")
        #expect(pull.base == "main")
        // Whole-PR patches include markdown only (README.md, not src/Runner.swift).
        #expect(pull.patches?["README.md"]?.contains("+Updated line.") == true)
        #expect(pull.patches?["src/Runner.swift"] == nil)

        // Commits ordered oldest-first, patch truncation & rename preserved.
        #expect(result.document.commits.count == 2)
        #expect(result.document.commits[0].sha == sha1)
        #expect(result.document.commits[0].subject == "First PR commit")
        #expect(result.document.commits[0].files[0].old == "src/OldRunner.swift")
        #expect(result.document.commits[0].files[0].truncated == true)
        #expect(result.document.commits[1].sha == sha2)

        // Files: symbols extracted, binary detected, status clean, remote == true.
        let byPath = Dictionary(uniqueKeysWithValues: result.document.files.map { ($0.path, $0) })
        let runner = try #require(byPath["src/Runner.swift"])
        #expect(runner.lang == "swift")
        #expect(runner.remote == true)
        #expect(runner.status == "clean")
        #expect(runner.symbols.contains { $0.name == "Runner" && $0.kind == "struct" })

        let png = try #require(byPath["assets/logo.png"])
        #expect(png.binary == true)
        #expect(png.text == nil)

        // PR comment guide: newest comment wins and parses cleanly with author attribution.
        let prGuide = try #require(result.pullGuide)
        #expect(prGuide.author == "bob-reviewer")
        #expect(result.guides.count == 1)
        #expect(result.guides[0].isPRComment == true)
        #expect(result.guides[0].author == "bob-reviewer")
        let parsedGuide = GuideParser.parse(result.guides[0].rawYAML)
        #expect(parsedGuide.errors.isEmpty)
        #expect(parsedGuide.guide?.title == "PR Review Guide")
        #expect(parsedGuide.guide?.steps.first?.view == .graph)
    }

    @Test("Authenticated blob fetch sends Bearer token only to api.github.com and decodes base64")
    func authenticatedBlobFetchAndErrors() async throws {
        let secret = "ghp_super_secret_test_token_12345"
        let encoded = Data("print('hello')\n".utf8).base64EncodedString()

        let transport = MockGitHubTransport { request in
            let url = request.url!
            if url.path.contains("/git/blobs/abc") {
                #expect(url.host == "api.github.com")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)")
                return (200, [:], Data(#"{"content":"\#(encoded)\n"}"#.utf8))
            }
            if url.path.contains("rate-limited") {
                return (403, ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1767225600"], Data())
            }
            if url.path.contains("unauth") {
                return (401, [:], Data())
            }
            if url.path.contains("/repos/acme/private/pulls") {
                let json = """
                [
                  { "number": 7, "title": "Fix bug", "user": { "login": "joel" }, "draft": true, "updated_at": "2026-01-05T00:00:00Z" }
                ]
                """
                return (200, [:], Data(json.utf8))
            }
            return (404, [:], Data())
        }

        let client = GitHubClient(transport: transport)
        let text = try await client.fetchFileText(
            owner: "acme",
            repo: "private",
            commitSHA: "deadbeef",
            path: "app.py",
            blobSHA: "abc",
            token: secret
        )
        #expect(text == "print('hello')\n")

        let pulls = try await client.listPulls(
            spec: GitHubRepoSpec(owner: "acme", repo: "private"),
            token: secret
        )
        #expect(pulls.count == 1)
        #expect(pulls[0].number == 7)
        #expect(pulls[0].draft == true)
        #expect(pulls[0].author == "joel")

        // Verify error mapping
        await #expect(throws: GitHubClientError.unauthorized) {
            _ = try await client.listPulls(spec: GitHubRepoSpec(owner: "acme", repo: "unauth"), token: secret)
        }
        await #expect(throws: GitHubClientError.notFound(owner: "acme", repo: "missing", hasToken: false)) {
            _ = try await client.listPulls(spec: GitHubRepoSpec(owner: "acme", repo: "missing"), token: nil)
        }
        do {
            _ = try await client.listPulls(spec: GitHubRepoSpec(owner: "acme", repo: "rate-limited"), token: nil)
            Issue.record("Expected rateLimited error")
        } catch let err as GitHubClientError {
            if case .rateLimited = err {
                // expected
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // Context description never contains any secret token
        let ctx = GitHubLoadContext(owner: "acme", repo: "private", commitSHA: "deadbeef1234", authenticated: true)
        #expect(!ctx.description.contains(secret))
        #expect(ctx.description.contains("auth=true"))
    }

    @Test("GitHubCLITokenLookup runs explicit Process arguments without shell")
    func ghCLILookupDirectProcess() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codemap-gh-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeGH = tempDir.appendingPathComponent("gh")
        let script = """
        #!/bin/sh
        if [ "$1" = "auth" ] && [ "$2" = "token" ]; then
          echo "gho_mock_cli_token"
          exit 0
        fi
        exit 1
        """
        try Data(script.utf8).write(to: fakeGH)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGH.path)

        let lookup = GitHubCLITokenLookup(executablePath: fakeGH.path)
        let token = try await lookup.fetchToken()
        #expect(token == "gho_mock_cli_token")

        let missingLookup = GitHubCLITokenLookup(executablePath: tempDir.appendingPathComponent("missing-gh").path)
        await #expect(throws: GitHubAuthError.ghNotInstalled) {
            _ = try await missingLookup.fetchToken()
        }
    }
}
