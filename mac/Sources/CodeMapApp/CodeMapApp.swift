import AppKit
import CodeMapCore
import JRLDesktop
import SwiftUI

@main
struct CodeMapApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootContentView(state: state)
                .preferredColorScheme(state.preferredColorScheme)
                .onOpenURL { url in
                    state.handleIncomingURL(url)
                }
                .onAppear {
                    state.handleLaunchArgumentsIfNeeded()
                }
        }
        .defaultSize(width: 1400, height: 900)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CodeMapCommands(state: state)
        }
    }
}

private struct RootContentView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var keyMonitor: Any?

    var body: some View {
        ZStack {
            if state.model != nil && state.layout != nil {
                MainWorkspaceView(state: state)
            } else {
                WelcomeView(state: state)
            }

            if state.isLoading {
                loadingOverlay
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(JRLColor.bg)
        .onAppear {
            state.systemColorScheme = colorScheme
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .onChange(of: colorScheme) { _, newValue in
            state.systemColorScheme = newValue
        }
        .alert(
            "Unable to Open Repository",
            isPresented: Binding(
                get: { state.errorMessage != nil && state.model != nil },
                set: { if !$0 { state.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                state.errorMessage = nil
            }
        } message: {
            Text(verbatim: state.errorMessage ?? "")
        }
        .sheet(isPresented: $state.isGitHubSheetPresented) {
            GitHubOpenSheet(state: state)
        }
    }

    /// Window-wide Esc / Backspace navigation matching the web app:
    /// Esc closes search -> deselects file -> steps up one focused folder.
    /// Backspace steps up one focused folder (ignored while typing in a text field).
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.isEmpty else { return event }

            // Let text inputs (filter box, search sheet) handle keys normally, except Esc to dismiss search.
            let editingText = NSApp.keyWindow?.firstResponder is NSTextView

            if event.keyCode == 53 { // Escape
                if state.isSearchPresented {
                    state.isSearchPresented = false
                    return nil
                }
                if editingText {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    return nil
                }
                if state.selectedPath != nil {
                    state.selectFile(nil)
                    return nil
                }
                if !state.focusPath.isEmpty {
                    state.focusParentFolder()
                    return nil
                }
            } else if event.keyCode == 51 && !editingText { // Backspace / Delete
                if !state.focusPath.isEmpty {
                    state.focusParentFolder()
                    return nil
                }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private var loadingOverlay: some View {
        ZStack {
            JRLColor.bg.opacity(0.68)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text(verbatim: state.loadingMessage.isEmpty ? "Scanning repository…" : state.loadingMessage)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .foregroundStyle(JRLColor.text)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .jrlPanel(JRLColor.surface, depth: 3)
        }
    }
}

private struct CodeMapCommands: Commands {
    let state: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Repository…") {
                state.presentOpenPanel()
            }
            .keyboardShortcut("o", modifiers: .command)

            Button("Open GitHub Repository or PR…") {
                state.presentGitHubSheet(prefillCurrentRepo: state.isRemoteGitHubRepo)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Button("Open Bundled Demo") {
                state.openBundledDemo()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Divider()

            Button("Rescan Repository") {
                state.rescanCurrentRepository()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(state.model == nil)

            Button("Close Repository") {
                state.closeRepository()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(state.model == nil)
        }

        CommandMenu("View") {
            Section("View Mode") {
                Button("City View") { state.setViewMode(.city) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(state.model == nil)
                Button("Graph View") { state.setViewMode(.graph) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(state.model == nil)
                Button("Strata View") { state.setViewMode(.strata) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(state.model == nil)
            }

            Divider()

            Section("Lens") {
                Button("Change Lens") { state.lens = .change }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                    .disabled(state.model == nil)
                Button("Language Lens") { state.lens = .language }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                    .disabled(state.model == nil)
                Button("Churn Lens") { state.lens = .churn }
                    .keyboardShortcut("3", modifiers: [.command, .option])
                    .disabled(state.model == nil)
                Button("Age Lens") { state.lens = .age }
                    .keyboardShortcut("4", modifiers: [.command, .option])
                    .disabled(state.model == nil)
                Button("Ownership Lens") { state.lens = .ownership }
                    .keyboardShortcut("5", modifiers: .command)
                    .disabled(state.model == nil)
                Button("Bus Factor Lens") { state.lens = .busFactor }
                    .keyboardShortcut("6", modifiers: .command)
                    .disabled(state.model == nil)
                Button("Cycle Lens") { state.cycleLens() }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(state.model == nil)
                Button(state.showTemporalCoupling ? "Hide Coupling Bridges" : "Show Coupling Bridges") {
                    state.showTemporalCoupling.toggle()
                }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(state.model == nil)
            }

            Divider()

            Section("Camera") {
                Button("Isometric") { state.setCameraPreset(.iso) }
                    .disabled(state.model == nil)
                Button("Top") { state.setCameraPreset(.top) }
                    .disabled(state.model == nil)
                Button("Front") { state.setCameraPreset(.front) }
                    .disabled(state.model == nil)
                Button("Side") { state.setCameraPreset(.side) }
                    .disabled(state.model == nil)
                Button("Frame Selection") { state.frameSelection() }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(state.selectedPath == nil)
                Button("Reset Camera") { state.resetCamera() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(state.model == nil)
            }

            Divider()

            Section("Appearance") {
                Button("System") { state.schemeMode = .system }
                Button("Light") { state.schemeMode = .light }
                Button("Dark") { state.schemeMode = .dark }
            }

            Divider()

            Button("Focus Parent Folder") {
                state.focusParentFolder()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(state.focusPath.isEmpty)

            Button("Find File…") {
                state.isSearchPresented = true
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(state.model == nil)
        }

        CommandMenu("Timeline") {
            Button("Previous Commit") {
                state.stepCommit(-1)
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(state.model == nil || state.commitIndex <= 0)

            Button("Next Commit") {
                state.stepCommit(1)
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(state.model == nil || state.commitIndex >= (state.model?.commitCount ?? 0))

            Button(state.isPlaying ? "Pause Playback" : "Play History") {
                state.togglePlay()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(state.model == nil || (state.model?.commitCount ?? 0) == 0)

            Divider()

            Button("Jump to First Commit") {
                state.setCommitIndex(0)
            }
            .disabled(state.model == nil)

            Button("Jump to Working Tree") {
                if let count = state.model?.commitCount {
                    state.setCommitIndex(count)
                }
            }
            .disabled(state.model == nil)

            Divider()

            Button(state.isComparingRange ? "Clear Compare Base" : "Pin Compare Base (A)") {
                state.toggleCompareBase()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(state.model == nil)

            if state.model?.document.pull != nil {
                Button("Compare Whole PR") {
                    state.compareWholePR()
                }
                .disabled((state.model?.commitCount ?? 0) == 0)
            }
        }

        CommandMenu("Guides") {
            Button("Previous Guide Step") {
                state.stepGuide(-1)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(state.activeGuide == nil || state.activeStepIndex <= 0)

            Button("Next Guide Step") {
                state.stepGuide(1)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(
                state.activeGuide == nil
                    || state.activeStepIndex >= ((state.activeGuide?.steps.count ?? 1) - 1)
            )

            Button("Close Active Guide") {
                state.closeGuide()
            }
            .disabled(state.activeGuide == nil)

            if !state.guides.isEmpty {
                Divider()
                ForEach(state.guides) { entry in
                    Button(entry.title) {
                        state.startGuide(entry.id)
                    }
                    .disabled(!entry.isValid)
                }
            }
        }
    }
}
