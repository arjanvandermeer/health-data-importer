import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

@Test func healthKitPlannerMapsValidatedScalarAndBloodPressureExactly() throws {
    let planner = HealthKitImportPlanner()
    let scalar = makeHealthKitObservation(
        index: 0,
        name: "Height",
        value: "178",
        unit: "cm",
        appleHealthKey: "HKQuantityTypeIdentifier.height",
        canonicalValue: "178",
        canonicalUnit: "cm",
        sourceText: "Height 178 cm"
    )
    let bloodPressure = makeHealthKitObservation(
        index: 1,
        name: "Blood Pressure",
        value: "122/78",
        unit: "mmHg",
        appleHealthKey: "HKCorrelationTypeIdentifier.bloodPressure",
        canonicalValue: nil,
        canonicalUnit: "mmHg",
        sourceText: "Blood pressure 122/78 mmHg"
    )

    let requests = try planner.makeRequests(
        for: PendingHealthImport(
            documentDate: "2026-07-05",
            observations: [scalar, bloodPressure],
            sourceDocumentReference: validDocumentReference
        )
    )

    #expect(requests.count == 2)
    #expect(
        requests[0].payload == .quantity(
            typeIdentifier: "HKQuantityTypeIdentifier.height",
            value: 178,
            unit: "cm"
        )
    )
    #expect(
        requests[1].payload == .bloodPressure(
            correlationIdentifier: "HKCorrelationTypeIdentifier.bloodPressure",
            systolicIdentifier: "HKQuantityTypeIdentifier.bloodPressureSystolic",
            diastolicIdentifier: "HKQuantityTypeIdentifier.bloodPressureDiastolic",
            systolic: 122,
            diastolic: 78,
            unit: "mmHg"
        )
    )
    #expect(requests[0].originalValue == "178")
    #expect(requests[0].originalUnit == "cm")
    #expect(requests[0].sourceDocumentReference == validDocumentReference)
    #expect(requests[0].sourceEvidenceReference.count == 64)
    #expect(requests[0].date == requests[1].date)
}

@Test func healthKitPlannerUsesStablePrivateReferencesAndDistinctObservationIDs() throws {
    let planner = HealthKitImportPlanner()
    let first = makeHealthKitObservation(index: 0)
    let second = makeHealthKitObservation(index: 1)
    let pendingImport = PendingHealthImport(
        documentDate: "2026-07-05",
        observations: [first, second],
        sourceDocumentReference: validDocumentReference
    )

    let firstPass = try planner.makeRequests(for: pendingImport)
    let secondPass = try planner.makeRequests(for: pendingImport)

    #expect(firstPass.map(\.externalUUID) == secondPass.map(\.externalUUID))
    #expect(Set(firstPass.map(\.externalUUID)).count == 2)
    #expect(!firstPass[0].sourceEvidenceReference.contains("Height"))
    #expect(!firstPass[0].sourceDocumentReference.contains("report"))
}

@Test func healthKitPlannerRejectsNonReadyOrIncompleteMetricsBeforeStoreAccess() async throws {
    let store = MockHealthKitImportStore()
    let importer = HealthKitReadyMetricImporter(store: store)
    let rejected = makeHealthKitObservation(index: 0, decision: .rejected)
    let unsupported = makeHealthKitObservation(
        index: 1,
        appleHealthKey: nil,
        decision: .unsupported
    )

    await #expect(throws: HealthKitMetricImportError.self) {
        _ = try await importer.importMetrics(
            PendingHealthImport(
                documentDate: "2026-07-05",
                observations: [rejected, unsupported],
                sourceDocumentReference: validDocumentReference
            )
        )
    }
    let snapshot = await store.snapshot()
    #expect(snapshot.authorizationRequests.isEmpty)
    #expect(snapshot.containsChecks.isEmpty)
    #expect(snapshot.saved.isEmpty)
}

@Test func healthKitPlannerRejectsAmbiguousNumericDatesBeforeStoreAccess() async throws {
    let store = MockHealthKitImportStore()
    let importer = HealthKitReadyMetricImporter(store: store)

    await #expect(throws: HealthKitMetricImportError.self) {
        _ = try await importer.importMetrics(
            PendingHealthImport(
                documentDate: "2026-07-05",
                observations: [makeHealthKitObservation(index: 0, date: "05/07/2026")],
                sourceDocumentReference: validDocumentReference
            )
        )
    }
    #expect(await store.snapshot().saved.isEmpty)
}

