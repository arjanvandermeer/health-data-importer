import Foundation
import Testing
@testable import HealthDataImporter

@Test func tokenizesNamesAndNumericValues() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    Patient name: Alex Sample
    Doctor: Dr Jane Clinician
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    Height 178 cm
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Patient name: TOKEN_0001"))
    #expect(tokenized.contains("Doctor: TOKEN_0002"))
    #expect(tokenized.contains("Blood Pressure: TOKEN_0003/TOKEN_0004 mmHg"))
    #expect(tokenized.contains("date: TOKEN_0005 october TOKEN_0006"))
    #expect(tokenized.contains("Height TOKEN_0007 cm"))
    #expect(!tokenized.contains("Alex Sample"))
    #expect(!tokenized.contains("122/78"))
}

@Test func tokenizesWholeFilenameBeforeDocumentText() throws {
    let tokenizer = DocumentTokenizer()
    let tokenizedFileName = tokenizer.tokenizeFileName("Alex Sample cardiology report 2026.pdf")
    let tokenizedText = try tokenizer.tokenizeAdditionalText("Height: 178 cm")

    #expect(tokenizedFileName == "TOKEN_FILENAME")
    #expect(tokenizedText == "Height: TOKEN_0001 cm")
    #expect(tokenizer.tokenMap["TOKEN_FILENAME"] == "Alex Sample cardiology report 2026.pdf")
    #expect(tokenizer.tokenMap["TOKEN_0001"] == "178")
    #expect(tokenizer.detokenize(#"{"fileName":"TOKEN_FILENAME","value":"TOKEN_0001"}"#).contains("Alex Sample cardiology report 2026.pdf"))
}

@Test func phoneNumbersUseGeneralNumericTokenization() throws {
    let tokenizer = DocumentTokenizer()
    let text = "Phone: +1 (555) 123-4567"

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized == "Phone: TOKEN_0001 (TOKEN_0002) TOKEN_0003-TOKEN_0004")
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func detokenizesModelResponse() throws {
    let tokenizer = DocumentTokenizer()
    _ = try tokenizer.tokenize("""
    Patient name: Alex Sample
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    """)

    let rawModelResponse = """
    {"patient":{"name":"TOKEN_0001"},"observations":[{"name":"Blood pressure","value":"TOKEN_0002/TOKEN_0003","date":"TOKEN_0004 october TOKEN_0005","sourceText":"Blood Pressure: TOKEN_0002/TOKEN_0003 mmHg"}]}
    """

    let detokenized = tokenizer.detokenize(rawModelResponse)

    #expect(detokenized.contains(#""name":"Alex Sample""#))
    #expect(detokenized.contains(#""value":"122/78""#))
    #expect(detokenized.contains(#""date":"12 october 2025""#))
    #expect(detokenized.contains(#""sourceText":"Blood Pressure: 122/78 mmHg""#))
}

@Test func assignsTokensInDocumentOrderAcrossNamesAndNumbers() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    Report number: 4455
    Patient name: Alex Sample
    Heart Rate: 64 bpm
    Doctor: Dr Jane Clinician
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Report number: TOKEN_0001"))
    #expect(tokenized.contains("Patient name: TOKEN_0002"))
    #expect(tokenized.contains("Heart Rate: TOKEN_0003 bpm"))
    #expect(tokenized.contains("Doctor: TOKEN_0004"))
    #expect(tokenizer.tokenMap["TOKEN_0001"] == "4455")
    #expect(tokenizer.tokenMap["TOKEN_0002"] == "Alex Sample")
    #expect(tokenizer.tokenMap["TOKEN_0003"] == "64")
    #expect(tokenizer.tokenMap["TOKEN_0004"] == "Dr Jane Clinician")
}

@Test func doesNotTreatMedicalLabelsAsNamesOrCrossLineNameMatches() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    Patient name: Alex Sample
    Blood Pressure: 122/78 mmHg
    Oxygen Saturation: 98 %
    Body Mass Index: 23.4 kg/m2
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Patient name: TOKEN_0001"))
    #expect(tokenized.contains("Blood Pressure: TOKEN_0002/TOKEN_0003 mmHg"))
    #expect(tokenized.contains("Oxygen Saturation: TOKEN_0004 %"))
    #expect(tokenized.contains("Body Mass Index: TOKEN_0005 kg/m2"))
    #expect(tokenized.contains("Blood Pressure"))
    #expect(tokenized.contains("Oxygen Saturation"))
    #expect(tokenized.contains("Body Mass Index"))
    #expect(!tokenized.contains("Alex Sample\nBlood Pressure"))
}

