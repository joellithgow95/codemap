import Foundation

// MARK: - Map Document Schema

public struct MapDocument: Codable, Sendable, Equatable {
    public var repo: String
    public var head: String
    public var branch: String
    public var generated: String
    public var source: String?
    public var owner: String?
    public var truncated: Bool?
    public var treeTruncated: Bool?
    public var pull: PullRequestMetadata?
    public var commits: [CommitRecord]
    public var files: [FileRecord]

    public init(
        repo: String,
        head: String,
        branch: String,
        generated: String,
        source: String? = nil,
        owner: String? = nil,
        truncated: Bool? = nil,
        treeTruncated: Bool? = nil,
        pull: PullRequestMetadata? = nil,
        commits: [CommitRecord] = [],
        files: [FileRecord] = []
    ) {
        self.repo = repo
        self.head = head
        self.branch = branch
        self.generated = generated
        self.source = source
        self.owner = owner
        self.truncated = truncated
        self.treeTruncated = treeTruncated
        self.pull = pull
        self.commits = commits
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case repo, head, branch, generated, source, owner, truncated, treeTruncated, pull, commits, files
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.repo = try c.decodeIfPresent(String.self, forKey: .repo) ?? ""
        self.head = try c.decodeIfPresent(String.self, forKey: .head) ?? ""
        self.branch = try c.decodeIfPresent(String.self, forKey: .branch) ?? ""
        self.generated = try c.decodeIfPresent(String.self, forKey: .generated) ?? ""
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.owner = try c.decodeIfPresent(String.self, forKey: .owner)
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated)
        self.treeTruncated = try c.decodeIfPresent(Bool.self, forKey: .treeTruncated)
        self.pull = try c.decodeIfPresent(PullRequestMetadata.self, forKey: .pull)
        self.commits = try c.decodeIfPresent([CommitRecord].self, forKey: .commits) ?? []
        self.files = try c.decodeIfPresent([FileRecord].self, forKey: .files) ?? []
    }
}

public struct PullRequestMetadata: Codable, Sendable, Equatable, Hashable {
    public var number: Int
    public var title: String
    public var state: String?
    public var head: String?
    public var base: String?
    public var patches: [String: String]?

    public init(
        number: Int,
        title: String,
        state: String? = nil,
        head: String? = nil,
        base: String? = nil,
        patches: [String: String]? = nil
    ) {
        self.number = number
        self.title = title
        self.state = state
        self.head = head
        self.base = base
        self.patches = patches
    }
}

public struct CommitRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var sha: String
    public var short: String
    public var author: String
    public var date: String
    public var subject: String
    public var files: [CommitFileRecord]

    public var id: String { sha }

    public init(
        sha: String,
        short: String,
        author: String,
        date: String,
        subject: String,
        files: [CommitFileRecord] = []
    ) {
        self.sha = sha
        self.short = short
        self.author = author
        self.date = date
        self.subject = subject
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case sha, short, author, date, subject, files
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let sha = try c.decode(String.self, forKey: .sha)
        self.sha = sha
        self.short = try c.decodeIfPresent(String.self, forKey: .short) ?? String(sha.prefix(7))
        self.author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
        self.subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
        self.files = try c.decodeIfPresent([CommitFileRecord].self, forKey: .files) ?? []
    }
}

public struct CommitFileRecord: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var old: String?
    public var add: Int
    public var del: Int
    public var status: String?
    public var patch: String?
    public var truncated: Bool?

    public init(
        path: String,
        old: String? = nil,
        add: Int = 0,
        del: Int = 0,
        status: String? = nil,
        patch: String? = nil,
        truncated: Bool? = nil
    ) {
        self.path = path
        self.old = old
        self.add = add
        self.del = del
        self.status = status
        self.patch = patch
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case path, old, add, del, status, patch, truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try c.decode(String.self, forKey: .path)
        self.old = try c.decodeIfPresent(String.self, forKey: .old)
        self.add = try c.decodeIfPresent(Int.self, forKey: .add) ?? 0
        self.del = try c.decodeIfPresent(Int.self, forKey: .del) ?? 0
        self.status = try c.decodeIfPresent(String.self, forKey: .status)
        self.patch = try c.decodeIfPresent(String.self, forKey: .patch)
        self.truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated)
    }
}

public struct SymbolRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var kind: String
    public var line: Int
    public var end: Int?
    public var parent: String?

    public var id: String {
        "\(parent ?? ""):\(kind):\(name):\(line)"
    }

    public init(
        name: String,
        kind: String,
        line: Int,
        end: Int? = nil,
        parent: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.line = line
        self.end = end
        self.parent = parent
    }

    private enum CodingKeys: String, CodingKey {
        case name, kind, line, end, parent
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let plainName = try? single.decode(String.self)
        {
            self.name = plainName
            self.kind = "symbol"
            self.line = 1
            self.end = nil
            self.parent = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decode(String.self, forKey: .name)
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "symbol"
        self.line = try c.decodeIfPresent(Int.self, forKey: .line) ?? 1
        self.end = try c.decodeIfPresent(Int.self, forKey: .end)
        self.parent = try c.decodeIfPresent(String.self, forKey: .parent)
    }
}

