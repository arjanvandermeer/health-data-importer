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
    let text = "TOKEN_OXYGEN_SATURATION TOKEN_OXYGEN_SATURATION_AAAA TOKEN_SQUARE_METER TOKEN_OXYGEN_SATURATION"
    let matches = registry.semanticMatches(in: text)
    let instructions = registry.promptInstructions(for: text)

    #expect(matches.map(\.token) == [
        "TOKEN_OXYGEN_SATURATION",
        "TOKEN_OXYGEN_SATURATION_AAAA",
        "TOKEN_SQUARE_METER",
        "TOKEN_OXYGEN_SATURATION"
    ])
    #expect(instructions.contains("measurement name Oxygen saturation"))
    #expect(instructions.contains("square metre unit suffix"))
    #expect(
        instructions.split(separator: "\n")
            .filter { $0.hasPrefix("- TOKEN_OXYGEN_SATURATION is") }
            .count == 1
    )
}

@Test func registryReturnsFirstSemanticObservation() throws {
    let registry = try DigitBearingTermRegistry.loadBundled()

    #expect(
        registry.firstSemanticObservation(
            in: "TOKEN_SQUARE_METER TOKEN_VITAMIN_B_TWELVE TOKEN_OXYGEN_SATURATION"
        )?.token == "TOKEN_VITAMIN_B_TWELVE"
    )
    #expect(registry.firstSemanticObservation(in: "TOKEN_SQUARE_METER") == nil)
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

    let singleTokenText = "TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAA mmol/mol"
    #expect(
        registry.semanticObservation(in: singleTokenText, matchingModelName: "Unknown measurement")?.token
            == "TOKEN_HEMOGLOBIN_A_ONE_C"
    )
    #expect(
        registry.semanticObservation(
            in: singleTokenText,
            matchingModelName: "Unknown measurement",
            allowSoleEvidenceFallback: false
        ) == nil
    )
    #expect(
        registry.semanticObservation(
            in: singleTokenText,
            matchingModelName: "Hemoglobin A1c",
            allowSoleEvidenceFallback: false
        )?.token == "TOKEN_HEMOGLOBIN_A_ONE_C"
    )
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
    #expect(throws: DigitBearingTermRegistryError.missingAliases("TOKEN_CARBON_DIOXIDE")) {
        try DigitBearingTermRegistry(entries: [registryEntry(aliases: [], token: "TOKEN_CARBON_DIOXIDE")])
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

@Test func registryErrorsHaveActionableDescriptions() {
    let cases: [(DigitBearingTermRegistryError, String)] = [
        (.missingResource, "Missing bundled digit-bearing clinical term registry."),
        (.invalidResource("broken JSON"), "The digit-bearing clinical term registry is invalid: broken JSON"),
        (.unsupportedVersion(2), "Unsupported digit-bearing clinical term registry version 2."),
        (.invalidToken("TOKEN_2"), "Semantic token 'TOKEN_2' must contain only uppercase letters and underscores after TOKEN_."),
        (.duplicateToken("TOKEN_DUPLICATE"), "Semantic token 'TOKEN_DUPLICATE' is duplicated."),
        (.missingAliases("TOKEN_EMPTY"), "Semantic token 'TOKEN_EMPTY' has no source aliases."),
        (.invalidAlias("glucose"), "Registry alias 'glucose' must contain at least one ASCII letter and digit."),
        (.duplicateAlias("CO2"), "Registry alias 'CO2' is duplicated.")
    ]

    for (error, description) in cases {
        #expect(error.errorDescription == description)
    }
}

private func registryEntry(alias: String, token: String) -> DigitBearingTermRegistry.Entry {
    registryEntry(aliases: [alias], token: token)
}

private func registryEntry(aliases: [String], token: String) -> DigitBearingTermRegistry.Entry {
    DigitBearingTermRegistry.Entry(
        aliases: aliases,
        token: token,
        meaning: aliases.first ?? "test term",
        observationName: aliases.first,
        category: "lab",
        modelNames: []
    )
}
