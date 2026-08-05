import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func bundledDigitBearingRegistryCoversClinicalTerms() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()

    #expect(registry.entry(matching: "HbA1c")?.token == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(registry.entry(matching: "spo2")?.token == "TOKEN_OXYGEN_SATURATION")
    #expect(registry.entry(matching: "CO2")?.token == "TOKEN_CARBON_DIOXIDE")
    #expect(registry.entry(matching: "b12")?.token == "TOKEN_VITAMIN_B_TWELVE")
    #expect(registry.entry(matching: "T3")?.token == "TOKEN_THYROID_T_THREE")
    #expect(registry.entry(matching: "t4")?.token == "TOKEN_THYROID_T_FOUR")
    #expect(registry.entry(matching: "m2")?.token == "TOKEN_SQUARE_METER")
}

@Test func registryRecognizesRepeatedSemanticTokensAndBuildsPromptInstructions() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()
    let text = "TOKEN_OXYGEN_SATURATION TOKEN_OXYGEN_SATURATION_AAAA TOKEN_SQUARE_METER"
    let matches = registry.semanticMatches(in: text)
    let instructions = registry.promptInstructions(for: text)

    #expect(matches.map(\.token) == [
        "TOKEN_OXYGEN_SATURATION",
        "TOKEN_OXYGEN_SATURATION_AAAA",
        "TOKEN_SQUARE_METER"
    ])
    #expect(instructions.contains("measurement name Oxygen saturation"))
    #expect(instructions.contains("square metre unit suffix"))
}

@Test func registryDisambiguatesSharedEvidenceByObservationName() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()
    let text = "TOKEN_OXYGEN_SATURATION TOKEN_AAAA %; TOKEN_VITAMIN_B_TWELVE TOKEN_AAAB pg/mL"

    #expect(
        registry.semanticObservation(in: text, matchingModelName: "Cobalamin")?.token
            == "TOKEN_VITAMIN_B_TWELVE"
    )
    #expect(
        registry.semanticObservation(in: text, matchingModelName: "TOKEN_OXYGEN_SATURATION")?.token
            == "TOKEN_OXYGEN_SATURATION"
    )
    #expect(registry.semanticObservation(in: text, matchingModelName: "Unknown measurement") == nil)
}

@Test func registryFindsUnitSuffixOnlyAfterNumericPrefixes() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()

    #expect(registry.trailingUnitAlias(in: "73m2") == "m2")
    #expect(registry.trailingUnitAlias(in: "73M2") == "M2")
    #expect(registry.trailingUnitAlias(in: "A7X") == nil)
    #expect(registry.trailingUnitAlias(in: "Am2") == nil)
    #expect(registry.trailingUnitAlias(in: "m2") == nil)
}

@Test func registryRejectsInvalidOrAmbiguousConfiguration() throws {
    let valid = registryEntry(alias: "CO2", token: "TOKEN_CARBON_DIOXIDE")

    #expect(throws: DigitBearingTermRegistryError.invalidToken("TOKEN_CO2")) {
        try DigitBearingTermRegistry(entries: [registryEntry(alias: "CO2", token: "TOKEN_CO2")])
    }
    #expect(throws: DigitBearingTermRegistryError.invalidAlias("CarbonDioxide")) {
        try DigitBearingTermRegistry(entries: [registryEntry(alias: "CarbonDioxide", token: "TOKEN_CARBON_DIOXIDE")])
    }
    #expect(throws: DigitBearingTermRegistryError.duplicateToken("TOKEN_CARBON_DIOXIDE")) {
        try DigitBearingTermRegistry(entries: [
            valid,
            registryEntry(alias: "PCO2", token: "TOKEN_CARBON_DIOXIDE")
        ])
    }
    #expect(throws: DigitBearingTermRegistryError.duplicateAlias("co2")) {
        try DigitBearingTermRegistry(entries: [
            valid,
            registryEntry(alias: "co2", token: "TOKEN_OTHER_TERM")
        ])
    }
}

private func registryEntry(alias: String, token: String) -> DigitBearingTermRegistry.Entry {
    DigitBearingTermRegistry.Entry(
        aliases: [alias],
        token: token,
        meaning: alias,
        observationName: alias,
        category: "lab",
        modelNames: []
    )
}
