import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI
import UIKit

struct SettingsScreen: View {
    @Bindable var settings: ImportSettingsStore
    @Bindable var faceIDLockController: FaceIDLockController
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
        self.installSamples = installSamples
        self.exportHealthData = exportHealthData
        self.removeExport = removeExport
    }

    var body: some View {
        Form {
            Section("MODEL") {
                modelChoice(
                    title: "Apple Foundation Models",
                    subtitle: "On-device · Private",
                    value: .appleFoundation
                )
                modelChoice(
                    title: "Hosted model",
                    subtitle: settings.tokenizeModelData ? "Tokenized data leaves this device" : "Untokenized data leaves this device",
                    value: .hosted
                )
                if settings.modelSelection == .hosted {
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
                        settings.modelSelection = .hosted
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
            if value == .hosted, settings.modelSelection != .hosted {
                confirmation = .hostedModel
            } else {
                settings.modelSelection = value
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
                Image(systemName: settings.modelSelection == value ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(settings.modelSelection == value ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityValue(settings.modelSelection == value ? "Selected" : "Not selected")
        .accessibilityAddTraits(settings.modelSelection == value ? .isSelected : [])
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

    var body: some View {
        Label {
            Text(
                HostedModelPrivacyCopy(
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
