import Foundation

enum StructuredTableText {
    static let openingMarker = "[Document table]"
    static let closingMarker = "[/Document table]"

    struct Measurement: Equatable, Sendable {
        let label: String
        let value: String
        let unit: String?
        let sourceText: String
        let sourceOffset: Int
        let sourceLength: Int
        let lineIndex: Int
    }

    struct Analysis: Equatable, Sendable {
        let measurements: [Measurement]
        let tableLineIndices: Set<Int>
        // Counts unsafe tables, including partially malformed tables whose safe rows are retained.
        let unsupportedTableCount: Int
    }

    private enum Column {
        case label, result, unit, context
    }

    private struct Row {
        let text: String
        let range: NSRange
        let lineIndex: Int

        var cells: [String] {
            text.components(separatedBy: "\t").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
    }

    static func render(rows: [[String]]) -> String {
        let lines = rows.map { cells in
            cells.map { cell in
                cell.map { character in
                    character.isNewline || character == "\t" ? " " : String(character)
                }.joined()
            }.joined(separator: "\t")
        }
        return ([openingMarker] + lines + [closingMarker]).joined(separator: "\n")
    }

    static func analyze(_ source: String) -> Analysis {
        var measurements: [Measurement] = []
        var tableLineIndices = Set<Int>()
        var unsupportedTableCount = 0
        var depth = 0
        var nested = false
        var rows: [Row] = []

        for (index, line) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let text = String(line)
            let marker = text.trimmingCharacters(in: .whitespaces)
            if marker == openingMarker {
                tableLineIndices.insert(index)
                if depth == 0 {
                    rows = []
                    nested = false
                } else {
                    nested = true
                }
                depth += 1
            } else if marker == closingMarker {
                tableLineIndices.insert(index)
                guard depth > 0 else {
                    unsupportedTableCount += 1
                    continue
                }
                depth -= 1
                if depth == 0 {
                    let parsed = nested ? ([], true) : parse(rows)
                    measurements.append(contentsOf: parsed.0)
                    if parsed.1 { unsupportedTableCount += 1 }
                }
            } else if depth > 0 {
                tableLineIndices.insert(index)
                rows.append(Row(
                    text: text,
                    range: NSRange(line.startIndex..<line.endIndex, in: source),
                    lineIndex: index
                ))
            }
        }

        // An unterminated block remains quarantined through the end of the source.
        if depth > 0 { unsupportedTableCount += 1 }
        return Analysis(
            measurements: measurements,
            tableLineIndices: tableLineIndices,
            unsupportedTableCount: unsupportedTableCount
        )
    }

    private static func parse(_ rawRows: [Row]) -> ([Measurement], Bool) {
        let rows = rawRows.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let header = rows.first else { return ([], true) }
        let columns = header.cells.compactMap(column)
        guard columns.count == header.cells.count,
              columns.filter({ $0 == .label }).count == 1,
              columns.filter({ $0 == .result }).count == 1,
              columns.filter({ $0 == .unit }).count <= 1,
              let labelIndex = columns.firstIndex(of: .label),
              let resultIndex = columns.firstIndex(of: .result) else {
            return ([], true)
        }
        let unitIndex = columns.firstIndex(of: .unit)
        var measurements: [Measurement] = []
        var unsupported = false
        for row in rows.dropFirst() {
            let cells = row.cells
            guard cells.count == columns.count,
                  !cells[labelIndex].isEmpty,
                  let result = result(in: cells[resultIndex], separateUnit: unitIndex.map { cells[$0] }),
                  !result.value.contains("/") || bloodPressureLabels.contains(normalized(cells[labelIndex])) else {
                unsupported = true
                continue
            }
            measurements.append(Measurement(
                label: cells[labelIndex],
                value: result.value,
                unit: result.unit,
                sourceText: row.text,
                sourceOffset: row.range.location,
                sourceLength: row.range.length,
                lineIndex: row.lineIndex
            ))
        }
        return (measurements, unsupported)
    }

    private static func result(in cell: String, separateUnit: String?) -> (value: String, unit: String?)? {
        guard cell.range(
            of: #"^[-+]?\d+(?:[.,]\d+)?[ \t]*[eE][-+]?\d+$"#, options: .regularExpression
        ) == nil else { return nil }
        let pattern = "^(" + valuePattern + ")"
            + (separateUnit == nil ? "(?:(?:[ \\t]+|(?=%))(" + unitPattern + "))?" : "") + "$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell)),
              let valueRange = Range(match.range(at: 1), in: cell) else { return nil }
        let unit: String?
        if let separateUnit {
            guard separateUnit.isEmpty || separateUnit.range(
                of: "^(?:" + unitPattern + ")$", options: .regularExpression
            ) != nil else { return nil }
            unit = separateUnit.isEmpty ? nil : separateUnit
        } else {
            unit = Range(match.range(at: 2), in: cell).map { String(cell[$0]) }
        }
        return (String(cell[valueRange]), unit)
    }

    private static func column(_ header: String) -> Column? {
        let header = normalized(header)
        if labelHeaders.contains(header) { return .label }
        if resultHeaders.contains(header) { return .result }
        if unitHeaders.contains(header) { return .unit }
        if contextHeaders.contains(header) { return .context }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ":."))
    }

    private static let scalarPattern = #"(?:TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?)"#
    private static let valuePattern = scalarPattern + #"(?:[ \t]*/[ \t]*"# + scalarPattern + #")?"#
    private static let unitPattern = #"(?:TOKEN_[A-Z]{4}|%|[A-Za-zµμ°][A-Za-z0-9µμ°²³⁻¹]*(?:[ \t]*[/\.^][ \t]*[A-Za-z0-9µμ°²³⁻¹+-]+)*|10\^[+-]?\d+/[A-Za-zµμ]+)"#
    private static let bloodPressureLabels: Set<String> = ["blood pressure", "bloeddruk", "bp", "arterial blood pressure"]
    private static let labelHeaders: Set<String> = [
        "test", "test name", "measurement", "measurement name", "parameter", "analyte", "marker", "name",
        "component", "determination", "investigation", "bepaling", "onderzoek", "testnaam", "meting", "naam", "analyse"
    ]
    private static let resultHeaders: Set<String> = [
        "result", "results", "value", "measured value", "test result", "current result",
        "resultaat", "uitslag", "waarde", "meetwaarde", "gemeten waarde"
    ]
    private static let unitHeaders: Set<String> = ["unit", "units", "eenheid", "eenheden"]
    private static let contextHeaders: Set<String> = [
        "reference", "reference range", "reference interval", "normal range", "normal values", "ref range",
        "referentie", "referentiewaarden", "referentiewaarde", "referentiebereik", "referentieinterval",
        "referentie interval", "normaalwaarden", "normaalwaarde", "status", "flag", "flags", "comment",
        "comments", "interpretation", "opmerking", "opmerkingen", "toelichting"
    ]
}
