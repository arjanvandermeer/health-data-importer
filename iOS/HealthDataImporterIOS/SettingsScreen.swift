import HealthDataImporterAppSupport
import HealthDataImporterCore
import SwiftUI

struct SettingsScreen: View {
    @Bindable var settings: ImportSettingsStore
    @Bindable var faceIDLockController: FaceIDLockController
    @State private var confirmation: Confirmation?
    @State private var installFeedback: InstallFeedback?
    private let installSamples: () throws -> SampleFileInstallResult

    init(
        settings: ImportSettingsStore,
        faceIDLockController: FaceIDLockController,
        installSamples: @escaping () throws -> SampleFileInstallResult = {
            try SampleFileInstaller.live().install()
        }
    ) {
        self.settings = settings
        self.faceIDLockController = faceIDLockController
        self.installSamples = installSamples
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

            Section("DEVELOPER OPTIONS") {
                Toggle(isOn: $settings.showProcessingDebugButtons) {
                    settingLabel(
                        "Show processing/debug buttons",
                        subtitle: "Shows sensitive raw-data controls during processing"
                    )
                }
                .accessibilityIdentifier("show-processing-debug-buttons")

                if settings.showProcessingDebugButtons {
                    installSampleFilesButton
                    if let installFeedback {
                        feedbackView(installFeedback)
                    }
                }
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
