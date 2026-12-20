import Foundation
import Testing
@testable import HealthDataImporterAppSupport
import HealthDataImporterCore

@MainActor
@Test func failedImportRefreshesCredentialsBeforeRetryAndHonorsRevocation() async {
    let attempts = LockedCounter()
    let replacement = LLMConfiguration(apiKey: "replacement", model: "custom", apiKeySource: "user-keychain", hostedAuthentication: .directAPIKey)
    let initial = LLMConfiguration(apiKey: "expired", model: "custom", apiKeySource: "user-keychain", hostedAuthentication: .directAPIKey)
    let model = ImportViewModel(configuration: initial, dependencies: makeDependencies(process: { _, config, _ in
        attempts.increment()
        if attempts.value == 1 { throw URLError(.userAuthenticationRequired) }
        #expect(config == replacement)
        return makeValidatedImport()
    }))
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.canRetry)
    model.apply(configuration: replacement, workflowOptions: .init())
    #expect(model.canRetry)
    model.retryImport()
    await model.waitForCurrentImport()
    #expect(attempts.value == 2 && model.state.reviewResult != nil)

    let revoked = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies(process: { _, _, _ in
        throw URLError(.userAuthenticationRequired)
    }))
    revoked.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await revoked.waitForCurrentImport()
    revoked.apply(configuration: nil, configurationFailure: .init(title: "Locked key", message: "Unlock device."), workflowOptions: .init())
    #expect(!revoked.canRetry && revoked.state.failure?.title == "Locked key")
    revoked.retryImport()
    #expect(revoked.state.failure?.title == "Locked key")
}

@Test func providerPrivacyDisclosuresDistinguishDirectAndManagedDestinations() {
    for tokenize in [false, true] {
        let direct = ImportProviderCapability(configuration: LLMConfiguration(apiKey: "test", model: "custom", apiKeySource: "test",
            endpoint: URL(string: "https://custom.example/chat")!, tokenizeModelData: tokenize, hostedAuthentication: .directAPIKey))
        #expect(direct.privacyDisclosure.contains("custom.example"))
        #expect(!direct.privacyDisclosure.contains("through OpenRouter"))
        #expect(direct.privacyDisclosure.contains(tokenize ? "does not guarantee anonymity" : "without tokenization"))
        #expect(direct.privacyDisclosure.contains("pays for usage"))
    }
    #expect(ImportProviderCapability(configuration: appSupportTestConfiguration).privacyDisclosure.contains("through OpenRouter"))
    #expect(ImportProviderCapability(configuration: nil).privacyDisclosure.contains("unavailable"))
    #expect(ImportProviderCapability(configuration: .init(provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "test")).privacyDisclosure.contains("on-device"))
}

@MainActor
@Test func unavailableModelBlocksSelectionExternalFilesAndReanalysisBeforeIO() async {
    let calls = LockedCounter(), accesses = LockedCounter(), retrievals = LockedCounter()
    let failure = ImportWorkflowFailure(title: "Model unavailable", message: "Unlock this device to access its API key.")
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in calls.increment(); return makeValidatedImport() },
        archive: { value, _, _ in calls.increment(); return .init(processedImport: value, storedFile: nil, archiveWarning: nil) },
        scanStoredFiles: { .init(files: [], issues: []) },
        startSecurityScopedAccess: { _ in accesses.increment(); return true },
        stopSecurityScopedAccess: { _ in accesses.increment() },
        retrieveForReanalysis: { _, directory in retrievals.increment(); return directory }
    )
    let model = ImportViewModel(configuration: nil, configurationFailure: failure, dependencies: dependencies)
    #expect(!model.providerCapability.isAvailable)
    #expect(model.providerCapability.name == "Model unavailable")
    #expect(model.providerCapability.processingDetail == "Model unavailable")
    model.beginSelection()
    #expect(model.state.failure == failure)
    let url = URL(fileURLWithPath: "/tmp/report.pdf")
    model.handleFileSelection(.success([url]))
    model.handleExternalDocument(url)
    model.reanalyse(.init(id: UUID(), fileName: "report.pdf", documentDate: nil, uploadedAt: .distantPast, storedFileName: "report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.state.failure == failure)
    #expect(!model.canRetry)
    #expect(calls.value == 0 && accesses.value == 0 && retrievals.value == 0)
}

@MainActor
@Test func unavailableModelRecoversOnlyAfterARealConfigurationIsApplied() async {
    let calls = LockedCounter()
    let model = ImportViewModel(configuration: nil, dependencies: makeDependencies(process: { _, configuration, _ in
        #expect(configuration == appSupportTestConfiguration)
        calls.increment()
        return makeValidatedImport()
    }))
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    #expect(model.state.failure?.title == "Model unavailable")
    model.apply(configuration: nil, configurationFailure: .init(title: "Still unavailable", message: "Enter a key."), workflowOptions: .init())
    model.beginSelection()
    #expect(model.state.failure?.title == "Still unavailable")
    model.apply(configuration: appSupportTestConfiguration, workflowOptions: .init())
    #expect(model.providerCapability.isAvailable)
    #expect(model.state.failure == nil)
    model.beginSelection()
    #expect(model.state.isSelecting)
    model.handleFileSelection(.success([URL(fileURLWithPath: "/tmp/report.pdf")]))
    await model.waitForCurrentImport()
    #expect(calls.value == 1 && model.state.reviewResult != nil)
}

@MainActor
@Test func losingConfigurationInvalidatesPreparedAnalysisWithoutMoreDocumentAccess() async {
    let preparations = LockedCounter(), analyses = LockedCounter(), accesses = LockedCounter()
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
        workflowOptions: .init(enableIntermediateScreen: true),
        dependencies: makeDependencies(prepare: { _, configuration, _ in
            preparations.increment()
            return PreparedImportWorkflow(context: .init(
                fileName: "report.pdf", documentType: "pdf", providerCapability: .init(configuration: configuration),
                originalOCRData: "fictional", modelInput: "fictional", completeness: .init()
            ), continuation: { _ in analyses.increment(); return makeValidatedImport() })
        }, startCalls: accesses))
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.state.isAwaitingAnalysis)
    model.applyPendingPreparationSettings(configuration: nil,
        configurationFailure: .init(title: "Key unavailable", message: "Open Settings."),
        workflowOptions: .init(enableIntermediateScreen: false))
    await model.waitForCurrentImport()
    #expect(model.state.failure?.title == "Key unavailable")
    model.continueAnalysis()
    await model.waitForCurrentImport()
    #expect(preparations.value == 1 && accesses.value == 1 && analyses.value == 0)
    #expect(model.activePreparationContext == nil)
    model.applyPendingPreparationSettings(configuration: appSupportTestConfiguration, workflowOptions: .init())
    model.beginSelection()
    #expect(model.state.isSelecting)
}

@MainActor
@Test func normalReviewExcludesUncheckedAndNonReadyObservations() async {
    let submissions = LockedPendingHealthImports()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies(
        process: { _, _, _ in makeValidatedImport() },
        importReadyMetrics: { submissions.append($0); return .init(objects: []) }
    ))
    model.beginSelection()
    model.handleFileSelection(.success([URL(fileURLWithPath: "/tmp/report.pdf")]))
    await model.waitForCurrentImport()
    model.acceptReview(selectedIndices: [])
    await model.waitForCurrentImport()
    #expect(submissions.values.isEmpty)
    #expect(model.state.completedResult != nil)
    model.dismissResult()
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    model.acceptReview(selectedIndices: [1, 2, 999])
    await model.waitForCurrentImport()
    #expect(submissions.values.isEmpty)
    #expect(model.state.completedResult != nil)
    model.dismissResult()
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    model.acceptReview(selectedIndices: [0, 1, 2, 999])
    await model.waitForCurrentImport()
    #expect(submissions.values.count == 1)
    #expect(submissions.values.first?.observations.map(\.index) == [0])
}

