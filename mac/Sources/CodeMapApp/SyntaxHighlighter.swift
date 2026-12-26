import AppKit
import Foundation
import JRLDesktop
import SwiftUI

/// Lightweight syntax highlighter matching CodeMap's WCAG AA light/dark token palette.
enum SyntaxHighlighter {
    private static let stringColor = adaptiveColor(light: 0x0F6B5C, dark: 0x7FE0D9)
    private static let keywordColor = JRLColor.accentText
    private static let numberColor = adaptiveColor(light: 0x8A5A00, dark: 0xFFE66D)
    private static let decoratorColor = adaptiveColor(light: 0x5B3CC4, dark: 0xC4B5FD)
    private static let tagColor = adaptiveColor(light: 0x1D5FA7, dark: 0x7CC4FA)
    private static let commentColor = JRLColor.textMuted

    private static func adaptiveColor(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: Double((hex >> 16) & 255) / 255.0,
                green: Double((hex >> 8) & 255) / 255.0,
                blue: Double(hex & 255) / 255.0,
                alpha: 1.0
            )
        })
    }

    private static let keywords: [String: String] = [
        "python": "and as assert async await break class continue def del elif else except finally for from global if import in is lambda None nonlocal not or pass raise return self True False try while with yield",
        "javascript": "async await break case catch class const continue default delete do else export extends finally for from function if import in instanceof let new null of return static super switch this throw true false try typeof undefined var void while yield",
        "typescript": "async await break case catch class const continue default delete do else enum export extends finally for from function if implements import in instanceof interface let new null of private protected public readonly return static super switch this throw true false try type typeof undefined var void while yield",
        "swift": "actor any as async await break case catch class continue default defer do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is lazy let mutating nil nonmutating open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var where while",
        "shell": "if then else fi for do done while case esac function in export set",
        "yaml": "true false null",
        "toml": "true false",
        "json": "true false null",
        "sql": "select from where create table index insert into values primary key not null default references on delete cascade",
    ]

    private static let lineComments: [String: String] = [
        "python": "#",
        "shell": "#",
        "yaml": "#",
        "toml": "#",
        "javascript": "//",
        "typescript": "//",
        "swift": "//",
        "sql": "--",
    ]

    private static func buildRegex(for lang: String) -> NSRegularExpression? {
        var parts: [String] = []
        if let comment = lineComments[lang] {
            let escaped = NSRegularExpression.escapedPattern(for: comment)
            parts.append("(?<c>\(escaped).*$)")
        }
        if lang == "html" {
            parts.append("(?<c><!--.*?-->)")
            parts.append("(?<t></?[\\w-]+)")
        }
        if lang == "css" {
            parts.append("(?<c>/\\*.*?\\*/)")
        }
        parts.append("(?<s>\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*'|`(?:\\\\.|[^`\\\\])*`)")
        if lang == "python" || lang == "swift" {
            parts.append("(?<d>@[\\w.]+)")
        }
        parts.append("(?<n>\\b\\d[\\d_.]*\\b)")
        if let kw = keywords[lang] {
            let joined = kw.split(separator: " ").joined(separator: "|")
            parts.append("(?<k>\\b(?:\(joined))\\b)")
        }
        let pattern = parts.joined(separator: "|")
        let options: NSRegularExpression.Options = lang == "sql" ? [.caseInsensitive] : []
        return try? NSRegularExpression(pattern: pattern, options: options)
    }

    static func highlightLines(text: String, lang: String) -> [AttributedString] {
        var rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n"), !rawLines.isEmpty {
            rawLines.removeLast()
        }

        let normalizedLang = lang.lowercased()
        let regex = buildRegex(for: normalizedLang)
        let supportsBlockComments = normalizedLang == "swift" || normalizedLang == "javascript"
            || normalizedLang == "typescript" || normalizedLang == "css"

        var inPythonDoc = false
        var inBlockComment = false

        return rawLines.map { line in
            if normalizedLang == "python" {
                let tripleCount = countOccurrences(of: "\"\"\"", in: line) + countOccurrences(of: "'''", in: line)
                if inPythonDoc || tripleCount > 0 {
                    let wasIn = inPythonDoc
                    if tripleCount % 2 == 1 {
                        inPythonDoc.toggle()
                    }
                    if wasIn || tripleCount > 0 {
                        var styled = AttributedString(line)
                        styled.foregroundColor = stringColor
                        return styled
                    }
                }
            }

            if supportsBlockComments {
                if inBlockComment {
                    if let endRange = line.range(of: "*/") {
                        inBlockComment = false
                        let commentPart = String(line[..<endRange.upperBound])
                        let restPart = String(line[endRange.upperBound...])
                        var result = AttributedString(commentPart)
                        result.foregroundColor = commentColor
                        result.append(highlightSingleLine(restPart, regex: regex))
                        return result
                    } else {
                        var styled = AttributedString(line)
                        styled.foregroundColor = commentColor
                        return styled
                    }
                } else if let startRange = line.range(of: "/*"), line.range(of: "*/", range: startRange.upperBound..<line.endIndex) == nil {
                    let before = String(line[..<startRange.lowerBound])
                    let after = String(line[startRange.lowerBound...])
                    if !before.contains("//") && !before.contains("\"") {
                        inBlockComment = true
                        var result = highlightSingleLine(before, regex: regex)
                        var tail = AttributedString(after)
                        tail.foregroundColor = commentColor
                        result.append(tail)
                        return result
                    }
                }
            }

            return highlightSingleLine(line, regex: regex)
        }
    }

    private static func highlightSingleLine(_ line: String, regex: NSRegularExpression?) -> AttributedString {
        guard let regex, !line.isEmpty else {
            var plain = AttributedString(line)
            plain.foregroundColor = JRLColor.text
            return plain
        }

        let nsLine = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
        if matches.isEmpty {
            var plain = AttributedString(line)
            plain.foregroundColor = JRLColor.text
            return plain
        }

        var result = AttributedString()
        var cursor = 0

        for match in matches {
            let range = match.range
            if range.location > cursor {
                let plainSlice = nsLine.substring(with: NSRange(location: cursor, length: range.location - cursor))
                var seg = AttributedString(plainSlice)
                seg.foregroundColor = JRLColor.text
                result.append(seg)
            }

            let tokenText = nsLine.substring(with: range)
            var tokenAttr = AttributedString(tokenText)
            tokenAttr.foregroundColor = colorForMatch(match, in: line)
            result.append(tokenAttr)
            cursor = range.location + range.length
        }

        if cursor < nsLine.length {
            let tailSlice = nsLine.substring(from: cursor)
            var tail = AttributedString(tailSlice)
            tail.foregroundColor = JRLColor.text
            result.append(tail)
        }

        return result
    }

    private static func colorForMatch(_ match: NSTextCheckingResult, in line: String) -> Color {
        if match.range(withName: "c").location != NSNotFound { return commentColor }
        if match.range(withName: "s").location != NSNotFound { return stringColor }
        if match.range(withName: "k").location != NSNotFound { return keywordColor }
        if match.range(withName: "n").location != NSNotFound { return numberColor }
        if match.range(withName: "d").location != NSNotFound { return decoratorColor }
        if match.range(withName: "t").location != NSNotFound { return tagColor }
        return JRLColor.text
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let found = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = found.upperBound
        }
        return count
    }
}