@Test func healthKitPlannerRejectsMissingMeasurementDateDespiteDocumentDate() throws {
    let planner = HealthKitImportPlanner()
    let observation = makeHealthKitObservation(index: 0, date: nil)
    #expect(throws: HealthKitMetricImportError.self) {
        try planner.makeRequests(for: PendingHealthImport(
            documentDate: "2026-07-05", observations: [observation],
            sourceDocumentReference: validDocumentReference
        ))
    }
}

@Test func healthKitPlannerRejectsForgedCatalogTypeOrCanonicalUnit() throws {
    let planner = HealthKitImportPlanner()
    let forgedType = makeHealthKitObservation(
        index: 0,
        appleHealthKey: "HKQuantityTypeIdentifier.activeEnergyBurned"
    )
    let forgedUnit = makeHealthKitObservation(index: 1, canonicalUnit: "m")

    #expect(throws: HealthKitMetricImportError.self) {
        try planner.makeRequests(
            for: PendingHealthImport(
                documentDate: "2026-07-05",
                observations: [forgedType, forgedUnit],
                sourceDocumentReference: validDocumentReference
            )
        )
    }
}

@Test func healthKitImporterRequestsOnlyNeededTypesAndWritesAfterAuthorization() async throws {
    let scalarType = "HKQuantityTypeIdentifier.height"
    let store = MockHealthKitImportStore(
        statuses: [scalarType: .notDetermined],
        grantOnRequest: true
    )
    let importer = HealthKitReadyMetricImporter(store: store)

    let receipt = try await importer.importMetrics(makePendingHealthImport())

    let snapshot = await store.snapshot()
    #expect(snapshot.authorizationRequests == [[scalarType]])
    #expect(snapshot.containsChecks.count == 1)
    #expect(snapshot.saved.count == 1)
    #expect(snapshot.saved[0].payload.primaryTypeIdentifier == scalarType)
    #expect(receipt.objects == [
        HealthKitImportedObjectReference(
            externalUUID: snapshot.saved[0].externalUUID,
            typeIdentifier: scalarType
        )
    ])
}

@Test func healthKitImporterRequestsAllBloodPressureTypes() async throws {
    let identifiers: Set<String> = [
        "HKCorrelationTypeIdentifier.bloodPressure",
        "HKQuantityTypeIdentifier.bloodPressureSystolic",
        "HKQuantityTypeIdentifier.bloodPressureDiastolic"
    ]
    let store = MockHealthKitImportStore(
        statuses: Dictionary(uniqueKeysWithValues: identifiers.map { ($0, .notDetermined) }),
        grantOnRequest: true
    )
    let importer = HealthKitReadyMetricImporter(store: store)
    let observation = makeHealthKitObservation(
        index: 0,
        name: "Blood Pressure",
        value: "122/78",
        unit: "mmHg",
        appleHealthKey: "HKCorrelationTypeIdentifier.bloodPressure",
        canonicalValue: nil,
        canonicalUnit: "mmHg",
        sourceText: "Blood pressure 122/78 mmHg"
    )

    let receipt = try await importer.importMetrics(
        PendingHealthImport(
            documentDate: "2026-07-05",
            observations: [observation],
            sourceDocumentReference: validDocumentReference
        )
    )

    let snapshot = await store.snapshot()
    #expect(snapshot.authorizationRequests == [identifiers])
    #expect(snapshot.saved.count == 1)
    #expect(receipt.objects.map(\.typeIdentifier) == ["HKCorrelationTypeIdentifier.bloodPressure"])
}