@MainActor
@Test(arguments: [false, true])
func malformedXLSXPickerAndExternalSelectionCannotArchiveOrWrite(external: Bool) async throws {
    let processes = LockedCounter()
    let archives = LockedCounter()
    let writes = LockedCounter()
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: makeDependencies(
            process: { url, configuration, _ in
                processes.increment()
                return try await HealthDataImporterEngine.processImport(at: url, configuration: configuration)
            },
            archiveCalls: archives,
            importReadyMetrics: { _ in writes.increment(); return HealthKitImportReceipt(objects: []) }
        )
    )
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".XLSX")
    try Data("not a workbook".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    if external {
        viewModel.handleExternalDocument(url)
    } else {
        viewModel.beginSelection()
        viewModel.handleFileSelection(.success([url]))
    }
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.failure?.title == "Analysis couldn’t be completed")
    #expect(viewModel.state.failure?.message == "This spreadsheet is unreadable or uses unsupported features. Choose an unencrypted XLSX file with values instead of formulas.")
    #expect(viewModel.state.failure?.technicalDetails == "Spreadsheet validation failed.")
    #expect(processes.value == 1)
    #expect(archives.value == 0)
    #expect(writes.value == 0)
}

@MainActor
@Test(arguments: [false, true])
func xlsxPickerAndExternalSelectionReachReview(external: Bool) async {
    let processes = LockedCounter()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies(
        process: { url, _, _ in
            #expect(url.pathExtension == "XLSX")
            processes.increment()
            return makeValidatedImport()
        }
    ))
    let url = URL(fileURLWithPath: "/tmp/report.XLSX")
    if external { model.handleExternalDocument(url) }
    else { model.beginSelection(); model.handleFileSelection(.success([url])) }
    await model.waitForCurrentImport()
    #expect(processes.value == 1)
    #expect(model.state.reviewResult != nil)
}

@MainActor
@Test func viewModelPausesForReviewThenImportsOnlyReadyMetricsAndArchives() async {
    let processCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let scanCalls = LockedCounter()
    let starts = LockedCounter()
    let stops = LockedCounter()
    let submittedImports = LockedPendingHealthImports()
    let archivedReceipts = LockedHealthKitReceipts()
    let expectedReceipt = HealthKitImportReceipt(
        objects: [
            HealthKitImportedObjectReference(
                externalUUID: UUID(),
                typeIdentifier: "HKQuantityTypeIdentifier.height"
            )
        ]
    )
    let storedFile = StoredImportedFile(
        id: UUID(),
        fileName: "report.pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1),
        storedFileName: "stored-report.pdf"
    )
    let dependencies = ImportViewModelDependencies(
        process: { _, _, progress in
            processCalls.increment()
            await progress(.reading)
            await progress(.validatingInput)
            await progress(.extracting)
            await progress(.validatingResults)
            return makeValidatedImport()
        },
        archive: { processed, _, receipt in
            archiveCalls.increment()
            archivedReceipts.append(receipt)
            return ArchivedImportResult(processedImport: processed, storedFile: storedFile, archiveWarning: nil)
        },
        importReadyMetrics: {
            submittedImports.append($0)
            return expectedReceipt
        },
        scanStoredFiles: {
            scanCalls.increment()
            return ImportedFileListing(files: [storedFile], issues: [])
        },
        startSecurityScopedAccess: { _ in
            starts.increment()
            return true
        },
        stopSecurityScopedAccess: { _ in stops.increment() }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.beginSelection()
    viewModel.handleFileSelection(.success([URL(fileURLWithPath: "/tmp/report.pdf")]))
    await viewModel.waitForCurrentImport()

    guard case .reviewing(let result) = viewModel.state else {
        Issue.record("Expected reviewing state, got \(viewModel.state)")
        return
    }
    #expect(result.summary.accepted == 1)
    #expect(result.processingData?.originalOCRData == "Height 178 cm")
    #expect(viewModel.storedFiles.isEmpty)
    #expect(processCalls.value == 1)
    #expect(archiveCalls.value == 0)
    #expect(scanCalls.value == 0)
    #expect(starts.value == 1)
    #expect(stops.value == 1)

    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    guard case .completed(let completed) = viewModel.state else {
        Issue.record("Expected completed state, got \(viewModel.state)")
        return
    }
    #expect(completed.processingData == nil)
    #expect(completed.summary.accepted == 1)
    #expect(submittedImports.values.count == 1)
    #expect(submittedImports.values[0].observations.map(\.decision) == [.accepted])
    #expect(submittedImports.values[0].observations.map(\.sourceText) == ["Height 178 cm Self-reported"])
    #expect(viewModel.storedFiles == [storedFile])
    #expect(archiveCalls.value == 1)
    #expect(archivedReceipts.values.map(\.objects) == [expectedReceipt.objects])
    #expect(archivedReceipts.values.first?.measurementKeys == [try! ReanalysisPolicy.key(for: result.readyObservations[0])])
    #expect(scanCalls.value == 1)

    viewModel.dismissResult()
    #expect(viewModel.state == .idle)
    viewModel.cancelImport()
    #expect(viewModel.state == .idle)
}

@MainActor
@Test func intermediateWorkflowPreparesLocallyAndWaitsForExplicitAnalysis() async {
    let prepareCalls = LockedCounter()
    let modelCalls = LockedCounter()
    let context = ImportPreparationContext(
        fileName: "report.pdf",
        documentType: "pdf",
        pageCount: 4,
        fileSizeBytes: 2_400_000,
        providerCapability: ImportProviderCapability(configuration: appSupportTestConfiguration),
        originalOCRData: "Height 178 cm",
        modelInput: "Height TOKEN_AAAA TOKEN_AAAB"
    )
    let dependencies = makeDependencies(
        prepare: { _, _, progress in
            prepareCalls.increment()
            await progress(.reading)
            await progress(.validatingInput)
            return PreparedImportWorkflow(context: context) { progress in
                modelCalls.increment()
                await progress(.extracting)
                await progress(.validatingResults)
                return makeValidatedImport()
            }
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: dependencies
    )

    viewModel.continueAnalysis()
    #expect(viewModel.state == .idle)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(prepareCalls.value == 1)
    #expect(modelCalls.value == 0)
    #expect(viewModel.state.preparationContext == context)
    #expect(viewModel.activePreparationContext == context)

    viewModel.applyPendingPreparationSettings(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true)
    )
    #expect(modelCalls.value == 0)

    viewModel.continueAnalysis()
    await viewModel.waitForCurrentImport()

    #expect(modelCalls.value == 1)
    #expect(viewModel.state.reviewResult != nil)
}

@MainActor
@Test func disablingIntermediateScreenWhileAwaitingStartsAnalysis() async {
    let modelCalls = LockedCounter()
    let dependencies = makeDependencies(
        prepare: { _, configuration, _ in
            PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: "report.pdf",
                    documentType: "pdf",
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: "Height 178 cm",
                    modelInput: "Height TOKEN_AAAA TOKEN_AAAB"
                ),
                continuation: { _ in
                    modelCalls.increment()
                    return makeValidatedImport()
                }
            )
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    viewModel.applyPendingPreparationSettings(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: false)
    )
    await viewModel.waitForCurrentImport()

    #expect(modelCalls.value == 1)
    #expect(viewModel.state.reviewResult != nil)
}

@MainActor
@Test func intermediatePreparationDeadlineFailsWithoutExposingPreparedData() async {
    let preparationStarted = AsyncSignal()
    let dependencies = makeDependencies(
        prepare: { _, configuration, _ in
            await preparationStarted.signal()
            try await Task.sleep(for: .seconds(30))
            return PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: "late.pdf",
                    documentType: "pdf",
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: "late OCR",
                    modelInput: "late input"
                ),
                continuation: { _ in makeValidatedImport() }
            )
        },
        importTimeout: .seconds(300),
        sleep: { _ in await preparationStarted.wait() }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.failure?.title == "Import timed out")
    #expect(viewModel.activePreparationContext == nil)
}

@MainActor
@Test func cancellingBeforeAnalysisClearsAllTemporaryPreparationData() async {
    let context = ImportPreparationContext(
        fileName: "report.pdf",
        documentType: "pdf",
        providerCapability: ImportProviderCapability(configuration: appSupportTestConfiguration),
        originalOCRData: "sensitive OCR",
        modelInput: "sensitive tokenized input"
    )
    let dependencies = makeDependencies(
        prepare: { _, _, _ in
            PreparedImportWorkflow(context: context) { _ in makeValidatedImport() }
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.activePreparationContext != nil)

    viewModel.cancelImport()

    #expect(viewModel.state == .cancelled)
    #expect(viewModel.activePreparationContext == nil)
}

@MainActor
@Test func disabledIntermediateScreenStillPreparesBeforeModelProcessing() async {
    let prepareCalls = LockedCounter()
    let processCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        },
        prepare: { _, configuration, _ in
            prepareCalls.increment()
            return PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: "report.pdf",
                    documentType: "pdf",
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: "",
                    modelInput: ""
                ),
                continuation: { _ in makeValidatedImport() }
            )
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: false),
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(prepareCalls.value == 1)
    #expect(processCalls.value == 0)
    #expect(viewModel.state.reviewResult != nil)
}

