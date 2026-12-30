import CodeMapCore
import JRLDesktop
import SwiftUI

/// Floating guide walkthrough card.
/// Per `openspec/specs/guides/spec.md`, all guide text is strictly rendered as plain text (`Text(verbatim:)`),
/// never interpreted as Markdown or HTML.
struct GuideBarView: View {
    @Bindable var state: AppState

    var body: some View {
        if let guide = state.activeGuide, let effective = state.activeEffectiveStep {
            let step = effective.step
            let total = guide.steps.count
            let anchors = state.activeStepResolvedAnchors
            let warnings = state.activeStepWarnings

            VStack(alignment: .leading, spacing: 10) {
                // Header
                HStack(spacing: 8) {
                    let isPRGuide = state.activeGuideEntry?.isPRComment == true
                    JRLBadge(
                        text: isPRGuide ? "PR GUIDE" : "GUIDE",
                        fill: isPRGuide ? JRLColor.accent2 : JRLColor.accent,
                        foreground: JRLColor.onAccent,
                        border: JRLColor.border
                    )
                    Text(verbatim: guide.title)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(JRLColor.textMuted)
                        .lineLimit(1)
                    if isPRGuide, let author = state.activeGuideEntry?.author {
                        Text(verbatim: "by @\(author)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.accentText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(verbatim: "Step \(state.activeStepIndex + 1) / \(total)")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .foregroundStyle(JRLColor.text)
                    JRLIconButton(systemImage: "xmark", help: "Close Guide") {
                        state.closeGuide()
                    }
                }

                // Step title (verbatim plain text)
                Text(verbatim: step.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(JRLColor.text)

                // Step note (strictly plain text — never Markdown/HTML)
                if let note = step.note, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.callout)
                        .foregroundStyle(JRLColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Anchor badges
                if !anchors.isEmpty {
                    FlowAnchorChips(anchors: anchors) { resolved in
                        guard resolved.ok else { return }
                        state.selectFile(resolved.anchor.path, jumpToLine: resolved.line, frame: true)
                    }
                }

                // Non-fatal unresolved anchor / schema warnings
                if !warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(JRLColor.danger)
                            Text(verbatim: "Guide warning")
                                .font(.system(.caption, design: .monospaced).weight(.bold))
                                .foregroundStyle(JRLColor.text)
                        }
                        ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                            Text(verbatim: "• \(warning)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(JRLColor.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        JRLColor.accent3.opacity(0.24),
                        in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                            .strokeBorder(JRLColor.danger, lineWidth: 1)
                    )
                }

                // Navigation footer
                HStack(spacing: 8) {
                    Button {
                        state.stepGuide(-1)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Text(verbatim: "Prev")
                        }
                    }
                    .buttonStyle(JRLAction(fill: JRLColor.accent3))
                    .disabled(state.activeStepIndex <= 0)

                    Spacer()

                    HStack(spacing: 5) {
                        ForEach(0..<total, id: \.self) { idx in
                            Button {
                                state.jumpToGuideStep(idx)
                            } label: {
                                Circle()
                                    .fill(idx == state.activeStepIndex ? JRLColor.accent : JRLColor.borderSubtle)
                                    .overlay(
                                        Circle().strokeBorder(
                                            idx == state.activeStepIndex ? JRLColor.border : Color.clear,
                                            lineWidth: 1
                                        )
                                    )
                                    .frame(width: idx == state.activeStepIndex ? 9 : 7, height: idx == state.activeStepIndex ? 9 : 7)
                            }
                            .buttonStyle(.plain)
                            .help("Step \(idx + 1)")
                        }
                    }

                    Spacer()

                    Button {
                        state.stepGuide(1)
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: "Next")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(JRLAction(fill: JRLColor.accent2))
                    .disabled(state.activeStepIndex >= total - 1)
                }
            }
            .padding(14)
            .frame(maxWidth: 460)
            .jrlPanel(JRLColor.surface.opacity(0.97), depth: 3)
        }
    }
}

private struct FlowAnchorChips: View {
    let anchors: [ResolvedAnchor]
    let onTap: (ResolvedAnchor) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(anchors.enumerated()), id: \.offset) { _, resolved in
                    Button {
                        onTap(resolved)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: iconName(for: resolved))
                                .font(.caption2)
                                .foregroundStyle(iconColor(for: resolved))
                            Text(verbatim: resolved.anchor.raw)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(JRLColor.text)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            resolved.ok ? JRLColor.bg : JRLColor.danger.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                                .strokeBorder(resolved.ok ? JRLColor.borderSubtle : JRLColor.danger, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!resolved.ok)
                }
            }
        }
    }

    private func iconName(for resolved: ResolvedAnchor) -> String {
        if !resolved.ok { return "exclamationmark.triangle" }
        if resolved.unchecked { return "questionmark.circle" }
        return "scope"
    }

    private func iconColor(for resolved: ResolvedAnchor) -> Color {
        if !resolved.ok { return JRLColor.danger }
        if resolved.unchecked { return JRLColor.textMuted }
        return JRLColor.focus
    }
}
