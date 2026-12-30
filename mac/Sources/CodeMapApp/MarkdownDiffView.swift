import JRLDesktop
import SwiftUI

struct MarkdownDiffView: View {
    let text: String
    let patch: String?
    let commitLabel: String?
    var canTogglePRScope: Bool = false
    var isWholePRScope: Bool = false
    var onTogglePRScope: (() -> Void)? = nil
    @State private var showDiffCallout = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let patch, !patch.isEmpty {
                    diffCallout(patch: patch)
                }

                let blocks = MarkdownBlock.parse(text)
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    renderBlock(block)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JRLColor.surface)
    }

    private func diffCallout(patch: String) -> some View {
        let diffLines = patch
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { $0.hasPrefix("+") || $0.hasPrefix("-") || $0.hasPrefix("@@") }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    showDiffCallout.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showDiffCallout ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.bold))
                        Text(verbatim: commitLabel ?? "DIFF IN SELECTED COMMIT")
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(JRLColor.accentText)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if canTogglePRScope, let onTogglePRScope {
                    JRLSegmentedChipButton(
                        title: isWholePRScope ? "Whole PR" : "This Commit",
                        isActive: true,
                        activeFill: isWholePRScope ? JRLColor.accent2 : JRLColor.accent3
                    ) {
                        onTogglePRScope()
                    }
                    .help("Switch between whole-PR markdown diff and selected commit diff")
                }

                Text(verbatim: "\(diffLines.count) lines")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(JRLColor.textMuted)
            }

            if showDiffCallout {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(diffLines.prefix(80).enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(diffLineForeground(line))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(diffLineBackground(line))
                    }
                    if diffLines.count > 80 {
                        Text(verbatim: "… \(diffLines.count - 80) more lines (open Diff tab for full patch)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(JRLColor.textMuted)
                            .padding(.top, 4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(10)
        .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
        )
    }

    private func diffLineForeground(_ line: String) -> Color {
        if line.hasPrefix("@@") { return JRLColor.accentText }
        if line.hasPrefix("+") { return JRLColor.focus }
        if line.hasPrefix("-") { return JRLColor.danger }
        return JRLColor.text
    }

    private func diffLineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") { return JRLColor.accent2.opacity(0.16) }
        if line.hasPrefix("-") { return JRLColor.danger.opacity(0.13) }
        return Color.clear
    }

    @ViewBuilder
    private func renderBlock(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let content):
            inlineMarkdownText(content)
                .font(headingFont(for: level))
                .foregroundStyle(JRLColor.text)
                .padding(.top, level == 1 ? 4 : 6)

        case .paragraph(let content):
            inlineMarkdownText(content)
                .font(.body)
                .foregroundStyle(JRLColor.text)
                .lineSpacing(3)

        case .codeBlock(let lang, let code):
            VStack(alignment: .leading, spacing: 4) {
                if !lang.isEmpty {
                    Text(verbatim: lang.uppercased())
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(JRLColor.textMuted)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: code)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(JRLColor.text)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(JRLColor.bg, in: RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: JRLDesktopMetrics.cornerRadius)
                    .strokeBorder(JRLColor.borderSubtle, lineWidth: 1)
            )

        case .blockquote(let content):
            HStack(alignment: .top, spacing: 10) {
                Rectangle()
                    .fill(JRLColor.accent2)
                    .frame(width: 3)
                inlineMarkdownText(content)
                    .font(.callout)
                    .foregroundStyle(JRLColor.textMuted)
            }
            .padding(.vertical, 2)

        case .listItem(let bullet, let content):
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: bullet)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(JRLColor.accentText)
                    .frame(minWidth: 16, alignment: .trailing)
                inlineMarkdownText(content)
                    .font(.body)
                    .foregroundStyle(JRLColor.text)
            }

        case .rule:
            Divider().overlay(JRLColor.borderSubtle)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .title2.weight(.bold)
        case 2: return .title3.weight(.bold)
        case 3: return .headline.weight(.bold)
        default: return .subheadline.weight(.semibold)
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(verbatim: raw)
    }
}

private enum MarkdownBlock {
    case heading(Int, String)
    case paragraph(String)
    case codeBlock(String, String)
    case blockquote(String)
    case listItem(String, String)
    case rule

    static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var blocks: [MarkdownBlock] = []
        var paragraphBuffer: [String] = []
        var i = 0

        func flushParagraph() {
            if !paragraphBuffer.isEmpty {
                blocks.append(.paragraph(paragraphBuffer.joined(separator: " ")))
                paragraphBuffer.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(lang, codeLines.joined(separator: "\n")))
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(heading)
                i += 1
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    let stripped = String(t.dropFirst()).trimmingCharacters(in: .whitespaces)
                    quoteLines.append(stripped)
                    i += 1
                }
                blocks.append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                blocks.append(.listItem("•", String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx != trimmed.startIndex,
               trimmed[..<dotIdx].allSatisfy(\.isNumber),
               trimmed.index(after: dotIdx) < trimmed.endIndex,
               trimmed[trimmed.index(after: dotIdx)] == " "
            {
                flushParagraph()
                let marker = String(trimmed[...dotIdx])
                let content = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                blocks.append(.listItem(marker, content))
                i += 1
                continue
            }

            paragraphBuffer.append(trimmed)
            i += 1
        }

        flushParagraph()
        return blocks
    }

    private static func parseHeading(_ line: String) -> MarkdownBlock? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6 else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        let title = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        return .heading(level, title)
    }
}
