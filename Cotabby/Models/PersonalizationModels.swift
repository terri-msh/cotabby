import Foundation

/// User-facing strength of the local lexical profile. The coefficients mirror the levels observed
/// in Cotypist; the branch controls keep an ambiguous one-token continuation from overpowering the
/// base model while allowing a longer learned phrase to become progressively more useful.
nonisolated enum PersonalizationStrength: Int, CaseIterable, Codable, Sendable, Identifiable {
    case off = 0
    case subtle
    case light
    case standard
    case strong
    case max

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .off: return "Off"
        case .subtle: return "Subtle"
        case .light: return "Light"
        case .standard: return "Standard"
        case .strong: return "Strong"
        case .max: return "Maximum"
        }
    }

    var coefficient: Float {
        switch self {
        case .off: return 0
        case .subtle: return 0.02
        case .light: return 0.04
        case .standard: return 0.06
        case .strong, .max: return 0.08
        }
    }

    var branchThreshold: Float {
        switch self {
        case .strong, .max: return 3
        case .off, .subtle, .light, .standard: return 2
        }
    }

    var steepness: Float {
        switch self {
        case .strong, .max: return 0.5
        case .off, .subtle, .light, .standard: return 1
        }
    }

    var depthGrowth: Float {
        self == .max ? 0.75 : 0.5
    }
}

nonisolated struct PersonalizationSettingsSnapshot: Equatable, Sendable {
    let isEnabled: Bool
    let strength: PersonalizationStrength
    let storesInputsWithoutAcceptedCompletions: Bool
    let includesCrossAppExamples: Bool
    let globalInstructions: String
    let perAppInstructions: [String: String]

    func instructions(for bundleIdentifier: String) -> [String] {
        [globalInstructions, perAppInstructions[bundleIdentifier] ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Stable routing identity used by both persistence and previous-writing retrieval.
nonisolated struct WritingContextKey: Equatable, Hashable, Codable, Sendable {
    let appBundleIdentifier: String
    let domain: String?
    let typingContext: String
}

/// One sanitized snapshot of text the user actually wrote. Suggestions themselves are never
/// stored: accepted text naturally becomes part of a later snapshot, and rejected text is replaced
/// by whatever the user typed instead.
nonisolated struct UserInputRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let createdAt: Date
    var updatedAt: Date
    let appBundleIdentifier: String
    let applicationName: String
    var windowTitle: String?
    var url: String?
    var domain: String?
    var typingContext: String
    let fieldIdentifier: String
    var fieldDescription: String?
    var fieldTitle: String?
    var fieldPlaceholder: String?
    var fieldHelp: String?
    var fieldLanguage: String?
    var textUpToCursor: String
    var selectedText: String
    var textAfterCursor: String
    var screenshotText: String
    var hasAcceptedCompletion: Bool

    var contextKey: WritingContextKey {
        WritingContextKey(
            appBundleIdentifier: appBundleIdentifier,
            domain: domain,
            typingContext: typingContext
        )
    }

    var assembledText: String {
        textUpToCursor + selectedText + textAfterCursor
    }
}

nonisolated struct WritingExample: Equatable, Identifiable, Sendable {
    let id: String
    let text: String
    let updatedAt: Date
    let contextKey: WritingContextKey
}

/// History-derived context added to a generation request. This value contains no persistence or
/// runtime objects, so request rendering remains deterministic and testable.
nonisolated struct PersonalizationPromptContext: Equatable, Sendable {
    let writingContextKey: WritingContextKey
    let instructions: [String]
    let previousWritingExamples: [WritingExample]
    let strength: PersonalizationStrength
}

/// Aggregated, content-free evidence of how the native profile affected one decode.
nonisolated struct PersonalizationGenerationDiagnostics: Codable, Equatable, Sendable {
    let matchedTokenCount: Int
    let maximumMatchedOrder: Int
    let maximumAdjustmentCount: Int
    let maximumScale: Double
}
