import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func tokenizesNamesAndNumericValues() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Patient name: Alex Sample
    Doctor: Dr Jane Clinician
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    Height 178 cm
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Patient name: TOKEN_AAAA"))
    #expect(tokenized.contains("Doctor: TOKEN_AAAB"))
    #expect(tokenized.contains("Blood Pressure: TOKEN_AAAC/TOKEN_AAAD mmHg"))
    #expect(tokenized.contains("date: TOKEN_AAAE october TOKEN_AAAF"))
    #expect(tokenized.contains("Height TOKEN_AAAG cm"))
    #expect(!tokenized.contains("Alex Sample"))
    #expect(!tokenized.contains("122/78"))
}

@Test func tokenizesWholeFilenameBeforeDocumentText() throws {
    let tokenizer = try DocumentTokenizer()
    let tokenizedFileName = try tokenizer.tokenizeFileName("Alex Sample cardiology report 2026.pdf")
    let tokenizedText = try tokenizer.tokenizeAdditionalText("Height: 178 cm")

    #expect(tokenizedFileName == "TOKEN_FILENAME")
    #expect(tokenizedText == "Height: TOKEN_AAAA cm")
    #expect(tokenizer.tokenMap["TOKEN_FILENAME"] == "Alex Sample cardiology report 2026.pdf")
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "178")
    #expect(tokenizer.detokenize(#"{"fileName":"TOKEN_FILENAME","value":"TOKEN_AAAA"}"#).contains("Alex Sample cardiology report 2026.pdf"))
}

@Test func rejectsSourceTextThatAlreadyContainsReservedTokens() throws {
    let tokenizer = try DocumentTokenizer()

    do {
        _ = try tokenizer.tokenize("Existing TOKEN_AAAA marker")
        Issue.record("Expected pre-existing generated token to be rejected.")
    } catch let error as DocumentTokenizerError {
        #expect(error.localizedDescription.contains("TOKEN_AAAA"))
    }

    do {
        _ = try tokenizer.tokenize("Existing TOKEN_EMAIL_ADDRESS marker")
        Issue.record("Expected pre-existing email token to be rejected.")
    } catch let error as DocumentTokenizerError {
        #expect(error.localizedDescription.contains("TOKEN_EMAIL_ADDRESS"))
    }
}

@Test func standaloneFilenameTokensRetainExactTypedAuditSpans() throws {
    let tokenizer = try DocumentTokenizer()
    let firstName = "Fictional \u{1F9EA} report 2026.pdf"
    let secondName = "Second fictional report.pdf"
    #expect(try tokenizer.tokenizeFileName(firstName) == "TOKEN_FILENAME")
    #expect(try tokenizer.tokenizeFileName(secondName) == "TOKEN_FILENAME_AAAA")
    #expect(tokenizer.auditReport.entries == [
        DocumentRedactionAuditEntry(kind: .filename, token: "TOKEN_FILENAME",
            utf16Location: 0, utf16Length: firstName.utf16.count),
        DocumentRedactionAuditEntry(kind: .filename, token: "TOKEN_FILENAME_AAAA",
            utf16Location: 0, utf16Length: secondName.utf16.count)
    ])
    #expect(tokenizer.auditReport.countsByKind == [.filename: 2])
    #expect(tokenizer.detokenize("TOKEN_FILENAME_AAAA") == secondName)
    #expect(!String(describing: tokenizer.auditReport).contains(firstName))
}

