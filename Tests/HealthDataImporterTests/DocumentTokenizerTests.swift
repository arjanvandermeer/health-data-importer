import Foundation
import Testing
@testable import HealthDataImporter

@Test func tokenizesNamesAndNumericValues() {
    let tokenizer = DocumentTokenizer()
    let text = """
    Patient name: Alex Sample
    Doctor: Dr Jane Clinician
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    Height 178 cm
    """

    let tokenized = tokenizer.tokenize(text)

    #expect(tokenized.contains("Patient name: TOKEN1"))
    #expect(tokenized.contains("Doctor: TOKEN2"))
    #expect(tokenized.contains("Blood Pressure: TOKEN3/TOKEN4 mmHg"))
    #expect(tokenized.contains("date: TOKEN5 october TOKEN6"))
    #expect(tokenized.contains("Height TOKEN7 cm"))
    #expect(!tokenized.contains("Alex Sample"))
    #expect(!tokenized.contains("122/78"))
}

@Test func detokenizesModelResponse() {
    let tokenizer = DocumentTokenizer()
    _ = tokenizer.tokenize("""
    Patient name: Alex Sample
    Blood Pressure: 122/78 mmHg
    date: 12 october 2025
    """)

    let rawModelResponse = """
    {"patient":{"name":"TOKEN1"},"observations":[{"name":"Blood pressure","value":"TOKEN2/TOKEN3","date":"TOKEN4 october TOKEN5","sourceText":"Blood Pressure: TOKEN2/TOKEN3 mmHg"}]}
    """

    let detokenized = tokenizer.detokenize(rawModelResponse)

    #expect(detokenized.contains(#""name":"Alex Sample""#))
    #expect(detokenized.contains(#""value":"122/78""#))
    #expect(detokenized.contains(#""date":"12 october 2025""#))
    #expect(detokenized.contains(#""sourceText":"Blood Pressure: 122/78 mmHg""#))
}
