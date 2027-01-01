import Foundation

public struct TextCompareOptions: Hashable, Sendable {
    public var ignoreWhitespace: Bool
    public var ignoreCase: Bool
    public var ignoreLineEndings: Bool

    public init(
        ignoreWhitespace: Bool = false,
        ignoreCase: Bool = false,
        ignoreLineEndings: Bool = true
    ) {
        self.ignoreWhitespace = ignoreWhitespace
        self.ignoreCase = ignoreCase
        self.ignoreLineEndings = ignoreLineEndings
    }
}

public enum DiffHunkKind: Sendable {
    case context
    case modified
    case addedLeft
    case addedRight
    case merged
}

public struct DiffHunk: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var kind: DiffHunkKind
    public var leftLines: [String]
    public var rightLines: [String]
    public let leftStartLine: Int
    public let rightStartLine: Int

    public init(
        id: UUID = UUID(),
        kind: DiffHunkKind,
        leftLines: [String],
        rightLines: [String],
        leftStartLine: Int,
        rightStartLine: Int
    ) {
        self.id = id
        self.kind = kind
        self.leftLines = leftLines
        self.rightLines = rightLines
        self.leftStartLine = leftStartLine
        self.rightStartLine = rightStartLine
    }
}

public struct IntraLineSegment: Hashable, Sendable {
    public let text: String
    public let isChanged: Bool

    public init(text: String, isChanged: Bool) {
        self.text = text
        self.isChanged = isChanged
    }
}

public struct LineDiffEngine: Sendable {
    public init() {}

    public func diff(
        leftText: String,
        rightText: String,
        options: TextCompareOptions = TextCompareOptions()
    ) -> [DiffHunk] {
        let leftRaw = splitLines(leftText, normalizeEndings: options.ignoreLineEndings)
        let rightRaw = splitLines(rightText, normalizeEndings: options.ignoreLineEndings)

        let leftNorm = leftRaw.map { normalize($0, options: options) }
        let rightNorm = rightRaw.map { normalize($0, options: options) }

        let difference = rightNorm.difference(from: leftNorm)
        var removedIndices = Set<Int>()
        var insertedIndices = Set<Int>()

        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                removedIndices.insert(offset)
            case .insert(let offset, _, _):
                insertedIndices.insert(offset)
            }
        }

        var hunks: [DiffHunk] = []
        var lIdx = 0
        var rIdx = 0

        while lIdx < leftRaw.count || rIdx < rightRaw.count {
            if lIdx < leftRaw.count && rIdx < rightRaw.count && !removedIndices.contains(lIdx) && !insertedIndices.contains(rIdx) {
                let startL = lIdx + 1
                let startR = rIdx + 1
                var ctxL: [String] = []
                var ctxR: [String] = []
                while lIdx < leftRaw.count && rIdx < rightRaw.count && !removedIndices.contains(lIdx) && !insertedIndices.contains(rIdx) {
                    ctxL.append(leftRaw[lIdx])
                    ctxR.append(rightRaw[rIdx])
                    lIdx += 1
                    rIdx += 1
                }
                hunks.append(DiffHunk(kind: .context, leftLines: ctxL, rightLines: ctxR, leftStartLine: startL, rightStartLine: startR))
            } else {
                let startL = lIdx + 1
                let startR = rIdx + 1
                var modL: [String] = []
                var modR: [String] = []
                while lIdx < leftRaw.count && removedIndices.contains(lIdx) {
                    modL.append(leftRaw[lIdx])
                    lIdx += 1
                }
                while rIdx < rightRaw.count && insertedIndices.contains(rIdx) {
                    modR.append(rightRaw[rIdx])
                    rIdx += 1
                }
                let kind: DiffHunkKind
                if !modL.isEmpty && !modR.isEmpty { kind = .modified }
                else if !modL.isEmpty { kind = .addedLeft }
                else { kind = .addedRight }

                hunks.append(DiffHunk(kind: kind, leftLines: modL, rightLines: modR, leftStartLine: startL, rightStartLine: startR))
            }
        }
        return hunks
    }

    /// Computes token/word-level intra-line diff segments for two modified lines.
    public func intraLineDiff(left: String, right: String) -> (left: [IntraLineSegment], right: [IntraLineSegment]) {
        let leftTokens = tokenize(left)
        let rightTokens = tokenize(right)

        let diff = rightTokens.difference(from: leftTokens)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }

        let leftSegs = coalesce(tokens: leftTokens, changedIndices: removed)
        let rightSegs = coalesce(tokens: rightTokens, changedIndices: inserted)
        return (leftSegs, rightSegs)
    }

    public func renderLeft(from hunks: [DiffHunk]) -> String {
        hunks.flatMap(\.leftLines).joined(separator: "\n")
    }

    public func renderRight(from hunks: [DiffHunk]) -> String {
        hunks.flatMap(\.rightLines).joined(separator: "\n")
    }

    private func splitLines(_ text: String, normalizeEndings: Bool) -> [String] {
        let cleaned = normalizeEndings
            ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            : text
        return cleaned.components(separatedBy: "\n")
    }

    private func normalize(_ line: String, options: TextCompareOptions) -> String {
        var result = line
        if options.ignoreWhitespace {
            result = result
                .trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        }
        if options.ignoreCase {
            result = result.lowercased()
        }
        return result
    }

    private func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsWord: Bool?

        for ch in line {
            let isWord = ch.isLetter || ch.isNumber || ch == "_"
            if let prev = currentIsWord, prev == isWord && isWord {
                current.append(ch)
            } else {
                if !current.isEmpty { tokens.append(current) }
                current = String(ch)
                currentIsWord = isWord
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private func coalesce(tokens: [String], changedIndices: Set<Int>) -> [IntraLineSegment] {
        var out: [IntraLineSegment] = []
        for (idx, tok) in tokens.enumerated() {
            let changed = changedIndices.contains(idx)
            if let last = out.last, last.isChanged == changed {
                out[out.count - 1] = IntraLineSegment(text: last.text + tok, isChanged: changed)
            } else {
                out.append(IntraLineSegment(text: tok, isChanged: changed))
            }
        }
        return out
    }
}