@Test func healthKitImporterKeepsReviewRecoverableWhenUnavailableOrDenied() async throws {
    let unavailableStore = MockHealthKitImportStore(available: false)
    let unavailableImporter = HealthKitReadyMetricImporter(store: unavailableStore)
    await #expect(throws: HealthKitMetricImportError.self) {
        _ = try await unavailableImporter.importMetrics(makePendingHealthImport())
    }

    let type = "HKQuantityTypeIdentifier.height"
    let deniedStore = MockHealthKitImportStore(statuses: [type: .denied])
    let deniedImporter = HealthKitReadyMetricImporter(store: deniedStore)
    await #expect(throws: HealthKitMetricImportError.self) {
        _ = try await deniedImporter.importMetrics(makePendingHealthImport())
    }
    let snapshot = await deniedStore.snapshot()
    #expect(snapshot.authorizationRequests.isEmpty)
    #expect(snapshot.saved.isEmpty)
}

@Test func healthKitAuthorizationFailureIsWrappedWithoutLosingTheReview() async throws {
    let type = "HKQuantityTypeIdentifier.height"
    let store = MockHealthKitImportStore(
        statuses: [type: .notDetermined],
        authorizationFailure: true
    )
    let importer = HealthKitReadyMetricImporter(store: store)

    do {
        _ = try await importer.importMetrics(makePendingHealthImport())
        Issue.record("Expected authorization failure")
    } catch let error as HealthKitMetricImportError {
        guard case .authorizationFailed = error else {
            Issue.record("Expected authorizationFailed, got \(error)")
            return
        }
        #expect(error.localizedDescription.contains("kept for retry"))
    }
    #expect(await store.snapshot().saved.isEmpty)
}

@Test func repeatedHealthKitImportSkipsTheExistingExternalUUID() async throws {
    let type = "HKQuantityTypeIdentifier.height"
    let store = MockHealthKitImportStore(statuses: [type: .authorized])
    let importer = HealthKitReadyMetricImporter(store: store)
    let pendingImport = makePendingHealthImport()

    _ = try await importer.importMetrics(pendingImport)
    _ = try await importer.importMetrics(pendingImport)

    let snapshot = await store.snapshot()
    #expect(snapshot.containsChecks.count == 2)
    #expect(snapshot.saved.count == 1)
}

@Test func partialHealthKitFailureReportsMetricAndRetryOnlyWritesMissingSample() async throws {
    let type = "HKQuantityTypeIdentifier.height"
    let store = MockHealthKitImportStore(
        statuses: [type: .authorized],
        saveFailuresRemaining: [1: 1]
    )
    let importer = HealthKitReadyMetricImporter(store: store)
    let pendingImport = PendingHealthImport(
        documentDate: "2026-07-05",
        observations: [
            makeHealthKitObservation(index: 0),
            makeHealthKitObservation(index: 1)
        ],
        sourceDocumentReference: validDocumentReference
    )

    do {
        _ = try await importer.importMetrics(pendingImport)
        Issue.record("Expected a partial HealthKit write failure")
    } catch let error as HealthKitMetricImportError {
        guard case .writeFailed(let completed, let failures) = error else {
            Issue.record("Expected writeFailed, got \(error)")
            return
        }
        #expect(completed == 1)
        #expect(failures.map(\.observationIndex) == [1])
    }

    _ = try await importer.importMetrics(pendingImport)
    let snapshot = await store.snapshot()
    #expect(snapshot.saved.map(\.observationIndex) == [0, 1])
    #expect(snapshot.saveAttempts == [0, 1, 1])
}

@Test func healthKitImportCancellationStopsBeforeAnySave() async throws {
    let type = "HKQuantityTypeIdentifier.height"
    let store = MockHealthKitImportStore(
        statuses: [type: .authorized],
        suspendContainsCheck: true
    )
    let importer = HealthKitReadyMetricImporter(store: store)
    let task = Task {
        try await importer.importMetrics(makePendingHealthImport())
    }

    await store.waitUntilContainsCheckStarted()
    task.cancel()
    await #expect(throws: CancellationError.self) {
        try await task.value
    }
    let snapshot = await store.snapshot()
    #expect(snapshot.saved.isEmpty)
}

@MainActor
@Test func viewModelPassesOnlyAcceptedMetricsAndStableSourceReferenceToImporter() async throws {
    let received = LockedPendingHealthImports()
    let dependencies = makeHealthKitViewModelDependencies { pending in
        received.append(pending)
        return HealthKitImportReceipt(objects: [])
    }
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(received.values.count == 1)
    #expect(received.values[0].observations.map(\.decision) == [.accepted])
    #expect(received.values[0].sourceDocumentReference.count == 64)
    #expect(received.values[0].sourceDocumentReference.allSatisfy { $0.isHexDigit })
}