@MainActor
@Test func changingProviderBeforeAnalysisRepreparesWithoutStartingEitherModel() async {
    let prepareCalls = LockedCounter()
    let modelCalls = LockedCounter()
    let dependencies = makeDependencies(
        prepare: { _, configuration, _ in
            prepareCalls.increment()
            return PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: "report.pdf",
                    documentType: "pdf",
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: "Height 178 cm",
                    modelInput: "Height TOKEN_AAAA TOKEN_AAAB"
                ),
                continuation: { _ in
                    modelCalls.increment()
                    return makeValidatedImport()
                }
            )
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.activePreparationContext?.providerCapability.name == "OpenRouter")

    viewModel.applyPendingPreparationSettings(
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "system",
            apiKeySource: "none"
        ),
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true)
    )
    await viewModel.waitForCurrentImport()

    #expect(prepareCalls.value == 2)
    #expect(modelCalls.value == 0)
    #expect(viewModel.activePreparationContext?.providerCapability.name == "Apple Foundation Models")
}

@Test func defaultPreparationDependencyWrapsLegacyProcessorWithoutRunningItEarly() async throws {
    let processCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        }
    )
    let preparation = try await dependencies.prepare(
        URL(fileURLWithPath: "/tmp/report.pdf"),
        appSupportTestConfiguration,
        { _ in }
    )

    #expect(processCalls.value == 0)
    #expect(preparation.context.fileName == "report.pdf")
    #expect(preparation.context.documentType == "pdf")
    #expect(preparation.context.providerCapability.name == "OpenRouter")

    _ = try await preparation.process { _ in }
    #expect(processCalls.value == 1)
}

@MainActor
@Test func viewModelReportsProcessingFailureWithoutArchiving() async {
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, progress in
            await progress(.reading)
            await progress(.validatingInput)
            throw AppSupportTestError.processingFailed
        },
        archiveCalls: archiveCalls
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.failure?.title == "Analysis couldn’t be completed")
    #expect(viewModel.state.failure?.message == "We couldn’t safely analyze this document. Check the file and try again.")
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func duplicateDocumentStopsBeforeExtractionReviewHealthImportAndArchive() async {
    let duplicateChecks = LockedCounter()
    let processCalls = LockedCounter()
    let importCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let telemetry = LockedTelemetryEvents()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        },
        checkForDuplicate: { _ in
            duplicateChecks.increment()
            throw DuplicateDocumentError(existingFileName: "original.pdf")
        },
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        },
        recordTelemetry: { telemetry.append($0) }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/renamed.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.failure?.title == "Document already imported")
    #expect(viewModel.state.failure?.message == "This document was already imported as original.pdf.")
    #expect(!viewModel.canRetry)
    #expect(duplicateChecks.value == 1)
    #expect(processCalls.value == 0)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)
    #expect(telemetry.values.map(\.kind) == [.started, .stageCompleted, .finished])
    #expect(telemetry.values.map(\.outcome) == [nil, nil, .duplicate])
}

@Test func duplicateDocumentErrorUsesNontechnicalFallbackWithoutAnArchivedName() {
    #expect(
        DuplicateDocumentError(existingFileName: nil).localizedDescription
            == "This document has already been imported."
    )
    #expect(
        DuplicateDocumentError(existingFileName: "").localizedDescription
            == "This document has already been imported."
    )
}

@MainActor
@Test func duplicateRecheckBeforeAcceptancePreventsHealthImportAndArchive() async {
    let duplicateChecks = LockedCounter()
    let importCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        checkForDuplicate: { _ in
            duplicateChecks.increment()
            if duplicateChecks.value == 2 {
                throw DuplicateDocumentError(existingFileName: "already-imported.pdf")
            }
        },
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult != nil)

    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Document already imported")
    #expect(duplicateChecks.value == 2)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func lateDuplicateResultCannotOverwriteCancelledImport() async {
    let duplicateCheckStarted = AsyncSignal()
    let releaseDuplicateCheck = AsyncSignal()
    let telemetry = LockedTelemetryEvents()
    let dependencies = makeDependencies(
        checkForDuplicate: { _ in
            await duplicateCheckStarted.signal()
            await releaseDuplicateCheck.wait()
            throw DuplicateDocumentError(existingFileName: "already-imported.pdf")
        },
        recordTelemetry: { telemetry.append($0) }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await duplicateCheckStarted.wait()
    viewModel.cancelImport()
    await releaseDuplicateCheck.signal()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state == .cancelled)
    #expect(telemetry.values.map(\.kind) == [.started, .stageCompleted, .finished])
    #expect(telemetry.values.map(\.outcome) == [nil, nil, .cancelled])
}

@MainActor
@Test func externallyOpenedDocumentBalancesSecurityScopedAccess() async {
    let starts = LockedCounter()
    let stops = LockedCounter()
    let dependencies = makeDependencies(startCalls: starts, stopCalls: stops)
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.handleExternalDocument(URL(fileURLWithPath: "/tmp/shared-report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(starts.value == 1)
    #expect(stops.value == 1)
}

@MainActor
@Test func externallyOpenedDocumentCancelsAndReplacesActiveProcessing() async {
    let processCalls = LockedCounter()
    let starts = LockedCounter()
    let stops = LockedCounter()
    let dependencies = makeDependencies(
        process: { url, _, progress in
            processCalls.increment()
            if url.lastPathComponent == "first.pdf" {
                await progress(.extracting)
                try await Task.sleep(for: .seconds(30))
            }
            return makeValidatedImport()
        },
        startCalls: starts,
        stopCalls: stops
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/first.pdf"))
    await waitUntil { viewModel.state == .extracting(fileName: "first.pdf") }
    viewModel.handleExternalDocument(URL(fileURLWithPath: "/tmp/shared-report.pdf"))
    await viewModel.waitForCurrentImport()
    await waitUntil { stops.value == 2 }

    #expect(viewModel.state.reviewResult?.documentTitle == "Shared Report")
    #expect(processCalls.value == 2)
    #expect(starts.value == 2)
    #expect(stops.value == 2)
}

@MainActor
@Test func externallyOpenedDocumentDiscardsPendingReviewAndStartsNewImport() async {
    let processCalls = LockedCounter()
    let dependencies = makeDependencies(process: { _, _, _ in
        processCalls.increment()
        return makeValidatedImport()
    })
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/first.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult?.documentTitle == "First")
    viewModel.handleExternalDocument(URL(fileURLWithPath: "/tmp/shared-report.pdf"))
    #expect(viewModel.state == .reading(fileName: "shared-report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult?.documentTitle == "Shared Report")
    #expect(processCalls.value == 2)
}

@MainActor
@Test func externalDocumentWaitsForAcceptedHealthImportThenStartsAutomatically() async {
    let acceptanceStarted = AsyncSignal()
    let finishAcceptance = AsyncSignal()
    let processCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        },
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            await acceptanceStarted.signal()
            await finishAcceptance.wait()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/first.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await acceptanceStarted.wait()
    viewModel.handleExternalDocument(URL(fileURLWithPath: "/tmp/shared-report.pdf"))
    #expect(viewModel.state.isImportingReviewedMetrics)
    #expect(processCalls.value == 1)

    await finishAcceptance.signal()
    await waitUntil { viewModel.state.reviewResult?.documentTitle == "Shared Report" }

    #expect(viewModel.state.reviewResult?.documentTitle == "Shared Report")
    #expect(viewModel.reviewFailure == nil)
    #expect(processCalls.value == 2)
    #expect(archiveCalls.value == 1)
}

@MainActor
@Test func failedImportCanBeDismissedBeforeStartingAnotherImport() async {
    let attempts = LockedCounter()
    let dependencies = makeDependencies(process: { _, _, _ in
        attempts.increment()
        if attempts.value == 1 {
            throw AppSupportTestError.processingFailed
        }
        return makeValidatedImport()
    })
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.canRetry)

    viewModel.dismissFailure()
    #expect(viewModel.state == .idle)
    #expect(!viewModel.canRetry)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult != nil)
    #expect(attempts.value == 2)
}

