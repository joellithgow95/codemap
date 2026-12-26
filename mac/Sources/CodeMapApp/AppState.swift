import AppKit
import CodeMapCore
import CodeMapData
import CodeMapScene
import Foundation
import Observation
import SwiftUI

public struct ParsedGuideEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let parseResult: GuideParseResult
    public let validation: GuideValidationResult?

    public var guide: GuideDocument? { parseResult.guide }
    public var title: String { parseResult.guide?.title ?? name }
    public var stepCount: Int { parseResult.guide?.steps.count ?? 0 }
    public var isValid: Bool { parseResult.guide != nil && parseResult.errors.isEmpty }
    public var problemCount: Int {
        parseResult.errors.count + parseResult.warnings.count + (validation?.problems.count ?? 0)
    }

    public init(
        name: String,
        path: String,
        parseResult: GuideParseResult,
        validation: GuideValidationResult?
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.parseResult = parseResult
        self.validation = validation
    }
}

public enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case read
    case code
    case diff
    case history
    case symbols

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .read: return "Read"
        case .code: return "Code"
        case .diff: return "Diff"
        case .history: return "History"
        case .symbols: return "Symbols"
        }
    }
}

public struct RecentRepo: Identifiable, Equatable, Hashable, Sendable {
    public let url: URL
    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            return "~" + url.path.dropFirst(home.count)
        }
        return url.path
    }
}

@MainActor
@Observable
public final class AppState {
    private static let recentReposKey = "codemap.recentRepos"
    private static let schemeModeKey = "codemap.schemeMode"
    private static let maxRecentRepos = 10

    // MARK: - Loaded Repository State
    public var repoURL: URL?
    public var repoDisplayName: String = ""
    public var model: CodeMapModel?
    public var layout: CityLayout?
    public var guides: [ParsedGuideEntry] = []

    public var isLoading: Bool = false
    public var loadingMessage: String = ""
    public var errorMessage: String?

    // MARK: - Timeline & Playback
    public var commitIndex: Int = 0
    public var isPlaying: Bool = false

    // MARK: - View, Navigation & Inspector
    public var lens: CodeMapLens = .change
    public var focusPath: String = ""
    public var selectedPath: String?
    public var selectedLineTarget: Int?
    public var scrollLineTrigger: Int = 0
    public var inspectorTab: InspectorTab = .code
    public var searchQuery: String = ""
    public var isSearchPresented: Bool = false
    public var changedOnlyTree: Bool = true
    public var treeFilterQuery: String = ""

    // MARK: - Appearance
    public var schemeMode: ColorSchemeMode {
        didSet {
            UserDefaults.standard.set(schemeMode.rawValue, forKey: Self.schemeModeKey)
        }
    }
    public var systemColorScheme: ColorScheme = .light

    // MARK: - Camera
    public var cameraPreset: CameraPreset = .iso
    public var cameraResetTrigger: Int = 0
    public var frameSelectionTrigger: Int = 0

    // MARK: - Guides Playback
    public var activeGuideID: String?
    public var activeStepIndex: Int = 0
    private var activeGuideStates: [EffectiveGuideStepState] = []

    // MARK: - On-Demand Blame Cache
    public var blameCache: [String: [Int]] = [:]
    public var blameLoadingPaths: Set<String> = []

    // MARK: - Recent Repos
    public var recentRepos: [RecentRepo] = []

    // MARK: - Internal Tasks
    private var scanTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var blameTasks: [String: Task<Void, Never>] = [:]
    private var handledLaunchArgs = false

    public init() {
        if let raw = UserDefaults.standard.string(forKey: Self.schemeModeKey),
           let saved = ColorSchemeMode(rawValue: raw)
        {
            self.schemeMode = saved
        } else {
            self.schemeMode = .system
        }
        self.recentRepos = Self.loadRecentRepos()
    }

    // MARK: - Derived State

