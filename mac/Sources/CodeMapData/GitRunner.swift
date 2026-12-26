import Foundation

public struct GitOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        String(decoding: stderr, as: UTF8.self)
    }
}

public enum GitRunnerError: Error, Sendable, LocalizedError, Equatable {
    case executableNotFound(String)
    case failed(arguments: [String], exitCode: Int32, stderr: String)
    case notAGitRepository(URL)

    public var errorDescription: String? {
        switch self {
        case .executableNotFound(let path):
            return "git executable not found at \(path)"
        case .failed(let args, let code, let stderr):
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "git \(args.joined(separator: " ")) failed with exit code \(code)\(msg.isEmpty ? "" : ": \(msg)")"
        case .notAGitRepository(let url):
            return "\(url.path) is not a git repository"
        }
    }
}

/// Safe async subprocess wrapper for `/usr/bin/git`.
/// Always invokes `Process` with an explicit `arguments: [String]` array — never a shell.
public struct GitRunner: Sendable {
    public let gitPath: String

    public init(gitPath: String = "/usr/bin/git") {
        self.gitPath = gitPath
    }

    public func run(in directory: URL, arguments: [String]) async throws -> GitOutput {
        guard FileManager.default.isExecutableFile(atPath: gitPath) else {
            throw GitRunnerError.executableNotFound(gitPath)
        }

        let executableURL = URL(fileURLWithPath: gitPath)
        return try await withCheckedThrowingContinuation { continuation in
            let workQueue = DispatchQueue(label: "com.joellithgow.codemap.gitrunner", qos: .userInitiated, attributes: .concurrent)
            workQueue.async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments
                process.currentDirectoryURL = directory
                process.standardInput = FileHandle.nullDevice

                var env = ProcessInfo.processInfo.environment
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["LC_ALL"] = "C"
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // Drain stdout and stderr concurrently before waitUntilExit() to prevent pipe buffer deadlocks.
                final class DataBox: @unchecked Sendable {
                    var data = Data()
                }
                let outBox = DataBox()
                let errBox = DataBox()
                let group = DispatchGroup()

                group.enter()
                workQueue.async {
                    outBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                workQueue.async {
                    errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()

                continuation.resume(
                    returning: GitOutput(
                        exitCode: process.terminationStatus,
                        stdout: outBox.data,
                        stderr: errBox.data
                    )
                )
            }
        }
    }

    public func runChecked(in directory: URL, arguments: [String]) async throws -> GitOutput {
        let output = try await run(in: directory, arguments: arguments)
        guard output.exitCode == 0 else {
            throw GitRunnerError.failed(
                arguments: arguments,
                exitCode: output.exitCode,
                stderr: output.stderrString
            )
        }
        return output
    }

    public func runString(in directory: URL, arguments: [String]) async throws -> String {
        try await runChecked(in: directory, arguments: arguments).stdoutString
    }
}
