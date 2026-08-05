struct HealthKitValidationReportBuilder {
    func build(
        totalObservationCount: Int,
        observations: [ObservationValidation]
    ) -> HealthKitValidationReport {
        let accepted = observations.filter { $0.decision == .accept }.count
        let unsupported = observations.filter { $0.decision == .unsupported }.count

        return HealthKitValidationReport(
            summary: ValidationSummary(
                totalObservations: totalObservationCount,
                accepted: accepted,
                unsupported: unsupported,
                rejected: observations.count - accepted - unsupported
            ),
            observations: observations
        )
    }
}
