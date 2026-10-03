import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum SpreadsheetReadError: LocalizedError {
    case unsupported(String)
    var errorDescription: String? {
        switch self { case .unsupported(let reason): "This spreadsheet cannot be imported: \(reason)" }
    }
}

/// A conservative OOXML subset. Unsupported cell semantics fail before extraction, not after a model call.
struct SpreadsheetWorkbookReader {
    let archive: any OOXMLArchiveReading
    let url: URL

    func text() throws -> String {
        let rootRelationships = try xml("_rels/.rels")
        let workbookPath = try target(rootRelationships, suffix: "/officeDocument", base: "")
        let workbook = try xml(workbookPath)
        guard workbook.name == "workbook", workbook.child("externalReferences") == nil else {
            throw fail("unsupported workbook or external references")
        }
        let base = (workbookPath as NSString).deletingLastPathComponent
        let relations = try xml(base + "/_rels/" + (workbookPath as NSString).lastPathComponent + ".rels")
        let dateSystem = workbook.child("workbookPr")?.attributes["date1904"] ?? "0"
        guard ["0", "1", "false", "true"].contains(dateSystem) else { throw fail("invalid date system") }
        let uses1904 = ["1", "true"].contains(dateSystem)
        let sharedPath = try optionalTarget(relations, suffix: "/sharedStrings", base: base)
        let strings = try sharedPath.map { try xml($0).children.filter { $0.name == "si" }.map { $0.allText() } } ?? []
        let stylesPath = try optionalTarget(relations, suffix: "/styles", base: base)
        let styles = try stylesPath.map { try xml($0) }
        let sheets = workbook.child("sheets")?.children ?? []
        guard !sheets.isEmpty, sheets.count <= 32 else { throw fail("missing or excessive worksheets") }
        var seenIDs: Set<String> = []
        var seenNames: Set<String> = []
        var seenPaths: Set<String> = []
        return try sheets.map { sheet in
            try Task.checkCancellation()
            guard let id = sheet.attributes["r:id"], seenIDs.insert(id).inserted,
                  let name = sheet.attributes["name"], !name.isEmpty, seenNames.insert(name).inserted else {
                throw fail("invalid worksheet identity")
            }
            let matching = relations.children.filter { $0.attributes["Id"] == id }
            guard matching.count == 1, matching[0].attributes["Type"]?.hasSuffix("/worksheet") == true else {
                throw fail("missing worksheet relationship")
            }
            let path = try resolve(matching[0], base: base)
            guard seenPaths.insert(path).inserted else { throw fail("duplicate worksheet target") }
            return try renderSheet(xml(path), name: name, path: path, strings: strings, styles: styles, uses1904: uses1904)
        }.joined(separator: "\n\n")
    }

    private func renderSheet(_ sheet: SpreadsheetXML.Node, name: String, path: String,
                             strings: [String], styles: SpreadsheetXML.Node?, uses1904: Bool) throws -> String {
        guard sheet.name == "worksheet", let rows = sheet.child("sheetData")?.children,
              rows.count <= 10_000, sheet.child("mergeCells") == nil else {
            throw fail("missing rows, excessive rows or merged cells")
        }
        var headers: [String: String] = [:]
        var priorRow = 0
        var output = ["Sheet: \(inline(name)) (\(path))"]
        for row in rows {
            try Task.checkCancellation()
            guard row.name == "row", let number = Int(row.attributes["r"] ?? ""), number > priorRow,
                  number <= 1_048_576, row.children.count <= 256 else { throw fail("invalid row order or size") }
            priorRow = number
            var columns: Set<String> = []
            var values: [String] = []
            for cell in row.children {
                guard cell.name == "c", let reference = cell.attributes["r"],
                      reference.range(of: "^[A-Z]{1,3}\(number)$", options: .regularExpression) != nil else {
                    throw fail("invalid cell coordinate")
                }
                let column = String(reference.prefix(while: { $0.isLetter }))
                guard columns.insert(column).inserted else { throw fail("duplicate cell coordinate") }
                // A1-style B12 is a medical term to both tokenization and models. Keep coordinates explicit but separated.
                let coordinate = "[column \(column); row \(number)]"
                let header = headers[column] ?? ""
                let value = try cellValue(cell, strings: strings, styles: styles, uses1904: uses1904,
                                          utc: header.uppercased().contains("(UTC)"))
                if number == rows.first.flatMap({ Int($0.attributes["r"] ?? "") }) {
                    // Only explicit text cells supply column headings, never numeric first-row values.
                    if ["s", "inlineStr", "str"].contains(cell.attributes["t"] ?? "") { headers[column] = value }
                    values.append("\(coordinate) \(value)")
                } else {
                    let parts = headingAndUnit(header)
                    values.append("\(coordinate) \(parts.name) \(value)\(value.isEmpty ? "" : parts.unit.map { " " + $0 } ?? "")")
                }
            }
            output.append("Row \(number): " + values.joined(separator: " | "))
        }
        return output.joined(separator: "\n")
    }