@MainActor
@Test func failedImportRetryUsesTheSameInMemorySelection() async {
    let attempts = LockedCounter()
    let dependencies = makeDependencies(process: { _, _, _ in
        attempts.increment()
        if attempts.value == 1 {
            throw AppSupportTestError.processingFailed
        }
        return makeValidatedImport()
    })
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.canRetry)

    viewModel.retryImport()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(attempts.value == 2)
    #expect(!viewModel.canRetry)
}

@MainActor
@Test func failedRetryRetainsModelAndStartsOnlyOneAttempt() async {
    let attempts = LockedCounter()
    let started = AsyncSignal()
    let finish = AsyncSignal()
    let archives = LockedCounter()
    let dependencies = makeDependencies(process: { url, configuration, _ in
        #expect(url.lastPathComponent == "retry-report.pdf")
        #expect(configuration.model == appSupportTestConfiguration.model)
        attempts.increment()
        if attempts.value == 1 { throw AppSupportTestError.processingFailed }
        await started.signal()
        await finish.wait()
        throw AppSupportTestError.processingFailed
    }, archiveCalls: archives)
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)
    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/retry-report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.selectedFileName == "retry-report.pdf")
    #expect(viewModel.state.failure?.isPreImportFailure == true)
    viewModel.apply(configuration: LLMConfiguration(provider: .appleFoundation, apiKey: "", model: "different", apiKeySource: "test"),
                    workflowOptions: ImportWorkflowOptions())
    viewModel.retryImport()
    await started.wait()
    viewModel.retryImport()
    #expect(viewModel.state.isProcessing)
    #expect(!viewModel.canRetry)
    #expect(attempts.value == 2)
    await finish.signal()
    await viewModel.waitForCurrentImport()
    #expect(attempts.value == 2) // A persistent failure never retries automatically.
    #expect(archives.value == 0)
    viewModel.dismissFailure()
    #expect(viewModel.state == .idle)
    #expect(viewModel.activePreparationContext == nil)
    #expect(!viewModel.canRetry)
    #expect(viewModel.selectedFileName == nil)
}

@MainActor
@Test func cancellingFailedPreparedAnalysisReleasesDataAndKeepsStoredDocuments() async {
    let archived = LockedCounter()
    let writes = LockedCounter()
    let existing = StoredImportedFile(id: UUID(), fileName: "existing.pdf", documentDate: nil,
                                     uploadedAt: Date(), storedFileName: "stored.pdf")
    let context = ImportPreparationContext(
        fileName: "failed.pdf", documentType: "PDF",
        providerCapability: ImportProviderCapability(configuration: appSupportTestConfiguration),
        originalOCRData: "private document", modelInput: "private model input"
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: true),
        dependencies: makeDependencies(
            prepare: { _, _, _ in
                PreparedImportWorkflow(context: context) { _ in throw URLError(.userAuthenticationRequired) }
            },
            archiveCalls: archived,
            importReadyMetrics: { _ in writes.increment(); return HealthKitImportReceipt(objects: []) },
            scanner: { ImportedFileListing(files: [existing], issues: []) }
        )
    )
    await viewModel.refreshStoredFiles()
    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/failed.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.activePreparationContext == context)
    viewModel.continueAnalysis()
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.failure?.technicalDetails == "Hosted service authentication failed.")
    #expect(viewModel.activePreparationContext == nil)
    #expect(viewModel.selectedFileName == "failed.pdf")
    // Back to Before Analysis must prepare again, never expose released OCR.
    viewModel.retryImport()
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.isAwaitingAnalysis)
    viewModel.continueAnalysis()
    await viewModel.waitForCurrentImport()
    viewModel.dismissFailure()
    #expect(viewModel.state == .idle)
    #expect(viewModel.selectedFileName == nil)
    #expect(viewModel.activePreparationContext == nil)
    #expect(viewModel.storedFiles == [existing])
    #expect(archived.value == 0)
    #expect(writes.value == 0)
    #expect(!ImportWorkflowFailure(title: "Partial write", message: "Retry remaining metrics").isPreImportFailure)
}

@MainActor
@Test func importDeadlineWinsOverLateProcessorAndRecordsScrubbedTelemetry() async {
    let archiveCalls = LockedCounter()
    let telemetry = LockedTelemetryEvents()
    let uptime = LockedUptimeSequence([100, 110, 400])
    let extractionStarted = AsyncSignal()
    let dependencies = makeDependencies(
        process: { _, _, progress in
            await progress(.extracting)
            await extractionStarted.signal()
            try? await Task.sleep(for: .seconds(30))
            return makeValidatedImport()
        },
        archiveCalls: archiveCalls,
        importTimeout: .seconds(300),
        sleep: { _ in await extractionStarted.wait() },
        uptime: { uptime.next() },
        recordTelemetry: { telemetry.append($0) }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/patient-name.pdf"))
    await viewModel.waitForCurrentImport()
    await Task.yield()

    #expect(viewModel.state.failure?.title == "Import timed out")
    #expect(viewModel.state.failure?.message.contains("5 minutes") == true)
    #expect(archiveCalls.value == 0)
    #expect(telemetry.values == [
        ImportTelemetryEvent(
            kind: .started,
            durationMilliseconds: 0,
            lastStage: ImportProcessingStage.reading.rawValue,
            provider: LLMProvider.openRouter.rawValue
        ),
        ImportTelemetryEvent(
            kind: .stageCompleted,
            durationMilliseconds: 10_000,
            lastStage: ImportProcessingStage.reading.rawValue,
            provider: LLMProvider.openRouter.rawValue,
            stageMeasurements: [
                ImportStageMeasurement(stage: ImportProcessingStage.reading.rawValue, durationMilliseconds: 10_000)
            ]
        ),
        ImportTelemetryEvent(
            kind: .stageCompleted,
            durationMilliseconds: 300_000,
            lastStage: ImportProcessingStage.extracting.rawValue,
            provider: LLMProvider.openRouter.rawValue,
            stageMeasurements: [
                ImportStageMeasurement(stage: ImportProcessingStage.extracting.rawValue, durationMilliseconds: 290_000)
            ]
        ),
        ImportTelemetryEvent(
            kind: .finished,
            outcome: .timedOut,
            durationMilliseconds: 300_000,
            lastStage: ImportProcessingStage.extracting.rawValue,
            provider: LLMProvider.openRouter.rawValue,
            stageMeasurements: [
                ImportStageMeasurement(stage: ImportProcessingStage.reading.rawValue, durationMilliseconds: 10_000),
                ImportStageMeasurement(stage: ImportProcessingStage.extracting.rawValue, durationMilliseconds: 290_000)
            ]
        )
    ])
    #expect(Mirror(reflecting: telemetry.values[3]).children.compactMap(\.label).sorted() == [
        "durationMilliseconds", "kind", "lastStage", "outcome", "provider", "stageMeasurements"
    ])
}

@MainActor
@Test func successfulImportRecordsEveryStageDurationAndTerminalTotal() async {
    let telemetry = LockedTelemetryEvents()
    let uptime = LockedUptimeSequence([10, 11, 13, 18, 20])
    let dependencies = makeDependencies(
        process: { _, _, progress in
            await progress(.reading)
            await progress(.validatingInput)
            await progress(.extracting)
            await progress(.validatingResults)
            return makeValidatedImport()
        },
        uptime: { uptime.next() },
        recordTelemetry: { telemetry.append($0) }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(telemetry.values.map(\.kind) == [
        .started,
        .stageCompleted,
        .stageCompleted,
        .stageCompleted,
        .stageCompleted,
        .finished
    ])
    #expect(telemetry.values.last == ImportTelemetryEvent(
        kind: .finished,
        outcome: .succeeded,
        durationMilliseconds: 10_000,
        lastStage: ImportProcessingStage.validatingResults.rawValue,
        provider: LLMProvider.openRouter.rawValue,
        stageMeasurements: [
            ImportStageMeasurement(stage: ImportProcessingStage.reading.rawValue, durationMilliseconds: 1_000),
            ImportStageMeasurement(stage: ImportProcessingStage.validatingInput.rawValue, durationMilliseconds: 2_000),
            ImportStageMeasurement(stage: ImportProcessingStage.extracting.rawValue, durationMilliseconds: 5_000),
            ImportStageMeasurement(stage: ImportProcessingStage.validatingResults.rawValue, durationMilliseconds: 2_000)
        ]
    ))
}

