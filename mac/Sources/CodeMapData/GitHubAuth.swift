import Foundation
import Security

/// Active authentication source for GitHub API requests.
public enum GitHubAuthSource: String, Sendable, Equatable, Hashable {
    case none
    case keychain
    case ghCLI
}

public enum GitHubAuthError: Error, Sendable, LocalizedError, Equatable {
    case emptyToken
    case keychainError(OSStatus)
    case ghNotInstalled
    case ghTokenUnavailable

    public var errorDescription: String? {
        switch self {
        case .emptyToken:
            return "GitHub token cannot be empty."
        case .keychainError(let status):
            return "macOS Keychain operation failed (status \(status))."
        case .ghNotInstalled:
            return "GitHub CLI (`gh`) was not found on this Mac."
        case .ghTokenUnavailable:
            return "`gh auth token` did not return a token. Run `gh auth login` in Terminal."
        }
    }
}

/// Stores and retrieves a GitHub personal access token strictly in the macOS Keychain.
/// Never logs tokens and never writes tokens to UserDefaults or disk.
public struct GitHubKeychainStore: Sendable {
    public let service: String
    public let account: String

    public init(
        service: String = "com.joellithgow.codemap.github",
        account: String = "personal-access-token"
    ) {
        self.service = service
        self.account = account
    }

    public func saveToken(_ rawToken: String) throws {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw GitHubAuthError.emptyToken
        }
        let data = Data(token.utf8)

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        // Delete any existing entry first, then insert cleanly.
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw GitHubAuthError.keychainError(status)
        }
    }

    public func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func hasStoredToken() -> Bool {
        loadToken() != nil
    }

    public func deleteToken() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GitHubAuthError.keychainError(status)
        }
    }
}

/// Optional on-demand token lookup via the GitHub CLI (`gh auth token`).
/// Always invokes `gh` directly via `Process` with explicit argument arrays — never a shell.
/// Tokens retrieved from `gh` remain in memory only and are never logged or persisted.
public struct GitHubCLITokenLookup: Sendable {
    public let explicitExecutablePath: String?

    public init(executablePath: String? = nil) {
        self.explicitExecutablePath = executablePath
    }

    public func locateExecutable() -> String? {
        let fm = FileManager.default
        if let explicitExecutablePath {
            return fm.isExecutableFile(atPath: explicitExecutablePath) ? explicitExecutablePath : nil
        }

        var candidates = [
            "/opt/homebrew/bin/gh",
            "/usr/local/bin/gh",
            "/usr/bin/gh",
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
                let candidate = URL(fileURLWithPath: dir, isDirectory: true)
                    .appendingPathComponent("gh")
                    .path
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public func fetchToken() async throws -> String {
        guard let ghPath = locateExecutable() else {
            throw GitHubAuthError.ghNotInstalled
        }

        let executableURL = URL(fileURLWithPath: ghPath)
        return try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.joellithgow.codemap.ghauth", qos: .userInitiated)
            queue.async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = ["auth", "token"]
                process.standardInput = FileHandle.nullDevice

                var env = ProcessInfo.processInfo.environment
                env["GH_PROMPT_DISABLED"] = "1"
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: GitHubAuthError.ghTokenUnavailable)
                    return
                }

                // Drain both pipes before waitUntilExit to avoid deadlocks.
                final class DataBox: @unchecked Sendable {
                    var data = Data()
                }
                let outBox = DataBox()
                let group = DispatchGroup()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()

                guard process.terminationStatus == 0 else {
                    continuation.resume(throwing: GitHubAuthError.ghTokenUnavailable)
                    return
                }

                let token = String(decoding: outBox.data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else {
                    continuation.resume(throwing: GitHubAuthError.ghTokenUnavailable)
                    return
                }
                continuation.resume(returning: token)
            }
        }
    }
}