@Test func separateDocumentsResetReservedTokensAfterSuccessAndFailure() throws {
    let tokenizer = try DocumentTokenizer(maxTokenCount: 1)
    let first = try tokenizer.tokenizeDocument(
        fileName: "first-fictional.pdf", text: "first@example.org 1"
    )
    #expect(first.tokenizedFileName == "TOKEN_FILENAME")
    #expect(first.tokenizedText == "TOKEN_EMAIL_ADDRESS TOKEN_AAAA")

    let second = try tokenizer.tokenizeDocument(
        fileName: "second-fictional.pdf", text: "second@example.org 2"
    )
    #expect(second.tokenizedFileName == "TOKEN_FILENAME")
    #expect(second.tokenizedText == "TOKEN_EMAIL_ADDRESS TOKEN_AAAA")
    #expect(tokenizer.tokenMap["TOKEN_FILENAME"] == "second-fictional.pdf")
    #expect(tokenizer.tokenMap["TOKEN_EMAIL_ADDRESS"] == "second@example.org")
    #expect(!tokenizer.tokenMap.values.contains("first@example.org"))
    #expect(second.audit.countsByKind == [.filename: 1, .email: 1, .numeric: 1])

    #expect(throws: DocumentTokenizerError.self) {
        try tokenizer.tokenizeDocument(fileName: "failed-fictional.pdf", text: "3 4")
    }
    #expect(tokenizer.tokenMap.isEmpty)
    #expect(tokenizer.auditReport.entries.isEmpty)
    let recovered = try tokenizer.tokenizeDocument(
        fileName: "recovered-fictional.pdf", text: "recovered@example.org 5"
    )
    #expect(recovered.tokenizedFileName == "TOKEN_FILENAME")
    #expect(recovered.tokenizedText == "TOKEN_EMAIL_ADDRESS TOKEN_AAAA")
    #expect(recovered.audit.countsByKind == [.filename: 1, .email: 1, .numeric: 1])
}

@Test(arguments: ["3.7widgets", "3,7widgets"])
func decimalBeforeUnknownSuffixKeepsItsCompleteNumericSpan(source: String) throws {
    let tokenizer = try DocumentTokenizer()
    let result = try tokenizer.tokenizeWithAudit("Value: \(source)")
    #expect(result.redactedText == "Value: TOKEN_AAAAwidgets")
    #expect(tokenizer.tokenMap == ["TOKEN_AAAA": String(source.prefix(3))])
    #expect(result.audit.countsByKind == [.numeric: 1])
    #expect(tokenizer.detokenize(result.redactedText) == "Value: \(source)")
}

@Test func overlappingHonorificDoesNotLeaveTheBeginningOfALabeledNameVisible() throws {
    let tokenizer = try DocumentTokenizer()
    let source = "Patient: Alice Dr Smith"
    let result = try tokenizer.tokenizeWithAudit(source)
    #expect(result.redactedText == "Patient: TOKEN_AAAA")
    #expect(tokenizer.tokenMap == ["TOKEN_AAAA": "Alice Dr Smith"])
    #expect(result.audit.countsByKind == [.name: 1])
    #expect(tokenizer.detokenize(result.redactedText) == source)
}

@Test(arguments: ["Dr", "Prof"])
func emailRedactionWinsWhenAnHonorificNameStartsBeforeIt(honorific: String) throws {
    let email = "Alex.Sample1985@example.org"
    try expectSingleOverlapRedaction(
        source: "Doctor: \(honorific) \(email)", original: email,
        redacted: "Doctor: \(honorific) TOKEN_EMAIL_ADDRESS",
        token: "TOKEN_EMAIL_ADDRESS", kind: .email
    )
}

@Test(arguments: ["Dr", "Prof"])
func urlRedactionWinsWhenAnHonorificNameStartsBeforeIt(honorific: String) throws {
    let url = "Https://example.org/report1985"
    try expectSingleOverlapRedaction(
        source: "Doctor: \(honorific) \(url)", original: url,
        redacted: "Doctor: \(honorific) TOKEN_URL",
        token: "TOKEN_URL", kind: .url
    )
}

@Test(arguments: ["\u{00E9}", "\u{03A9}"])
func emailRedactionWinsWhenAUnicodeIdentifierStartsBeforeIt(prefix: String) throws {
    let email = "12alex@example.org"
    try expectSingleOverlapRedaction(
        source: "Record \u{1F9EA}: \(prefix)\(email)", original: email,
        redacted: "Record \u{1F9EA}: \(prefix)TOKEN_EMAIL_ADDRESS",
        token: "TOKEN_EMAIL_ADDRESS", kind: .email
    )
}