@MainActor
@Test func defaultImportDeadlineIsFiveMinutes() {
    #expect(makeDependencies().importTimeout == .seconds(300))
}

@Test func liveArchiveDependencyStopsBeforeCloudKitWhenAlreadyCancelled() async {
    await Task {
        withUnsafeCurrentTask { task in
            task?.cancel()
        }
        do {
            _ = try await ImportViewModelDependencies.live.archive(
                makeValidatedImport(),
                URL(fileURLWithPath: "/tmp/report.pdf"),
                HealthKitImportReceipt(objects: [])
            )
            Issue.record("Expected the live archive dependency to preserve cancellation.")
        } catch is CancellationError {
            // Expected: the archive coordinator checks cancellation before CloudKit access.
        } catch {
            Issue.record("Expected CancellationError, got \(error).")
        }
    }.value
}

@Test func liveDuplicateDependencyReportsMissingLocalFileBeforeCloudKit() async {
    let missingURL = URL(fileURLWithPath: "/tmp/missing-duplicate-check-input.pdf")
    do {
        try await ImportViewModelDependencies.live.checkForDuplicate(missingURL)
        Issue.record("Expected duplicate checking to reject a missing local file.")
    } catch {
        #expect(error is CocoaError)
    }
}

@MainActor
@Test func viewModelCancellationCannotArchiveOrOverwriteCancelledState() async {
    let archiveCalls = LockedCounter()
    let stops = LockedCounter()
    let telemetry = LockedTelemetryEvents()
    let uptime = LockedUptimeSequence([20, 21, 22.5])
    let dependencies = makeDependencies(
        process: { _, _, progress in
            await progress(.extracting)
            try? await Task.sleep(for: .seconds(30))
            return makeValidatedImport()
        },
        archiveCalls: archiveCalls,
        stopCalls: stops,
        uptime: { uptime.next() },
        recordTelemetry: { telemetry.append($0) }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await waitUntil { if case .extracting = viewModel.state { true } else { false } }
    viewModel.cancelImport()
    await viewModel.waitForCurrentImport()
    await waitUntil { stops.value == 1 }

    #expect(viewModel.state == .cancelled)
    #expect(archiveCalls.value == 0)
    #expect(stops.value == 1)
    #expect(telemetry.values.map(\.kind) == [.started, .stageCompleted, .stageCompleted, .finished])
    #expect(telemetry.values.map(\.outcome) == [nil, nil, nil, .cancelled])
    #expect(telemetry.values.last?.durationMilliseconds == 2_500)
}

@MainActor
@Test func viewModelRejectsUnsupportedTypeBeforeSecurityAccessOrProcessing() async {
    let processCalls = LockedCounter()
    let starts = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        },
        startCalls: starts
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.docx"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.failure?.title == "Unsupported document")
    #expect(viewModel.state.failure?.message.contains("Select a PDF, HTML or XLSX document") == true)
    #expect(processCalls.value == 0)
    #expect(starts.value == 0)
}

@MainActor
@Test func viewModelExposesConfiguredProviderCapability() {
    let openRouter = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies())
    let apple = ImportViewModel(
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "system",
            apiKeySource: "none"
        ),
        dependencies: makeDependencies()
    )
    let directOpenRouter = ImportViewModel(
        configuration: LLMConfiguration(
            apiKey: "test-key",
            model: "test/model",
            apiKeySource: "test"
        ),
        dependencies: makeDependencies()
    )

    #expect(openRouter.providerCapability.name == "OpenRouter")
    #expect(openRouter.providerCapability.detail.contains("proxy"))
    #expect(directOpenRouter.providerCapability.detail == "Remote extraction through OpenRouter")
    #expect(apple.providerCapability.name == "Apple Foundation Models")
    #expect(apple.providerCapability.detail == "On-device extraction")
}

@MainActor
@Test func cancelledFilePickerReturnsToIdleWithoutAnError() {
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies())

    viewModel.retryImport()
    viewModel.dismissFailure()
    #expect(viewModel.state == .idle)

    viewModel.beginSelection()
    viewModel.handleFileSelection(.failure(CocoaError(.userCancelled)))

    #expect(viewModel.state == .idle)
}

@MainActor
@Test func workflowStateExposesEveryUserVisibleTransition() throws {
    let completed = try ImportResultPresentation(processedImport: makeValidatedImport())
    let failure = ImportWorkflowFailure(title: "Failed", message: "Try again")
    let processingStates: [(ImportWorkflowState, String)] = [
        (.reading(fileName: "report.pdf"), "Reading document"),
        (.validatingInput(fileName: "report.pdf"), "Checking document safety"),
        (.extracting(fileName: "report.pdf"), "Extracting health data"),
        (.validatingResults(fileName: "report.pdf"), "Validating extracted values")
    ]

    #expect(ImportWorkflowState.selecting.isSelecting)
    #expect(!ImportWorkflowState.idle.isSelecting)
    for (state, title) in processingStates {
        #expect(state.isProcessing)
        #expect(state.progressTitle == title)
        #expect(state.fileName == "report.pdf")
    }
    let preparationContext = ImportPreparationContext(
        fileName: "prepared.pdf",
        documentType: "pdf",
        providerCapability: ImportProviderCapability(configuration: appSupportTestConfiguration),
        originalOCRData: "",
        modelInput: ""
    )
    #expect(ImportWorkflowState.awaitingAnalysis(preparationContext).fileName == "prepared.pdf")
    #expect(ImportWorkflowState.idle.fileName == nil)
    #expect(!ImportWorkflowState.idle.isProcessing)
    #expect(ImportWorkflowState.idle.progressTitle == nil)
    #expect(ImportWorkflowState.completed(completed).completedResult == completed)
    #expect(ImportWorkflowState.reviewing(completed).reviewResult == completed)
    #expect(ImportWorkflowState.importing(completed).reviewResult == completed)
    #expect(ImportWorkflowState.importing(completed).isImportingReviewedMetrics)
    #expect(!ImportWorkflowState.reviewing(completed).isImportingReviewedMetrics)
    #expect(ImportWorkflowState.idle.completedResult == nil)
    #expect(ImportWorkflowState.failed(failure).failure == failure)
    #expect(ImportWorkflowState.idle.failure == nil)
    #expect(failure.title == "Failed")
    #expect(failure.message == "Try again")
}

@MainActor
@Test func selectionCancellationEmptySelectionAndFailureHaveDistinctStates() {
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies())

    viewModel.cancelSelection()
    #expect(viewModel.state == .idle)

    viewModel.beginSelection()
    viewModel.cancelSelection()
    #expect(viewModel.state == .idle)

    viewModel.beginSelection()
    viewModel.handleFileSelection(.success([]))
    #expect(viewModel.state == .idle)

    viewModel.beginSelection()
    viewModel.handleFileSelection(.failure(CancellationError()))
    #expect(viewModel.state == .idle)

    viewModel.beginSelection()
    viewModel.handleFileSelection(.failure(AppSupportTestError.processingFailed))
    #expect(viewModel.state.failure?.title == "Document selection failed")
    #expect(viewModel.state.failure?.message == "The test processor failed.")
    viewModel.dismissResult()
    #expect(viewModel.state.failure?.title == "Document selection failed")
}

@MainActor
@Test func selectionAndSecondImportCannotReplaceAnActiveImport() async {
    let processCalls = LockedCounter()
    let dependencies = makeDependencies(process: { _, _, progress in
        processCalls.increment()
        await progress(.extracting)
        try await Task.sleep(for: .seconds(30))
        return makeValidatedImport()
    })
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/first.pdf"))
    await waitUntil { if case .extracting = viewModel.state { true } else { false } }
    viewModel.beginSelection()
    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/second.pdf"))

    #expect(viewModel.state == .extracting(fileName: "first.pdf"))
    #expect(processCalls.value == 1)

    viewModel.cancelImport()
    await viewModel.waitForCurrentImport()
}

@MainActor
@Test func processorCancellationBecomesCancelledWithoutUserAction() async {
    let dependencies = makeDependencies(process: { _, _, _ in
        throw CancellationError()
    })
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state == .cancelled)
}

