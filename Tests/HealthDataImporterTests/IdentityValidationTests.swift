import Testing
@testable import HealthDataImporterCore

@Test func matchesCommonNameVariants() {
    let matcher = NameMatcher()

    #expect(matcher.matches("Alex Sample", "Alexander Sample"))
    #expect(matcher.matches("Lex Sample", "Alexander Sample"))
    #expect(matcher.matches("Jeff Smith", "Geoffrey Smith"))
    #expect(!matcher.matches("Alex Sample", "Arjan van der Meer"))
}

@Test func parsesCommonDateFormatsToISO() {
    #expect(DateParser.isoDate(from: "01 Jan 1985") == "1985-01-01")
    #expect(DateParser.isoDate(from: "1985-01-01") == "1985-01-01")
}