    private func cellValue(_ cell: SpreadsheetXML.Node, strings: [String], styles: SpreadsheetXML.Node?,
                           uses1904: Bool, utc: Bool) throws -> String {
        guard cell.child("f") == nil else { throw fail("formula cells must be exported as values first") }
        let raw = cell.child("v")?.text ?? ""
        switch cell.attributes["t"] ?? "n" {
        case "s":
            guard let index = Int(raw), strings.indices.contains(index) else { throw fail("invalid shared string") }
            return inline(strings[index])
        case "inlineStr": return inline(cell.child("is")?.allText() ?? "")
        case "str": return inline(raw)
        case "d":
            guard raw.range(of: #"^\d{4}-\d{2}-\d{2}(?:T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})?)?$"#, options: .regularExpression) != nil,
                  DocumentDateInferrer.dateMatches(in: raw).first?.date != nil else { throw fail("invalid ISO date cell") }
            return raw
        case "n":
            if raw.isEmpty { return "" }
            guard let number = Double(raw), number.isFinite else { throw fail("invalid numeric cell") }
            let format = try numberFormat(cell, styles: styles)
            if format == "General" || ["0", "0.00", "#,##0", "#,##0.00"].contains(format) { return raw }
            return try excelDate(raw, format: format, uses1904: uses1904, utc: utc)
        default: throw fail("unsupported cell type")
        }
    }

    private func numberFormat(_ cell: SpreadsheetXML.Node, styles: SpreadsheetXML.Node?) throws -> String {
        guard let style = cell.attributes["s"] else { return "General" }
        guard let index = Int(style), let formats = styles?.child("cellXfs")?.children,
              formats.indices.contains(index), let id = Int(formats[index].attributes["numFmtId"] ?? "0") else {
            throw fail("invalid cell style")
        }
        let builtins = [0: "General", 1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00",
                        14: "mm-dd-yy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy", 22: "m/d/yy h:mm"]
        if let builtin = builtins[id] { return builtin }
        let custom = styles?.child("numFmts")?.children.filter { $0.attributes["numFmtId"] == String(id) } ?? []
        guard custom.count == 1, let format = custom[0].attributes["formatCode"] else { throw fail("unsupported number format") }
        return format
    }

    private func excelDate(_ raw: String, format: String, uses1904: Bool, utc: Bool) throws -> String {
        let dateOnly = ["yyyy-mm-dd", "mm-dd-yy", "d-mmm-yy", "d-mmm", "mmm-yy", "m/d/yy", "mm/dd/yyyy"]
        let timed = ["yyyy-mm-dd hh:mm:ss", "yyyy-mm-dd h:mm:ss", "yyyy-mm-dd hh:mm", "m/d/yy h:mm"]
        guard dateOnly.contains(format) || timed.contains(format), let serial = Double(raw), serial >= 0,
              serial < 2_950_000, uses1904 || (serial >= 1 && floor(serial) != 60) else {
            throw fail("ambiguous date format or invalid Excel serial")
        }
        let seconds = serial * 86_400
        guard abs(seconds - seconds.rounded()) < 0.001,
              !dateOnly.contains(format) || serial == floor(serial) else { throw fail("date precision would be lost") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let epoch = formatter.date(from: uses1904 ? "1904-01-01" : "1899-12-31")!
        let leapCorrection = !uses1904 && serial >= 61 ? 86_400.0 : 0
        let value = epoch.addingTimeInterval(seconds.rounded() - leapCorrection)
        formatter.dateFormat = dateOnly.contains(format) ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: value) + (utc && timed.contains(format) ? "Z" : "")
            + " (Excel serial \(raw); \(uses1904 ? "1904" : "1900") date system)"
    }

    private func headingAndUnit(_ header: String) -> (name: String, unit: String?) {
        guard let open = header.lastIndex(of: "("), header.hasSuffix(")") else { return (header, nil) }
        let unit = String(header[header.index(after: open)..<header.index(before: header.endIndex)])
        if unit.uppercased() == "UTC" { return (header, nil) }
        return (String(header[..<open]).trimmingCharacters(in: .whitespaces), unit)
    }
    private func xml(_ path: String) throws -> SpreadsheetXML.Node { try SpreadsheetXML.parse(archive.data(in: url, at: path)) }
    private func target(_ relations: SpreadsheetXML.Node, suffix: String, base: String) throws -> String {
        guard let path = try optionalTarget(relations, suffix: suffix, base: base) else { throw fail("missing \(suffix) relationship") }
        return path
    }
    private func optionalTarget(_ relations: SpreadsheetXML.Node, suffix: String, base: String) throws -> String? {
        let matches = relations.children.filter { $0.attributes["Type"]?.hasSuffix(suffix) == true }
        guard matches.count <= 1 else { throw fail("duplicate relationship") }
        return try matches.first.map { try resolve($0, base: base) }
    }
    private func resolve(_ relation: SpreadsheetXML.Node, base: String) throws -> String {
        guard relation.attributes["TargetMode"] != "External", let target = relation.attributes["Target"],
              !target.contains(":"), !target.contains("\\"), !target.contains("%"),
              !target.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            throw fail("unsafe or external relationship")
        }
        return target.hasPrefix("/") ? String(target.dropFirst()) : (base.isEmpty ? target : base + "/" + target)
    }
    private func inline(_ text: String) -> String { text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ") }
    private func fail(_ reason: String) -> SpreadsheetReadError { .unsupported(reason) }
}

private final class SpreadsheetXML: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
        func child(_ name: String) -> Node? { children.first { $0.name == name } }
        func allText() -> String { text + children.map { $0.allText() }.joined() }
    }
    private var stack: [Node] = []
    private var root: Node?
    private var count = 0
    static func parse(_ data: Data) throws -> Node {
        // OOXML parts are UTF-8. DTD/entity declarations are never needed for supported workbooks.
        guard let text = String(data: data, encoding: .utf8), !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw SpreadsheetReadError.unsupported("unsupported XML encoding or declarations")
        }
        let delegate = SpreadsheetXML()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else { throw SpreadsheetReadError.unsupported("invalid workbook XML") }
        return root
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        count += 1
        guard stack.count < 32, count <= 200_000, !Task.isCancelled else { parser.abortParsing(); return }
        let node = Node(String(elementName.split(separator: ":").last ?? Substring(elementName)), attributes)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = stack.popLast() }
}