@Test func identifierRedactionWinsWhenAnHonorificNameStartsBeforeIt() throws {
    try expectSingleOverlapRedaction(
        source: "Doctor: Dr Abc123", original: "Abc123",
        redacted: "Doctor: Dr TOKEN_AAAA", token: "TOKEN_AAAA", kind: .identifier
    )
}

@Test(arguments: ["Co2/kg", "Mg2^3"])
func numericCompoundRedactionWinsWhenAnHonorificNameStartsBeforeIt(compound: String) throws {
    try expectSingleOverlapRedaction(
        source: "Record \u{1F9EA}: Dr \(compound)", original: compound,
        redacted: "Record \u{1F9EA}: Dr TOKEN_AAAA",
        token: "TOKEN_AAAA", kind: .numeric
    )
}

@Test(arguments: ["-", "+"])
func identifierRedactionWinsWhenASignedNumberStartsBeforeIt(sign: String) throws {
    let identifier = "12Abc3"
    try expectSingleOverlapRedaction(
        source: "Record \u{1F9EA}: \(sign)\(identifier)", original: identifier,
        redacted: "Record \u{1F9EA}: \(sign)TOKEN_AAAA",
        token: "TOKEN_AAAA", kind: .identifier
    )
}

private func expectSingleOverlapRedaction(
    source: String, original: String, redacted: String,
    token: String, kind: DocumentRedactionKind
) throws {
    let tokenizer = try DocumentTokenizer()
    let result = try tokenizer.tokenizeWithAudit(source)
    let sourceRange = (source as NSString).range(of: original)

    #expect(sourceRange.location != NSNotFound)
    #expect(result.redactedText == redacted)
    #expect(!result.redactedText.contains(original))
    #expect(tokenizer.tokenMap == [token: original])
    #expect(result.audit.countsByKind == [kind: 1])
    #expect(result.audit.entries == [DocumentRedactionAuditEntry(
        kind: kind, token: token,
        utf16Location: sourceRange.location, utf16Length: sourceRange.length
    )])
    #expect(!String(describing: result.audit).contains(original))
    #expect(tokenizer.detokenize(result.redactedText) == source)
}

@Test func rejectsFileNameThatAlreadyContainsReservedTokens() throws {
    let tokenizer = try DocumentTokenizer()

    do {
        _ = try tokenizer.tokenizeFileName("report-TOKEN_FILENAME.pdf")
        Issue.record("Expected pre-existing filename token to be rejected.")
    } catch let error as DocumentTokenizerError {
        #expect(error.localizedDescription.contains("TOKEN_FILENAME"))
    }
}

@Test func phoneNumbersUseGeneralNumericTokenization() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "Phone: +1 (555) 123-4567"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized == "Phone: TOKEN_AAAA (TOKEN_AAAB) TOKEN_AAAC-TOKEN_AAAD")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesEmailAddressesBeforeNumericValues() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Email: alex.sample+cardio2026@example-health.org
    Backup email: care.team@example.org
    Reference number: 42
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Email: TOKEN_EMAIL_ADDRESS"))
    #expect(tokenized.contains("Backup email: TOKEN_EMAIL_ADDRESS_AAAA"))
    #expect(tokenized.contains("Reference number: TOKEN_AAAA"))
    #expect(!tokenized.contains("alex.sample"))
    #expect(!tokenized.contains("2026@example"))
    #expect(tokenizer.tokenMap["TOKEN_EMAIL_ADDRESS"] == "alex.sample+cardio2026@example-health.org")
    #expect(tokenizer.tokenMap["TOKEN_EMAIL_ADDRESS_AAAA"] == "care.team@example.org")
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "42")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesUrlsAsSensitiveValues() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "Portal: https://example-health.org/patient/AlexSample?visit=2026"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized == "Portal: TOKEN_URL")
    #expect(tokenizer.tokenMap["TOKEN_URL"] == "https://example-health.org/patient/AlexSample?visit=2026")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func detokenizesModelResponse() throws {
    let tokenizer = try DocumentTokenizer()
    _ = try tokenizer.tokenize("""
    Patient name: Alex Sample
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    """)

    let rawModelResponse = """
    {"patient":{"name":"TOKEN_AAAA"},"observations":[{"name":"Blood pressure","value":"TOKEN_AAAB/TOKEN_AAAC","date":"TOKEN_AAAD october TOKEN_AAAE","sourceText":"Blood Pressure: TOKEN_AAAB/TOKEN_AAAC mmHg"}]}
    """

    let detokenized = tokenizer.detokenize(rawModelResponse)

    #expect(detokenized.contains(#""name":"Alex Sample""#))
    #expect(detokenized.contains(#""value":"122/78""#))
    #expect(detokenized.contains(#""date":"12 october 2025""#))
    #expect(detokenized.contains(#""sourceText":"Blood Pressure: 122/78 mmHg""#))
}

