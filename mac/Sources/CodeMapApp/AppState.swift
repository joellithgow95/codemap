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
    public let author: String?
    public let isPRComment: Bool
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
        author: String? = nil,
        isPRComment: Bool = false,
        parseResult: GuideParseResult,
        validation: GuideValidationResult?
    ) {
        self.id = path
        self.name = name
        self.path = path
        self.author = author
        self.isPRComment = isPRComment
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

public enum MarkdownDiffScope: String, CaseIterable, Identifiable, Sendable {
    case wholePR
    case selectedCommit

    public var id: String { rawValue }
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
    public var repositoryID: String = ""
    public var repoURL: URL?
    public var repoDisplayName: String = ""
    public var model: CodeMapModel?
    public var layout: CityLayout?
    public var graphLayout: GraphLayout?
    public var strataLayout: StrataLayout?
    public var guides: [ParsedGuideEntry] = []

    public var isLoading: Bool = false
    public var loadingMessage: String = ""
    public var errorMessage: String?

    // MARK: - Remote GitHub State & Auth
    public var githubContext: GitHubLoadContext?
    public var githubSpecInput: String = ""
    public var githubCommitLimit: Int = 50
    public var isGitHubSheetPresented: Bool = false
    public var githubAuthSource: GitHubAuthSource = .none
    public var githubAuthStatusMessage: String?
    public var openPulls: [GitHubPullSummary] = []
    public var isLoadingPulls: Bool = false
    public var pullsErrorMessage: String?
    public var remoteLoadingPaths: Set<String> = []
    public var markdownDiffScope: MarkdownDiffScope = .wholePR

    // In-memory only token for `gh auth token` — never logged, never persisted to disk.
    private var transientGHToken: String?
    private let keychainStore = GitHubKeychainStore()
    private let ghCLILookup = GitHubCLITokenLookup()

    // MARK: - Live Repo Watching
    public var isLiveWatching: Bool = true
    public var isBackgroundRescanning: Bool = false
    private var repoWatcher: LocalRepoWatcher?
    private var liveRescanTask: Task<Void, Never>?
    private var pendingLiveRescan = false
    private var lastSnapshotFingerprint: String = ""

    // MARK: - Timeline & Playback
    public var commitIndex: Int = 0
    public var compareBaseIndex: Int?
    public var isPlaying: Bool = false

    // MARK: - View, Navigation & Inspector
    public var viewMode: CodeMapViewMode = .city
    public var lens: CodeMapLens = .change
    public var mutedAuthors: Set<String> = []
    public var focusPath: String = ""
    public var selectedPath: String?
    public var selectedLineTarget: Int?
    public var scrollLineTrigger: Int = 0
    public var inspectorTab: InspectorTab = .code
    public var searchQuery: String = ""
    public var isSearchPresented: Bool = false
    public var changedOnlyTree: Bool = true
    public var treeFilterQuery: String = ""
    public var showTemporalCoupling: Bool = true

    // MARK: - Blast Radius & Import Cycles
    public var blastDepth: BlastRadiusDepth = .one
    public var isBlastActive: Bool = false
    public var showCycles: Bool = false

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

    // MARK: - On-Demand Blame & Remote File Tasks
    public var blameCache: [String: [Int]] = [:]
    public var blameLoadingPaths: Set<String> = []

    // MARK: - Recent Repos
    public var recentRepos: [RecentRepo] = []

    // MARK: - Internal Tasks
    private var scanTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var blameTasks: [String: Task<Void, Never>] = [:]
    private var remoteFetchTasks: [String: Task<Void, Never>] = [:]
    private var pullsTask: Task<Void, Never>?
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
        if self.keychainStore.hasStoredToken() {
            self.githubAuthSource = .keychain
        }
    }

    // MARK: - Derived State

    public var isGHCLIInstalled: Bool {
        ghCLILookup.locateExecutable() != nil
    }

    public var isRemoteGitHubRepo: Bool {
        githubContext != nil || model?.document.source == "github"
    }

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
        guard let model, !isRemoteGitHubRepo else { return false }
        return commitIndex >= model.commitCount
    }

    public var currentCommit: CommitRecord? {
        guard let model, commitIndex >= 0, commitIndex < model.commitCount else { return nil }
        return model.commits[commitIndex]
    }

    public var isComparingRange: Bool {
        compareBaseIndex != nil
    }

    public var activeRangeDelta: RangeDelta? {
        guard let model, let base = compareBaseIndex else { return nil }
        return model.computeRangeDelta(from: base, to: commitIndex)
    }

    public func shortLabel(forTimelineIndex index: Int) -> String {
        guard let model else { return "\(index)" }
        if index >= model.commitCount || model.commits.isEmpty {
            return "WT"
        }
        let clamped = max(0, index)
        return model.commits[clamped].short
    }

    public var selectedFile: ModelFile? {
        guard let selectedPath, let model else { return nil }
        return model.file(atPath: selectedPath)
    }

    public var isSelectedFileMarkdown: Bool {
        guard let file = selectedFile else { return false }
        return file.lang == "markdown" || Parse.isMarkdownPath(file.path)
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

    public var importCycles: ImportCyclesResult {
        model?.cycles ?? .empty
    }

    public var selectedBlastRadius: BlastRadiusResult? {
        guard let model, let selectedPath else { return nil }
        return model.computeBlastRadius(from: selectedPath, maxDepth: blastDepth)
    }

    public var activeSceneBlastRadius: BlastRadiusResult? {
        guard isBlastActive || blastDepth != .one else { return nil }
        return selectedBlastRadius
    }

    public var sceneInput: CitySceneInput? {
        guard let model, let layout else { return nil }
        return CitySceneInput(
            repositoryID: repositoryID,
            model: model,
            layout: layout,
            graphLayout: graphLayout,
            strataLayout: strataLayout,
            viewMode: viewMode,
            commitIndex: commitIndex,
            compareBaseIndex: compareBaseIndex,
            lens: lens,
            focusPath: focusPath,
            selectedPath: selectedPath,
            spotlightPaths: spotlightPaths,
            blastRadius: activeSceneBlastRadius,
            showCycles: showCycles,
            mutedAuthors: mutedAuthors,
            scheme: resolvedScheme,
            cameraPreset: cameraPreset,
            showTemporalCoupling: showTemporalCoupling,
            cameraResetTrigger: cameraResetTrigger,
            frameSelectionTrigger: frameSelectionTrigger
        )
    }

    // MARK: - GitHub Auth Management (Keychain & `gh auth token`)

    public func saveKeychainToken(_ rawToken: String) {
        do {
            try keychainStore.saveToken(rawToken)
            transientGHToken = nil
            githubAuthSource = .keychain
            githubAuthStatusMessage = "Token saved to macOS Keychain."
        } catch {
            githubAuthStatusMessage = error.localizedDescription
        }
    }

    public func enableGHCLIAuth() async {
        do {
            let token = try await ghCLILookup.fetchToken()
            transientGHToken = token
            githubAuthSource = .ghCLI
            githubAuthStatusMessage = "Using `gh auth token` in memory (not written to disk)."
        } catch {
            githubAuthStatusMessage = error.localizedDescription
        }
    }

    public func clearGitHubAuth() {
        transientGHToken = nil
        try? keychainStore.deleteToken()
        githubAuthSource = .none
        githubAuthStatusMessage = "Cleared GitHub authentication."
    }

    private func resolveActiveGitHubToken() async -> String? {
        switch githubAuthSource {
        case .none:
            return nil
        case .keychain:
            return keychainStore.loadToken()
        case .ghCLI:
            if let cached = transientGHToken {
                return cached
            }
            if let fresh = try? await ghCLILookup.fetchToken() {
                transientGHToken = fresh
                return fresh
            }
            return nil
        }
    }

    // MARK: - Local Repository Loading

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

    public func presentGitHubSheet(prefillCurrentRepo: Bool = false) {
        if prefillCurrentRepo, let ctx = githubContext {
            githubSpecInput = "\(ctx.owner)/\(ctx.repo)"
        }
        pullsErrorMessage = nil
        isGitHubSheetPresented = true
    }

    public func openRepository(at url: URL, preserveNavigation: Bool = false) {
        let standardized = url.standardizedFileURL
        stopPlayback()
        cancelAllBlameTasks()
        cancelAllRemoteFetchTasks()
        stopRepoWatcher()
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
                    let builtGraph = CityLayout.computeGraph(model: builtModel, cityLayout: builtLayout)
                    let builtStrata = StrataLayout.compute(model: builtModel)
                    let parsedGuides = Self.parseAndValidateGuides(scanResult.guides, against: builtModel)
                    let fingerprint = Self.snapshotFingerprint(document: scanResult.document, guides: scanResult.guides)
                    return (scanResult.rootURL, builtModel, builtLayout, builtGraph, builtStrata, parsedGuides, fingerprint)
                }.value

                guard !Task.isCancelled, let self else { return }
                let (rootURL, builtModel, builtLayout, builtGraph, builtStrata, parsedGuides, fingerprint) = result

                self.repositoryID = "local:\(rootURL.resolvingSymlinksInPath().path)"
                self.repoURL = rootURL
                self.githubContext = nil
                self.repoDisplayName = builtModel.document.repo.isEmpty
                    ? rootURL.lastPathComponent
                    : builtModel.document.repo
                self.model = builtModel
                self.layout = builtLayout
                self.graphLayout = builtGraph
                self.strataLayout = builtStrata
                self.guides = parsedGuides
                self.lastSnapshotFingerprint = fingerprint
                self.blameCache = [:]
                self.blameLoadingPaths = []
                self.activeGuideID = nil
                self.activeGuideStates = []
                self.activeStepIndex = 0

                self.commitIndex = builtModel.defaultCommitIndex()
                self.compareBaseIndex = nil
                if preserveNavigation {
                    self.focusPath = builtModel.folders.contains(previousFocus) ? previousFocus : ""
                    if let prev = previousSelection, builtModel.file(atPath: prev) != nil {
                        self.selectedPath = prev
                        self.loadBlameIfNeeded(for: prev)
                    } else {
                        self.selectedPath = nil
                    }
                    self.mutedAuthors = self.mutedAuthors.filter { builtModel.authorByName[$0] != nil }
                } else {
                    self.focusPath = ""
                    self.selectedPath = nil
                    self.blastDepth = .one
                    self.isBlastActive = false
                    self.showCycles = false
                    self.mutedAuthors = []
                    self.cameraPreset = .iso
                    self.cameraResetTrigger += 1
                    self.changedOnlyTree = builtModel.hasWorkingTreeChanges || builtModel.commitCount > 0
                }

                self.addRecentRepo(rootURL)
                self.isLoading = false
                self.loadingMessage = ""
                self.startRepoWatcherIfNeeded(for: rootURL)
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
        } else if let ctx = githubContext {
            let spec = ctx.pullNumber.map { "\(ctx.owner)/\(ctx.repo)#\($0)" } ?? "\(ctx.owner)/\(ctx.repo)"
            openGitHubRepository(specInput: spec, commitLimit: githubCommitLimit)
        } else if model != nil {
            openBundledDemo()
        }
    }

    // MARK: - Live Local Repo Watching

    public func toggleLiveWatching() {
        isLiveWatching.toggle()
        if isLiveWatching, let repoURL {
            startRepoWatcherIfNeeded(for: repoURL)
        } else {
            stopRepoWatcher()
        }
    }

    private func startRepoWatcherIfNeeded(for rootURL: URL) {
        stopRepoWatcher()
        guard isLiveWatching else { return }
        let watcher = LocalRepoWatcher(rootURL: rootURL, debounceInterval: 0.45) { [weak self] in
            Task { @MainActor [weak self] in
                self?.triggerLiveRescan()
            }
        }
        watcher.start()
        repoWatcher = watcher
    }

    private func stopRepoWatcher() {
        repoWatcher?.stop()
        repoWatcher = nil
        liveRescanTask?.cancel()
        liveRescanTask = nil
        pendingLiveRescan = false
        isBackgroundRescanning = false
    }

    private func triggerLiveRescan() {
        guard isLiveWatching, let targetURL = repoURL, !isLoading else { return }
        if isBackgroundRescanning {
            pendingLiveRescan = true
            return
        }

        isBackgroundRescanning = true
        pendingLiveRescan = false
        let expectedRepoID = repositoryID

        liveRescanTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .utility) {
                    let scanner = LocalGitScanner()
                    let scanResult = try await scanner.scan(
                        repositoryURL: targetURL,
                        commitLimit: 100,
                        includePatches: true
                    )
                    let fingerprint = Self.snapshotFingerprint(document: scanResult.document, guides: scanResult.guides)
                    let builtModel = CodeMapModel(document: scanResult.document)
                    let builtLayout = CityLayout.compute(model: builtModel)
                    let builtGraph = CityLayout.computeGraph(model: builtModel, cityLayout: builtLayout)
                    let builtStrata = StrataLayout.compute(model: builtModel)
                    let parsedGuides = Self.parseAndValidateGuides(scanResult.guides, against: builtModel)
                    return (builtModel, builtLayout, builtGraph, builtStrata, parsedGuides, fingerprint)
                }.value

                guard !Task.isCancelled, let self, self.repositoryID == expectedRepoID else { return }
                let (builtModel, builtLayout, builtGraph, builtStrata, parsedGuides, fingerprint) = result

                if fingerprint != self.lastSnapshotFingerprint {
                    self.applyLiveRescan(
                        model: builtModel,
                        layout: builtLayout,
                        graphLayout: builtGraph,
                        strataLayout: builtStrata,
                        guides: parsedGuides,
                        fingerprint: fingerprint
                    )
                }
            } catch {
                // Transient mid-commit/rebase git lock errors are ignored; next FS event will rescan cleanly.
            }

            guard let self else { return }
            self.isBackgroundRescanning = false
            if self.pendingLiveRescan {
                self.pendingLiveRescan = false
                self.triggerLiveRescan()
            }
        }
    }

    private func applyLiveRescan(
        model builtModel: CodeMapModel,
        layout builtLayout: CityLayout,
        graphLayout builtGraph: GraphLayout,
        strataLayout builtStrata: StrataLayout,
        guides parsedGuides: [ParsedGuideEntry],
        fingerprint: String
    ) {
        let oldModel = self.model
        let wasWorkingTree = self.isWorkingTree
        let wasAtLatestCommit = oldModel.map { self.commitIndex == max(0, $0.commitCount - 1) } ?? false
        let previousCommitSHA = self.currentCommit?.sha
        let previousFocus = self.focusPath
        let previousSelection = self.selectedPath
        let previousGuideID = self.activeGuideID
        let previousStep = self.activeStepIndex

        self.model = builtModel
        self.layout = builtLayout
        self.graphLayout = builtGraph
        self.strataLayout = builtStrata
        self.guides = parsedGuides
        self.lastSnapshotFingerprint = fingerprint
        self.blameCache = [:]
        self.blameLoadingPaths = []

        // Keep user anchored cleanly without jumping backwards unexpectedly.
        if wasWorkingTree {
            self.commitIndex = builtModel.hasWorkingTreeChanges
                ? builtModel.commitCount
                : builtModel.defaultCommitIndex()
        } else if wasAtLatestCommit {
            self.commitIndex = builtModel.defaultCommitIndex()
        } else if let sha = previousCommitSHA,
                  let matchedIdx = builtModel.commits.firstIndex(where: { $0.sha == sha })
        {
            self.commitIndex = matchedIdx
        } else {
            self.commitIndex = min(self.commitIndex, builtModel.commitCount)
        }

        // Preserve focus & selection if they still exist in the rescanned repo.
        self.focusPath = builtModel.folders.contains(previousFocus) ? previousFocus : ""
        if let prev = previousSelection, builtModel.file(atPath: prev) != nil {
            self.selectedPath = prev
            self.loadBlameIfNeeded(for: prev)
        } else {
            self.selectedPath = nil
        }

        // Keep active guide alive if still valid.
        if let guideID = previousGuideID,
           let entry = parsedGuides.first(where: { $0.id == guideID }),
           let guide = entry.guide,
           !guide.steps.isEmpty
        {
            self.activeGuideStates = GuideParser.effectiveStates(
                for: guide,
                in: builtModel,
                initialView: self.viewMode,
                initialLens: self.lens,
                initialCommitIndex: self.commitIndex
            )
            self.activeStepIndex = min(previousStep, guide.steps.count - 1)
        } else if previousGuideID != nil {
            self.closeGuide()
        }
    }

    // MARK: - GitHub Repository & PR Loading

    public func openGitHubRepository(
        specInput: String? = nil,
        pullOverride: Int? = nil,
        commitLimit: Int? = nil
    ) {
        let rawInput = (specInput ?? githubSpecInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawInput.isEmpty else {
            errorMessage = "Enter a GitHub repository (owner/name, owner/name#123, or URL)."
            return
        }

        let parsedSpec: GitHubRepoSpec
        do {
            let base = try GitHubRepoSpec.parse(rawInput)
            if let pullOverride {
                parsedSpec = GitHubRepoSpec(owner: base.owner, repo: base.repo, ref: nil, pull: pullOverride)
            } else {
                parsedSpec = base
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        githubSpecInput = parsedSpec.displaySpec
        let effectiveLimit = commitLimit ?? githubCommitLimit

        stopPlayback()
        cancelAllBlameTasks()
        cancelAllRemoteFetchTasks()
        stopRepoWatcher()
        scanTask?.cancel()

        isGitHubSheetPresented = false
        isLoading = true
        loadingMessage = "Connecting to GitHub (\(parsedSpec.displaySpec))…"
        errorMessage = nil

        scanTask = Task { [weak self] in
            guard let self else { return }
            let token = await self.resolveActiveGitHubToken()
            let onProgress: @Sendable (String, Int, Int) -> Void = { [weak self] stage, done, total in
                let msg = total > 1 ? "GitHub: \(stage) \(done)/\(total)" : "GitHub: \(stage)…"
                Task { @MainActor [weak self] in
                    self?.loadingMessage = msg
                }
            }

            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let client = GitHubClient()
                    let loadResult = try await client.loadRepository(
                        spec: parsedSpec,
                        token: token,
                        commitLimit: effectiveLimit,
                        onProgress: onProgress
                    )
                    let builtModel = CodeMapModel(document: loadResult.document)
                    let builtLayout = CityLayout.compute(model: builtModel)
                    let builtGraph = CityLayout.computeGraph(model: builtModel, cityLayout: builtLayout)
                    let builtStrata = StrataLayout.compute(model: builtModel)
                    let parsedGuides = Self.parseAndValidateGuides(loadResult.guides, against: builtModel)
                    return (loadResult, builtModel, builtLayout, builtGraph, builtStrata, parsedGuides)
                }.value

                guard !Task.isCancelled else { return }
                let (loadResult, builtModel, builtLayout, builtGraph, builtStrata, parsedGuides) = result

                self.repositoryID = "github:\(parsedSpec.fullName)#\(parsedSpec.pull ?? 0)@\(parsedSpec.ref ?? "")"
                self.repoURL = nil
                self.githubContext = loadResult.context
                self.repoDisplayName = "\(parsedSpec.owner)/\(parsedSpec.repo)"
                self.model = builtModel
                self.layout = builtLayout
                self.graphLayout = builtGraph
                self.strataLayout = builtStrata
                self.guides = parsedGuides
                self.blameCache = [:]
                self.blameLoadingPaths = []
                self.activeGuideID = nil
                self.activeGuideStates = []
                self.activeStepIndex = 0
                self.markdownDiffScope = .wholePR
                self.commitIndex = max(0, builtModel.commitCount - 1)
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
                self.isLoading = false
                self.loadingMessage = ""
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func fetchOpenPulls(for rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetText: String
        if !trimmed.isEmpty {
            targetText = trimmed
        } else if let ctx = githubContext {
            targetText = "\(ctx.owner)/\(ctx.repo)"
        } else {
            pullsErrorMessage = "Enter a GitHub repo (owner/name) to list open pull requests."
            openPulls = []
            return
        }

        let spec: GitHubRepoSpec
        do {
            spec = try GitHubRepoSpec.parse(targetText)
        } catch {
            pullsErrorMessage = error.localizedDescription
            openPulls = []
            return
        }

        pullsTask?.cancel()
        isLoadingPulls = true
        pullsErrorMessage = nil

        pullsTask = Task { [weak self] in
            guard let self else { return }
            let token = await self.resolveActiveGitHubToken()
            do {
                let pulls = try await Task.detached(priority: .userInitiated) {
                    let client = GitHubClient()
                    return try await client.listPulls(spec: spec, token: token)
                }.value
                guard !Task.isCancelled else { return }
                self.openPulls = pulls
                self.isLoadingPulls = false
                if pulls.isEmpty {
                    self.pullsErrorMessage = "No open pull requests in \(spec.fullName)."
                }
            } catch is CancellationError {
                return
            } catch {
                self.openPulls = []
                self.isLoadingPulls = false
                self.pullsErrorMessage = error.localizedDescription
            }
        }
    }

    /// Lazily fetches file text for a remote GitHub file whose text was omitted during initial load.
    public func loadRemoteFileTextIfNeeded(for path: String) {
        guard let ctx = githubContext,
              let currentModel = model,
              let file = currentModel.file(atPath: path),
              let cur = file.cur,
              cur.remote == true,
              cur.text == nil,
              !file.binary,
              !remoteLoadingPaths.contains(path)
        else {
            return
        }

        let expectedRepoID = repositoryID
        let blobSHA = cur.sha
        let lang = file.lang

        remoteLoadingPaths.insert(path)
        remoteFetchTasks[path]?.cancel()
        remoteFetchTasks[path] = Task { [weak self] in
            guard let self else { return }
            let token = await self.resolveActiveGitHubToken()

            let fetchedText: String? = await Task.detached(priority: .userInitiated) {
                let client = GitHubClient()
                return try? await client.fetchFileText(
                    owner: ctx.owner,
                    repo: ctx.repo,
                    commitSHA: ctx.commitSHA,
                    path: path,
                    blobSHA: blobSHA,
                    token: token
                )
            }.value

            guard !Task.isCancelled, self.repositoryID == expectedRepoID else { return }
            self.remoteLoadingPaths.remove(path)
            self.remoteFetchTasks.removeValue(forKey: path)

            guard let latestModel = self.model else { return }
            var updatedDoc = latestModel.document
            guard let docIdx = updatedDoc.files.firstIndex(where: { $0.path == path }) else { return }

            if let text = fetchedText {
                let resolver = Parse.ImportResolver(paths: updatedDoc.files.map(\.path))
                updatedDoc.files[docIdx].text = text
                updatedDoc.files[docIdx].loc = Parse.countLines(text)
                updatedDoc.files[docIdx].symbols = Parse.parsesSymbols(lang: lang)
                    ? Parse.extractSymbols(text: text, lang: lang)
                    : []
                updatedDoc.files[docIdx].imports = Parse.extractImports(
                    text: text,
                    lang: lang,
                    path: path,
                    resolver: resolver
                )
            } else {
                updatedDoc.files[docIdx].binary = true
            }

            self.model = CodeMapModel(document: updatedDoc)
        }
    }

    private func cancelAllRemoteFetchTasks() {
        for task in remoteFetchTasks.values {
            task.cancel()
        }
        remoteFetchTasks.removeAll()
        remoteLoadingPaths.removeAll()
    }

    // MARK: - Bundled Demo & Close

    public func openBundledDemo() {
        stopPlayback()
        cancelAllBlameTasks()
        cancelAllRemoteFetchTasks()
        stopRepoWatcher()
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
                    let builtGraph = CityLayout.computeGraph(model: builtModel, cityLayout: builtLayout)
                    let builtStrata = StrataLayout.compute(model: builtModel)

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
                    return (builtModel, builtLayout, builtGraph, builtStrata, parsedGuides)
                }.value

                guard !Task.isCancelled, let self else { return }
                let (builtModel, builtLayout, builtGraph, builtStrata, parsedGuides) = result

                self.repositoryID = "demo:joellithgow95-codemap"
                self.repoURL = nil
                self.githubContext = nil
                let baseName = builtModel.document.repo.isEmpty ? "codemap" : builtModel.document.repo
                self.repoDisplayName = "\(baseName) (demo)"
                self.model = builtModel
                self.layout = builtLayout
                self.graphLayout = builtGraph
                self.strataLayout = builtStrata
                self.guides = parsedGuides
                self.blameCache = [:]
                self.blameLoadingPaths = []
                self.activeGuideID = nil
                self.activeGuideStates = []
                self.activeStepIndex = 0
                self.commitIndex = builtModel.defaultCommitIndex()
                self.compareBaseIndex = nil
                self.focusPath = ""
                self.selectedPath = nil
                self.blastDepth = .one
                self.isBlastActive = false
                self.showCycles = false
                self.mutedAuthors = []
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
        cancelAllRemoteFetchTasks()
        stopRepoWatcher()
        scanTask?.cancel()
        repositoryID = ""
        repoURL = nil
        githubContext = nil
        repoDisplayName = ""
        model = nil
        layout = nil
        graphLayout = nil
        strataLayout = nil
        guides = []
        selectedPath = nil
        focusPath = ""
        blastDepth = .one
        isBlastActive = false
        showCycles = false
        mutedAuthors = []
        compareBaseIndex = nil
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
            if let ghValue = components.queryItems?.first(where: { $0.name == "gh" })?.value,
               !ghValue.isEmpty
            {
                let prValue = components.queryItems?.first(where: { $0.name == "pr" })?.value.flatMap(Int.init)
                openGitHubRepository(specInput: ghValue, pullOverride: prValue)
                return
            }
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
        loadRemoteFileTextIfNeeded(for: path)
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

    public func maxTimelineIndex(for model: CodeMapModel) -> Int {
        isRemoteGitHubRepo ? max(0, model.commitCount - 1) : model.commitCount
    }

    public func stepCommit(_ delta: Int) {
        guard let model else { return }
        let upper = maxTimelineIndex(for: model)
        commitIndex = max(0, min(upper, commitIndex + delta))
    }

    public func setCommitIndex(_ index: Int) {
        guard let model else { return }
        let upper = maxTimelineIndex(for: model)
        commitIndex = max(0, min(upper, index))
    }

    public func pinCompareBase(at index: Int? = nil) {
        guard let model else { return }
        stopPlayback()
        let target = index ?? commitIndex
        compareBaseIndex = max(0, min(model.commitCount, target))
    }

    public func clearCompareBase() {
        compareBaseIndex = nil
    }

    public func toggleCompareBase() {
        if compareBaseIndex != nil {
            clearCompareBase()
        } else {
            pinCompareBase()
        }
    }

    public func compareWholePR() {
        guard let model, model.document.pull != nil, model.commitCount > 0 else { return }
        stopPlayback()
        let targetB = model.commitCount > 1 ? model.commitCount - 1 : model.commitCount
        if compareBaseIndex == 0 && commitIndex == targetB {
            clearCompareBase()
        } else {
            compareBaseIndex = 0
            commitIndex = targetB
        }
    }

    public func togglePlay() {
        if isPlaying {
            stopPlayback()
            return
        }
        guard let model, model.commitCount > 0 else { return }
        let lastIndex = (!isRemoteGitHubRepo && model.hasWorkingTreeChanges)
            ? model.commitCount
            : max(0, model.commitCount - 1)
        if commitIndex >= lastIndex {
            commitIndex = 0
        }
        isPlaying = true
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, let self, let model = self.model else { break }
                let end = (!self.isRemoteGitHubRepo && model.hasWorkingTreeChanges)
                    ? model.commitCount
                    : max(0, model.commitCount - 1)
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

    // MARK: - View Modes, Lenses & Camera

    public func setViewMode(_ mode: CodeMapViewMode) {
        viewMode = mode
    }

    public func cycleLens() {
        let all = CodeMapLens.allCases
        guard let idx = all.firstIndex(of: lens) else { return }
        lens = all[(idx + 1) % all.count]
    }

    public func toggleMutedAuthor(_ author: String) {
        if mutedAuthors.contains(author) {
            mutedAuthors.remove(author)
        } else {
            mutedAuthors.insert(author)
        }
    }

    public func clearMutedAuthors() {
        mutedAuthors.removeAll()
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

    // MARK: - Blast Radius & Cycles

    public func setBlastDepth(_ depth: BlastRadiusDepth) {
        blastDepth = depth
        isBlastActive = true
    }

    public func toggleBlastActive() {
        isBlastActive.toggle()
        if !isBlastActive {
            blastDepth = .one
        }
    }

    public func toggleCycles() {
        showCycles.toggle()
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
            initialView: viewMode,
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
        viewMode = effective.view
        lens = effective.lens
        if let targetCommit = effective.commitIndex {
            let upper = maxTimelineIndex(for: model)
            commitIndex = max(0, min(upper, targetCommit))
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

    nonisolated private static func snapshotFingerprint(
        document: MapDocument,
        guides: [LoadedGuideFile]
    ) -> String {
        var parts: [String] = [
            document.head,
            document.branch,
            String(document.commits.count),
            document.commits.last?.sha ?? "",
            String(document.files.count),
        ]
        for file in document.files {
            parts.append("\(file.path)|\(file.status)|\(file.loc)|\(file.bytes)|\(file.dirtyLines.count)")
        }
        for guide in guides {
            parts.append("\(guide.path)|\(guide.rawYAML.count)")
        }
        return parts.joined(separator: "\n")
    }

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
                author: file.author,
                isPRComment: file.isPRComment,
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