#if os(macOS)
@Test func liveReadyMetricImporterReportsUnavailableOutsideIOS() async throws {
    await #expect(throws: HealthKitMetricImportError.self) {
        try await ImportViewModelDependencies.live.importReadyMetrics(makePendingHealthImport())
    }
}
#endif

private let validDocumentReference = String(repeating: "a", count: 64)

@Test func healthKitPercentageRequestsUseFractionsWithoutChangingEvidence() throws {
    let planner = HealthKitImportPlanner()
    for (metric, values) in [
        ("bodyFatPercentage", [13.1, 0.5, 0, 1, 75]),
        ("oxygenSaturation", [98.0, 50, 100])
    ] {
        for value in values {
            for originalUnit in ["%", "percent", "percentage"] {
                let text = String(value)
                let evidence = "\(metric) \(text) \(originalUnit)"
                let observation = makeHealthKitObservation(
                    index: 0, name: metric, value: text, unit: originalUnit,
                    appleHealthKey: "HKQuantityTypeIdentifier.\(metric)",
                    canonicalValue: text, canonicalUnit: "%", sourceText: evidence
                )
                let pending = PendingHealthImport(
                    documentDate: "2026-07-05", observations: [observation],
                    sourceDocumentReference: validDocumentReference
                )
                let request = try #require(planner.makeRequests(for: pending).first)
                guard case .quantity(_, let actual, let unit) = request.payload else {
                    Issue.record("Expected a percentage quantity")
                    continue
                }
                #expect(abs(actual - value / 100) < 0.000000001)
                #expect(unit == "%")
                #expect(request.originalValue == text)
                #expect(request.originalUnit == originalUnit)
                #expect(observation.canonicalValue == text)
                #expect(observation.sourceText == evidence)
                #expect(try planner.makeRequests(for: pending) == [request])
            }
        }
    }
}

@Test func healthKitPercentageRetryKeepsScalingAndReceiptStable() async throws {
    let identifier = "HKQuantityTypeIdentifier.bodyFatPercentage"
    let store = MockHealthKitImportStore(
        statuses: [identifier: .authorized], saveFailuresRemaining: [0: 1]
    )
    let importer = HealthKitReadyMetricImporter(store: store)
    let pending = PendingHealthImport(
        documentDate: "2026-07-05",
        observations: [makeHealthKitObservation(
            index: 0, name: "Body Fat Percentage", value: "13.1", unit: "%",
            appleHealthKey: identifier, canonicalValue: "13.1", canonicalUnit: "%",
            sourceText: "Body fat 13.1%"
        )], sourceDocumentReference: validDocumentReference
    )
    await #expect(throws: HealthKitMetricImportError.self) {
        try await importer.importMetrics(pending)
    }
    let receipt = try await importer.importMetrics(pending)
    let repeated = try await importer.importMetrics(pending)
    #expect(receipt == repeated)
    let snapshot = await store.snapshot()
    #expect(snapshot.saved.count == 1)
    #expect(snapshot.saveAttempts == [0, 0])
    #expect(snapshot.saved.first?.payload == .quantity(typeIdentifier: identifier, value: 0.131, unit: "%"))
}

private func makePendingHealthImport() -> PendingHealthImport {
    PendingHealthImport(
        documentDate: "2026-07-05",
        observations: [makeHealthKitObservation(index: 0)],
        sourceDocumentReference: validDocumentReference
    )
}

private func makeHealthKitObservation(
    index: Int,
    name: String = "Height",
    value: String = "178",
    unit: String = "cm",
    appleHealthKey: String? = "HKQuantityTypeIdentifier.height",
    canonicalValue: String? = "178",
    canonicalUnit: String? = "cm",
    sourceText: String? = "Height 178 cm",
    date: String? = "05 Jul 2026",
    decision: ImportObservationDecision = .accepted
) -> ImportObservationPresentation {
    ImportObservationPresentation(
        index: index,
        name: name,
        value: value,
        unit: unit,
        date: date,
        category: "bodyMeasurement",
        appleHealthKey: appleHealthKey,
        canonicalValue: canonicalValue,
        canonicalUnit: canonicalUnit,
        sourceText: sourceText,
        decision: decision,
        reasons: []
    )
}