@Test func assignsTokensInDocumentOrderAcrossNamesAndNumbers() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Report number: 4455
    Patient name: Alex Sample
    Heart Rate: 64 bpm
    Doctor: Dr Jane Clinician
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Report number: TOKEN_AAAA"))
    #expect(tokenized.contains("Patient name: TOKEN_AAAB"))
    #expect(tokenized.contains("Heart Rate: TOKEN_AAAC bpm"))
    #expect(tokenized.contains("Doctor: TOKEN_AAAD"))
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "4455")
    #expect(tokenizer.tokenMap["TOKEN_AAAB"] == "Alex Sample")
    #expect(tokenizer.tokenMap["TOKEN_AAAC"] == "64")
    #expect(tokenizer.tokenMap["TOKEN_AAAD"] == "Dr Jane Clinician")
}

@Test func doesNotTreatMedicalLabelsAsNamesOrCrossLineNameMatches() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Patient name: Alex Sample
    Blood Pressure: 122/78 mmHg
    Oxygen Saturation: 98 %
    Body Mass Index: 23.4 kg/m2
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Patient name: TOKEN_AAAA"))
    #expect(tokenized.contains("Blood Pressure: TOKEN_AAAB/TOKEN_AAAC mmHg"))
    #expect(tokenized.contains("Oxygen Saturation: TOKEN_AAAD %"))
    #expect(tokenized.contains("Body Mass Index: TOKEN_AAAE TOKEN_AAAF"))
    #expect(tokenized.contains("Blood Pressure"))
    #expect(tokenized.contains("Oxygen Saturation"))
    #expect(tokenized.contains("Body Mass Index"))
    #expect(!tokenized.contains("Alex Sample\nBlood Pressure"))
}

