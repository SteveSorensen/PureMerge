import Foundation

public enum CSVCellDiffStatus: Sendable, Equatable {
    case same
    case modified
    case leftOnly
    case rightOnly
}

public struct CSVRowDiff: Identifiable, Sendable {
    public let id: Int
    public let rowIndex: Int
    public let leftCells: [String]
    public let rightCells: [String]
    public let cellStatuses: [CSVCellDiffStatus]
    public let isHeader: Bool

    public var hasDifference: Bool {
        cellStatuses.contains(where: { $0 != .same })
    }
}

public struct CSVTableDiffResult: Sendable {
    public let columnCount: Int
    public let rows: [CSVRowDiff]
    public let changedCellCount: Int
}

public struct CSVDiffEngine: Sendable {
    public init() {}

    /// Parses RFC-4180 CSV or TSV text into rows of cell strings.
    public func parse(_ text: String, delimiter: Character = ",") -> [[String]] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(normalized)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }

    public func diff(leftText: String, rightText: String, isTSV: Bool = false) -> CSVTableDiffResult {
        let delim: Character = isTSV ? "\t" : ","
        let leftRows = parse(leftText, delimiter: delim)
        let rightRows = parse(rightText, delimiter: delim)

        let rowCount = max(leftRows.count, rightRows.count)
        let colCount = max(
            leftRows.map(\.count).max() ?? 0,
            rightRows.map(\.count).max() ?? 0
        )

        var outRows: [CSVRowDiff] = []
        var changedCells = 0

        for r in 0..<rowCount {
            let hasLeft = r < leftRows.count
            let hasRight = r < rightRows.count
            let lRaw = hasLeft ? leftRows[r] : []
            let rRaw = hasRight ? rightRows[r] : []

            var lCells: [String] = []
            var rCells: [String] = []
            var statuses: [CSVCellDiffStatus] = []

            for c in 0..<colCount {
                let lv = c < lRaw.count ? lRaw[c] : ""
                let rv = c < rRaw.count ? rRaw[c] : ""
                lCells.append(lv)
                rCells.append(rv)

                let st: CSVCellDiffStatus
                if hasLeft && !hasRight {
                    st = .leftOnly
                    changedCells += 1
                } else if !hasLeft && hasRight {
                    st = .rightOnly
                    changedCells += 1
                } else if lv == rv {
                    st = .same
                } else {
                    st = .modified
                    changedCells += 1
                }
                statuses.append(st)
            }

            outRows.append(CSVRowDiff(
                id: r,
                rowIndex: r + 1,
                leftCells: lCells,
                rightCells: rCells,
                cellStatuses: statuses,
                isHeader: r == 0
            ))
        }

        return CSVTableDiffResult(columnCount: colCount, rows: outRows, changedCellCount: changedCells)
    }
}
