import Testing
@testable import HealthDataImporterCore

@Test func promptKeepsExtractionSeparateFromValidation() {
    #expect(Prompt.system.contains("Extract only. Do not validate"))
    #expect(Prompt.system.contains("Swift code validates them later"))
}

@Test func promptDefinesDeterministicObservationCategories() {
    #expect(Prompt.system.contains(#"Use "bodyMeasurement" for: Height, Weight, Body Mass, BMI, Body Fat Percentage, Waist Circumference."#))
    #expect(Prompt.system.contains(#"Use "vital" for: Heart Rate, Resting Heart Rate, Resting pulse, HRV, Blood pressure, Respiratory Rate, Oxygen saturation, Temperature."#))
    #expect(Prompt.system.contains(#"Use "activity" for: Step Count, Steps."#))
    #expect(Prompt.system.contains(#"Use "nutrition" for: Dietary Energy, Calories, Water."#))
    #expect(Prompt.system.contains(#"Use "lab" for: Fasting glucose, Blood glucose."#))
    #expect(Prompt.system.contains("Do not choose a category from clinical interpretation"))
}
