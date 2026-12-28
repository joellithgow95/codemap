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

            JRLSegmentedChipButton(
                title: state.isComparingRange ? "Pin A ✓" : "Pin A",
                isActive: state.isComparingRange,
                activeFill: JRLColor.accent2
            ) {
                state.toggleCompareBase()
            }
            .help(state.isComparingRange ? "Clear compare base (P)" : "Pin current stop as compare base A (P)")

            if model.document.pull != nil && model.commitCount > 0 {
                let prTargetB = model.commitCount > 1 ? model.commitCount - 1 : model.commitCount
                JRLSegmentedChipButton(
                    title: "Whole PR",
                    isActive: state.compareBaseIndex == 0 && state.commitIndex == prTargetB,
                    activeFill: JRLColor.accent3
                ) {
                    state.compareWholePR()
                }
                .help("Compare the PR's full commit range")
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
            .tint(state.isComparingRange ? JRLColor.accent2 : JRLColor.accent)

            if let delta = state.activeRangeDelta {
                HStack(spacing: 5) {
                    Text(
                        verbatim: "\(state.shortLabel(forTimelineIndex: delta.fromIndex)) → \(state.shortLabel(forTimelineIndex: delta.toIndex))"
                    )
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(JRLColor.accentText)

                    Button {
                        state.clearCompareBase()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(JRLColor.text)
                            .frame(width: 16, height: 16)
                            .background(JRLColor.surface, in: RoundedRectangle(cornerRadius: 3))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Exit range compare mode")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                        .strokeBorder(JRLColor.border, lineWidth: 1)
                )
            }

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
            if let delta = state.activeRangeDelta {
                let s = delta.summary
                let shortA = state.shortLabel(forTimelineIndex: delta.fromIndex)
                let shortB = state.shortLabel(forTimelineIndex: delta.toIndex)

                JRLBadge(
                    text: "DELTA",
                    fill: JRLColor.accent2,
                    foreground: JRLColor.onAccent,
                    border: JRLColor.border
                )

                Text(verbatim: "\(shortA) → \(shortB)")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(JRLColor.text)

                if s.changedCount == 0 {
                    Text(verbatim: "No changes in range")
                        .font(.callout)
                        .foregroundStyle(JRLColor.textMuted)
                } else {
                    HStack(spacing: 8) {
                        if s.added > 0 {
                            Text(verbatim: "+\(s.added) added")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.focus)
                        }
                        if s.grew > 0 {
                            Text(verbatim: "↑\(s.grew) grew")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.focus)
                        }
                        if s.shrank > 0 {
                            Text(verbatim: "↓\(s.shrank) shrank")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.accentText)
                        }
                        if s.modified > 0 {
                            Text(verbatim: "~\(s.modified) mod")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.textMuted)
                        }
                        if s.deleted > 0 {
                            Text(verbatim: "-\(s.deleted) del")
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(JRLColor.danger)
                        }
                    }
                }

                Spacer(minLength: 8)

                Text(verbatim: "\(formatSignedDelta(s.totalDeltaLoc)) LOC")
                    .font(.system(.caption, design: .monospaced).weight(.bold))
                    .foregroundStyle(
                        s.totalDeltaLoc > 0
                            ? JRLColor.focus
                            : (s.totalDeltaLoc < 0 ? JRLColor.danger : JRLColor.textMuted)
                    )
            } else if state.isWorkingTree {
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
                if state.isComparingRange {
                    legendSwatch(color: palette.deltaColor(for: .added).displayColor, label: "Added")
                    legendSwatch(color: palette.deltaColor(for: .grew).displayColor, label: "Grew")
                    legendSwatch(color: palette.deltaColor(for: .shrank).displayColor, label: "Shrank")
                    legendSwatch(color: palette.deltaColor(for: .modified).displayColor, label: "Modified")
                    ghostLegendSwatch(color: palette.deltaColor(for: .deleted).displayColor, label: "Deleted")
                    legendSwatch(color: palette.deltaColor(for: .unchanged).displayColor, label: "Unchanged")
                } else {
                    legendSwatch(color: palette.stateColor(for: .added).displayColor, label: "Added")
                    legendSwatch(color: palette.stateColor(for: .modified).displayColor, label: "Modified")
                    legendSwatch(color: palette.stateColor(for: .deleted).displayColor, label: "Deleted")
                    legendSwatch(color: palette.stateColor(for: .staged).displayColor, label: "Staged")
                    legendSwatch(color: palette.stateColor(for: .clean).displayColor, label: "Clean")
                }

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

            case .ownership:
                ownershipLegendContent(model: model, palette: palette)

            case .busFactor:
                Text(verbatim: "Shared")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
                gradientBar(stops: palette.busFactorStops)
                Text(verbatim: "High risk")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
            }

            if state.lens != .ownership {
                Spacer()

                Text(verbatim: legendFooterHint)
                    .font(.caption2)
                    .foregroundStyle(JRLColor.textMuted)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func ownershipLegendContent(model: CodeMapModel, palette: ScenePalette) -> some View {
        let topAuthors = Array(model.authors.prefix(10))
        let offboardingActive = !state.mutedAuthors.isEmpty
        let exposedCount = offboardingActive
            ? model.exposedFileCount(atCommit: state.commitIndex, mutedAuthors: state.mutedAuthors)
            : 0

        if offboardingActive {
            HStack(spacing: 5) {
                JRLBadge(
                    text: "\(exposedCount) EXPOSED",
                    fill: palette.offboardingExposed.displayColor,
                    foreground: JRLColor.onAccent,
                    border: JRLColor.border
                )
                Button {
                    state.clearMutedAuthors()
                } label: {
                    Text(verbatim: "Clear")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(JRLColor.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                .strokeBorder(JRLColor.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Clear offboarding simulation")
            }
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(topAuthors) { author in
                    let isMuted = state.mutedAuthors.contains(author.name)
                    let swatch = palette.authorColor(for: author.colorIndex).displayColor
                    Button {
                        state.toggleMutedAuthor(author.name)
                    } label: {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(swatch)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2)
                                        .strokeBorder(JRLColor.border.opacity(0.6), lineWidth: 0.75)
                                )
                                .frame(width: 9, height: 9)
                            Text(verbatim: author.name)
                                .font(.system(.caption2, design: .monospaced).weight(isMuted ? .semibold : .medium))
                                .strikethrough(isMuted)
                                .foregroundStyle(isMuted ? JRLColor.danger : JRLColor.text)
                                .lineLimit(1)
                            Text(verbatim: isMuted ? "OFF" : "\(author.fileCount)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(isMuted ? JRLColor.danger : JRLColor.textMuted)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            isMuted ? JRLColor.danger.opacity(0.14) : JRLColor.bg,
                            in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                .strokeBorder(isMuted ? JRLColor.danger : JRLColor.borderSubtle, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isMuted ? "Restore \(author.name)" : "Simulate offboarding \(author.name)")
                }

                if model.authors.count > topAuthors.count {
                    legendSwatch(
                        color: palette.authorOverflow.displayColor,
                        label: "+\(model.authors.count - topAuthors.count) more"
                    )
                }

                if !offboardingActive && !topAuthors.isEmpty {
                    Text(verbatim: "· Click author to simulate offboarding")
                        .font(.caption2)
                        .foregroundStyle(JRLColor.textMuted)
                        .lineLimit(1)
                }
            }
>>>>>>> 82e8bbe (feat: add ownership, bus factor, and offboarding simulation lenses)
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

    private func ghostLegendSwatch(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.4, dash: [2.5, 1.5]))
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