public struct FileRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var path: String
    public var lang: String
    public var loc: Int
    public var bytes: Int
    public var text: String?
    public var symbols: [SymbolRecord]
    public var imports: [String]
    public var commits: [Int]
    public var added: Int
    public var deleted: Int
    public var authors: [String]
    public var tracked: Bool
    public var status: String
    public var dirtyLines: [Int]
    public var blame: [Int]
    public var sha: String?
    public var binary: Bool?
    public var remote: Bool?

    public var id: String { path }

    public init(
        path: String,
        lang: String,
        loc: Int,
        bytes: Int,
        text: String? = nil,
        symbols: [SymbolRecord] = [],
        imports: [String] = [],
        commits: [Int] = [],
        added: Int = 0,
        deleted: Int = 0,
        authors: [String] = [],
        tracked: Bool = true,
        status: String = "clean",
        dirtyLines: [Int] = [],
        blame: [Int] = [],
        sha: String? = nil,
        binary: Bool? = nil,
        remote: Bool? = nil
    ) {
        self.path = path
        self.lang = lang
        self.loc = loc
        self.bytes = bytes
        self.text = text
        self.symbols = symbols
        self.imports = imports
        self.commits = commits
        self.added = added
        self.deleted = deleted
        self.authors = authors
        self.tracked = tracked
        self.status = status
        self.dirtyLines = dirtyLines
        self.blame = blame
        self.sha = sha
        self.binary = binary
        self.remote = remote
    }

    private enum CodingKeys: String, CodingKey {
        case path, lang, loc, bytes, text, symbols, imports, commits, added, deleted
        case authors, tracked, status, dirtyLines, blame, sha, binary, remote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try c.decode(String.self, forKey: .path)
        self.lang = try c.decodeIfPresent(String.self, forKey: .lang) ?? "text"
        self.loc = try c.decodeIfPresent(Int.self, forKey: .loc) ?? 0
        self.bytes = try c.decodeIfPresent(Int.self, forKey: .bytes) ?? 0
        self.text = try c.decodeIfPresent(String.self, forKey: .text)
        self.symbols = try c.decodeIfPresent([SymbolRecord].self, forKey: .symbols) ?? []
        self.imports = try c.decodeIfPresent([String].self, forKey: .imports) ?? []
        self.commits = try c.decodeIfPresent([Int].self, forKey: .commits) ?? []
        self.added = try c.decodeIfPresent(Int.self, forKey: .added) ?? 0
        self.deleted = try c.decodeIfPresent(Int.self, forKey: .deleted) ?? 0
        self.authors = try c.decodeIfPresent([String].self, forKey: .authors) ?? []
        self.tracked = try c.decodeIfPresent(Bool.self, forKey: .tracked) ?? true
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "clean"
        self.dirtyLines = try c.decodeIfPresent([Int].self, forKey: .dirtyLines) ?? []
        if let rawBlame = try c.decodeIfPresent([Int?].self, forKey: .blame) {
            self.blame = rawBlame.map { $0 ?? -1 }
        } else {
            self.blame = []
        }
        self.sha = try c.decodeIfPresent(String.self, forKey: .sha)
        self.binary = try c.decodeIfPresent(Bool.self, forKey: .binary)
        self.remote = try c.decodeIfPresent(Bool.self, forKey: .remote)
    }
}

// MARK: - Domain Vocabularies

public enum FileState: String, Codable, Sendable, CaseIterable, Hashable {
    case added
    case modified
    case deleted
    case untracked
    case staged
    case clean
    case gone
}

public enum CodeMapLens: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case change
    case language
    case churn
    case age
    case ownership
    case busFactor = "busfactor"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .change: return "CHANGE"
        case .language: return "LANGUAGE"
        case .churn: return "CHURN"
        case .age: return "AGE"
        case .ownership: return "OWNERSHIP"
        case .busFactor: return "BUS FACTOR"
        }
    }

    public var hint: String {
        switch self {
        case .change: return "what the selected commit touched"
        case .language: return "colour by language"
        case .churn: return "lines added + removed so far"
        case .age: return "how recently each file moved"
        case .ownership: return "primary author & offboarding simulation"
        case .busFactor: return "single-owner risk weighted by size & churn"
        }
    }
}

public enum CodeMapViewMode: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case city
    case graph
    case strata

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .city: return "CITY"
        case .graph: return "GRAPH"
        case .strata: return "STRATA"
        }
    }

    public var hint: String {
        switch self {
        case .city: return "files as towers, folders as districts"
        case .graph: return "import network in free space"
        case .strata: return "each tower built from its commits"
        }
    }
}

public enum CameraPreset: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case iso
    case top
    case front
    case side

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .iso: return "ISO"
        case .top: return "TOP"
        case .front: return "FRONT"
        case .side: return "SIDE"
        }
    }
}
