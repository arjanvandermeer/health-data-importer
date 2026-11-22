import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI
import UIKit

struct SettingsScreen: View {
    @Bindable var settings: ImportSettingsStore
    @Bindable var faceIDLockController: FaceIDLockController
    @Bindable var ownModel: OwnModelSelectionStore
    @State private var ownModelFailure: String?
    @State private var isConfiguringModel = false
    @State private var confirmation: Confirmation?
    @State private var installFeedback: InstallFeedback?
    @State private var exportFeedback: ExportFeedback?
    @State private var exportedArtifact: AppleHealthBackupArtifact?
    @State private var isExportingHealthData = false
    @State private var isPresentingExport = false
    @State private var exportTask: Task<Void, Never>?
    private let installSamples: () throws -> SampleFileInstallResult
    private let exportHealthData: @MainActor () async throws -> AppleHealthBackupArtifact
    private let removeExport: @MainActor (URL) -> Void

    init(
        settings: ImportSettingsStore,
        faceIDLockController: FaceIDLockController,
        ownModel: OwnModelSelectionStore? = nil,
        installSamples: @escaping () throws -> SampleFileInstallResult = {
            try SampleFileInstaller.live().install()
        },
        exportHealthData: @escaping @MainActor () async throws -> AppleHealthBackupArtifact = {
            try await AppleHealthCSVBackupExporter().export()
        },
        removeExport: @escaping @MainActor (URL) -> Void = { url in
            AppleHealthCSVBackupExporter().removeTemporaryExport(at: url)
        }
    ) {
        self.settings = settings
        self.faceIDLockController = faceIDLockController
        self.ownModel = ownModel ?? OwnModelSelectionStore()
        self.installSamples = installSamples
        self.exportHealthData = exportHealthData
        self.removeExport = removeExport
    }

