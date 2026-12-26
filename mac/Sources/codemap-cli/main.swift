import Foundation

private let appVersion = "0.1.0"

private func writeStderr(_ message: String) {
    FileHandle.standardError.write(Data(message.utf8))
}

private func printUsage() {
    let text = """
    Usage: codemap [path]

    Open a local directory in CodeMap.app.

    Arguments:
      path        Directory to open (defaults to the current directory)

    Options:
      -h, --help  Show this help message
      --version   Show version information
    """
    print(text)
}

private func parseTargetPath(from arguments: [String]) -> String {
    var positional: [String] = []
    var literalMode = false

    for arg in arguments {
        if literalMode {
            positional.append(arg)
            continue
        }
        switch arg {
        case "--":
            literalMode = true
        case "-h", "--help":
            printUsage()
            exit(0)
        case "--version":
            print("codemap \(appVersion)")
            exit(0)
        default:
            if arg.hasPrefix("-") && arg != "-" {
                writeStderr("codemap: unknown option: \(arg)\nTry 'codemap --help' for usage.\n")
                exit(2)
            }
            positional.append(arg)
        }
    }

    if positional.count > 1 {
        writeStderr("codemap: expected at most one directory path\nTry 'codemap --help' for usage.\n")
        exit(2)
    }

    return positional.first ?? "."
}

private func resolveDirectoryURL(_ rawPath: String) -> URL {
    let expanded = NSString(string: rawPath).expandingTildeInPath
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let url = URL(fileURLWithPath: expanded, relativeTo: cwd).standardizedFileURL

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
        writeStderr("codemap: path does not exist: \(url.path)\n")
        exit(1)
    }
    guard isDirectory.boolValue else {
        writeStderr("codemap: not a directory: \(url.path)\n")
        exit(1)
    }
    return url
}

private func makeOpenURL(for directory: URL) -> URL {
    var components = URLComponents()
    components.scheme = "codemap"
    components.host = "open"
    components.queryItems = [URLQueryItem(name: "path", value: directory.path)]
    guard let url = components.url else {
        writeStderr("codemap: could not encode path: \(directory.path)\n")
        exit(1)
    }
    return url
}

private func locateAppBundle() -> URL? {
    let fm = FileManager.default
    var candidates: [URL] = [
        fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/CodeMap.app"),
        URL(fileURLWithPath: "/Applications/CodeMap.app"),
    ]

    if let executablePath = CommandLine.arguments.first {
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let execURL = URL(fileURLWithPath: executablePath, relativeTo: cwd)
            .resolvingSymlinksInPath()
            .standardizedFileURL

        // Running from inside CodeMap.app/Contents/MacOS/codemap.
        let enclosingBundle = execURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if enclosingBundle.pathExtension == "app" {
            candidates.append(enclosingBundle)
        }

        // Running from a SwiftPM checkout (e.g. mac/.build/<triple>/release/codemap).
        var ancestor = execURL.deletingLastPathComponent()
        for _ in 0..<5 {
            candidates.append(ancestor.appendingPathComponent("build/CodeMap.app"))
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
    }

    for candidate in candidates {
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
            return candidate
        }
    }
    return nil
}

let rawPath = parseTargetPath(from: Array(CommandLine.arguments.dropFirst()))
let directoryURL = resolveDirectoryURL(rawPath)
let openURL = makeOpenURL(for: directoryURL)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
if let appBundle = locateAppBundle() {
    process.arguments = ["-a", appBundle.path, openURL.absoluteString]
} else {
    process.arguments = [openURL.absoluteString]
}

do {
    try process.run()
    process.waitUntilExit()
} catch {
    writeStderr("codemap: failed to launch CodeMap.app: \(error.localizedDescription)\n")
    exit(1)
}

if process.terminationStatus != 0 {
    writeStderr("codemap: /usr/bin/open exited with status \(process.terminationStatus)\n")
    exit(process.terminationStatus)
}
