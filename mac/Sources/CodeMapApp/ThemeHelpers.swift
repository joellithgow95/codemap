import CodeMapCore
import JRLDesktop
import SwiftUI

extension CodeMapCore.RGBColor {
    var displayColor: Color {
        Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: 1.0)
    }
}

enum DateFormatting {
    static func shortDate(from isoString: String) -> String {
        guard !isoString.isEmpty else { return "" }
        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]

        let date = isoWithFrac.date(from: isoString) ?? isoBasic.date(from: isoString)
        guard let date else {
            return String(isoString.prefix(10))
        }
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .none
        return fmt.string(from: date)
    }
}

struct JRLBadge: View {
    let text: String
    var fill: Color = JRLColor.surface
    var foreground: Color = JRLColor.text
    var border: Color = JRLColor.borderSubtle

    var body: some View {
        Text(verbatim: text)
            .font(.system(.caption2, design: .monospaced).weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(fill, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    .strokeBorder(border, lineWidth: 1)
            )
    }
}

struct JRLSegmentedChipButton: View {
    let title: String
    let isActive: Bool
    var activeFill: Color = JRLColor.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(.caption, design: .monospaced).weight(isActive ? .bold : .medium))
                .foregroundStyle(isActive ? JRLColor.onAccent : JRLColor.text)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isActive ? activeFill : JRLColor.surface,
                    in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                        .strokeBorder(isActive ? JRLColor.border : JRLColor.borderSubtle, lineWidth: isActive ? 1.5 : 1)
                )
        }
        .buttonStyle(.plain)
    }
}

struct JRLIconButton: View {
    let systemImage: String
    let help: String
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isDisabled ? JRLColor.textMuted.opacity(0.5) : JRLColor.text)
                .frame(width: 26, height: 24)
                .background(
                    JRLColor.surface,
                    in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius - 1)
                        .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
    }
}

func stateBadgeStyle(for state: FileState) -> (label: String, fill: Color, fg: Color, border: Color) {
    switch state {
    case .added:
        return ("ADDED", JRLColor.accent2, JRLColor.onAccent, JRLColor.border)
    case .modified:
        return ("MODIFIED", JRLColor.accent3, JRLColor.onAccent, JRLColor.border)
    case .deleted:
        return ("DELETED", JRLColor.danger, JRLColor.surface, JRLColor.border)
    case .untracked:
        return ("UNTRACKED", JRLColor.accent2.opacity(0.75), JRLColor.onAccent, JRLColor.border)
    case .staged:
        return ("STAGED", JRLColor.border, JRLColor.surface, JRLColor.border)
    case .clean:
        return ("CLEAN", JRLColor.bg, JRLColor.textMuted, JRLColor.borderSubtle)
    case .gone:
        return ("GONE", JRLColor.bg, JRLColor.textMuted, JRLColor.borderSubtle)
    }
}

func rangeDeltaBadgeStyle(
    for status: RangeDeltaStatus,
    scheme: ResolvedScheme
) -> (label: String, fill: Color, fg: Color, border: Color) {
    let palette = ThemePalette.palette(for: scheme)
    switch status {
    case .added:
        return ("ADDED", palette.deltaColor(for: .added).displayColor, JRLColor.onAccent, JRLColor.border)
    case .deleted:
        return ("DELETED", JRLColor.danger, JRLColor.surface, JRLColor.border)
    case .grew:
        return ("GREW", palette.deltaColor(for: .grew).displayColor, JRLColor.onAccent, JRLColor.border)
    case .shrank:
        return ("SHRANK", palette.deltaColor(for: .shrank).displayColor, JRLColor.onAccent, JRLColor.border)
    case .modified:
        return ("MODIFIED", palette.deltaColor(for: .modified).displayColor, JRLColor.onAccent, JRLColor.border)
    case .unchanged:
        return ("UNCHANGED", JRLColor.bg, JRLColor.textMuted, JRLColor.borderSubtle)
    case .absent:
        return ("ABSENT", JRLColor.bg, JRLColor.textMuted, JRLColor.borderSubtle)
    }
}

func formatSignedDelta(_ value: Int) -> String {
    if value > 0 { return "+\(value)" }
    if value < 0 { return "-\(abs(value))" }
    return "±0"
}