private struct MockHealthKitStoreSnapshot: Sendable {
    let authorizationRequests: [Set<String>]
    let containsChecks: [(UUID, String)]
    let saved: [HealthKitWriteRequest]
    let saveAttempts: [Int]
}

private actor MockHealthKitImportStore: HealthKitImportStore {
    private let available: Bool
    private var statuses: [String: HealthKitWriteAuthorization]
    private let grantOnRequest: Bool
    private let authorizationFailure: Bool
    private let suspendContainsCheck: Bool
    private var saveFailuresRemaining: [Int: Int]
    private var authorizationRequests: [Set<String>] = []
    private var containsChecks: [(UUID, String)] = []
    private var saved: [HealthKitWriteRequest] = []
    private var saveAttempts: [Int] = []
    private var existingExternalUUIDs = Set<UUID>()
    private var containsCheckStarted = false

    init(
        available: Bool = true,
        statuses: [String: HealthKitWriteAuthorization] = [:],
        grantOnRequest: Bool = false,
        authorizationFailure: Bool = false,
        saveFailuresRemaining: [Int: Int] = [:],
        suspendContainsCheck: Bool = false
    ) {
        self.available = available
        self.statuses = statuses
        self.grantOnRequest = grantOnRequest
        self.authorizationFailure = authorizationFailure
        self.saveFailuresRemaining = saveFailuresRemaining
        self.suspendContainsCheck = suspendContainsCheck
    }

    func isHealthDataAvailable() async -> Bool {
        available
    }

    func authorizationStatus(for typeIdentifier: String) async throws -> HealthKitWriteAuthorization {
        statuses[typeIdentifier] ?? .notDetermined
    }

    func requestAuthorization(toShare typeIdentifiers: Set<String>) async throws {
        authorizationRequests.append(typeIdentifiers)
        if authorizationFailure {
            throw TestHealthKitStoreError.authorizationFailed
        }
        if grantOnRequest {
            for identifier in typeIdentifiers {
                statuses[identifier] = .authorized
            }
        }
    }

    func containsSample(externalUUID: UUID, typeIdentifier: String) async throws -> Bool {
        containsChecks.append((externalUUID, typeIdentifier))
        containsCheckStarted = true
        if suspendContainsCheck {
            try await Task.sleep(for: .seconds(30))
        }
        return existingExternalUUIDs.contains(externalUUID)
    }

    func save(_ request: HealthKitWriteRequest) async throws {
        saveAttempts.append(request.observationIndex)
        if let remaining = saveFailuresRemaining[request.observationIndex], remaining > 0 {
            saveFailuresRemaining[request.observationIndex] = remaining - 1
            throw TestHealthKitStoreError.saveFailed
        }
        saved.append(request)
        existingExternalUUIDs.insert(request.externalUUID)
    }

    func deleteSample(externalUUID: UUID, typeIdentifier: String) async throws -> Int {
        existingExternalUUIDs.remove(externalUUID) == nil ? 0 : 1
    }

    func waitUntilContainsCheckStarted() async {
        while !containsCheckStarted {
            await Task.yield()
        }
    }

    func snapshot() -> MockHealthKitStoreSnapshot {
        MockHealthKitStoreSnapshot(
            authorizationRequests: authorizationRequests,
            containsChecks: containsChecks,
            saved: saved,
            saveAttempts: saveAttempts
        )
    }
}

private enum TestHealthKitStoreError: LocalizedError {
    case authorizationFailed
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .authorizationFailed:
            "The test HealthKit store could not authorize access."
        case .saveFailed:
            "The test HealthKit store rejected the sample."
        }
    }
}

private func makeHealthKitViewModelDependencies(
    importReadyMetrics: @escaping ImportViewModelDependencies.ReadyMetricImporter
) -> ImportViewModelDependencies {
    ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, _, _ in
            ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
        },
        importReadyMetrics: importReadyMetrics,
        scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in }
    )
}
