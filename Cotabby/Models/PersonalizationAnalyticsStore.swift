import Combine
import Foundation
import Logging

/// Content-free, local request ledger for diagnosing personalization quality. It deliberately stores
/// no typed text, prompt, completion, URL, window title, or field label; debug-mode LLM I/O remains
/// the explicit opt-in path when a concrete prompt must be inspected.
nonisolated struct PersonalizationAnalyticsEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let timestamp: Date
    let appBundleIdentifier: String
    /// Engine selected in Settings when the request entered the router.
    let engine: String
    /// Backend that actually generated the response. This differs after an Apple Intelligence
    /// locale fallback and remains nil when routing failed before a backend was called.
    var actualEngine: String?
    var modelIdentifier: String?
    var fallbackReason: String?
    let personalizationEnabled: Bool
    let strength: PersonalizationStrength
    let instructionCount: Int
    let exampleCount: Int
    let exactContextExampleCount: Int
    let sameAppExampleCount: Int
    let crossAppExampleCount: Int
    let profileEntryCount: Int
    let promptCharacters: Int
    let prefixCharacters: Int
    let suffixCharacters: Int
    let selectedCharacters: Int
    let maxPredictionTokens: Int
    let temperature: Double
    let topK: Int
    let topP: Double
    let minP: Double
    let repetitionPenalty: Double
    let isMultiLineEnabled: Bool
    let surfaceClass: String?
    let includedSurfaceContext: Bool
    let includedWindowTitle: Bool
    let includedDomain: Bool
    let includedFieldPlaceholder: Bool
    let includedFieldDescription: Bool
    let includedFieldTitle: Bool
    let includedFieldHelp: Bool
    let includedFieldLanguage: Bool
    let includedUserName: Bool
    let includedLanguageInstruction: Bool
    let includedExtendedContext: Bool
    let includedClipboardContext: Bool
    let includedVisualContext: Bool
    var latencyMilliseconds: Int?
    var rawGeneratedCharacters: Int?
    var generatedCharacters: Int?
    var averageLogprob: Double?
    var stopReason: String?
    var suppressionReason: String?
    var wasShown: Bool
    var shownAt: Date?
    var wasAccepted: Bool
    var acceptedAt: Date?
    var acceptedCharacters: Int
    var terminalReason: String?
    var failureCategory: String?
    var personalizationDiagnostics: PersonalizationGenerationDiagnostics?
}

@MainActor
final class PersonalizationAnalyticsStore: ObservableObject {
    static let maximumEntries = 500

    @Published private(set) var entries: [PersonalizationAnalyticsEntry]

    private let defaults: UserDefaults
    private static let defaultsKey = "personalization.analytics.entries.v2"

    nonisolated deinit {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([PersonalizationAnalyticsEntry].self, from: data) {
            entries = Array(decoded.suffix(Self.maximumEntries))
        } else {
            entries = []
        }
    }

    func recordRequest(
        _ request: SuggestionRequest,
        engine: String,
        profileEntryCount: Int
    ) {
        let personalization = request.personalizationContext
        let examples = personalization?.previousWritingExamples ?? []
        let exactCount: Int
        let sameAppCount: Int
        if let currentKey = personalization?.writingContextKey {
            exactCount = examples.filter { $0.contextKey == currentKey }.count
            sameAppCount = examples.filter {
                $0.contextKey.appBundleIdentifier == currentKey.appBundleIdentifier
                    && $0.contextKey != currentKey
            }.count
        } else {
            exactCount = 0
            sameAppCount = 0
        }
        let crossAppCount = examples.count - exactCount - sameAppCount
        let surface = request.surfaceContext

        let entry = PersonalizationAnalyticsEntry(
            id: request.requestID,
            timestamp: Date(),
            appBundleIdentifier: request.context.bundleIdentifier,
            engine: engine,
            actualEngine: nil,
            modelIdentifier: nil,
            fallbackReason: nil,
            personalizationEnabled: personalization != nil,
            strength: personalization?.strength ?? .off,
            instructionCount: personalization?.instructions.count ?? 0,
            exampleCount: examples.count,
            exactContextExampleCount: exactCount,
            sameAppExampleCount: sameAppCount,
            crossAppExampleCount: max(0, crossAppCount),
            profileEntryCount: max(0, profileEntryCount),
            promptCharacters: request.prompt.count,
            prefixCharacters: request.prefixText.count,
            suffixCharacters: request.context.trailingText.count,
            selectedCharacters: request.context.selectedText.count,
            maxPredictionTokens: request.maxPredictionTokens,
            temperature: request.temperature,
            topK: request.topK,
            topP: request.topP,
            minP: request.minP,
            repetitionPenalty: request.repetitionPenalty,
            isMultiLineEnabled: request.isMultiLineEnabled,
            surfaceClass: surface.map { String(describing: $0.surfaceClass) },
            includedSurfaceContext: surface != nil,
            includedWindowTitle: surface?.windowTitle != nil,
            includedDomain: surface?.domain != nil,
            includedFieldPlaceholder: surface?.fieldPlaceholder != nil,
            includedFieldDescription: Self.hasContent(request.context.fieldDescription),
            includedFieldTitle: Self.hasContent(request.context.fieldTitle),
            includedFieldHelp: Self.hasContent(request.context.fieldHelp),
            includedFieldLanguage: Self.hasContent(request.context.fieldLanguage),
            includedUserName: Self.hasContent(request.userName),
            includedLanguageInstruction: Self.hasContent(request.languageInstruction),
            includedExtendedContext: Self.hasContent(request.extendedContext),
            includedClipboardContext: request.clipboardContext != nil,
            includedVisualContext: request.visualContextSummary != nil,
            latencyMilliseconds: nil,
            rawGeneratedCharacters: nil,
            generatedCharacters: nil,
            averageLogprob: nil,
            stopReason: nil,
            suppressionReason: nil,
            wasShown: false,
            shownAt: nil,
            wasAccepted: false,
            acceptedAt: nil,
            acceptedCharacters: 0,
            terminalReason: nil,
            failureCategory: nil,
            personalizationDiagnostics: nil
        )
        entries.removeAll { $0.id == request.requestID }
        entries.append(entry)
        trimAndPersist()
    }