    var body: some View {
        Form {
            Section("MODEL") {
                modelChoice(
                    title: "Apple Vision",
                    subtitle: "On-device · Document extraction",
                    value: .appleVision
                )
                modelChoice(
                    title: "Apple Foundation Models",
                    subtitle: "On-device · Private",
                    value: .appleFoundation
                )
                #if HDI_HOSTED_MODEL
                modelChoice(
                    title: "Hosted model",
                    subtitle: settings.tokenizeModelData ? "Tokenized data leaves this device" : "Untokenized data leaves this device",
                    value: .hosted
                )
                #endif
                Button {
                    isConfiguringModel = true
                } label: {
                    HStack {
                        settingLabel(
                            ownModel.isEnabled && ownModel.configuration != nil ? "Your Model" : "Configure Model",
                            subtitle: ownModel.isEnabled
                                ? (ownModel.configuration?.model ?? "Model unavailable")
                                : "Connect your own provider"
                        )
                        Spacer()
                        Image(systemName: ownModel.isEnabled || isConfiguringModel ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(ownModel.isEnabled || isConfiguringModel ? Color.accentColor : .secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("model-configure")
                .accessibilityValue(ownModel.isEnabled || isConfiguringModel ? "Selected" : "Not selected")
                .accessibilityAddTraits(ownModel.isEnabled || isConfiguringModel ? .isSelected : [])

                #if HDI_HOSTED_MODEL
                if settings.modelSelection == .hosted && !ownModel.isEnabled && !isConfiguringModel {
                    Picker("Hosted model", selection: $settings.hostedModel) {
                        if settings.hostedModel.modelID == nil {
                            Text("Unavailable model").tag(settings.hostedModel)
                        }
                        ForEach(HostedImportModel.allCases, id: \.self) { model in
                            Text(model.displayName).tag(model)
                        }
                    }
                    .accessibilityIdentifier("hosted-model-picker")
                    HostedModelDisclosure(
                        selectedModelDisplayName: settings.hostedModel.displayName,
                        tokenizeModelData: settings.tokenizeModelData
                    )
                }
                #endif
                if ownModel.isEnabled || isConfiguringModel {
                    NavigationLink {
                        OwnModelConfigurationScreen(selection: ownModel)
                    } label: {
                        Text(ownModel.isEnabled ? "Manage Model" : "Configure Model")
                    }
                    .accessibilityIdentifier("configure-own-model")
                }
                if ownModel.isEnabled {
                    Text(ownModel.resolve(tokenizeModelData: settings.tokenizeModelData) {
                        settings.snapshot.configuration(environment: EnvLoader.loadLLMConfiguration())
                    }.configuration.map { ImportProviderCapability(configuration: $0).privacyDisclosure }
                        ?? "Model unavailable. Configure your model before importing.")
                        .font(.footnote)
                        .accessibilityIdentifier("own-model-disclosure")
                }
                if let ownModelFailure { Text(ownModelFailure).foregroundStyle(.red) }
            }

            Section {
                Toggle(isOn: tokenizationBinding) {
                    settingLabel("Tokenize model data", subtitle: "Replaces identifiers before model processing")
                }
                .accessibilityIdentifier("tokenize-model-data")
            } header: {
                Text("MODEL DATA PRIVACY")
            } footer: {
                if settings.tokenizeModelData {
                    Text("Recommended. Limits exposure in every model interaction; does not guarantee anonymity.")
                } else {
                    Text("Warning: models receive original health information without tokenization.")
                        .accessibilityIdentifier("tokenization-off-warning")
                }
            }

            Section("IMPORT WORKFLOW") {
                Toggle(isOn: $settings.enableIntermediateScreen) {
                    settingLabel(
                        "Before analysis",
                        subtitle: "Pause to confirm the document and model"
                    )
                }
                .accessibilityIdentifier("enable-intermediate-screen")
                Toggle(isOn: requireImportReviewBinding) {
                    settingLabel(
                        "After analysis",
                        subtitle: "Review extracted values before writing to Apple Health"
                    )
                }
                .accessibilityIdentifier("require-import-review")
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard settings.requireImportReview else {
                            return
                        }
                        confirmation = .automaticImport
                    }
                )

                if !settings.requireImportReview {
                    AutomaticImportDisclosure()
                }
            }

            Section {
                Toggle(isOn: requireFaceIDBinding) {
                    settingLabel(
                        "Require Face ID",
                        subtitle: "Unlock Health Importer with Face ID"
                    )
                }
                .disabled(
                    !faceIDLockController.availability.isAvailable
                        || faceIDLockController.isAuthenticating
                )
                .accessibilityIdentifier("require-face-id")

                if let failureMessage = faceIDLockController.failureMessage,
                   faceIDLockController.availability.isAvailable,
                   !settings.requireFaceID {
                    Label(failureMessage, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("face-id-setting-failure")
                }
            } header: {
                Text("SECURITY")
            } footer: {
                Text(faceIDDescription)
                    .accessibilityIdentifier("face-id-availability")
            }

            Section {
                Toggle(isOn: $settings.enableDeveloperTools) {
                    settingLabel(
                        "Enable developer tools",
                        subtitle: "Shows advanced testing and backup actions"
                    )
                }
                .accessibilityIdentifier("enable-developer-tools")

                if settings.enableDeveloperTools {
                    Toggle(isOn: $settings.showProcessingDebugButtons) {
                        settingLabel(
                            "Show processing/debug buttons",
                            subtitle: "Adds diagnostic actions during import"
                        )
                    }
                    .accessibilityIdentifier("show-processing-debug-buttons")

                    installSampleFilesButton
                    if let installFeedback {
                        feedbackView(installFeedback)
                    }

                    exportAppleHealthButton
                    if let exportFeedback {
                        exportFeedbackView(exportFeedback)
                    }
                }
            } header: {
                Text("DEVELOPER TOOLS")
            } footer: {
                Text(settings.enableDeveloperTools
                     ? "Exports only supported records Apple Health makes available to this app."
                     : "Advanced controls stay hidden until Developer Tools is enabled.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .accessibilityIdentifier("settings-screen")
        .alert(item: $confirmation) { confirmation in
            switch confirmation {
            case .tokenizationOff:
                Alert(
                    title: Text("Turn off tokenization?"),
                    message: Text("The selected model will receive original document text, filenames, and health values. Apple Foundation Models keep processing on-device; hosted models send this data off-device."),
                    primaryButton: .destructive(Text("Turn Off Tokenization")) { settings.tokenizeModelData = false },
                    secondaryButton: .cancel()
                )
            case .hostedModel:
                Alert(
                    title: Text("Use Hosted Model?"),
                    message: Text(
                        HostedModelPrivacyCopy(
                            selectedModelDisplayName: settings.hostedModel.displayName,
                            tokenizeModelData: settings.tokenizeModelData
                        ).confirmationMessage
                    ),
                    primaryButton: .default(Text("Use Hosted Model")) {
                        selectExistingModel(.hosted)
                    },
                    secondaryButton: .cancel()
                )
            case .automaticImport:
                Alert(
                    title: Text("Turn Off Import Review?"),
                    message: Text("Validated health data will be written to Apple Health automatically after extraction. You will not be asked to confirm each import."),
                    primaryButton: .destructive(Text("Turn Off Review")) {
                        settings.requireImportReview = false
                    },
                    secondaryButton: .cancel()
                )
            }
        }
        .sheet(isPresented: $isPresentingExport, onDismiss: removeCurrentExport) {
            if let exportedArtifact {
                ActivityViewController(activityItems: [exportedArtifact.url])
                    .ignoresSafeArea()
            }
        }
        .onDisappear {
            guard !isPresentingExport else { return }
            exportTask?.cancel()
            removeCurrentExport()
        }
    }

    private var installSampleFilesButton: some View {
        Button(action: installSampleFiles) {
            HStack(spacing: 12) {
                Image(systemName: "doc.badge.plus")
                    .font(.title3)
                    .foregroundStyle(.blue)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Install Sample Files")
                        .foregroundStyle(.blue)
                    Text("Copies bundled fictional reports to this device for testing.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("install-sample-files")
        .accessibilityLabel("Install Sample Files")
        .accessibilityHint("Copies bundled fictional reports to this device for testing")
    }

    private var exportAppleHealthButton: some View {
        Button(action: exportAppleHealth) {
            HStack(spacing: 12) {
                Group {
                    if isExportingHealthData {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text(isExportingHealthData ? "Preparing Apple Health CSV…" : "Export Apple Health Data")
                        .foregroundStyle(.blue)
                    Text("Creates one CSV with all authorized supported records.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isExportingHealthData)
        .accessibilityIdentifier("export-apple-health-data")
        .accessibilityLabel("Export Apple Health Data")
        .accessibilityHint("Creates a protected temporary CSV and opens the save or share sheet")
    }

    private var requireImportReviewBinding: Binding<Bool> {
        Binding(
            get: { settings.requireImportReview },
            set: { newValue in
                if newValue {
                    settings.requireImportReview = true
                }
            }
        )
    }

    private var tokenizationBinding: Binding<Bool> {
        Binding(
            get: { settings.tokenizeModelData },
            set: { enabled in
                if enabled { settings.tokenizeModelData = true }
                else { confirmation = .tokenizationOff }
            }
        )
    }

    private var requireFaceIDBinding: Binding<Bool> {
        Binding(
            get: { settings.requireFaceID },
            set: { required in
                Task {
                    await faceIDLockController.setRequirement(required)
                }
            }
        )
    }

    private var faceIDDescription: String {
        if let unavailableReason = faceIDLockController.availability.unavailableReason {
            return unavailableReason
        }
        return "When on, Health Importer locks whenever you leave the app and uses Face ID to unlock."
    }

    private func modelChoice(
        title: String,
        subtitle: String,
        value: ImportModelSelection
    ) -> some View {
        Button {
            if value == .hosted, settings.modelSelection != .hosted || ownModel.isEnabled {
                confirmation = .hostedModel
            } else {
                selectExistingModel(value)
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Image(systemName: settings.modelSelection == value && !ownModel.isEnabled && !isConfiguringModel ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(settings.modelSelection == value && !ownModel.isEnabled && !isConfiguringModel ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityValue(settings.modelSelection == value && !ownModel.isEnabled && !isConfiguringModel ? "Selected" : "Not selected")
        .accessibilityAddTraits(settings.modelSelection == value && !ownModel.isEnabled && !isConfiguringModel ? .isSelected : [])
        .accessibilityIdentifier("model-\(value.rawValue)")
    }

    private func settingLabel(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func selectExistingModel(_ value: ImportModelSelection) {
        do {
            try ownModel.disable()
            settings.modelSelection = value
            isConfiguringModel = false
            ownModelFailure = nil
        } catch { ownModelFailure = "The model selection could not be saved. Try again." }
    }

    @ViewBuilder
    private func feedbackView(_ feedback: InstallFeedback) -> some View {
        switch feedback {
        case .success(let count):
            Label(
                "\(count) sample \(count == 1 ? "file" : "files") installed on this device.",
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote)
            .foregroundStyle(.green)
            .accessibilityIdentifier("sample-files-installed")
        case .failure(let message):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Error: \(message)")
                    Text("Try again.")
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.red)
            .accessibilityIdentifier("sample-files-install-error")
        }
    }

    private func installSampleFiles() {
        do {
            let result = try installSamples()
            installFeedback = .success(result.installedCount)
            SentryImportTelemetry.recordAction("install_sample_files_succeeded")
        } catch {
            installFeedback = .failure(error.localizedDescription)
            SentryImportTelemetry.recordAction("install_sample_files_failed")
        }
    }

    private func exportAppleHealth() {
        guard !isExportingHealthData else { return }
        removeCurrentExport()
        exportFeedback = nil
        isExportingHealthData = true
        exportTask = Task { @MainActor in
            defer {
                isExportingHealthData = false
                exportTask = nil
            }
            do {
                let artifact = try await exportHealthData()
                exportedArtifact = artifact
                exportFeedback = .success(
                    recordCount: artifact.recordCount,
                    unavailableTypeCount: artifact.unavailableTypeCount
                )
                isPresentingExport = true
                SentryImportTelemetry.recordAction("apple_health_csv_export_succeeded")
            } catch is CancellationError {
                exportFeedback = nil
            } catch {
                exportFeedback = .failure(error.localizedDescription)
                SentryImportTelemetry.recordAction("apple_health_csv_export_failed")
            }
        }
    }

    private func removeCurrentExport() {
        guard let exportedArtifact else { return }
        removeExport(exportedArtifact.url)
        self.exportedArtifact = nil
    }

    @ViewBuilder
    private func exportFeedbackView(_ feedback: ExportFeedback) -> some View {
        switch feedback {
        case .success(let count, let unavailableTypeCount):
            Label(
                exportSuccessMessage(recordCount: count, unavailableTypeCount: unavailableTypeCount),
                systemImage: "checkmark.circle.fill"
            )
            .font(.footnote)
            .foregroundStyle(.green)
            .accessibilityIdentifier("apple-health-export-ready")
        case .failure(let message):
            Label("Export failed: \(message)", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier("apple-health-export-error")
        }
    }

    private func exportSuccessMessage(recordCount: Int, unavailableTypeCount: Int) -> String {
        let records = "Prepared \(recordCount) Apple Health \(recordCount == 1 ? "record" : "records")."
        guard unavailableTypeCount > 0 else {
            return records + " Categories you did not allow may be absent."
        }
        return records + " \(unavailableTypeCount) unavailable \(unavailableTypeCount == 1 ? "category was" : "categories were") skipped."
    }

    private enum Confirmation: String, Identifiable {
        case hostedModel
        case automaticImport
        case tokenizationOff

        var id: Self { self }
    }

    private enum InstallFeedback: Equatable {
        case success(Int)
        case failure(String)
    }

    private enum ExportFeedback: Equatable {
        case success(recordCount: Int, unavailableTypeCount: Int)
        case failure(String)
    }
}

private struct OwnModelConfigurationScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var selection: OwnModelSelectionStore
    @State private var setup: OwnModelSetupController
    @State private var provider: Provider
    @State private var consent: OwnModelSetupController.DestinationConsent?
    @State private var showsConsent = false
    @State private var catalogConsent: OwnModelSetupController.CatalogConsent?
    @State private var showsCatalogConsent = false
    @State private var discoveryTask: Task<Void, Never>?
    @State private var showsRemoval = false
    @State private var failure: String?
    @State private var failurePresentationID = UUID()
    @State private var testTask: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private enum Provider: String, CaseIterable { case openRouter = "OpenRouter", custom = "Custom (OpenAI-compatible)" }
    private enum Field: Hashable { case key, model }

    init(selection: OwnModelSelectionStore) {
        self.selection = selection
        let setup = OwnModelSetupController()
        if let saved = selection.configuration {
            setup.endpoint = saved.endpoint.absoluteString
            setup.model = saved.model
        }
        _setup = State(initialValue: setup)
        _provider = State(initialValue: setup.endpoint == "https://openrouter.ai/api/v1/chat/completions" ? .openRouter : .custom)
    }

    var body: some View {
        ScrollViewReader { proxy in
            configurationForm
                .onChange(of: failurePresentationID) { _, _ in
                    proxy.scrollTo("own-setup-error", anchor: .center)
                }
        }
    }

    private var configurationForm: some View {
        Form {
            Section("CONNECTION") {
                Picker("Provider", selection: $provider) {
                    ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .accessibilityIdentifier("own-provider")
                TextField("HTTPS chat-completions URL", text: $setup.endpoint, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL)
                    .disabled(provider == .openRouter)
                    .accessibilityIdentifier("own-endpoint")
                SecureField("API key", text: $setup.apiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focusedField, equals: .key)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .model }
                    .privacySensitive()
                    .accessibilityIdentifier("own-api-key")
                TextField("Model identifier", text: $setup.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focusedField, equals: .model)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                    .accessibilityIdentifier("own-model-id")
                if setup.supportsDiscovery {
                    Button("Find Models", systemImage: "magnifyingglass") {
                        focusedField = nil
                        do {
                            catalogConsent = try setup.catalogConsentRequest()
                            failure = nil
                            showsCatalogConsent = true
                        } catch { presentFailure(error) }
                    }
                    .disabled(setup.isDiscovering || setup.state == .testing)
                    .accessibilityIdentifier("own-find-models")
                }
                if setup.isDiscovering {
                    ProgressView("Loading models")
                    Button("Cancel Discovery", role: .cancel) { discoveryTask?.cancel() }
                }
                if !setup.discoveredModels.isEmpty {
                    Menu("Choose Model") {
                        ForEach(setup.discoveredModels) { entry in
                            Button("\(entry.name) (\(entry.id))") { setup.model = entry.id }
                        }
                    }
                    .accessibilityIdentifier("own-discovered-models")
                }
                if let message = setup.discoveryFailure { Text(message).foregroundStyle(.secondary) }
            }
            Section {
                Text(setup.disclosure).font(.footnote)
                OwnModelActionButton("Test Connection") {
                    do {
                        consent = try setup.consentRequest()
                        failure = nil
                        showsConsent = true
                    } catch { presentFailure(error) }
                }
                .disabled(setup.state == .testing || setup.isDiscovering)
                .accessibilityIdentifier("own-test-connection")
                if setup.state == .testing {
                    ProgressView("Testing connection")
                    Button("Cancel Test", role: .cancel) { testTask?.cancel(); setup.cancel() }
                } else if setup.state == .verified {
                    Label("Connection verified", systemImage: "checkmark.circle")
                } else if case .failed(let message) = setup.state {
                    Text(message).foregroundStyle(.red)
                }
                if let failure {
                    Text(failure).foregroundStyle(.red)
                        .accessibilityIdentifier("own-setup-error")
                        .id("own-setup-error")
                }
            }
            Section {
                OwnModelActionButton("Save Configuration") {
                    do { try selection.save(using: setup); dismiss() }
                    catch { presentFailure(error) }
                }
                .disabled(!setup.canSave)
                .accessibilityIdentifier("own-save-configuration")
                if selection.configuration != nil || selection.isEnabled {
                    Button("Remove Configuration", role: .destructive) { showsRemoval = true }
                        .accessibilityIdentifier("own-remove-configuration")
                }
            }
        }
        .navigationTitle("Configure Model")
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("own-model-configuration-screen")
        .onChange(of: provider) { _, value in
            setup.endpoint = value == .openRouter ? "https://openrouter.ai/api/v1/chat/completions" : ""
        }
        .alert("Test this provider?", isPresented: $showsConsent) {
            Button("Test Connection") {
                guard let consent else { return }
                do { try setup.confirmDestinationAndBilling(consent) }
                catch { presentFailure(error); return }
                testTask = Task {
                    do { try await setup.testConnection() }
                    catch is CancellationError { }
                    catch { presentFailure(error) }
                }
            }
            Button("Cancel", role: .cancel) { consent = nil }
        } message: { Text(consent?.message ?? "") }
        .alert("List your OpenRouter models?", isPresented: $showsCatalogConsent) {
            Button("Find Models") {
                guard let catalogConsent else { return }
                discoveryTask = Task {
                    do { try await setup.discoverModels(after: catalogConsent) }
                    catch is CancellationError { }
                    catch { presentFailure(error) }
                }
            }
            Button("Cancel", role: .cancel) { catalogConsent = nil }
        } message: { Text(catalogConsent?.message ?? "") }
        .confirmationDialog("Remove your model and its saved API key?", isPresented: $showsRemoval, titleVisibility: .visible) {
            Button("Remove Configuration", role: .destructive) {
                do { try selection.remove(); dismiss() }
                catch { presentFailure(error) }
            }
        }
        .onDisappear { testTask?.cancel(); discoveryTask?.cancel(); setup.cancel() }
    }

    private func presentFailure(_ error: Error) {
        focusedField = nil
        failure = safeMessage(error)
        // A repeated validation message still needs to return to the visible error row.
        failurePresentationID = UUID()
    }

    private func safeMessage(_ error: Error) -> String {
        if let error = error as? OwnModelConfigurationError { return error.localizedDescription }
        if let error = error as? OwnModelCredentialError { return error.localizedDescription }
        if let error = error as? OwnModelSetupError { return error.localizedDescription }
        return "The model could not be configured securely. Please try again."
    }
}

private struct ActivityViewController: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct HostedModelDisclosure: View {
    let selectedModelDisplayName: String
    var tokenizeModelData: Bool = true
    var message: String? = nil

    var body: some View {
        Label {
            Text(
                message ?? HostedModelPrivacyCopy(
                    selectedModelDisplayName: selectedModelDisplayName,
                    tokenizeModelData: tokenizeModelData
                ).disclosureMessage
            )
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hosted-model-disclosure")
    }
}

private struct OwnModelActionButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
        }
        .font(.body)
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(minHeight: 50)
        .listRowBackground(Color.clear)
    }
}

struct AutomaticImportDisclosure: View {
    var body: some View {
        Label {
            Text("Review is off. Validated health data will be written to Apple Health automatically after extraction.")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("automatic-import-disclosure")
    }
}

struct TokenizationOffDisclosure: View {
    var body: some View {
        Label("Tokenization is off. Apple Foundation Models receive original health information; processing stays on this device.", systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("on-device-tokenization-off-disclosure")
    }
}
