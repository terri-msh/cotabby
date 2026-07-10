import Combine
import Foundation

/// Owns the explicit consent and tuning controls for content-bearing personalization storage.
/// Keeping it separate from `SuggestionSettingsModel` avoids making the existing completion
/// snapshot publisher responsible for database lifecycle and privacy state.
@MainActor
final class PersonalizationSettingsModel: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var strength: PersonalizationStrength
    @Published private(set) var storesInputsWithoutAcceptedCompletions: Bool
    @Published private(set) var includesCrossAppExamples: Bool
    @Published private(set) var globalInstructions: String
    @Published private(set) var perAppInstructions: [String: String]

    private let defaults: UserDefaults

    private enum Key {
        static let enabled = "personalization.enabled"
        static let strength = "personalization.strength"
        static let storeUnaccepted = "personalization.storeUnaccepted"
        static let crossApp = "personalization.crossAppExamples"
        static let globalInstructions = "personalization.globalInstructions"
        static let perAppInstructions = "personalization.perAppInstructions"
    }

    nonisolated deinit {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Key.enabled)
        strength = PersonalizationStrength(
            rawValue: defaults.object(forKey: Key.strength) == nil
                ? PersonalizationStrength.strong.rawValue
                : defaults.integer(forKey: Key.strength)
        ) ?? .strong
        storesInputsWithoutAcceptedCompletions = defaults.object(forKey: Key.storeUnaccepted) == nil
            ? true
            : defaults.bool(forKey: Key.storeUnaccepted)
        includesCrossAppExamples = defaults.object(forKey: Key.crossApp) == nil
            ? true
            : defaults.bool(forKey: Key.crossApp)
        globalInstructions = defaults.string(forKey: Key.globalInstructions) ?? ""
        if let data = defaults.data(forKey: Key.perAppInstructions),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            perAppInstructions = decoded
        } else {
            perAppInstructions = [:]
        }
    }

    var snapshot: PersonalizationSettingsSnapshot {
        PersonalizationSettingsSnapshot(
            isEnabled: isEnabled,
            strength: strength,
            storesInputsWithoutAcceptedCompletions: storesInputsWithoutAcceptedCompletions,
            includesCrossAppExamples: includesCrossAppExamples,
            globalInstructions: globalInstructions,
            perAppInstructions: perAppInstructions
        )
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
    }

    func setStrength(_ value: PersonalizationStrength) {
        strength = value
        defaults.set(value.rawValue, forKey: Key.strength)
    }

    func setStoresInputsWithoutAcceptedCompletions(_ enabled: Bool) {
        storesInputsWithoutAcceptedCompletions = enabled
        defaults.set(enabled, forKey: Key.storeUnaccepted)
    }

    func setIncludesCrossAppExamples(_ enabled: Bool) {
        includesCrossAppExamples = enabled
        defaults.set(enabled, forKey: Key.crossApp)
    }

    func setGlobalInstructions(_ value: String) {
        globalInstructions = String(value.prefix(2_000))
        defaults.set(globalInstructions, forKey: Key.globalInstructions)
    }

    func setInstructions(_ value: String, for bundleIdentifier: String) {
        let trimmed = String(value.prefix(2_000)).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            perAppInstructions.removeValue(forKey: bundleIdentifier)
        } else {
            perAppInstructions[bundleIdentifier] = trimmed
        }
        if let data = try? JSONEncoder().encode(perAppInstructions) {
            defaults.set(data, forKey: Key.perAppInstructions)
        }
    }
}