    func recordEngineResolution(
        requestID: String,
        actualEngine: String,
        modelIdentifier: String,
        fallbackReason: String? = nil
    ) {
        mutate(id: requestID) { entry in
            entry.actualEngine = actualEngine
            entry.modelIdentifier = modelIdentifier
            entry.fallbackReason = fallbackReason
        }
    }

    func recordGeneration(_ result: SuggestionResult) {
        mutate(id: result.requestID) { entry in
            entry.latencyMilliseconds = Int((result.latency * 1_000).rounded())
            entry.rawGeneratedCharacters = result.rawText.count
            entry.generatedCharacters = result.text.count
            entry.averageLogprob = result.averageLogprob
            entry.stopReason = result.stopReason
            entry.personalizationDiagnostics = result.personalizationDiagnostics
            if let reason = result.suppressionReason {
                entry.suppressionReason = reason
            }
        }
    }

    func recordSuppressed(requestID: String, reason: String) {
        mutate(id: requestID) { $0.suppressionReason = reason }
    }

    func recordShown(requestID: String) {
        mutate(id: requestID) { entry in
            entry.wasShown = true
            if entry.shownAt == nil {
                entry.shownAt = Date()
            }
        }
    }

    func recordAccepted(requestID: String, characterCount: Int = 0) {
        mutate(id: requestID) { entry in
            entry.wasAccepted = true
            if entry.acceptedAt == nil {
                entry.acceptedAt = Date()
            }
            entry.acceptedCharacters += max(0, characterCount)
        }
    }

    func recordTerminal(requestID: String, reason: String) {
        mutate(id: requestID) { entry in
            entry.terminalReason = Self.terminalCategory(for: reason)
        }
    }

    func recordFailure(requestID: String, category: String) {
        mutate(id: requestID) { $0.failureCategory = category }
    }

    func clear() {
        entries = []
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    func exportData() throws -> Data {
        let export = Export(schemaVersion: 2, exportedAt: Date(), entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }

    private struct Export: Encodable {
        let schemaVersion: Int
        let exportedAt: Date
        let entries: [PersonalizationAnalyticsEntry]
    }

    private func mutate(id: String, change: (inout PersonalizationAnalyticsEntry) -> Void) {
        guard let index = entries.lastIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        persist()
    }

    private func trimAndPersist() {
        if entries.count > Self.maximumEntries {
            entries.removeFirst(entries.count - Self.maximumEntries)
        }
        persist()
    }

    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(entries), forKey: Self.defaultsKey)
        } catch {
            CotabbyLogger.app.error(
                "Unable to persist personalization analytics: \(error.localizedDescription)"
            )
        }
    }

    private static func hasContent(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Converts user-facing teardown messages into a fixed, content-free taxonomy. Some messages
    /// contain an app or web host, so persisting the original string would violate the export
    /// contract even though no typed text is involved.
    private static func terminalCategory(for reason: String) -> String {
        let value = reason.lowercased()
        if value.contains("typed through") { return "typed_through" }
        if value.contains("fully consumed") { return "consumed" }
        if value.contains("dismiss") || value.contains("escape") { return "dismissal" }
        if value.contains("navigation") || value.contains("caret") { return "navigation" }
        if value.contains("focus") || value.contains("field changed") { return "focus_changed" }
        if value.contains("selection") { return "selection_changed" }
        if value.contains("shortcut") { return "shortcut_mutation" }
        if value.contains("emoji") { return "emoji_picker" }
        if value.contains("permission") || value.contains("access") { return "permission" }
        if value.contains("disabled") || value.contains("turned off") || value.contains("paused") {
            return "disabled"
        }
        if value.contains("text") || value.contains("typing") || value.contains("suggestion") {
            return "text_diverged"
        }
        return "other"
    }
}
