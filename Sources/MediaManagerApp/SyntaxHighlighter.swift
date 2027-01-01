import MediaManagerCore
import SwiftUI

enum SyntaxLanguage {
    case swift, markdown, json, yaml, python, web, shell, plain

    init(fileName: String) {
        let ext = (fileName as NSString).pathExtension.lowercased()
        switch ext {
        case "swift": self = .swift
        case "md", "markdown": self = .markdown
        case "json": self = .json
        case "yml", "yaml": self = .yaml
        case "py": self = .python
        case "html", "htm", "css", "js", "ts", "tsx", "jsx": self = .web
        case "sh", "zsh", "bash": self = .shell
        default: self = .plain
        }
    }
}

struct SyntaxHighlighter {
    static func attributedLine(
        _ text: String,
        language: SyntaxLanguage,
        intraSegments: [IntraLineSegment]?,
        changeHighlightColor: Color,
        searchQuery: String,
        isDark: Bool
    ) -> AttributedString {
        var result = AttributedString(text.isEmpty ? " " : text)

        // 1. Apply lightweight syntax coloring
        applySyntax(to: &result, raw: text, language: language, isDark: isDark)

        // 2. Overlay intra-line token highlights on changed spans
        if let segments = intraSegments, !text.isEmpty {
            var offset = text.startIndex
            for seg in segments {
                guard let next = text.index(offset, offsetBy: seg.text.count, limitedBy: text.endIndex) else { break }
                if seg.isChanged,
                   let attrStart = AttributedString.Index(offset, within: result),
                   let attrEnd = AttributedString.Index(next, within: result) {
                    result[attrStart..<attrEnd].backgroundColor = changeHighlightColor.opacity(isDark ? 0.34 : 0.24)
                }
                offset = next
            }
        }

        // 3. Overlay in-pane search highlight
        if !searchQuery.isEmpty, !text.isEmpty {
            var searchStart = text.startIndex
            while let range = text.range(of: searchQuery, options: .caseInsensitive, range: searchStart..<text.endIndex) {
                if let attrStart = AttributedString.Index(range.lowerBound, within: result),
                   let attrEnd = AttributedString.Index(range.upperBound, within: result) {
                    result[attrStart..<attrEnd].backgroundColor = Color.yellow.opacity(isDark ? 0.42 : 0.55)
                    result[attrStart..<attrEnd].foregroundColor = isDark ? .white : .black
                }
                searchStart = range.upperBound
            }
        }

        return result
    }

    private static func applySyntax(to attr: inout AttributedString, raw: String, language: SyntaxLanguage, isDark: Bool) {
        let keywordColor: Color = isDark ? Color(red: 0.98, green: 0.45, blue: 0.65) : Color(red: 0.65, green: 0.12, blue: 0.42)
        let stringColor: Color = isDark ? Color(red: 0.99, green: 0.52, blue: 0.44) : Color(red: 0.77, green: 0.1, blue: 0.09)
        let commentColor: Color = isDark ? Color(white: 0.55) : Color(white: 0.48)
        let headingColor: Color = isDark ? Color(red: 0.4, green: 0.72, blue: 1.0) : Color(red: 0.11, green: 0.36, blue: 0.78)
        let keyColor: Color = isDark ? Color(red: 0.45, green: 0.85, blue: 0.78) : Color(red: 0.06, green: 0.45, blue: 0.44)

        let trimmed = raw.trimmingCharacters(in: .whitespaces)

        switch language {
        case .markdown:
            if trimmed.hasPrefix("#") {
                attr.foregroundColor = headingColor
                attr.font = .system(size: 12.5, weight: .bold, design: .monospaced)
            } else if trimmed.hasPrefix(">") {
                attr.foregroundColor = commentColor
            } else {
                colorRegex("`[^`]+`", in: &attr, raw: raw, color: stringColor)
                colorRegex("\\*\\*[^*]+\\*\\*", in: &attr, raw: raw, color: headingColor)
            }
        case .swift:
            if trimmed.hasPrefix("//") {
                attr.foregroundColor = commentColor
                return
            }
            colorRegex("\\b(import|struct|class|enum|protocol|extension|func|var|let|return|if|else|guard|switch|case|for|while|public|private|internal|async|await|throws|try|true|false|nil|self|some|any)\\b", in: &attr, raw: raw, color: keywordColor)
            colorRegex("\"[^\"]*\"", in: &attr, raw: raw, color: stringColor)
            colorRegex("//.*$", in: &attr, raw: raw, color: commentColor)
        case .python:
            if trimmed.hasPrefix("#") {
                attr.foregroundColor = commentColor
                return
            }
            colorRegex("\\b(def|class|import|from|return|if|elif|else|for|while|with|as|try|except|None|True|False|async|await)\\b", in: &attr, raw: raw, color: keywordColor)
            colorRegex("(\"[^\"]*\"|'[^']*')", in: &attr, raw: raw, color: stringColor)
            colorRegex("#.*$", in: &attr, raw: raw, color: commentColor)
        case .json:
            colorRegex("\"[^\"]+\"(?=\\s*:)", in: &attr, raw: raw, color: keyColor)
            colorRegex(":\\s*\"[^\"]*\"", in: &attr, raw: raw, color: stringColor)
            colorRegex("\\b(true|false|null)\\b", in: &attr, raw: raw, color: keywordColor)
        case .yaml:
            if trimmed.hasPrefix("#") {
                attr.foregroundColor = commentColor
                return
            }
            colorRegex("^[\\s-]*[A-Za-z0-9_.-]+(?=:)", in: &attr, raw: raw, color: keyColor)
            colorRegex("\"[^\"]*\"|'[^']*'", in: &attr, raw: raw, color: stringColor)
        case .web:
            colorRegex("</?[A-Za-z0-9-]+|>", in: &attr, raw: raw, color: headingColor)
            colorRegex("\\b(const|let|var|function|return|if|else|export|import|from|async|await)\\b", in: &attr, raw: raw, color: keywordColor)
            colorRegex("\"[^\"]*\"|'[^']*'", in: &attr, raw: raw, color: stringColor)
        case .shell:
            if trimmed.hasPrefix("#") {
                attr.foregroundColor = commentColor
                return
            }
            colorRegex("\\b(if|then|else|fi|for|do|done|echo|export|local|set|return|exit)\\b", in: &attr, raw: raw, color: keywordColor)
            colorRegex("\"[^\"]*\"|'[^']*'", in: &attr, raw: raw, color: stringColor)
            colorRegex("#.*$", in: &attr, raw: raw, color: commentColor)
        case .plain:
            break
        }
    }

    private static func colorRegex(_ pattern: String, in attr: inout AttributedString, raw: String, color: Color) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        for match in regex.matches(in: raw, range: nsRange) {
            if let swiftRange = Range(match.range, in: raw),
               let aStart = AttributedString.Index(swiftRange.lowerBound, within: attr),
               let aEnd = AttributedString.Index(swiftRange.upperBound, within: attr) {
                attr[aStart..<aEnd].foregroundColor = color
            }
        }
    }
}