@Test func tokenizesSignedDecimalAndCommaDecimalValues() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Temperature: +37.2 C
    Change: -1.5 kg
    European decimal: 5,8 mmol/L
    Fractional value: .8 ratio
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Temperature: TOKEN_AAAA C"))
    #expect(tokenized.contains("Change: TOKEN_AAAB kg"))
    #expect(tokenized.contains("European decimal: TOKEN_AAAC mmol/L"))
    #expect(tokenized.contains("Fractional value: TOKEN_AAAD ratio"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesCompleteDecimalsAdjacentToUnits() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    eGFR: 92 mL/min/1.73m2
    BMI: 24.6 kg/m2
    Scientific unit: 6.1 x10^9/L
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("eGFR: TOKEN_AAAA TOKEN_AAAB"))
    #expect(tokenized.contains("BMI: TOKEN_AAAC TOKEN_AAAD"))
    #expect(tokenized.contains("Scientific unit: TOKEN_AAAE TOKEN_AAAF"))
    #expect(tokenizer.tokenMap["TOKEN_AAAB"] == "mL/min/1.73m2")
    #expect(tokenizer.tokenMap["TOKEN_AAAD"] == "kg/m2")
    #expect(tokenizer.tokenMap["TOKEN_AAAF"] == "x10^9/L")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesDigitsEmbeddedInLabelsAndUnits() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "HbA1c 34 mmol/mol; Area 1.9 m2; BMI 24.6 kg/m2; WBC 6.1 x10^9/L"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.range(of: #"\d"#, options: .regularExpression) == nil)
    #expect(tokenizer.tokenMap.values.contains("HbA1c"))
    #expect(tokenized.contains("TOKEN_HEMOGLOBIN_A_ONE_C"))
    #expect(tokenizer.tokenMap.values.contains("m2"))
    #expect(tokenizer.tokenMap.values.contains("kg/m2"))
    #expect(tokenizer.tokenMap.values.contains("x10^9/L"))
    #expect(!tokenizer.tokenMap.values.contains("1"))
    #expect(!tokenizer.tokenMap.values.contains("2"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesKnownAndUnknownDigitBearingTermsWithoutVisibleDigits() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "HbA1c SpO2 CO2 B12 T3 T4 m2 A7X"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.range(of: #"[0-9]"#, options: .regularExpression) == nil)
    #expect(tokenized.contains("TOKEN_HEMOGLOBIN_A_ONE_C"))
    #expect(tokenized.contains("TOKEN_OXYGEN_SATURATION"))
    #expect(tokenized.contains("TOKEN_CARBON_DIOXIDE"))
    #expect(tokenized.contains("TOKEN_VITAMIN_B_TWELVE"))
    #expect(tokenized.contains("TOKEN_THYROID_T_THREE"))
    #expect(tokenized.contains("TOKEN_THYROID_T_FOUR"))
    #expect(tokenized.contains("TOKEN_SQUARE_METER"))
    #expect(tokenizer.tokenMap.values.contains("A7X"))
    #expect(!tokenized.contains("A7X"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesDigitFirstTermsAsWholeOpaqueIdentifiers() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "Identifiers 7A and 12Lead"

    let result = try tokenizer.tokenizeWithAudit(text)

    #expect(result.redactedText.range(of: #"[0-9]"#, options: .regularExpression) == nil)
    #expect(tokenizer.tokenMap.values.contains("7A"))
    #expect(tokenizer.tokenMap.values.contains("12Lead"))
    #expect(!tokenizer.tokenMap.values.contains("7"))
    #expect(!tokenizer.tokenMap.values.contains("12"))
    #expect(result.audit.countsByKind[.identifier] == 2)
    #expect(tokenizer.detokenize(result.redactedText) == text)
}

@Test func repeatedSemanticTermsPreserveExactCaseAndPunctuation() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "SpO2, spo2; (SPO2)."

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized == "TOKEN_OXYGEN_SATURATION, TOKEN_OXYGEN_SATURATION_AAAA; (TOKEN_OXYGEN_SATURATION_AAAB).")
    #expect(tokenizer.detokenize(tokenized) == text)
    let json: [String: Any] = ["terms": [tokenized]]
    let restored = try #require(tokenizer.detokenizeJSONValue(json) as? [String: Any])
    #expect(restored["terms"] as? [String] == [text])
}

@Test func rejectsEveryBundledSemanticTokenCollision() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()

    for entry in registry.entries {
        let tokenizer = try DocumentTokenizer()
        #expect(throws: DocumentTokenizerError.self) {
            try tokenizer.tokenize("Existing \(entry.token) value")
        }

        let suffixedTokenizer = try DocumentTokenizer()
        #expect(throws: DocumentTokenizerError.self) {
            try suffixedTokenizer.tokenize("Existing \(entry.token)_AAAA value")
        }
    }
}

@Test func generatedDecimalsAdjacentToUnitsAlwaysRoundTrip() throws {
    let units = ["m2", "kg/m2", "mL/min/1.73m2", "x10^9/L"]

    for whole in 1...20 {
        for fraction in [1, 5, 25, 73, 99] {
            for unit in units {
                let value = "\(whole).\(fraction)"
                let text = "Measurement \(value)\(unit)"
                let tokenizer = try DocumentTokenizer()
                let tokenized = try tokenizer.tokenize(text)

                #expect(tokenizer.tokenMap.values.contains(value))
                #expect(tokenizer.detokenize(tokenized) == text)
            }
        }
    }
}

