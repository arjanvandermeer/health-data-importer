import Foundation
import Testing
import ZIPFoundation
@testable import HealthDataImporterCore

struct SpreadsheetWorkbookReaderTests {
    @Test func workbookPipelineValidatesAllSixtyValuesWithSourceDates() async throws {
        let source = try XLSXDocumentExtractor().extractText(from: sample)
        let sourceRows = source.components(separatedBy: "\n").filter { $0.hasPrefix("Row ") }.dropFirst()
        var observations: [[String: String]] = []
        for (index, line) in sourceRows.enumerated() {
            observations.append(["name": "Weight", "value": String(Double(700 + index) / 10).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression), "unit": "kg", "sourceText": line, "date": "2099-01-01"])
            observations.append(["name": "Blood Glucose", "value": String(Double(45 + index % 10) / 10).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression), "unit": "mmol/L", "sourceText": line, "date": "2099-01-01"])
        }
        let response = String(decoding: try JSONSerialization.data(withJSONObject: ["observations": observations]), as: UTF8.self)
        let pipeline = HealthDataImportPipeline(
            readDocument: { try DocumentReader.importDocument(from: $0) },
            inferDocumentDate: { DocumentDateInferrer.inferPrimaryDate(from: $0)?.date },
            validateInput: { try PromptInjectionValidator.validate(document: $0) },
            extractModelResult: { _, _, _ in try ModelExtractionResult(content: response, promptSource: .builtInDefault) },
            validateIdentity: { PatientIdentityValidator.validate(extracted: $0.patient, activeUser: .init(
                localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
                contactsStatus: "fixture has no patient identity", healthKitDateOfBirth: nil, healthKitStatus: "not requested")) },
            validateResult: { try HealthKitValidator(catalog: HealthKitMetricCatalog.load()).validate(response: $0, identityValidation: $1) },
            formatResult: { try OutputFormatter.prettyPrinted($0) }
        )
        let result = try await pipeline.processImport(at: sample, configuration: .init(apiKey: "test-only", model: "test-model", apiKeySource: "test"))
        let root = try #require(JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any])
        let validation = try #require(root["validation"] as? [String: Any])
        let validated = try #require(validation["observations"] as? [[String: Any]])
        #expect(validated.count == 60)
        #expect(validated.allSatisfy { $0["decision"] as? String == "accept" })
        var ids: Set<String> = []
        for index in 0..<30 {
            for metric in 0..<2 {
                let row = validated[index * 2 + metric]
                #expect(row["date"] as? String == String(format: "2026-07-%02d", 1 + index / 2))
                #expect(row["time"] as? String == (index.isMultiple(of: 2) ? "08:00:00Z" : "20:00:00Z"))
                let evidence = try #require(row["sourceEvidence"] as? [String: Any])
                ids.insert(try #require(evidence["occurrenceID"] as? String))
                let expected = metric == 0 ? Double(700 + index) / 10 : Double(45 + index % 10) / 10
                #expect(Double(row["value"] as? String ?? "") == expected)
                #expect(row["unit"] as? String == (metric == 0 ? "kg" : "mmol/L"))
            }
        }
        #expect(ids.count == 60)
    }
    private var sample: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Samples/dummy_health_measurements.xlsx")
    }

    @Test func physicalWorkbookRetainsAllThirtyRowAssociations() throws {
        let reader = try BoundedOOXMLArchiveReader(url: sample)
        let paths = try reader.entryPaths(in: sample)
        #expect(paths.contains("xl/sharedStrings.xml"))
        let text = try XLSXDocumentExtractor().extractText(from: sample)
        #expect(text.components(separatedBy: "\n").filter { $0.hasPrefix("Row ") }.count == 31)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let start = try #require(formatter.date(from: "2026-07-01 08:00:00"))
        for index in 0..<30 {
            let row = index + 2
            let line = try #require(text.components(separatedBy: "\n").first { $0.hasPrefix("Row \(row):") })
            #expect(line.contains("[column A; row \(row)] Timestamp (UTC) " + formatter.string(from: start.addingTimeInterval(Double(index) * 43_200)) + "Z"))
            let weight = String(Double(700 + index) / 10).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
            #expect(line.contains("[column B; row \(row)] Weight \(weight) kg"))
            #expect(line.contains("[column C; row \(row)] Blood glucose "))
            let glucose = String(Double(45 + index % 10) / 10).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
            #expect(line.contains("[column C; row \(row)] Blood glucose \(glucose) mmol/L"))
        }
        let dates = try SourceDateResolver(source: text)
        #expect(!text.contains("[B12]"))
        #expect(!text.contains("B12"))
        #expect(try ObservationCandidateExtractor.extract(from: text).allSatisfy { $0.deterministicName != "B12" })
        for line in text.components(separatedBy: "\n").dropFirst(2) {
            let span = (text as NSString).range(of: line)
            let date = try #require(dates.date(at: span.location))
            let time = try #require(SourceTimeResolver.time(in: text, at: span.location, date: date))
            #expect(["08:00:00Z", "20:00:00Z"].contains(time.originalText))
        }
    }

    @Test func resolvesRelationshipsInsteadOfWorksheetFilenameOrder() throws {
        let text = try extracted(sheets: [
            ("Second", "sheet9.xml", "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>Second sheet</t></is></c></row>"),
            ("First", "sheet1.xml", "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>First sheet</t></is></c></row>")
        ])
        #expect(try #require(text.range(of: "Second sheet")).lowerBound < #require(text.range(of: "First sheet")).lowerBound)
    }

    @Test(arguments: [false, true])
    func convertsBothExcelDateSystemsAndPreservesTimes(use1904: Bool) throws {
        let serial = use1904 ? "0.5" : "1462.5"
        let text = try extracted(rows: "<row r=\"1\"><c r=\"A1\" s=\"1\"><v>\(serial)</v></c></row>", use1904: use1904)
        #expect(text.contains("1904-01-01 12:00:00"))
    }

    @Test func dateOnlyAndBlankCellsDoNotInventTimeOrValues() throws {
        let text = try extracted(rows: "<row r=\"1\"><c r=\"A1\" s=\"2\"><v>46204</v></c><c r=\"B1\"/></row>")
        #expect(text.contains("[column A; row 1] 2026-07-01 (Excel serial 46204; 1900 date system) | [column B; row 1] "))
        #expect(!text.contains("00:00"))
    }

    @Test(arguments: [
        "<c r=\"A1\" s=\"1\"><v>60</v></c>",
        "<c r=\"A1\" s=\"2\"><v>46204.5</v></c>",
        "<c r=\"A1\" s=\"99\"><v>10</v></c>",
        "<c r=\"A1\"><v>nan</v></c>",
        "<c r=\"A1\" t=\"s\"><v>99</v></c>",
        "<c r=\"A1\" t=\"b\"><v>1</v></c>",
        "<c r=\"A1\" t=\"e\"><v>#VALUE!</v></c>",
        "<c r=\"A1\"><f>1+1</f></c>",
        "<c r=\"A1\"><f>1+1</f><v>2</v></c>",
        "<c r=\"A2\"><v>2</v></c>",
        "<c r=\"A1\"/><c r=\"A1\"/>",
        "<c r=\"A1\" t=\"d\"><v>07/08/2026</v></c>"
    ])
    func rejectsUnsafeCellSemantics(cells: String) throws {
        #expect(throws: SpreadsheetReadError.self) { try extracted(rows: "<row r=\"1\">\(cells)</row>") }
    }

    @Test func retainsISOAndAmbiguousTextWithoutCoercion() throws {
        let text = try extracted(rows: "<row r=\"1\"><c r=\"A1\" t=\"d\"><v>2026-07-01T08:00:00Z</v></c><c r=\"B1\" t=\"str\"><v>07/08/2026</v></c></row>")
        #expect(text.contains("2026-07-01T08:00:00Z"))
        #expect(text.contains("07/08/2026"))
    }

    @Test func rejectsMissingRelationshipsExternalTargetsAndDTD() throws {
        for replacement in ["", "<Relationships><Relationship Type=\"x/officeDocument\" Target=\"https://example.com/a\" TargetMode=\"External\"/></Relationships>", "<!DOCTYPE root [<!ENTITY a 'x'>]><Relationships/>"] {
            #expect(throws: (any Error).self) { try extracted(overrides: ["_rels/.rels": replacement]) }
        }
    }

    private func extracted(rows: String = "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>", use1904: Bool = false,
                           sheets: [(String, String, String)]? = nil, overrides: [String: String] = [:]) throws -> String {
        let sheets = sheets ?? [("Measurements", "sheet1.xml", rows)]
        var parts: [String: String] = [
            "_rels/.rels": "<Relationships><Relationship Type=\"x/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>",
            "xl/workbook.xml": "<workbook xmlns:r=\"urn:r\"><workbookPr date1904=\"\(use1904 ? 1 : 0)\"/><sheets>" + sheets.enumerated().map { "<sheet name=\"\($0.element.0)\" r:id=\"r\($0.offset)\"/>" }.joined() + "</sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships><Relationship Type=\"x/styles\" Target=\"styles.xml\"/>" + sheets.enumerated().map { "<Relationship Id=\"r\($0.offset)\" Type=\"x/worksheet\" Target=\"worksheets/\($0.element.1)\"/>" }.joined() + "</Relationships>",
            "xl/styles.xml": "<styleSheet><numFmts><numFmt numFmtId=\"164\" formatCode=\"yyyy-mm-dd hh:mm:ss\"/></numFmts><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"164\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>"
        ]
        for (_, path, rows) in sheets { parts["xl/worksheets/" + path] = "<worksheet><sheetData>\(rows)</sheetData></worksheet>" }
        parts.merge(overrides) { _, new in new }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let archive = try Archive(url: url, accessMode: .create)
            for (path, text) in parts.sorted(by: { $0.key < $1.key }) {
                let data = Data(text.utf8)
                try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                    data.subdata(in: Int(position)..<Int(position) + size)
                }
            }
        }
        return try XLSXDocumentExtractor().extractText(from: url)
    }
}