@MainActor
@Test func deniedSecurityScopeDoesNotRequireAStopCall() async {
    let starts = LockedCounter()
    let stops = LockedCounter()
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, _, _ in
            ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
        },
        scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
        startSecurityScopedAccess: { _ in
            starts.increment()
            return false
        },
        stopSecurityScopedAccess: { _ in stops.increment() }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.html"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(starts.value == 1)
    #expect(stops.value == 0)
}

@MainActor
@Test func storedFileRefreshReportsListingIssuesAndHandlesUnavailableStorage() async {
    let storedFile = StoredImportedFile(
        id: UUID(),
        fileName: "report.pdf",
        documentDate: nil,
        uploadedAt: .distantPast,
        storedFileName: "stored-report.pdf"
    )
    let issue = ImportedFileStoreIssue(metadataFileName: "broken.json", message: "Unreadable metadata")
    let listingViewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: makeDependencies(scanner: {
            ImportedFileListing(files: [storedFile], issues: [issue])
        })
    )
    await listingViewModel.refreshStoredFiles()
    #expect(listingViewModel.storedFiles == [storedFile])
    #expect(listingViewModel.storageWarning == "Unreadable metadata")

    let unavailableViewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: makeDependencies(scanner: {
            throw ImportedFileStoreError.iCloudUnavailable
        })
    )
    await unavailableViewModel.refreshStoredFiles()
    #expect(unavailableViewModel.storedFiles.isEmpty)
    #expect(unavailableViewModel.storageWarning == nil)

    let failedViewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: makeDependencies(scanner: {
            throw AppSupportTestError.processingFailed
        })
    )
    await failedViewModel.refreshStoredFiles()
    #expect(failedViewModel.storageWarning == "The test processor failed.")
}

@MainActor
@Test func readingAndSafetyCheckKeepTheSelectedFileAndProvider() async {
    let active = LLMConfiguration(
        apiKey: "", model: "vendor/test-model-v1", apiKeySource: "test",
        endpoint: URL(string: "https://provider.example/v1/chat/completions")!,
        tokenizeModelData: false, hostedAuthentication: .directAPIKey
    )
    let replacement = LLMConfiguration(
        provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "test"
    )
    let safetyCheck = AsyncSignal()
    let finish = AsyncSignal()
    let source = URL(fileURLWithPath: "/tmp/Fictional report.pdf")
    let model = ImportViewModel(configuration: active, dependencies: makeDependencies(process: {
        url, configuration, progress in
        #expect(url == source)
        #expect(configuration == active)
        await progress(.validatingInput)
        await safetyCheck.signal()
        await finish.wait()
        return makeValidatedImport()
    }))

    model.startImport(at: source)
    #expect(model.state == .reading(fileName: source.lastPathComponent))
    model.apply(configuration: replacement, workflowOptions: .init())
    #expect(model.selectedFileName == source.lastPathComponent)
    #expect(model.providerCapability.modelName == "vendor/test-model-v1")
    #expect(model.providerCapability.processingDetail == "Remote · Your provider · Not tokenized")

    await safetyCheck.wait()
    #expect(model.state == .validatingInput(fileName: source.lastPathComponent))
    model.apply(configuration: replacement, workflowOptions: .init())
    #expect(model.providerCapability == ImportProviderCapability(configuration: active))
    await finish.signal()
    await model.waitForCurrentImport()
    #expect(model.state.reviewResult != nil)
}

@MainActor
@Test(arguments: [0, 1, 2])
func staleStoredFileRefreshCannotOverwriteNewerListing(oldFailure: Int) async {
    let started = AsyncSignal()
    let release = AsyncSignal()
    let calls = LockedCounter()
    let saved = StoredImportedFile(id: UUID(), fileName: "new.pdf", documentDate: nil,
        uploadedAt: .distantPast, storedFileName: "new.pdf")
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
        dependencies: makeDependencies(scanner: {
            calls.increment()
            if calls.value == 1 {
                await started.signal()
                await release.wait()
                if oldFailure == 1 { throw ImportedFileStoreError.iCloudUnavailable }
                if oldFailure == 2 { throw AppSupportTestError.processingFailed }
                return ImportedFileListing(files: [], issues: [])
            }
            return ImportedFileListing(files: [saved], issues: [])
        }))
    let oldRefresh = Task { await model.refreshStoredFiles() }
    await started.wait()
    await model.refreshStoredFiles()
    #expect(model.storedFiles == [saved])
    await release.signal()
    await oldRefresh.value
    #expect(model.storedFiles == [saved])
    #expect(model.storageWarning == nil)
}

@MainActor
@Test func completedImportPublishesSavedDocumentBeforeSlowRefresh() async {
    let started = AsyncSignal()
    let release = AsyncSignal()
    let saved = StoredImportedFile(id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
        fileName: "new.pdf", documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1), storedFileName: "new.pdf")
    let tied = StoredImportedFile(id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
        fileName: "tied.pdf", documentDate: nil,
        uploadedAt: saved.uploadedAt, storedFileName: "tied.pdf")
    let older = StoredImportedFile(id: UUID(), fileName: "old.pdf", documentDate: nil,
        uploadedAt: .distantPast, storedFileName: "old.pdf")
    let scans = LockedCounter()
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, _, _ in
            ArchivedImportResult(processedImport: processed, storedFile: saved, archiveWarning: nil)
        },
        importReadyMetrics: { _ in HealthKitImportReceipt(objects: []) },
        scanStoredFiles: {
            scans.increment()
            if scans.value == 1 {
                return ImportedFileListing(files: [older, tied], issues: [])
            }
            await started.signal()
            await release.wait()
            return ImportedFileListing(files: [saved, tied, older], issues: [])
        }, startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in }
    )
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)
    await model.refreshStoredFiles()
    model.startImport(at: URL(fileURLWithPath: "/tmp/new.pdf"))
    await model.waitForCurrentImport()
    model.acceptReview()
    await started.wait()
    #expect(model.state.completedResult != nil)
    #expect(model.storedFiles == [saved, tied, older])
    await release.signal()
    // The refresh lives in the acceptance task even after the navigation state changes.
    await model.refreshStoredFiles()
    #expect(model.storedFiles == [saved, tied, older])
}

@MainActor
@Test func unsupportedFileWithoutExtensionIsDescribedWithoutStartingWork() {
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies())

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report"))

    #expect(viewModel.state.failure?.title == "Unsupported document")
    #expect(viewModel.state.failure?.message.hasPrefix("unknown files") == true)
}

@MainActor
@Test func malformedArchivedResultBecomesAWorkflowFailure() async {
    let archiveCalls = LockedCounter()
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in ProcessedImport(output: "{}", documentDate: nil) },
        archive: { processed, _, _ in
            archiveCalls.increment()
            return ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
        },
        scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(archiveCalls.value == 0)
    #expect(viewModel.state.failure?.title == "Analysis couldn’t be completed")
    #expect(viewModel.state.failure?.message == "We couldn’t safely analyze this document. Check the file and try again.")
}

@MainActor
@Test func rejectingReviewDiscardsPendingStateWithoutImportingOrArchiving() async {
    let archiveCalls = LockedCounter()
    let importCalls = LockedCounter()
    let dependencies = makeDependencies(
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult != nil)

    viewModel.rejectReview()

    #expect(viewModel.state == .cancelled)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)
    viewModel.acceptReview()
    viewModel.rejectReview()
    #expect(importCalls.value == 0)
}