    public var resolvedScheme: ResolvedScheme {
        switch schemeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemColorScheme == .dark ? .dark : .light
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch schemeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public var isWorkingTree: Bool {
        guard let model else { return false }
        return commitIndex >= model.commitCount
    }

    public var currentCommit: CommitRecord? {
        guard let model, commitIndex >= 0, commitIndex < model.commitCount else { return nil }
        return model.commits[commitIndex]
    }

    public var selectedFile: ModelFile? {
        guard let selectedPath, let model else { return nil }
        return model.file(atPath: selectedPath)
    }

    public var isSelectedFileMarkdown: Bool {
        guard let file = selectedFile else { return false }
        let lower = file.path.lowercased()
        return file.lang == "markdown" || lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
    }

    public var availableInspectorTabs: [InspectorTab] {
        if isSelectedFileMarkdown {
            return [.read, .code, .diff, .history, .symbols]
        }
        return [.code, .diff, .history, .symbols]
    }

    public var activeGuideEntry: ParsedGuideEntry? {
        guard let activeGuideID else { return nil }
        return guides.first { $0.id == activeGuideID }
    }

    public var activeGuide: GuideDocument? {
        activeGuideEntry?.guide
    }

    public var activeEffectiveStep: EffectiveGuideStepState? {
        guard activeStepIndex >= 0, activeStepIndex < activeGuideStates.count else { return nil }
        return activeGuideStates[activeStepIndex]
    }

    public var activeStepResolvedAnchors: [ResolvedAnchor] {
        guard let validation = activeGuideEntry?.validation,
              activeStepIndex >= 0,
              activeStepIndex < validation.resolvedAnchorsByStep.count
        else {
            return []
        }
        return validation.resolvedAnchorsByStep[activeStepIndex]
    }

    public var activeStepWarnings: [String] {
        guard let entry = activeGuideEntry else { return [] }
        var warnings: [String] = []
        if activeStepIndex == 0 {
            warnings.append(contentsOf: entry.parseResult.warnings)
        }
        if let validation = entry.validation {
            for problem in validation.problems where problem.stepIndex == activeStepIndex {
                warnings.append(problem.message)
            }
        }
        return warnings
    }

    public var spotlightPaths: Set<String>? {
        guard let step = activeEffectiveStep, !step.focus.isEmpty else { return nil }
        return Set(step.focus.map(\.path))
    }

    public var sceneInput: CitySceneInput? {
        guard let model, let layout else { return nil }
        return CitySceneInput(
            model: model,
            layout: layout,
            commitIndex: commitIndex,
            lens: lens,
            focusPath: focusPath,
            selectedPath: selectedPath,
            spotlightPaths: spotlightPaths,
            scheme: resolvedScheme,
            cameraPreset: cameraPreset,
            cameraResetTrigger: cameraResetTrigger,
            frameSelectionTrigger: frameSelectionTrigger
        )
    }

    // MARK: - Repository Loading

    public func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Local Git Repository"
        panel.prompt = "Open Repository"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            openRepository(at: url)
        }
    }

    public func openRepository(at url: URL, preserveNavigation: Bool = false) {
        let standardized = url.standardizedFileURL
        stopPlayback()
        cancelAllBlameTasks()
        scanTask?.cancel()

        let previousFocus = preserveNavigation ? focusPath : ""
        let previousSelection = preserveNavigation ? selectedPath : nil

        isLoading = true
        loadingMessage = "Scanning \(standardized.lastPathComponent)…"
        errorMessage = nil

        scanTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let scanner = LocalGitScanner()
                    let scanResult = try await scanner.scan(
                        repositoryURL: standardized,
                        commitLimit: 100,
                        includePatches: true
                    )
                    let builtModel = CodeMapModel(document: scanResult.document)
                    let builtLayout = CityLayout.compute(model: builtModel)
                    let parsedGuides = Self.parseAndValidateGuides(scanResult.guides, against: builtModel)
                    return (scanResult.rootURL, builtModel, builtLayout, parsedGuides)
                }.value

                guard !Task.isCancelled, let self else { return }
                let (rootURL, builtModel, builtLayout, parsedGuides) = result

                self.repoURL = rootURL
                self.repoDisplayName = builtModel.document.repo.isEmpty
                    ? rootURL.lastPathComponent
                    : builtModel.document.repo
                self.model = builtModel
                self.layout = builtLayout
                self.guides = parsedGuides
                self.blameCache = [:]
                self.blameLoadingPaths = []
                self.activeGuideID = nil
                self.activeGuideStates = []
                self.activeStepIndex = 0

                self.commitIndex = builtModel.defaultCommitIndex()
                if preserveNavigation {
                    self.focusPath = builtModel.folders.contains(previousFocus) ? previousFocus : ""
                    if let prev = previousSelection, builtModel.file(atPath: prev) != nil {
                        self.selectedPath = prev
                        self.loadBlameIfNeeded(for: prev)
                    } else {
                        self.selectedPath = nil
                    }
                } else {
                    self.focusPath = ""
                    self.selectedPath = nil
                    self.cameraPreset = .iso
                    self.cameraResetTrigger += 1
                    self.changedOnlyTree = builtModel.hasWorkingTreeChanges || builtModel.commitCount > 0
                }

                self.addRecentRepo(rootURL)
                self.isLoading = false
                self.loadingMessage = ""
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                self.isLoading = false
                self.loadingMessage = ""
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func rescanCurrentRepository() {
        if let repoURL {
            openRepository(at: repoURL, preserveNavigation: true)
        } else if model != nil {
            openBundledDemo()
        }
    }

    public func openBundledDemo() {
        stopPlayback()
        cancelAllBlameTasks()
        scanTask?.cancel()

        isLoading = true
        loadingMessage = "Loading bundled demo…"
        errorMessage = nil

        scanTask = Task { [weak self] in
            do {
                guard let demoURL = Self.locateBundledDemoURL() else {
                    throw DemoLoaderError.unreadableFile(
                        URL(fileURLWithPath: "DemoMaps/joellithgow95-codemap.json"),
                        "Bundled demo file was not found in app bundle or local checkout."
                    )
                }

                let result = try await Task.detached(priority: .userInitiated) {
                    let doc = try DemoLoader.load(from: demoURL)
                    let builtModel = CodeMapModel(document: doc)
                    let builtLayout = CityLayout.compute(model: builtModel)

                    // Extract any committed guides embedded in the demo map document,
                    // falling back to DemoGuides bundled in the app or checkout when the
                    // demo snapshot predates .codemap/guides/.
                    let guidePrefix = "\(GuideParser.guideDirectory)/"
                    var embeddedGuides: [LoadedGuideFile] = doc.files.compactMap { file in
                        guard file.path.hasPrefix(guidePrefix),
                              let text = file.text
                        else { return nil }
                        let lower = file.path.lowercased()
                        guard lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") else { return nil }
                        let fileName = URL(fileURLWithPath: file.path).deletingPathExtension().lastPathComponent
                        return LoadedGuideFile(name: fileName, path: file.path, rawYAML: text)
                    }
                    if embeddedGuides.isEmpty, let guidesDir = Self.locateBundledDemoGuidesURL() {
                        embeddedGuides = Self.loadGuidesFromDirectory(guidesDir)
                    }
                    let parsedGuides = Self.parseAndValidateGuides(embeddedGuides, against: builtModel)
                    return (builtModel, builtLayout, parsedGuides)
                }.value

                guard !Task.isCancelled, let self else { return }
                let (builtModel, builtLayout, parsedGuides) = result

                self.repoURL = nil
                let baseName = builtModel.document.repo.isEmpty ? "codemap" : builtModel.document.repo
                self.repoDisplayName = "\(baseName) (demo)"
                self.model = builtModel
                self.layout = builtLayout
                self.guides = parsedGuides
                self.blameCache = [:]
                self.blameLoadingPaths = []
                self.activeGuideID = nil
                self.activeGuideStates = []
                self.activeStepIndex = 0
                self.commitIndex = builtModel.defaultCommitIndex()
                self.focusPath = ""
                self.selectedPath = nil
                self.cameraPreset = .iso
                self.cameraResetTrigger += 1
                self.changedOnlyTree = builtModel.commitCount > 0
                self.isLoading = false
                self.loadingMessage = ""
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                self.isLoading = false
                self.loadingMessage = ""
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func closeRepository() {
        stopPlayback()
        cancelAllBlameTasks()
        scanTask?.cancel()
        repoURL = nil
        repoDisplayName = ""
        model = nil
        layout = nil
        guides = []
        selectedPath = nil
        focusPath = ""
        activeGuideID = nil
        activeGuideStates = []
        activeStepIndex = 0
        blameCache = [:]
        blameLoadingPaths = []
        errorMessage = nil
    }

    // MARK: - External URLs & CLI Arguments

    public func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "codemap" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
            if let pathValue = components.queryItems?.first(where: { $0.name == "path" })?.value,
               !pathValue.isEmpty
            {
                let expanded = NSString(string: pathValue).expandingTildeInPath
                let target = URL(fileURLWithPath: expanded).standardizedFileURL
                openFolderOrContainingDirectory(target)
            }
            return
        }

        if url.isFileURL {
            openFolderOrContainingDirectory(url.standardizedFileURL)
        }
    }

    public func handleLaunchArgumentsIfNeeded(_ arguments: [String] = CommandLine.arguments) {
        guard !handledLaunchArgs else { return }
        handledLaunchArgs = true

        let args = Array(arguments.dropFirst())
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if arg == "--open", idx + 1 < args.count {
                let rawPath = args[idx + 1]
                let expanded = NSString(string: rawPath).expandingTildeInPath
                let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                let url = URL(fileURLWithPath: expanded, relativeTo: cwd).standardizedFileURL
                openFolderOrContainingDirectory(url)
                return
            } else if arg.hasPrefix("--open=") {
                let rawPath = String(arg.dropFirst("--open=".count))
                let expanded = NSString(string: rawPath).expandingTildeInPath
                let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                let url = URL(fileURLWithPath: expanded, relativeTo: cwd).standardizedFileURL
                openFolderOrContainingDirectory(url)
                return
            }
            idx += 1
        }
    }

    public func openDroppedFileURLs(_ urls: [URL]) {
        guard let first = urls.first(where: { $0.isFileURL }) else { return }
        openFolderOrContainingDirectory(first.standardizedFileURL)
    }

    private func openFolderOrContainingDirectory(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            errorMessage = "Path does not exist: \(url.path)"
            return
        }
        let targetDir = isDir.boolValue ? url : url.deletingLastPathComponent()
        openRepository(at: targetDir)
    }

    // MARK: - Selection, Focus & Navigation

    public func selectFile(_ path: String?, jumpToLine: Int? = nil, frame: Bool = false) {
        guard let path, let model, model.file(atPath: path) != nil else {
            selectedPath = nil
            selectedLineTarget = nil
            return
        }

        let wasNil = selectedPath == nil
        selectedPath = path

        let validTabs = availableInspectorTabs
        if let jumpToLine {
            inspectorTab = .code
            selectedLineTarget = jumpToLine
            scrollLineTrigger += 1
        } else if !validTabs.contains(inspectorTab) {
            inspectorTab = validTabs.first ?? .code
        } else if wasNil && isSelectedFileMarkdown {
            inspectorTab = .read
        }

        if frame {
            frameSelectionTrigger += 1
        }

        loadBlameIfNeeded(for: path)
    }

    public func jumpToLine(_ line: Int) {
        inspectorTab = .code
        selectedLineTarget = line
        scrollLineTrigger += 1
    }

    public func focusFolder(_ path: String) {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalized.isEmpty {
            focusPath = ""
        } else if let model, model.folders.contains(normalized) {
            focusPath = normalized
        } else {
            focusPath = normalized
        }
    }

    public func focusParentFolder() {
        guard !focusPath.isEmpty else { return }
        if let slash = focusPath.lastIndex(of: "/") {
            focusPath = String(focusPath[..<slash])
        } else {
            focusPath = ""
        }
    }

    // MARK: - Timeline & Playback

    public func stepCommit(_ delta: Int) {
        guard let model else { return }
        let clamped = max(0, min(model.commitCount, commitIndex + delta))
        commitIndex = clamped
    }

    public func setCommitIndex(_ index: Int) {
        guard let model else { return }
        commitIndex = max(0, min(model.commitCount, index))
    }

    public func togglePlay() {
        if isPlaying {
            stopPlayback()
            return
        }
        guard let model, model.commitCount > 0 else { return }
        let lastIndex = model.hasWorkingTreeChanges ? model.commitCount : max(0, model.commitCount - 1)
        if commitIndex >= lastIndex {
            commitIndex = 0
        }
        isPlaying = true
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, let self, let model = self.model else { break }
                let end = model.hasWorkingTreeChanges ? model.commitCount : max(0, model.commitCount - 1)
                if self.commitIndex < end {
                    self.commitIndex += 1
                } else {
                    self.isPlaying = false
                    break
                }
            }
        }
    }

    public func stopPlayback() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
    }

    // MARK: - Lenses & Camera

    public func cycleLens() {
        let all = CodeMapLens.allCases
        guard let idx = all.firstIndex(of: lens) else { return }
        lens = all[(idx + 1) % all.count]
    }

    public func setCameraPreset(_ preset: CameraPreset) {
        cameraPreset = preset
    }

    public func resetCamera() {
        cameraPreset = .iso
        cameraResetTrigger += 1
    }

    public func frameSelection() {
        guard selectedPath != nil else { return }
        frameSelectionTrigger += 1
    }

    // MARK: - Guides Playback

    public func startGuide(_ id: String) {
        guard let model,
              let entry = guides.first(where: { $0.id == id }),
              let guide = entry.guide,
              !guide.steps.isEmpty
        else {
            return
        }

        stopPlayback()
        activeGuideStates = GuideParser.effectiveStates(
            for: guide,
            in: model,
            initialView: .city,
            initialLens: lens,
            initialCommitIndex: commitIndex
        )
        activeGuideID = id
        activeStepIndex = 0
        applyCurrentGuideStep()
    }

    public func stepGuide(_ delta: Int) {
        guard !activeGuideStates.isEmpty else { return }
        let next = max(0, min(activeGuideStates.count - 1, activeStepIndex + delta))
        guard next != activeStepIndex else { return }
        activeStepIndex = next
        applyCurrentGuideStep()
    }

    public func jumpToGuideStep(_ index: Int) {
        guard index >= 0, index < activeGuideStates.count else { return }
        activeStepIndex = index
        applyCurrentGuideStep()
    }

    public func closeGuide() {
        activeGuideID = nil
        activeGuideStates = []
        activeStepIndex = 0
    }

    private func applyCurrentGuideStep() {
        guard let effective = activeEffectiveStep, let model else { return }
        stopPlayback()
        lens = effective.lens
        if let targetCommit = effective.commitIndex {
            commitIndex = max(0, min(model.commitCount, targetCommit))
        }
        if let camera = effective.camera {
            cameraPreset = camera
        }
        // Per guides spec: folder and focus always reset on each step.
        if effective.folder.isEmpty {
            focusPath = ""
        } else if model.folders.contains(effective.folder) {
            focusPath = effective.folder
        } else {
            focusPath = ""
        }

        if let firstResolved = activeStepResolvedAnchors.first(where: { $0.ok && model.file(atPath: $0.anchor.path) != nil }) {
            selectFile(firstResolved.anchor.path, jumpToLine: firstResolved.line, frame: true)
        } else if let firstPath = effective.focus.first?.path, model.file(atPath: firstPath) != nil {
            selectFile(firstPath, frame: true)
        } else {
            selectedPath = nil
            selectedLineTarget = nil
        }
    }

    // MARK: - On-Demand Blame

    public func blameLines(for path: String) -> [Int]? {
        if let cached = blameCache[path] {
            return cached
        }
        if let precomputed = model?.file(atPath: path)?.cur?.blame, !precomputed.isEmpty {
            return precomputed
        }
        return nil
    }

    public func loadBlameIfNeeded(for path: String) {
        guard let repoURL,
              let model,
              let file = model.file(atPath: path),
              let cur = file.cur,
              cur.tracked,
              !file.binary,
              cur.text != nil,
              blameCache[path] == nil,
              !blameLoadingPaths.contains(path)
        else {
            return
        }

        var shaIndex: [String: Int] = [:]
        shaIndex.reserveCapacity(model.commits.count)
        for (idx, commit) in model.commits.enumerated() {
            shaIndex[commit.sha] = idx
        }
        let targetRepo = repoURL
        let map = shaIndex

        blameLoadingPaths.insert(path)
        blameTasks[path]?.cancel()
        blameTasks[path] = Task { [weak self] in
            let scanner = LocalGitScanner()
            let lines = (try? await scanner.blame(
                repoURL: targetRepo,
                relativePath: path,
                commitIndexBySHA: map
            )) ?? []

            guard !Task.isCancelled, let self, self.repoURL == targetRepo else { return }
            self.blameLoadingPaths.remove(path)
            self.blameCache[path] = lines
            self.blameTasks.removeValue(forKey: path)
        }
    }

    private func cancelAllBlameTasks() {
        for task in blameTasks.values {
            task.cancel()
        }
        blameTasks.removeAll()
        blameLoadingPaths.removeAll()
    }

    // MARK: - Recent Repos Persistence

    public func addRecentRepo(_ url: URL) {
        let path = url.standardizedFileURL.path
        var paths = recentRepos.map(\.url.path).filter { $0 != path }
        paths.insert(path, at: 0)
        if paths.count > Self.maxRecentRepos {
            paths = Array(paths.prefix(Self.maxRecentRepos))
        }
        UserDefaults.standard.set(paths, forKey: Self.recentReposKey)
        recentRepos = Self.filterExistingDirectories(paths)
    }

    public func clearRecentRepos() {
        UserDefaults.standard.removeObject(forKey: Self.recentReposKey)
        recentRepos = []
    }

    private static func loadRecentRepos() -> [RecentRepo] {
        let saved = UserDefaults.standard.stringArray(forKey: recentReposKey) ?? []
        return filterExistingDirectories(saved)
    }

    private static func filterExistingDirectories(_ paths: [String]) -> [RecentRepo] {
        let fm = FileManager.default
        var seen = Set<String>()
        var results: [RecentRepo] = []
        for path in paths {
            guard seen.insert(path).inserted else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                results.append(RecentRepo(url: URL(fileURLWithPath: path, isDirectory: true)))
            }
        }
        return results
    }

    // MARK: - Helpers

    nonisolated private static func parseAndValidateGuides(
        _ files: [LoadedGuideFile],
        against model: CodeMapModel
    ) -> [ParsedGuideEntry] {
        files.map { file in
            let parsed = GuideParser.parse(file.rawYAML)
            let validation = parsed.guide.map { GuideParser.validate($0, against: model) }
            return ParsedGuideEntry(
                name: file.name,
                path: file.path,
                parseResult: parsed,
                validation: validation
            )
        }
    }

    nonisolated private static func locateBundledDemoURL() -> URL? {
        if let url = Bundle.main.url(
            forResource: "joellithgow95-codemap",
            withExtension: "json",
            subdirectory: "DemoMaps"
        ) {
            return url
        }
        if let url = Bundle.main.url(forResource: "joellithgow95-codemap", withExtension: "json") {
            return url
        }

        let fm = FileManager.default
        let relSuffix = "web/public/demo/joellithgow95-codemap.json"
        var roots: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true),
            Bundle.main.bundleURL,
            URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
        ]
        if let execPath = CommandLine.arguments.first {
            roots.append(URL(fileURLWithPath: execPath).deletingLastPathComponent())
        }

        for start in roots {
            var cursor = start.standardizedFileURL
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent(relSuffix)
                if fm.fileExists(atPath: candidate.path) {
                    return candidate
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        return nil
    }

    nonisolated private static func locateBundledDemoGuidesURL() -> URL? {
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("DemoGuides", isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: bundled.path, isDirectory: &isDir), isDir.boolValue {
                return bundled
            }
        }

        let fm = FileManager.default
        let relSuffix = GuideParser.guideDirectory
        var roots: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true),
            Bundle.main.bundleURL,
            URL(fileURLWithPath: #filePath).deletingLastPathComponent(),
        ]
        if let execPath = CommandLine.arguments.first {
            roots.append(URL(fileURLWithPath: execPath).deletingLastPathComponent())
        }

        for start in roots {
            var cursor = start.standardizedFileURL
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent(relSuffix, isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    return candidate
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        return nil
    }

    nonisolated private static func loadGuidesFromDirectory(_ directory: URL) -> [LoadedGuideFile] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [LoadedGuideFile] = []
        for fileURL in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let ext = fileURL.pathExtension.lowercased()
            guard ext == "yaml" || ext == "yml" else { continue }
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8)
            else { continue }
            let name = fileURL.deletingPathExtension().lastPathComponent
            let relPath = "\(GuideParser.guideDirectory)/\(fileURL.lastPathComponent)"
            results.append(LoadedGuideFile(name: name, path: relPath, rawYAML: text))
        }
        return results
    }
}
