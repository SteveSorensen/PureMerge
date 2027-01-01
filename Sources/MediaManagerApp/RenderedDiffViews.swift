import MediaManagerCore
import SwiftUI

// MARK: - Rendered Markdown Side-by-Side Diff View

struct RenderedMarkdownDiffView: View {
    let leftText: String
    let rightText: String
    let theme: MediaManagerTheme

    private enum MDBlockStatus {
        case same, modified, leftOnly, rightOnly
    }

    private struct AlignedMDBlockRow: Identifiable {
        let id: Int
        let left: MDBlock?
        let right: MDBlock?
        let status: MDBlockStatus
    }

    var body: some View {
        let alignedRows = buildAlignedRows(left: parseBlocks(leftText), right: parseBlocks(rightText))
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(alignedRows) { row in
                    HStack(alignment: .top, spacing: 0) {
                        // Left block
                        blockCell(block: row.left, status: row.status, isLeft: true)

                        // Center diff status gutter
                        VStack {
                            statusBadge(for: row.status)
                                .padding(.top, 10)
                            Spacer(minLength: 0)
                        }
                        .frame(width: 34)
                        .frame(maxHeight: .infinity)
                        .background(theme.subtleBG)
                        .overlay(alignment: .leading) { Divider().opacity(0.6) }
                        .overlay(alignment: .trailing) { Divider().opacity(0.6) }

                        // Right block
                        blockCell(block: row.right, status: row.status, isLeft: false)
                    }
                    .overlay(alignment: .bottom) {
                        if row.status != .same {
                            Divider().opacity(0.25)
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .background(theme.windowBG)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockCell(block: MDBlock?, status: MDBlockStatus, isLeft: Bool) -> some View {
        let bg = blockBackground(status: status, isLeft: isLeft)
        let barColor = blockAccentBar(status: status, isLeft: isLeft)

        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(barColor)
                .frame(width: 3)

            Group {
                if let block {
                    renderBlock(block)
                } else {
                    Spacer(minLength: 18)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(bg)
    }

    @ViewBuilder
    private func statusBadge(for status: MDBlockStatus) -> some View {
        switch status {
        case .same:
            Image(systemName: "equal")
                .font(.system(size: 10))
                .foregroundStyle(theme.sameColor.swiftUIColor.opacity(0.6))
        case .modified:
            Circle()
                .fill(theme.modifiedColor.swiftUIColor)
                .frame(width: 8, height: 8)
                .help("Modified block")
        case .leftOnly:
            Circle()
                .fill(theme.leftOnlyColor.swiftUIColor)
                .frame(width: 8, height: 8)
                .help("Only in Left")
        case .rightOnly:
            Circle()
                .fill(theme.rightOnlyColor.swiftUIColor)
                .frame(width: 8, height: 8)
                .help("Only in Right")
        }
    }

    private func blockBackground(status: MDBlockStatus, isLeft: Bool) -> Color {
        let alpha = theme.isDarkMode ? 0.16 : 0.09
        switch status {
        case .same: return .clear
        case .modified:
            return (isLeft ? theme.leftOnlyColor : theme.modifiedColor).swiftUIColor.opacity(alpha)
        case .leftOnly:
            return isLeft ? theme.leftOnlyColor.swiftUIColor.opacity(alpha) : Color.secondary.opacity(0.03)
        case .rightOnly:
            return !isLeft ? theme.rightOnlyColor.swiftUIColor.opacity(alpha) : Color.secondary.opacity(0.03)
        }
    }

    private func blockAccentBar(status: MDBlockStatus, isLeft: Bool) -> Color {
        switch status {
        case .same: return .clear
        case .modified:
            return (isLeft ? theme.leftOnlyColor : theme.modifiedColor).swiftUIColor.opacity(0.75)
        case .leftOnly:
            return isLeft ? theme.leftOnlyColor.swiftUIColor.opacity(0.75) : .clear
        case .rightOnly:
            return !isLeft ? theme.rightOnlyColor.swiftUIColor.opacity(0.75) : .clear
        }
    }

    private func buildAlignedRows(left: [MDBlock], right: [MDBlock]) -> [AlignedMDBlockRow] {
        let diff = right.difference(from: left)
        var removedLeftIndices = Set<Int>()
        var insertedRightIndices = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removedLeftIndices.insert(offset)
            case .insert(let offset, _, _): insertedRightIndices.insert(offset)
            }
        }

        var rows: [AlignedMDBlockRow] = []
        var li = 0
        var ri = 0
        var rowID = 0

        while li < left.count || ri < right.count {
            var leftRun: [MDBlock] = []
            while li < left.count && removedLeftIndices.contains(li) {
                leftRun.append(left[li])
                li += 1
            }
            var rightRun: [MDBlock] = []
            while ri < right.count && insertedRightIndices.contains(ri) {
                rightRun.append(right[ri])
                ri += 1
            }

            if !leftRun.isEmpty || !rightRun.isEmpty {
                let count = max(leftRun.count, rightRun.count)
                for k in 0..<count {
                    let l = k < leftRun.count ? leftRun[k] : nil
                    let r = k < rightRun.count ? rightRun[k] : nil
                    let st: MDBlockStatus = (l != nil && r != nil) ? .modified : (l != nil ? .leftOnly : .rightOnly)
                    rows.append(AlignedMDBlockRow(id: rowID, left: l, right: r, status: st))
                    rowID += 1
                }
            }

            if li < left.count && ri < right.count {
                rows.append(AlignedMDBlockRow(id: rowID, left: left[li], right: right[ri], status: .same))
                rowID += 1
                li += 1
                ri += 1
            }
        }
        return rows
    }

    private enum MDBlock: Equatable {
        case heading(Int, String)
        case quote(String)
        case bullet(String)
        case code(String)
        case divider
        case paragraph(String)
    }

    private func parseBlocks(_ raw: String) -> [MDBlock] {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        var blocks: [MDBlock] = []
        var inCode = false
        var codeBuffer: [String] = []
        var paraBuffer: [String] = []

        func flushPara() {
            let joined = paraBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paraBuffer.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flushPara()
                if inCode {
                    blocks.append(.code(codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    inCode = false
                } else {
                    inCode = true
                }
                continue
            }
            if inCode {
                codeBuffer.append(line)
                continue
            }
            if trimmed.isEmpty {
                flushPara()
            } else if trimmed == "---" || trimmed == "***" {
                flushPara()
                blocks.append(.divider)
            } else if trimmed.hasPrefix("### ") {
                flushPara()
                blocks.append(.heading(3, String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                flushPara()
                blocks.append(.heading(2, String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                flushPara()
                blocks.append(.heading(1, String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("> ") {
                flushPara()
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushPara()
                blocks.append(.bullet(String(trimmed.dropFirst(2))))
            } else {
                paraBuffer.append(trimmed)
            }
        }
        flushPara()
        if !codeBuffer.isEmpty {
            blocks.append(.code(codeBuffer.joined(separator: "\n")))
        }
        return blocks
    }

    @ViewBuilder
    private func renderBlock(_ block: MDBlock) -> some View {
        let base = theme.bodyFontSize
        switch block {
        case .heading(let level, let text):
            let size: CGFloat = level == 1 ? base + 8 : (level == 2 ? base + 4 : base + 2)
            Text(inlineMarkdown(text))
                .font(.system(size: size, weight: .bold))
                .padding(.top, level == 1 ? 6 : 4)
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.accentColor.swiftUIColor.opacity(0.6))
                    .frame(width: 3)
                Text(inlineMarkdown(text))
                    .font(.system(size: base))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        case .bullet(let text):
            HStack(alignment: .top, spacing: 8) {
                Text("•")
                    .font(.system(size: base, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(inlineMarkdown(text))
                    .font(.system(size: base))
            }
            .padding(.leading, 6)
        case .code(let code):
            Text(code)
                .font(.system(size: max(11, base - 1.5), design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.subtleBG, in: RoundedRectangle(cornerRadius: 8))
        case .divider:
            Divider().padding(.vertical, 4)
        case .paragraph(let text):
            Text(inlineMarkdown(text))
                .font(.system(size: base))
                .lineSpacing(3)
        }
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

// MARK: - Rendered CSV / TSV Side-by-Side Table Diff View

struct RenderedCSVTableDiffView: View {
    let leftText: String
    let rightText: String
    let isTSV: Bool
    let theme: MediaManagerTheme

    private let engine = CSVDiffEngine()

    var body: some View {
        let table = engine.diff(leftText: leftText, rightText: rightText, isTSV: isTSV)
        let colWidth: CGFloat = 136

        if table.rows.isEmpty {
            Text("Empty table")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.windowBG)
        } else {
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(table.rows) { row in
                        HStack(spacing: 0) {
                            // Row number
                            Text("\(row.rowIndex)")
                                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                                .padding(.trailing, 8)
                                .frame(maxHeight: .infinity)
                                .background(theme.subtleBG)

                            // Left cells
                            HStack(spacing: 0) {
                                ForEach(0..<table.columnCount, id: \.self) { c in
                                    let val = c < row.leftCells.count ? row.leftCells[c] : ""
                                    let st = c < row.cellStatuses.count ? row.cellStatuses[c] : .same
                                    Text(val.isEmpty ? " " : val)
                                        .font(.system(size: theme.smallFontSize, weight: row.isHeader ? .semibold : .regular).monospacedDigit())
                                        .foregroundStyle(cellTextColor(st, isLeft: true, isHeader: row.isHeader))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(width: colWidth, alignment: .leading)
                                        .background(cellBG(st, isLeft: true, isHeader: row.isHeader))
                                        .overlay(alignment: .trailing) { Divider().opacity(0.45) }
                                }
                            }

                            // Center status divider
                            HStack {
                                Image(systemName: row.hasDifference ? "exclamationmark.circle.fill" : "equal")
                                    .font(.system(size: 11))
                                    .foregroundStyle(row.hasDifference ? theme.modifiedColor.swiftUIColor : theme.sameColor.swiftUIColor)
                            }
                            .frame(width: 38)
                            .frame(maxHeight: .infinity)
                            .background(theme.subtleBG)
                            .overlay(alignment: .leading) { Divider() }
                            .overlay(alignment: .trailing) { Divider() }

                            // Right cells
                            HStack(spacing: 0) {
                                ForEach(0..<table.columnCount, id: \.self) { c in
                                    let val = c < row.rightCells.count ? row.rightCells[c] : ""
                                    let st = c < row.cellStatuses.count ? row.cellStatuses[c] : .same
                                    Text(val.isEmpty ? " " : val)
                                        .font(.system(size: theme.smallFontSize, weight: row.isHeader ? .semibold : .regular).monospacedDigit())
                                        .foregroundStyle(cellTextColor(st, isLeft: false, isHeader: row.isHeader))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(width: colWidth, alignment: .leading)
                                        .background(cellBG(st, isLeft: false, isHeader: row.isHeader))
                                        .overlay(alignment: .trailing) { Divider().opacity(0.45) }
                                }
                            }
                        }
                        .overlay(alignment: .bottom) { Divider().opacity(row.isHeader ? 0.9 : 0.4) }
                    }
                }
            }
            .background(theme.windowBG)
        }
    }

    private func cellBG(_ status: CSVCellDiffStatus, isLeft: Bool, isHeader: Bool) -> Color {
        if isHeader && status == .same { return theme.subtleBG }
        switch status {
        case .same: return .clear
        case .modified: return theme.modifiedColor.swiftUIColor.opacity(theme.isDarkMode ? 0.2 : 0.14)
        case .leftOnly: return isLeft ? theme.leftOnlyColor.swiftUIColor.opacity(0.14) : Color.secondary.opacity(0.04)
        case .rightOnly: return !isLeft ? theme.rightOnlyColor.swiftUIColor.opacity(0.14) : Color.secondary.opacity(0.04)
        }
    }

    private func cellTextColor(_ status: CSVCellDiffStatus, isLeft: Bool, isHeader: Bool) -> Color {
        switch status {
        case .same: return isHeader ? .primary : .secondary
        case .modified: return theme.modifiedColor.swiftUIColor
        case .leftOnly: return isLeft ? theme.leftOnlyColor.swiftUIColor : .secondary
        case .rightOnly: return !isLeft ? theme.rightOnlyColor.swiftUIColor : .secondary
        }
    }
}