@MainActor
@Test func abandoningReviewDiscardsPendingStateAndAllowsAFreshImport() async {
    let processCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let importCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in
            processCalls.increment()
            return makeValidatedImport()
        },
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.handleNavigationReturnedToHome()
    #expect(viewModel.state == .idle)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/first.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult?.documentTitle == "First")

    viewModel.handleNavigationReturnedToHome()

    #expect(viewModel.state == .cancelled)
    #expect(viewModel.state.reviewResult == nil)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)

    viewModel.beginSelection()
    #expect(viewModel.state == .selecting)
    viewModel.handleFileSelection(.success([URL(fileURLWithPath: "/tmp/second.pdf")]))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult?.documentTitle == "Second")
    #expect(processCalls.value == 2)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func failedReadyMetricImportPreservesReviewForSafeRetry() async {
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in throw AppSupportTestError.processingFailed }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Apple Health import could not be completed")
    #expect(viewModel.reviewFailure?.message == "The test processor failed.")
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func deniedHealthWriteAccessArchivesWithoutHealthDataAndShowsOneTimeNotice() async {
    let archivedReceipts = LockedHealthKitReceipts()
    let storedFile = StoredImportedFile(
        id: UUID(),
        fileName: "report.pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1),
        storedFileName: "stored-report.pdf"
    )
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, _, receipt in
            archivedReceipts.append(receipt)
            return ArchivedImportResult(
                processedImport: processed,
                storedFile: storedFile,
                archiveWarning: nil
            )
        },
        importReadyMetrics: { _ in
            throw HealthKitMetricImportError.authorizationDenied([
                "HKQuantityTypeIdentifier.height"
            ])
        },
        scanStoredFiles: {
            ImportedFileListing(files: [storedFile], issues: [])
        },
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.completedResult != nil)
    #expect(viewModel.state.reviewResult == nil)
    #expect(viewModel.reviewFailure == nil)
    #expect(viewModel.storedFiles == [storedFile])
    #expect(archivedReceipts.values == [HealthKitImportReceipt(objects: [], measurementKeys: [])])
    #expect(viewModel.completionNotice?.title == "Apple Health access not granted")
    #expect(viewModel.completionNotice?.message ==
        "Your document was saved, but no metrics were added to Apple Health. You can allow access in Settings for future imports.")

    viewModel.dismissCompletionNotice()
    #expect(viewModel.completionNotice == nil)
    #expect(viewModel.state.completedResult != nil)
}

@MainActor
@Test func deniedHealthWriteAccessKeepsReviewWhenDocumentArchiveFails() async {
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { _, _, _ in throw AppSupportTestError.processingFailed },
        importReadyMetrics: { _ in
            throw HealthKitMetricImportError.authorizationDenied([
                "HKQuantityTypeIdentifier.height"
            ])
        },
        scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Apple Health import could not be completed")
    #expect(viewModel.reviewFailure?.message == "The test processor failed.")
    #expect(viewModel.completionNotice == nil)
}

@MainActor
@Test func nonDenialHealthKitFailureStillPreservesReviewForRetry() async {
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            throw HealthKitMetricImportError.authorizationFailed("Health data is restricted.")
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Apple Health import could not be completed")
    #expect(viewModel.reviewFailure?.message.contains("kept for retry") == true)
    #expect(viewModel.completionNotice == nil)
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func cancelledReadyMetricImportPreservesReviewForSafeRetry() async {
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in throw CancellationError() }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Apple Health import was cancelled")
    #expect(viewModel.reviewFailure?.message == "No completion was recorded. You can safely try again.")
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func defaultReadyMetricImporterFailsTruthfullyAndPreservesReview() async {
    let archiveCalls = LockedCounter()
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, _, _ in
            archiveCalls.increment()
            return ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
        },
        scanStoredFiles: { ImportedFileListing(files: [], issues: []) },
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.reviewFailure?.title == "Apple Health import could not be completed")
    #expect(viewModel.reviewFailure?.message ==
        "Apple Health import is not available yet. Your reviewed results are still here.")
    #expect(ImportReviewAcceptanceError.capabilityUnavailable.localizedDescription ==
        "Apple Health import is not available yet. Your reviewed results are still here.")
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test(arguments: [0, 1, 2])
func documentOnlyImportArchivesWithoutWritingHealthData(scenario: Int) async {
    let deselectReady = scenario == 1
    let importCalls = LockedCounter()
    let receipts = LockedHealthKitReceipts()
    let storedFile = StoredImportedFile(
        id: UUID(), fileName: "report.pdf", documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1), storedFileName: "stored-report.pdf"
    )
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in
            try makeReviewImport(decisions: scenario == 2 ? [] :
                (deselectReady ? [.accepted] : [.rejected, .unsupported]))
        },
        archive: { processed, _, receipt in
            receipts.append(receipt)
            return ArchivedImportResult(processedImport: processed, storedFile: storedFile, archiveWarning: nil)
        },
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        },
        scanStoredFiles: { ImportedFileListing(files: [storedFile], issues: []) },
        startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in }
    )
    let viewModel = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: dependencies)

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    viewModel.acceptReview(selectedIndices: deselectReady ? [] : nil)
    await viewModel.waitForCurrentImport()

    #expect(importCalls.value == 0)
    #expect(viewModel.reviewFailure == nil)
    #expect(viewModel.state.completedResult != nil)
    #expect(viewModel.storedFiles == [storedFile])
    #expect(receipts.values == [HealthKitImportReceipt(objects: [], measurementKeys: [])])
}

@MainActor
@Test(arguments: [false, true])
func completedAnalysisWaitsForExplicitReview(prepareFirst: Bool) async {
    let importCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        prepare: prepareFirst ? { @Sendable _, configuration, _ in
            PreparedImportWorkflow(context: ImportPreparationContext(
                fileName: "report.pdf", documentType: "pdf",
                providerCapability: .init(configuration: configuration),
                originalOCRData: "source text", modelInput: "prepared input"
            )) { _ in makeValidatedImport() }
        } : nil,
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.completedResult == nil)
    #expect(viewModel.state.reviewResult != nil)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)

    viewModel.acceptReview()
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.completedResult != nil)
    #expect(viewModel.state.reviewResult == nil)
    #expect(importCalls.value == 1)
    #expect(archiveCalls.value == 1)
}

@MainActor
@Test(arguments: [[ImportObservationDecision](), [.rejected], [.unsupported], [.rejected, .unsupported]])
func completedAnalysisWithoutReadyMetricsStillWaitsForReview(decisions: [ImportObservationDecision]) async {
    let importCalls = LockedCounter()
    let archiveCalls = LockedCounter()
    let dependencies = makeDependencies(
        process: { _, _, _ in try makeReviewImport(decisions: decisions) },
        archiveCalls: archiveCalls,
        importReadyMetrics: { _ in
            importCalls.increment()
            return HealthKitImportReceipt(objects: [])
        }
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: dependencies
    )

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()

    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.state.reviewResult?.readyObservations.isEmpty == true)
    #expect(viewModel.reviewFailure == nil)
    #expect(importCalls.value == 0)
    #expect(archiveCalls.value == 0)
}

@MainActor
@Test func workflowConfigurationCanChangeOnlyOutsideAnActiveReview() async {
    let appleConfiguration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "on-device"
    )
    let viewModel = ImportViewModel(
        configuration: appSupportTestConfiguration,
        dependencies: makeDependencies()
    )

    viewModel.applyPendingPreparationSettings(
        configuration: appleConfiguration,
        workflowOptions: ImportWorkflowOptions()
    )
    #expect(viewModel.providerCapability.name == "Apple Foundation Models")

    viewModel.apply(
        configuration: appSupportTestConfiguration,
        workflowOptions: ImportWorkflowOptions()
    )
    #expect(viewModel.providerCapability.name == "OpenRouter")

    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    #expect(viewModel.state.reviewResult != nil)

    viewModel.apply(
        configuration: appleConfiguration,
        workflowOptions: ImportWorkflowOptions()
    )
    #expect(viewModel.providerCapability.name == "OpenRouter")
    #expect(viewModel.state.reviewResult != nil)
}

@MainActor
@Test(arguments: [false, true])
func partialPagesRequireConsentAndReviewRegardlessOfOptionalSettings(intermediate: Bool) async throws {
    let calls = LockedCounter()
    let archives = LockedCounter()
    let coverage = DocumentCompleteness(pages: [.init(number: 1, status: .readable), .init(number: 2, status: .noExtractableText)])
    let baseline = makeValidatedImport()
    var root = try #require(JSONSerialization.jsonObject(with: Data(baseline.output.utf8)) as? [String: Any])
    root["documentCompleteness"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(coverage))
    let output = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    let dependencies = makeDependencies(prepare: { _, configuration, _ in
        PreparedImportWorkflow(context: ImportPreparationContext(
            fileName: "report.pdf", documentType: "pdf", providerCapability: .init(configuration: configuration),
            originalOCRData: "readable page", modelInput: "prepared request", completeness: coverage
        ), acceptingPartialInput: { accepted, _ in
            #expect(accepted)
            calls.increment()
            return ProcessedImport(output: output, documentDate: baseline.documentDate)
        })
    }, archiveCalls: archives)
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
                                workflowOptions: .init(enableIntermediateScreen: intermediate), dependencies: dependencies)
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.state.isAwaitingAnalysis)
    #expect(calls.value == 0)
    #expect(archives.value == 0)
    model.applyPendingPreparationSettings(configuration: appSupportTestConfiguration, workflowOptions: .init(enableIntermediateScreen: false))
    #expect(model.state.isAwaitingAnalysis)
    model.continueAnalysis()
    await model.waitForCurrentImport()
    #expect(model.state.reviewResult?.completeness.isPartial == true)
    #expect(calls.value == 1)
    #expect(archives.value == 0)
    model.acceptReview()
    await model.waitForCurrentImport()
    #expect(archives.value == 1)
    model.acceptReview()
    #expect(archives.value == 1)
}

