import CodeMapCore
import JRLDesktop
import SwiftUI
import UniformTypeIdentifiers

enum FolderDropHandler {
    @MainActor
    static func handle(providers: [NSItemProvider], onOpenURL: @escaping @MainActor @Sendable (URL) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data else { return }
            let url = URL(dataRepresentation: data, relativeTo: nil)
                ?? String(data: data, encoding: .utf8)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .flatMap(URL.init(string:))
            guard let url, url.isFileURL else { return }
            Task { @MainActor in
                onOpenURL(url)
            }
        }
        return true
    }
}

struct WelcomeView: View {
    @Bindable var state: AppState
    @State private var isDropTargeted = false

    var body: some View {
        ZStack {
            JRLGrid()
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                headerSection
                actionsSection
                githubSection
                dropZoneSection
                if let error = state.errorMessage {
                    errorBanner(error)
                }
                if !state.recentRepos.isEmpty {
                    recentReposSection
                }
            }
            .padding(28)
            .frame(maxWidth: 560)
            .jrlPanel(JRLColor.surface, depth: 4)
            .padding(32)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            FolderDropHandler.handle(providers: providers) { url in
                state.openDroppedFileURLs([url])
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: "CODEMAP // ARCHITECTURAL MAQUETTE")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .tracking(1.4)
                    .foregroundStyle(JRLColor.accentText)
                Spacer()
                appearancePicker
            }

            Text(verbatim: "CodeMap")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(JRLColor.text)

            Text(verbatim: "3D architectural maquette of any local git checkout or GitHub repo/PR")
                .font(.body)
                .foregroundStyle(JRLColor.textMuted)
        }
    }

    private var appearancePicker: some View {
        HStack(spacing: 3) {
            JRLSegmentedChipButton(
                title: "Auto",
                isActive: state.schemeMode == .system,
                activeFill: JRLColor.accent2
            ) { state.schemeMode = .system }
            JRLSegmentedChipButton(
                title: "Light",
                isActive: state.schemeMode == .light,
                activeFill: JRLColor.accent2
            ) { state.schemeMode = .light }
            JRLSegmentedChipButton(
                title: "Dark",
                isActive: state.schemeMode == .dark,
                activeFill: JRLColor.accent2
            ) { state.schemeMode = .dark }
        }
    }

    private var actionsSection: some View {
        HStack(spacing: 12) {
            Button {
                state.presentOpenPanel()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                    Text(verbatim: "Open Local Repository…")
                    Text(verbatim: "⌘O")
                        .font(.system(.caption2, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(JRLColor.onAccent.opacity(0.45), lineWidth: 1)
                        )
                }
            }
            .buttonStyle(JRLAction(fill: JRLColor.accent))

            Button {
                state.openBundledDemo()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "building.2")
                    Text(verbatim: "Try Bundled Demo")
                }
            }
            .buttonStyle(JRLAction(fill: JRLColor.accent2))

            Spacer()
        }
    }

    private var githubSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: "OPEN FROM GITHUB")
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(JRLColor.accentText)

                if state.githubAuthSource != .none {
                    JRLBadge(
                        text: state.githubAuthSource == .keychain ? "KEYCHAIN" : "GH CLI",
                        fill: JRLColor.accent2,
                        foreground: JRLColor.onAccent,
                        border: JRLColor.border
                    )
                }

                Spacer()

                Button {
                    state.presentGitHubSheet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.pull")
                            .font(.caption2)
                        Text(verbatim: "PRs & Auth…")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                    }
                    .foregroundStyle(JRLColor.accentText)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                TextField("owner/name, owner/name#123, or github.com URL", text: $state.githubSpecInput)
                    .textFieldStyle(.plain)
                    .font(.system(.callout, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                    )
                    .onSubmit {
                        state.openGitHubRepository()
                    }

                Button("Open") {
                    state.openGitHubRepository()
                }
                .buttonStyle(JRLAction(fill: JRLColor.accent3))
                .disabled(state.githubSpecInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var dropZoneSection: some View {
        HStack(spacing: 12) {
            Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "arrow.down.doc")
                .font(.title3)
                .foregroundStyle(isDropTargeted ? JRLColor.focus : JRLColor.textMuted)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: isDropTargeted ? "Release to map repository" : "Drop a git repository folder anywhere here")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isDropTargeted ? JRLColor.focus : JRLColor.text)
                Text(verbatim: "Or run `codemap .` from your terminal")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
            }
            Spacer()
        }
        .padding(14)
        .background(
            isDropTargeted ? JRLColor.accent2.opacity(0.14) : JRLColor.bg,
            in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                .strokeBorder(
                    isDropTargeted ? JRLColor.focus : JRLColor.borderSubtle,
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.5, dash: isDropTargeted ? [] : [6, 4])
                )
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(JRLColor.danger)
            Text(verbatim: message)
                .font(.caption)
                .foregroundStyle(JRLColor.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button {
                state.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(JRLColor.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            JRLColor.danger.opacity(0.10),
            in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                .strokeBorder(JRLColor.danger, lineWidth: 1.5)
        )
    }

    private var recentReposSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: "RECENT REPOSITORIES")
                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(JRLColor.accentText)
                Spacer()
                Button("Clear") {
                    state.clearRecentRepos()
                }
                .buttonStyle(.plain)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted)
            }

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(state.recentRepos) { recent in
                        RecentRepoRow(recent: recent) {
                            state.openRepository(at: recent.url)
                        }
                    }
                }
            }
            .frame(maxHeight: 210)
        }
    }
}

private struct RecentRepoRow: View {
    let recent: RecentRepo
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.callout)
                    .foregroundStyle(JRLColor.accentText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: recent.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(JRLColor.text)
                        .lineLimit(1)
                    Text(verbatim: recent.displayPath)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(JRLColor.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isHovered ? JRLColor.text : JRLColor.textMuted.opacity(0.6))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isHovered ? JRLColor.bg : JRLColor.surface,
                in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    .strokeBorder(isHovered ? JRLColor.border : JRLColor.borderSubtle, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
