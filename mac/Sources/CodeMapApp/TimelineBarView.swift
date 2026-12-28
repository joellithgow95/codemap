import CodeMapCore
import JRLDesktop
import SwiftUI

struct TimelineBarView: View {
    @Bindable var state: AppState

    var body: some View {
        if let model = state.model {
            VStack(spacing: 8) {
                sliderRow(model: model)
                metadataRow(model: model)
                legendStrip(model: model)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .jrlPanel(JRLColor.surface.opacity(0.95), depth: 2)
        }
    }

    private func sliderRow(model: CodeMapModel) -> some View {
        HStack(spacing: 8) {
            Button {
                state.togglePlay()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(JRLAction(fill: state.isPlaying ? JRLColor.accent : JRLColor.accent2))
            .disabled(model.commitCount == 0)
            .help(state.isPlaying ? "Pause Playback" : "Play Commit History")

            JRLIconButton(
                systemImage: "chevron.left",
                help: "Previous Commit (⌘[)",
                isDisabled: state.commitIndex <= 0
            ) {
                state.stepCommit(-1)
            }

            let upperBound = state.maxTimelineIndex(for: model)

            JRLIconButton(
                systemImage: "chevron.right",
                help: "Next Commit (⌘])",
                isDisabled: state.commitIndex >= upperBound
            ) {
                state.stepCommit(1)
            }

            Slider(
                value: Binding(
                    get: { Double(min(state.commitIndex, upperBound)) },
                    set: { newVal in
                        state.stopPlayback()
                        state.setCommitIndex(Int(newVal.rounded()))
                    }
                ),
                in: 0...Double(max(1, upperBound)),
                step: 1
            )
            .disabled(model.commitCount == 0 || upperBound == 0)
            .tint(JRLColor.accent)

            if !state.isRemoteGitHubRepo {
                JRLSegmentedChipButton(
                    title: "WT",
                    isActive: state.isWorkingTree,
                    activeFill: JRLColor.accent3
                ) {
                    state.stopPlayback()
                    state.setCommitIndex(model.commitCount)
                }
                .help("Jump to Working Tree")
            }
        }
    }

    private func metadataRow(model: CodeMapModel) -> some View {
        HStack(spacing: 8) {
            if state.isWorkingTree {
                JRLBadge(
                    text: "WORKING TREE",
                    fill: JRLColor.accent3,
                    foreground: JRLColor.onAccent,
                    border: JRLColor.border
                )

                let dirtyCount = model.files.filter { file in
                    guard let cur = file.cur else { return false }
                    return cur.status != "clean"
                }.count

                Text(
                    verbatim: dirtyCount > 0
                        ? "\(dirtyCount) uncommitted \(dirtyCount == 1 ? "file" : "files")"
                        : "Clean working tree"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(JRLColor.text)
                Spacer()
                Text(verbatim: "HEAD + WT")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
            } else if let commit = state.currentCommit {
                JRLBadge(
                    text: commit.short,
                    fill: JRLColor.bg,
                    foreground: JRLColor.accentText,
                    border: JRLColor.border
                )
                Text(verbatim: commit.subject)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(JRLColor.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(verbatim: commit.author)
                    .font(.caption)
                    .foregroundStyle(JRLColor.textMuted)
                    .lineLimit(1)
                Text(verbatim: "·")
                    .foregroundStyle(JRLColor.textMuted)
                Text(verbatim: DateFormatting.shortDate(from: commit.date))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
                Text(verbatim: "\(state.commitIndex + 1)/\(model.commitCount)")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(JRLColor.text)
            } else {
                Text(verbatim: "No commits in repository")
                    .font(.caption)
                    .foregroundStyle(JRLColor.textMuted)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func legendStrip(model: CodeMapModel) -> some View {
        let palette = ThemePalette.palette(for: state.resolvedScheme)

        HStack(spacing: 10) {
            Text(verbatim: state.lens.label)
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .tracking(1.0)
                .foregroundStyle(JRLColor.accentText)

            switch state.lens {
            case .change:
                legendSwatch(color: palette.stateColor(for: .added).displayColor, label: "Added")
                legendSwatch(color: palette.stateColor(for: .modified).displayColor, label: "Modified")
                legendSwatch(color: palette.stateColor(for: .deleted).displayColor, label: "Deleted")
                legendSwatch(color: palette.stateColor(for: .staged).displayColor, label: "Staged")
                legendSwatch(color: palette.stateColor(for: .clean).displayColor, label: "Clean")

            case .language:
                let topLangs = topLanguages(in: model, limit: 7)
                ForEach(topLangs, id: \.self) { lang in
                    legendSwatch(color: palette.langColor(for: lang).displayColor, label: lang)
                }

            case .churn:
                Text(verbatim: "Low")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
                gradientBar(stops: palette.churnStops)
                Text(verbatim: "High (\(model.maxChurn) Δ)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)

            case .age:
                Text(verbatim: "Older")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
                gradientBar(stops: palette.ageStops)
                Text(verbatim: "Recent")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
            }

            Spacer()

            Text(verbatim: legendFooterHint)
                .font(.caption2)
                .foregroundStyle(JRLColor.textMuted)
                .lineLimit(1)
        }
    }

    private var legendFooterHint: String {
        switch state.viewMode {
        case .city:
            return state.lens.hint
        case .graph:
            return "node size = lines · edge brightens toward imported file"
        case .strata:
            return "slab height = lines changed · slab hue = commit"
        }
    }

    private func legendSwatch(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75)
                )
                .frame(width: 10, height: 10)
            Text(verbatim: label)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(JRLColor.textMuted)
        }
    }

    private func gradientBar(stops: [CodeMapCore.RGBColor]) -> some View {
        LinearGradient(
            colors: stops.map(\.displayColor),
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 130, height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75)
        )
    }

    private func topLanguages(in model: CodeMapModel, limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        for file in model.files {
            counts[file.lang, default: 0] += 1
        }
        return counts
            .sorted { a, b in
                if a.value != b.value { return a.value > b.value }
                return a.key < b.key
            }
            .prefix(limit)
            .map(\.key)
    }
}
