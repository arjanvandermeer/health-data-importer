import Testing
@testable import HealthDataImporterAppSupport

@Test func processingDataCopyPolicyPreservesEveryRepresentationExactly() throws {
    let representations = [
        "OCR text\nPatient: Example\nBlood pressure: 118 / 76 mmHg\n",
        "System instructions\n\nTOKEN_ABCD / TOKEN_EFGH\n",
        #"{"observations":[{"value":"TOKEN_ABCD","unit":"mmHg"}]}"#,
        "  Leading and trailing whitespace must remain unchanged.  \n"
    ]

    for representation in representations {
        let copied = try #require(
            ProcessingDataCopyPolicy.copyableContent(
                representation,
                isAvailable: true
            )
        )

        #expect(copied == representation)
        #expect(Array(copied.utf8) == Array(representation.utf8))
    }
}

@Test func processingDataCopyPolicyRejectsMissingOrUnavailableRepresentations() {
    #expect(ProcessingDataCopyPolicy.copyableContent("", isAvailable: true) == nil)
    #expect(ProcessingDataCopyPolicy.copyableContent("Unavailable", isAvailable: false) == nil)
}