@Test func tokenizesSignedDecimalAndCommaDecimalValues() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    Temperature: +37.2 C
    Change: -1.5 kg
    European decimal: 5,8 mmol/L
    Fractional value: .8 ratio
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Temperature: TOKEN_0001 C"))
    #expect(tokenized.contains("Change: TOKEN_0002 kg"))
    #expect(tokenized.contains("European decimal: TOKEN_0003 mmol/L"))
    #expect(tokenized.contains("Fractional value: TOKEN_0004 ratio"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func preservesSeparatorsInNumericRanges() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    Activity: Runs or brisk walks 3 times per week, 20-30 minutes per session
    Range with spaces: 120 - 130 bpm
    En dash range: 5–10 reps
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("Activity: Runs or brisk walks TOKEN_0001 times per week, TOKEN_0002-TOKEN_0003 minutes per session"))
    #expect(tokenized.contains("Range with spaces: TOKEN_0004 - TOKEN_0005 bpm"))
    #expect(tokenized.contains("En dash range: TOKEN_0006–TOKEN_0007 reps"))
    #expect(!tokenized.contains("TOKEN_0002TOKEN_0003"))
    #expect(tokenizer.detokenize(tokenized) == text)
}

@Test func repeatedValuesGetSeparateTokens() throws {
    let tokenizer = DocumentTokenizer()
    let text = """
    First reading: 98 %
    Second reading: 98 %
    """

    let tokenized = try tokenizer.tokenize(text)

    #expect(tokenized.contains("First reading: TOKEN_0001 %"))
    #expect(tokenized.contains("Second reading: TOKEN_0002 %"))
    #expect(tokenizer.tokenMap["TOKEN_0001"] == "98")
    #expect(tokenizer.tokenMap["TOKEN_0002"] == "98")
    #expect(tokenizer.detokenize("TOKEN_0001 and TOKEN_0002") == "98 and 98")
}

@Test func tokenizeResetsTokenMapBetweenDocuments() throws {
    let tokenizer = DocumentTokenizer()
    _ = try tokenizer.tokenize("Patient name: Alex Sample\nHeight: 178 cm")

    let tokenized = try tokenizer.tokenize("Weight: 72 kg")

    #expect(tokenized == "Weight: TOKEN_0001 kg")
    #expect(tokenizer.tokenMap.count == 1)
    #expect(tokenizer.tokenMap["TOKEN_0001"] == "72")
    #expect(tokenizer.tokenMap["TOKEN_0002"] == nil)
}

@Test func detokenizesLongerTokenNamesBeforeShorterPrefixes() throws {
    let tokenizer = DocumentTokenizer()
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

    let detokenized = tokenizer.detokenize("TOKEN_0010 TOKEN_0001 TOKEN_0011")

    #expect(detokenized == "10 1 TOKEN_0011")
}

@Test func unknownTokensRemainUnchangedDuringDetokenization() throws {
    let tokenizer = DocumentTokenizer()
    _ = try tokenizer.tokenize("Height: 178 cm")

    let detokenized = tokenizer.detokenize("TOKEN_0001 TOKEN_0099 TOKENABC")

    #expect(detokenized == "178 TOKEN_0099 TOKENABC")
}

@Test func detokenizesNestedJSONValuesOnly() throws {
    let tokenizer = DocumentTokenizer()
    _ = try tokenizer.tokenize("""
    Patient name: Alex Sample
    Height: 178 cm
    """)

    let object: [String: Any] = [
        "patient": [
            "name": "TOKEN_0001",
            "sourceText": "Patient name: TOKEN_0001"
        ],
        "observations": [
            [
                "name": "Height",
                "value": "TOKEN_0002",
                "unit": "cm",
                "sourceText": "Height: TOKEN_0002 cm"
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
    let tokenizer = DocumentTokenizer()
    let text = (1...10_000)
        .map(String.init)
        .joined(separator: " ")

    do {
        _ = try tokenizer.tokenize(text)
        Issue.record("Expected tokenization to stop before TOKEN_10000.")
    } catch let error as DocumentTokenizerError {
        #expect(error.localizedDescription.contains("TOKEN_9999"))
    }
}