@MainActor
@Test func cancellingPartialPreparationPreventsAnalysisAndDiscardsOriginalReference() async {
    let calls = LockedCounter()
    let archives = LockedCounter()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: makeDependencies(
        prepare: { _, configuration, _ in
            PreparedImportWorkflow(context: ImportPreparationContext(
                fileName: "report.pdf", documentType: "pdf", providerCapability: .init(configuration: configuration),
                originalOCRData: "readable", modelInput: "prepared",
                completeness: .init(pages: [.init(number: 1, status: .readable), .init(number: 2, status: .noExtractableText)])
            ), continuation: { _ in calls.increment(); return makeValidatedImport() })
        }, archiveCalls: archives
    ))
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.state.isAwaitingAnalysis)
    #expect(model.originalDocumentURL != nil)
    model.cancelImport()
    model.continueAnalysis()
    #expect(model.originalDocumentURL == nil)
    #expect(model.activePreparationContext == nil)
    #expect(calls.value == 0)
    #expect(archives.value == 0)
}

@MainActor
@Test(arguments: [false, true])
func hostedReviewDisclosureSurvivesPreparationCleanupAndIgnoresChangedSettings(pause: Bool) async throws {
    let configuration = LLMConfiguration(
        provider: .openRouter, apiKey: "", model: "openai/gpt-5.4", apiKeySource: "test"
    )
    let viewModel = ImportViewModel(
        configuration: configuration,
        workflowOptions: ImportWorkflowOptions(enableIntermediateScreen: pause),
        dependencies: makeDependencies(prepare: { _, configuration, _ in
            PreparedImportWorkflow(context: ImportPreparationContext(
                fileName: "report.pdf", documentType: "pdf",
                providerCapability: ImportProviderCapability(configuration: configuration),
                originalOCRData: "temporary source text", modelInput: "temporary tokenized input"
            )) { _ in makeValidatedImport() }
        })
    )
    viewModel.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await viewModel.waitForCurrentImport()
    if pause {
        #expect(viewModel.activePreparationContext != nil)
        viewModel.continueAnalysis()
        await viewModel.waitForCurrentImport()
    }
    #expect(viewModel.state.reviewResult != nil)
    #expect(viewModel.activePreparationContext == nil)
    #expect(viewModel.providerCapability.isHosted)
    #expect(viewModel.providerCapability.modelName == "GPT-5.4")
    #expect(viewModel.providerCapability.processingDetail == "Remote · OpenRouter · Tokenized")
    viewModel.apply(configuration: LLMConfiguration(
        provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "test"
    ), workflowOptions: ImportWorkflowOptions())
    #expect(viewModel.providerCapability.modelName == "GPT-5.4")
    #expect(viewModel.providerCapability.isHosted)
}

private func makeDependencies(
    process: @escaping ImportViewModelDependencies.Processor = { _, _, _ in makeValidatedImport() },
    prepare: ImportViewModelDependencies.Preparer? = nil,
    checkForDuplicate: @escaping ImportViewModelDependencies.DuplicateChecker = { _ in },
    archiveCalls: LockedCounter = LockedCounter(),
    importReadyMetrics: @escaping ImportViewModelDependencies.ReadyMetricImporter = { _ in
        HealthKitImportReceipt(objects: [])
    },
    startCalls: LockedCounter = LockedCounter(),
    stopCalls: LockedCounter = LockedCounter(),
    importTimeout: Duration = .seconds(300),
    sleep: ImportViewModelDependencies.TimeoutSleeper? = nil,
    uptime: @escaping ImportViewModelDependencies.UptimeProvider = { ProcessInfo.processInfo.systemUptime },
    recordTelemetry: @escaping ImportViewModelDependencies.TelemetryRecorder = { _ in },
    scanner: @escaping ImportViewModelDependencies.StoredFileScanner = {
        ImportedFileListing(files: [], issues: [])
    }
) -> ImportViewModelDependencies {
    ImportViewModelDependencies(
        process: process,
        prepare: prepare,
        archive: { processed, _, _ in
            archiveCalls.increment()
            return ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
        },
        checkForDuplicate: checkForDuplicate,
        importReadyMetrics: importReadyMetrics,
        scanStoredFiles: scanner,
        startSecurityScopedAccess: { _ in
            startCalls.increment()
            return true
        },
        stopSecurityScopedAccess: { _ in stopCalls.increment() },
        importTimeout: importTimeout,
        sleep: sleep,
        uptime: uptime,
        recordTelemetry: recordTelemetry
    )
}

@MainActor
private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
    for _ in 0..<1_000 {
        if condition() {
            return
        }
        await Task.yield()
    }
    Issue.record("Timed out waiting for view-model state.")
}

@MainActor
@Test func automaticReviewAnalyzesReadablePagesOnceAndWaitsForApproval() async throws {
    let calls = LockedCounter()
    let archives = LockedCounter()
    let coverage = DocumentCompleteness(pages: [.init(number: 1, status: .readable), .init(number: 2, status: .noExtractableText)])
    let baseline = makeValidatedImport()
    var root = try #require(JSONSerialization.jsonObject(with: Data(baseline.output.utf8)) as? [String: Any])
    root["documentCompleteness"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(coverage))
    let output = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    let dependencies = makeDependencies(prepare: { _, configuration, _ in
        PreparedImportWorkflow(context: ImportPreparationContext(
            fileName: "report.pdf", documentType: "pdf", providerCapability: .init(configuration: configuration),
            originalOCRData: "readable page", modelInput: "prepared request", completeness: coverage
        ), acceptingPartialInput: { accepted, _ in
            #expect(accepted)
            calls.increment()
            return ProcessedImport(output: output, documentDate: baseline.documentDate)
        })
    }, archiveCalls: archives)
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
                                workflowOptions: .automaticReview, dependencies: dependencies)
    model.startImport(at: URL(fileURLWithPath: "/tmp/report.pdf"))
    await model.waitForCurrentImport()
    #expect(model.state.reviewResult?.completeness.isPartial == true)
    #expect(calls.value == 1)
    #expect(archives.value == 0)
    model.acceptReview()
    await model.waitForCurrentImport()
    #expect(archives.value == 1)
    model.acceptReview()
    #expect(archives.value == 1)
}

@MainActor
@Test(arguments: [true, false])
func unreadableOriginalRequiresExplicitStorageAndNeverWritesMeasurements(save: Bool) async {
    let archives = LockedCounter()
    let writes = LockedCounter()
    let url = URL(fileURLWithPath: "/tmp/unreadable.pdf")
    let model = ImportViewModel(configuration: appSupportTestConfiguration, workflowOptions: .automaticReview,
        dependencies: makeDependencies(prepare: { _, _, _ in
            throw DocumentCompletenessError.noReadableText
        }, archiveCalls: archives, importReadyMetrics: { _ in
            writes.increment()
            return HealthKitImportReceipt(objects: [])
        }))
    model.startImport(at: url)
    await model.waitForCurrentImport()
    #expect(model.canReviewOriginalOnly)
    model.reviewOriginalOnly()
    #expect(model.originalDocumentURL == url)
    #expect(model.state.reviewResult?.observations.isEmpty == true)
    #expect(archives.value == 0)
    if save {
        model.acceptReview()
        await model.waitForCurrentImport()
    } else {
        model.rejectReview()
    }
    #expect(archives.value == (save ? 1 : 0))
    #expect(writes.value == 0)
    #expect(model.originalDocumentURL == nil)
}