@Test func tokenizesSpelledOutNumberWords() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Blood pressure: twenty two over thirty three
    Dose: two million units
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Blood pressure: TOKEN_AAAA TOKEN_AAAB over TOKEN_AAAC TOKEN_AAAD"))
    #expect(tokenized.contains("Dose: TOKEN_AAAE TOKEN_AAAF units"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func tokenizesConcatenatedNumberWords() throws {
    let tokenizer = try DocumentTokenizer()
    let text = "Amount: fivehundred units and twentyone steps"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized == "Amount: TOKEN_AAAATOKEN_AAAB units and TOKEN_AAACTOKEN_AAAD steps")
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "five")
    #expect(tokenizer.tokenMap["TOKEN_AAAB"] == "hundred")
    #expect(tokenizer.tokenMap["TOKEN_AAAC"] == "twenty")
    #expect(tokenizer.tokenMap["TOKEN_AAAD"] == "one")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func preservesSeparatorsInNumericRanges() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    Activity: Runs or brisk walks 3 times per week, 20-30 minutes per session
    Range with spaces: 120 - 130 bpm
    En dash range: 5–10 reps
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Activity: Runs or brisk walks TOKEN_AAAA times per week, TOKEN_AAAB-TOKEN_AAAC minutes per session"))
    #expect(tokenized.contains("Range with spaces: TOKEN_AAAD - TOKEN_AAAE bpm"))
    #expect(tokenized.contains("En dash range: TOKEN_AAAF–TOKEN_AAAG reps"))
    #expect(!tokenized.contains("TOKEN_AAABTOKEN_AAAC"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func repeatedValuesGetSeparateTokens() throws {
    let tokenizer = try DocumentTokenizer()
    let text = """
    First reading: 98 %
    Second reading: 98 %
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("First reading: TOKEN_AAAA %"))
    #expect(tokenized.contains("Second reading: TOKEN_AAAB %"))
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "98")
    #expect(tokenizer.tokenMap["TOKEN_AAAB"] == "98")
    #expect(tokenizer.detokenize("TOKEN_AAAA and TOKEN_AAAB") == "98 and 98")
}

@Test func tokenizeResetsTokenMapBetweenDocuments() throws {
    let tokenizer = try DocumentTokenizer()
    _ = try tokenizer.tokenize("Patient name: Alex Sample\nHeight: 178 cm")

    let tokenized = try tokenizer.tokenize("Weight: 72 kg")

    #expect(tokenized == "Weight: TOKEN_AAAA kg")
    #expect(tokenizer.tokenMap.count == 1)
    #expect(tokenizer.tokenMap["TOKEN_AAAA"] == "72")
    #expect(tokenizer.tokenMap["TOKEN_AAAB"] == nil)
}

@Test func detokenizesLongerTokenNamesBeforeShorterPrefixes() throws {
    let tokenizer = try DocumentTokenizer()
    _ = try tokenizer.tokenize("""
    Value 1
    Value 2
    Value 3
    Value 4
    Value 5
    Value 6
    Value 7
    Value 8
    Value 9
    Value 10
    """)

    let detokenized = tokenizer.detokenize("TOKEN_AAAJ TOKEN_AAAA TOKEN_AAAK")

    #expect(detokenized == "10 1 TOKEN_AAAK")
}

@Test func unknownTokensRemainUnchangedDuringDetokenization() throws {
    let tokenizer = try DocumentTokenizer()
    _ = try tokenizer.tokenize("Height: 178 cm")

    let detokenized = tokenizer.detokenize("TOKEN_AAAA TOKEN_AADV TOKEN_EMAIL_ADDRESS_EXTRA TOKENABC")

    #expect(detokenized == "178 TOKEN_AADV TOKEN_EMAIL_ADDRESS_EXTRA TOKENABC")
}

@Test func detokenizesNestedJSONValuesOnly() throws {
    let tokenizer = try DocumentTokenizer()
    _ = try tokenizer.tokenize("""
    Patient name: Alex Sample
    Height: 178 cm
    """)

    let object: [String: Any] = [
        "patient": [
            "name": "TOKEN_AAAA",
            "sourceText": "Patient name: TOKEN_AAAA"
        ],
        "observations": [
            [
                "name": "Height",
                "value": "TOKEN_AAAB",
                "unit": "cm",
                "sourceText": "Height: TOKEN_AAAB cm"
            ]
        ],
        "unchanged": NSNull()
    ]

    let detokenized = tokenizer.detokenizeJSONValue(object) as? [String: Any]
    let patient = detokenized?["patient"] as? [String: Any]
    let observations = detokenized?["observations"] as? [[String: Any]]

    #expect(patient?["name"] as? String == "Alex Sample")
    #expect(patient?["sourceText"] as? String == "Patient name: Alex Sample")
    #expect(observations?.first?["value"] as? String == "178")
    #expect(observations?.first?["sourceText"] as? String == "Height: 178 cm")
    #expect(detokenized?["unchanged"] is NSNull)
}

@Test func throwsBeforeCreatingTokenBeyondMaximum() throws {
    let tokenizer = try DocumentTokenizer(maxTokenCount: 2)
    let text = (1...3)
        .map(String.init)
        .joined(separator: " ")

    do {
        _ = try tokenizer.tokenize(text)
        Issue.record("Expected tokenization to stop before creating a third token.")
    } catch let error as DocumentTokenizerError {
        #expect(error.localizedDescription.contains("TOKEN_AAAB"))
    }
    #expect(tokenizer.tokenMap.isEmpty)
    #expect(tokenizer.auditReport.entries.isEmpty)
}

@Test func tokenizationReturnsTypedAuditEntriesWithoutSourceValues() throws {
    let tokenizer = try DocumentTokenizer()
    let result = try tokenizer.tokenizeDocument(
        fileName: "Alex report 2026.pdf",
        text: """
        Patient name: Alex Sample
        Email: alex42@example.org
        Portal: https://example.org/patient/42
        Phone: +1 (555) 123-4567
        HbA1c 38 mmol/mol
        Dose five hundred mg
        """
    )

    #expect(result.tokenizedFileName == "TOKEN_FILENAME")
    #expect(!result.tokenizedText.contains("Alex Sample"))
    #expect(result.audit.entries.first?.kind == .filename)
    #expect(Set(result.audit.entries.map(\.kind)).isSuperset(of: [
        .filename, .email, .url, .phone, .identifier, .numeric, .numberWord, .name
    ]))
    #expect(result.audit.countsByKind[.phone] == 4)
    #expect(result.audit.entries.allSatisfy { !$0.token.isEmpty && $0.utf16Length > 0 })
    #expect(!String(describing: result.audit).contains("Alex Sample"))
    #expect(tokenizer.detokenize(result.tokenizedText).contains("Phone: +1 (555) 123-4567"))
}

@Test func documentCollisionFailsBeforeAnyTokenAllocation() throws {
    let tokenizer = try DocumentTokenizer()

    #expect(throws: DocumentTokenizerError.self) {
        _ = try tokenizer.tokenizeDocument(
            fileName: "Alex report 2026.pdf",
            text: "Height 178 cm; source marker TOKEN_AAAA"
        )
    }
    #expect(tokenizer.tokenMap.isEmpty)
    #expect(tokenizer.auditReport.entries.isEmpty)
}

@Test func typedSpansCoverSuperscriptsUnicodeDigitsAndAdjacentNumberWords() throws {
    let tokenizer = try DocumentTokenizer()
    let input = "BMI kg/m² value ١٢; dose fivehundred mg"

    let result = try tokenizer.tokenizeWithAudit(input)

    #expect(!result.redactedText.contains("²"))
    #expect(!result.redactedText.contains("١٢"))
    #expect(result.redactedText.contains("TOKEN_"))
    #expect(result.audit.countsByKind[.numeric] == 2)
    #expect(result.audit.countsByKind[.numberWord] == 2)
    #expect(tokenizer.detokenize(result.redactedText) == input)
}

@Test func generatedUnicodeNumbersAlwaysRoundTripWithNumericAudit() throws {
    let samples = ["0", "42", "-12.5", "+7,4", "١٢٣", "９８", "²", "⁴⁵"]

    for sample in samples {
        let tokenizer = try DocumentTokenizer()
        let input = "Value \(sample) mg"
        let result = try tokenizer.tokenizeWithAudit(input)

        #expect(result.audit.entries.contains { $0.kind == .numeric })
        #expect(tokenizer.detokenize(result.redactedText) == input)
    }
}
