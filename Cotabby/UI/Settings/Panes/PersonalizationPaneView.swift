import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Explicit opt-in controls for content-bearing local personalization. Disabling pauses collection
/// but preserves the encrypted corpus; Erase removes the database, sidecars, and installation key.
struct PersonalizationPaneView: View {
    @ObservedObject var settings: PersonalizationSettingsModel
    @ObservedObject var service: PersonalizationService
    @ObservedObject var analytics: PersonalizationAnalyticsStore

    @State private var appBundleIdentifier = ""
    @State private var appInstructions = ""
    @State private var isEraseConfirmationPresented = false
    @State private var isImportConfirmationPresented = false
    @State private var exportError: String?

    var body: some View {
        SettingsPaneScaffold(callout: privacyCallout) {
            consentSection
            tuningSection
            instructionsSection
            appInstructionsSection
            importSection
            storageSection
            diagnosticsSection
        }
        .confirmationDialog(
            "Erase personalization data?",
            isPresented: $isEraseConfirmationPresented
        ) {
            Button("Erase Data and Turn Off", role: .destructive) {
                service.disableAndErase()
                analytics.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the encrypted writing history and its Keychain key. It cannot be undone.")
        }
        .confirmationDialog(
            "Import Cotypist writing history?",
            isPresented: $isImportConfirmationPresented
        ) {
            Button("Import History") {
                service.importCotypistHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cotabbist reads the local Cotypist database without modifying it, sanitizes the records, and re-encrypts them with Cotabbist's own Keychain key.")
        }
    }

    private var privacyCallout: SettingsPaneCallout {
        SettingsPaneCallout(
            tone: .info,
            message: "Personalization is off until you enable it. Writing history stays on this Mac "
                + "in a SQLCipher-encrypted database; common credential shapes are removed before storage."
        )
    }

    private var consentSection: some View {
        Section("Personalization") {
            Toggle("Learn from my writing", isOn: enabledBinding)
                .settingsItem(.learnFromWriting)
            Text("Uses prior writing examples in prompts and a local token-bias profile before sampling.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tuningSection: some View {
        Section("Tuning") {
            Picker("Strength", selection: strengthBinding) {
                ForEach(PersonalizationStrength.allCases) { strength in
                    Text(strength.label).tag(strength)
                }
            }
            .disabled(!settings.isEnabled)
            .settingsItem(.personalizationStrength)

            Toggle("Use recent examples from other apps", isOn: crossAppBinding)
                .disabled(!settings.isEnabled)
                .settingsItem(.crossAppExamples)
            Toggle("Learn even when no suggestion was accepted", isOn: storeUnacceptedBinding)
                .disabled(!settings.isEnabled)
                .settingsItem(.storeUnacceptedWriting)
        }
    }

    private var instructionsSection: some View {
        Section("Writing instructions") {
            TextEditor(text: globalInstructionsBinding)
                .font(.system(size: 13, design: .monospaced))
                .frame(minHeight: 120)
                .disabled(!settings.isEnabled)
                .accessibilityLabel("Global personalization instructions")
                .settingsItem(.personalizationInstructions)
            Text("Applied to every personalized completion. Maximum 2,000 characters.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var appInstructionsSection: some View {
        Section("Per-app instructions") {
            ForEach(settings.perAppInstructions.keys.sorted(), id: \.self) { bundleIdentifier in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(bundleIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(role: .destructive) {
                            settings.setInstructions("", for: bundleIdentifier)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove app instructions")
                    }
                    TextEditor(text: appInstructionsBinding(for: bundleIdentifier))
                        .frame(minHeight: 72)
                }
                .padding(.vertical, 4)
            }

            TextField("Bundle identifier, for example com.apple.mail", text: $appBundleIdentifier)
                .settingsItem(.perAppInstructions)
            TextEditor(text: $appInstructions)
                .frame(minHeight: 72)
                .accessibilityLabel("New per-app instructions")
            Button {
                let bundle = appBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bundle.isEmpty else { return }
                settings.setInstructions(appInstructions, for: bundle)
                appBundleIdentifier = ""
                appInstructions = ""
            } label: {
                Label("Add App Instructions", systemImage: "plus")
            }
            .disabled(
                !settings.isEnabled
                    || appBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || appInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
    }

    private var storageSection: some View {
        Section("Local data") {
            LabeledContent("Stored writing sessions", value: service.recordCount.formatted())
                .settingsItem(.personalizationData)
            if let date = service.lastProfileRebuildAt {
                LabeledContent("Profile updated", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            if let error = service.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Erase Personalization Data", role: .destructive) {
                isEraseConfirmationPresented = true
            }
            .disabled(service.recordCount == 0 && !settings.isEnabled)
        }
    }

    private var importSection: some View {
        Section("Import") {
            LabeledContent {
                Button {
                    isImportConfirmationPresented = true
                } label: {
                    Label("Import Cotypist History", systemImage: "square.and.arrow.down")
                }
                .disabled(
                    !settings.isEnabled
                        || !service.isCotypistImportAvailable
                        || service.isImportingCotypistHistory
                )
            } label: {
                SettingsRowLabel(
                    title: "Cotypist History",
                    description: service.isCotypistImportAvailable
                        ? "Copy local writing snapshots into Cotabbist without changing the source database."
                        : "No local Cotypist database was found.",
                    systemImage: "externaldrive.badge.plus"
                )
            }
            .settingsItem(.importCotypistHistory)

            if service.isImportingCotypistHistory {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Importing and re-encrypting history...")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let count = service.lastCotypistImportCount {
                let skipped = service.lastCotypistImportSkippedCount ?? 0
                Text("Imported or updated \(count.formatted()) records; skipped \(skipped.formatted()).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = service.cotypistImportError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var diagnosticsSection: some View {
        Section("Quality diagnostics") {
            LabeledContent("Recent requests", value: analytics.entries.count.formatted())
                .settingsItem(.personalizationDiagnostics)
            LabeledContent("Personalized suggestions shown", value: personalizedShownCount.formatted())
            LabeledContent("Personalized suggestions accepted", value: personalizedAcceptedCount.formatted())
            LabeledContent("Requests with n-gram matches", value: ngramMatchedCount.formatted())
            Text("The rolling 500-request ledger contains counters, settings, outcomes, and native "
                + "bias diagnostics, but no typed text, prompts, completions, URLs, or window titles.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let exportError {
                Text(exportError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Button {
                    exportDiagnostics()
                } label: {
                    Label("Export Diagnostics", systemImage: "square.and.arrow.up")
                }
                .disabled(analytics.entries.isEmpty)

                Button("Clear Diagnostics", role: .destructive) {
                    analytics.clear()
                }
                .disabled(analytics.entries.isEmpty)
            }
        }
    }

    private var personalizedShownCount: Int {
        analytics.entries.filter { $0.personalizationEnabled && $0.wasShown }.count
    }

    private var personalizedAcceptedCount: Int {
        analytics.entries.filter { $0.personalizationEnabled && $0.wasAccepted }.count
    }

    private var ngramMatchedCount: Int {
        analytics.entries.filter {
            ($0.personalizationDiagnostics?.matchedTokenCount ?? 0) > 0
        }.count
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "cotabbist-personalization-diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try analytics.exportData().write(to: url, options: .atomic)
            exportError = nil
        } catch {
            exportError = error.localizedDescription
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { settings.isEnabled }, set: settings.setEnabled)
    }

    private var strengthBinding: Binding<PersonalizationStrength> {
        Binding(get: { settings.strength }, set: settings.setStrength)
    }

    private var crossAppBinding: Binding<Bool> {
        Binding(get: { settings.includesCrossAppExamples }, set: settings.setIncludesCrossAppExamples)
    }

    private var storeUnacceptedBinding: Binding<Bool> {
        Binding(
            get: { settings.storesInputsWithoutAcceptedCompletions },
            set: settings.setStoresInputsWithoutAcceptedCompletions
        )
    }

    private var globalInstructionsBinding: Binding<String> {
        Binding(get: { settings.globalInstructions }, set: settings.setGlobalInstructions)
    }

    private func appInstructionsBinding(for bundleIdentifier: String) -> Binding<String> {
        Binding(
            get: { settings.perAppInstructions[bundleIdentifier] ?? "" },
            set: { settings.setInstructions($0, for: bundleIdentifier) }
        )
    }
}
