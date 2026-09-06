import Foundation

struct HealthKitValidator {
    private let parser: HealthKitResponseParser
    private let observationValidator: HealthKitObservationValidator
    private let reportBuilder: HealthKitValidationReportBuilder

    init(
        catalog: HealthKitMetricCatalog,
        parser: HealthKitResponseParser = HealthKitResponseParser(),
        reportBuilder: HealthKitValidationReportBuilder = HealthKitValidationReportBuilder()
    ) {
        self.parser = parser
        observationValidator = HealthKitObservationValidator(catalog: catalog)
        self.reportBuilder = reportBuilder
    }

    static func validate(
        rawLLMResponse: String,
        identityValidation: IdentityValidationReport
    ) throws -> ValidationOutput {
        let validator = try HealthKitValidator(catalog: HealthKitMetricCatalog.load())
        return try validator.validate(
            rawLLMResponse: rawLLMResponse,
            identityValidation: identityValidation
        )
    }

    func validate(
        rawLLMResponse: String,
        identityValidation: IdentityValidationReport
    ) throws -> ValidationOutput {
        let response = try parser.parse(rawLLMResponse)
        return validate(response: response, identityValidation: identityValidation)
    }

    func validate(
        response: ParsedHealthKitResponse,
        identityValidation: IdentityValidationReport
    ) -> ValidationOutput {
        let observations = response.observations.enumerated().map { index, observation in
            observationValidator.validate(
                index: index,
                observation: observation.jsonObject,
                fallbackDate: response.sourceDatesApplied ? nil : response.fallbackDate
            )
        }

        return ValidationOutput(
            extraction: response.extraction,
            identityValidation: identityValidation,
            validation: reportBuilder.build(
                totalObservationCount: response.observations.count,
                observations: observations
            )
        )
    }
}
