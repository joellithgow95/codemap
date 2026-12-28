import CodeMapCore
import CodeMapData
import JRLDesktop
import SwiftUI

struct GitHubOpenSheet: View {
    @Bindable var state: AppState
    @State private var tokenDraft: String = ""
    @State private var isTestingGH = false
    @FocusState private var isRepoFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow
            Divider().overlay(JRLColor.borderSubtle)
            repoInputSection
            pullRequestsSection
            Divider().overlay(JRLColor.borderSubtle)
            authSection
        }
        .padding(20)
        .frame(width: 560)
        .background(JRLColor.surface)
        .onAppear {
            isRepoFieldFocused = true
        }
        .onExitCommand {
            state.isGitHubSheetPresented = false
        }
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "GITHUB REPOSITORY & PULL REQUESTS")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .tracking(1.2)
                    .foregroundStyle(JRLColor.accentText)
                Text(verbatim: "Open a remote repository or PR")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(JRLColor.text)
            }
            Spacer()
            JRLIconButton(systemImage: "xmark", help: "Close") {
                state.isGitHubSheetPresented = false
            }
        }
    }

    private var repoInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("owner/name, owner/name#123, or github.com URL", text: $state.githubSpecInput)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .focused($isRepoFieldFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.border, lineWidth: 1)
                    )
                    .onSubmit {
                        state.openGitHubRepository()
                    }

                Button("Open") {
                    state.openGitHubRepository()
                }
                .buttonStyle(JRLAction(fill: JRLColor.accent))
                .disabled(state.githubSpecInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 8) {
                Text(verbatim: "Commits:")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)

                ForEach([25, 50, 100], id: \.self) { limit in
                    JRLSegmentedChipButton(
                        title: "\(limit)",
                        isActive: state.githubCommitLimit == limit,
                        activeFill: JRLColor.accent2
                    ) {
                        state.githubCommitLimit = limit
                    }
                }

                Spacer()

                Button {
                    state.fetchOpenPulls(for: state.githubSpecInput)
                } label: {
                    HStack(spacing: 5) {
                        if state.isLoadingPulls {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.pull")
                        }
                        Text(verbatim: "List Open PRs")
                    }
                }
                .buttonStyle(JRLAction(fill: JRLColor.accent3))
                .disabled(state.isLoadingPulls)
            }
        }
    }

    @ViewBuilder
    private var pullRequestsSection: some View {
        if let err = state.pullsErrorMessage {
            Text(verbatim: err)
                .font(.caption)
                .foregroundStyle(JRLColor.textMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                )
        } else if !state.openPulls.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "OPEN PULL REQUESTS (\(state.openPulls.count))")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(JRLColor.accentText)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(state.openPulls) { pr in
                            Button {
                                state.openGitHubRepository(
                                    specInput: state.githubSpecInput.isEmpty
                                        ? (state.githubContext.map { "\($0.owner)/\($0.repo)" } ?? "")
                                        : state.githubSpecInput,
                                    pullOverride: pr.number
                                )
                            } label: {
                                HStack(spacing: 8) {
                                    JRLBadge(
                                        text: "#\(pr.number)",
                                        fill: JRLColor.accent2,
                                        foreground: JRLColor.onAccent,
                                        border: JRLColor.border
                                    )
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(verbatim: pr.title)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(JRLColor.text)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        HStack(spacing: 6) {
                                            Text(verbatim: "@\(pr.author)")
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundStyle(JRLColor.textMuted)
                                            if pr.draft {
                                                Text(verbatim: "DRAFT")
                                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(JRLColor.accentText)
                                            }
                                            if !pr.updatedAt.isEmpty {
                                                Text(verbatim: "· \(DateFormatting.shortDate(from: pr.updatedAt))")
                                                    .font(.system(.caption2, design: .monospaced))
                                                    .foregroundStyle(JRLColor.textMuted)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(JRLColor.textMuted)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                                .overlay(
                                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 170)
            }
        }
    }

    private var authSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: "AUTHENTICATION")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(JRLColor.accentText)

                authStatusBadge

                Spacer()

                if state.githubAuthSource != .none {
                    Button("Clear Auth") {
                        tokenDraft = ""
                        state.clearGitHubAuth()
                    }
                    .buttonStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.danger)
                }
            }

            Text(verbatim: "Tokens stay in macOS Keychain or memory only, go exclusively to api.github.com, and are never logged.")
                .font(.caption)
                .foregroundStyle(JRLColor.textMuted)

            HStack(spacing: 8) {
                SecureField("Paste GitHub PAT (stored in Keychain)", text: $tokenDraft)
                    .textFieldStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                    )

                Button("Save to Keychain") {
                    state.saveKeychainToken(tokenDraft)
                    tokenDraft = ""
                }
                .buttonStyle(JRLAction(fill: JRLColor.accent2))
                .disabled(tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if state.isGHCLIInstalled {
                    Button {
                        isTestingGH = true
                        Task {
                            await state.enableGHCLIAuth()
                            isTestingGH = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isTestingGH {
                                ProgressView().controlSize(.mini)
                            }
                            Text(verbatim: "Use gh CLI")
                        }
                    }
                    .buttonStyle(JRLAction(fill: state.githubAuthSource == .ghCLI ? JRLColor.accent : JRLColor.accent3))
                    .disabled(isTestingGH)
                    .help("Read token on demand via `gh auth token` (kept in memory only)")
                }
            }

            if let msg = state.githubAuthStatusMessage {
                Text(verbatim: msg)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.focus)
            }
        }
    }

    private var authStatusBadge: some View {
        switch state.githubAuthSource {
        case .keychain:
            return JRLBadge(
                text: "KEYCHAIN PAT",
                fill: JRLColor.accent2,
                foreground: JRLColor.onAccent,
                border: JRLColor.border
            )
        case .ghCLI:
            return JRLBadge(
                text: "GH CLI (MEMORY)",
                fill: JRLColor.accent3,
                foreground: JRLColor.onAccent,
                border: JRLColor.border
            )
        case .none:
            return JRLBadge(
                text: "PUBLIC ONLY (60/HR)",
                fill: JRLColor.bg,
                foreground: JRLColor.textMuted,
                border: JRLColor.borderSubtle
            )
        }
    }
}
