import Foundation
import XCTest
@testable import Cotabby

final class PersonalizationTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

    func test_secretSanitizerRedactsCredentialsWithoutDroppingOrdinaryText() {
        let input = "Deploy with api_key=super-secret-value and token=abc123, then notify the team."
        let sanitized = PersonalizationSecretSanitizer.sanitize(input)

        XCTAssertFalse(sanitized.contains("super-secret-value"))
        XCTAssertFalse(sanitized.contains("abc123"))
        XCTAssertTrue(sanitized.contains("[REDACTED]"))
        XCTAssertTrue(sanitized.contains("notify the team"))
    }

    func test_retrieverSelectsLongestRecentAndCrossAppWithinObservedQuotas() {
        let key = WritingContextKey(
            appBundleIdentifier: "com.example.mail",
            domain: nil,
            typingContext: "Inbox"
        )
        let records = [
            record(id: "long", app: key.appBundleIdentifier, context: key.typingContext,
                   text: String(repeating: "long phrase ", count: 20), offset: -40),
            record(id: "recent", app: key.appBundleIdentifier, context: key.typingContext,
                   text: String(repeating: "recent phrase ", count: 10), offset: -10),
            record(id: "cross", app: "com.example.chat", context: "General",
                   text: String(repeating: "cross app phrase ", count: 10), offset: -5)
        ]

        let selected = WritingExampleRetriever.select(
            from: records,
            currentContext: key,
            before: baseDate,
            includesCrossApp: true
        )

        XCTAssertEqual(Set(selected.map(\.id)), Set(["long", "recent", "cross"]))
        XCTAssertEqual(selected.map(\.id), ["long", "recent", "cross"], "Examples render chronologically")
        XCTAssertLessThanOrEqual(
            selected.reduce(0) { $0 + TokenCountEstimator.estimate($1.text) },
            400
        )
    }

    func test_retrieverDropsShortAndCurrentOrFutureRecords() {
        let key = WritingContextKey(
            appBundleIdentifier: "com.example.mail",
            domain: nil,
            typingContext: "Inbox"
        )
        let selected = WritingExampleRetriever.select(
            from: [
                record(id: "short", app: key.appBundleIdentifier, context: key.typingContext,
                       text: "too short", offset: -1),
                record(id: "future", app: key.appBundleIdentifier, context: key.typingContext,
                       text: String(repeating: "future text ", count: 20), offset: 1)
            ],
            currentContext: key,
            before: baseDate,
            includesCrossApp: true
        )

        XCTAssertTrue(selected.isEmpty)
    }

    func test_databaseEncryptsContentAndRequiresTheOriginalKey() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CotabbistPersonalizationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("personalization.sqlite")
        let key = Data(repeating: 0x31, count: 32)
        let sentinel = "UNIQUE_PLAINTEXT_SENTINEL_7E9484"

        let database = try PersonalizationDatabase(url: url, key: key)
        try database.save(record(
            id: "encrypted",
            app: "com.example.mail",
            context: "Inbox",
            text: sentinel + String(repeating: " writing", count: 20),
            offset: -1
        ))
        try database.close()

        let bytes = try Data(contentsOf: url)
        XCTAssertFalse(bytes.starts(with: Data("SQLite format 3\0".utf8)))
        XCTAssertNil(String(data: bytes, encoding: .utf8)?.range(of: sentinel))

        let reopened = try PersonalizationDatabase(url: url, key: key)
        XCTAssertEqual(try reopened.fetchRecent().first?.id, "encrypted")
        try reopened.close()

        XCTAssertThrowsError(
            try PersonalizationDatabase(url: url, key: Data(repeating: 0x32, count: 32))
        )
    }

    @MainActor
    func test_serviceRequiresConsentPersistsAcceptedWritingAndErasesEverything() throws {
        let suiteName = "io.cotabbist.tests.PersonalizationService-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CotabbistServiceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("personalization.sqlite")
        let keyStore = InMemoryPersonalizationKeyStore()
        let settings = PersonalizationSettingsModel(defaults: defaults)
        let service = PersonalizationService(
            settings: settings,
            keyStore: keyStore,
            databaseURL: databaseURL
        )
        let context = CotabbyTestFixtures.focusedInputContext(
            precedingText: "A sufficiently long piece of accepted personal writing."
        )

        service.observe(context: context, screenshotText: nil)
        service.flush()
        XCTAssertEqual(service.recordCount, 0, "Collection must remain off before explicit consent")

        settings.setEnabled(true)
        service.observe(context: context, screenshotText: nil)
        service.recordAcceptedCompletion(context: context)
        XCTAssertEqual(service.recordCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))

        service.disableAndErase()
        XCTAssertFalse(settings.isEnabled)
        XCTAssertEqual(service.recordCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
        XCTAssertTrue(keyStore.wasDeleted)
    }

    func test_personalizedRendererIncludesRecoveredContextAndLeavesPrefixLast() {
        let context = CotabbyTestFixtures.focusedInputContext(
            applicationName: "Mail",
            bundleIdentifier: "com.apple.mail",
            precedingText: "Thanks for taking the time to",
            trailingText: " tomorrow.",
            focusedURLString: "https://example.com/thread?secret=1",
            windowTitle: "Quarterly review"
        )
        let key = WritingContextKey(
            appBundleIdentifier: context.bundleIdentifier,
            domain: "example.com",
            typingContext: "example.com/thread"
        )
        let personalization = PersonalizationPromptContext(
            writingContextKey: key,
            instructions: ["Prefer concise, direct wording."],
            previousWritingExamples: [
                WritingExample(
                    id: "example",
                    text: "Thanks again for the thoughtful discussion and clear next steps.",
                    updatedAt: baseDate,
                    contextKey: key
                )
            ],
            strength: .strong
        )

        let prompt = CotypistCompletionPromptRenderer.prompt(
            context: context,
            prefixText: context.precedingText,
            trailingText: context.trailingText,
            userName: nil,
            customRules: [],
            extendedContext: nil,
            languageInstruction: "Match English.",
            clipboardContext: "Agenda and action items",
            visualContextSummary: "A calendar invite is visible",
            surfaceContext: nil,
            personalizationContext: personalization,
            tokenBudget: 1_000,
            now: baseDate,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        XCTAssertTrue(prompt.contains("Prefer concise, direct wording."))
        XCTAssertTrue(prompt.contains("Previous writing example 1"))
        XCTAssertTrue(prompt.contains("tomorrow"))
        XCTAssertTrue(prompt.contains("Agenda and action items"))
        XCTAssertTrue(prompt.hasSuffix(context.precedingText))
        XCTAssertFalse(prompt.contains("?secret=1"))
    }

    @MainActor
    func test_analyticsTracksCausalSignalsAndExportsNoContent() throws {
        let suiteName = "io.cotabby.tests.PersonalizationAnalytics-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PersonalizationAnalyticsStore(defaults: defaults)
        let key = WritingContextKey(
            appBundleIdentifier: "com.example.TestApp",
            domain: nil,
            typingContext: "field"
        )
        let personalization = PersonalizationPromptContext(
            writingContextKey: key,
            instructions: ["Be concise"],
            previousWritingExamples: [
                WritingExample(id: "one", text: "private example text", updatedAt: baseDate, contextKey: key)
            ],
            strength: .strong
        )
        let request = CotabbyTestFixtures.suggestionRequest(
            prefixText: "private prefix",
            prompt: "TOP SECRET PROMPT",
            personalizationContext: personalization,
            requestID: "req_analytics"
        )
        store.recordRequest(request, engine: "llama", profileEntryCount: 42)
        store.recordEngineResolution(
            requestID: request.requestID,
            actualEngine: "llama",
            modelIdentifier: "test-model.gguf"
        )
        store.recordGeneration(SuggestionResult(
            generation: request.generation,
            rawText: "private completion",
            text: " completion",
            latency: 0.125,
            requestID: request.requestID,
            stopReason: "sentence_boundary",
            personalizationDiagnostics: PersonalizationGenerationDiagnostics(
                matchedTokenCount: 2,
                maximumMatchedOrder: 4,
                maximumAdjustmentCount: 3,
                maximumScale: 0.16
            )
        ))
        store.recordShown(requestID: request.requestID)
        store.recordAccepted(requestID: request.requestID, characterCount: 7)
        store.recordTerminal(requestID: request.requestID, reason: "typed-through")

        let entry = try XCTUnwrap(store.entries.first)
        XCTAssertEqual(entry.profileEntryCount, 42)
        XCTAssertEqual(entry.actualEngine, "llama")
        XCTAssertEqual(entry.modelIdentifier, "test-model.gguf")
        XCTAssertEqual(entry.rawGeneratedCharacters, "private completion".count)
        XCTAssertEqual(entry.generatedCharacters, " completion".count)
        XCTAssertEqual(entry.personalizationDiagnostics?.maximumMatchedOrder, 4)
        XCTAssertTrue(entry.wasShown)
        XCTAssertNotNil(entry.shownAt)
        XCTAssertTrue(entry.wasAccepted)
        XCTAssertNotNil(entry.acceptedAt)
        XCTAssertEqual(entry.acceptedCharacters, 7)
        XCTAssertEqual(entry.terminalReason, "typed_through")

        let exported = try XCTUnwrap(String(data: store.exportData(), encoding: .utf8))
        XCTAssertFalse(exported.contains("TOP SECRET PROMPT"))
        XCTAssertFalse(exported.contains("private prefix"))
        XCTAssertFalse(exported.contains("private completion"))
        XCTAssertFalse(exported.contains("private example text"))
        XCTAssertTrue(exported.contains("req_analytics"))
    }

    private func record(
        id: String,
        app: String,
        context: String,
        text: String,
        offset: TimeInterval
    ) -> UserInputRecord {
        UserInputRecord(
            id: id,
            createdAt: baseDate.addingTimeInterval(offset - 10),
            updatedAt: baseDate.addingTimeInterval(offset),
            appBundleIdentifier: app,
            applicationName: app,
            windowTitle: nil,
            url: nil,
            domain: nil,
            typingContext: context,
            fieldIdentifier: "field",
            fieldDescription: nil,
            fieldTitle: nil,
            fieldPlaceholder: nil,
            fieldHelp: nil,
            fieldLanguage: nil,
            textUpToCursor: text,
            selectedText: "",
            textAfterCursor: "",
            screenshotText: "",
            hasAcceptedCompletion: false
        )
    }
}

nonisolated final class InMemoryPersonalizationKeyStore: PersonalizationKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var key: Data? = Data(repeating: 0x5A, count: 32)
    private var deleted = false

    var wasDeleted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return deleted
    }

    func loadOrCreateKey() throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let key { return key }
        let newKey = Data(repeating: 0x5A, count: 32)
        key = newKey
        return newKey
    }

    func deleteKey() throws {
        lock.lock()
        defer { lock.unlock() }
        key = nil
        deleted = true
    }
}
