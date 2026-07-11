import Combine
import Foundation
import Logging

/// Coordinates consent, encrypted persistence, request-time retrieval, and runtime profile rebuilds.
/// The recent-record array is the request-path source of truth; SQLCipher is only touched at session
/// checkpoints, never while a prompt is being assembled.
@MainActor
final class PersonalizationService: ObservableObject {
    typealias ProfileUpdateHandler = (_ corpus: [String], _ strength: PersonalizationStrength) -> Void

    @Published private(set) var recordCount = 0
    @Published private(set) var lastProfileRebuildAt: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isImportingCotypistHistory = false
    @Published private(set) var lastCotypistImportCount: Int?
    @Published private(set) var lastCotypistImportSkippedCount: Int?
    @Published private(set) var cotypistImportError: String?

    let settings: PersonalizationSettingsModel

    private let keyStore: any PersonalizationKeyStoring
    private let databaseURL: URL
    private var database: PersonalizationDatabase?
    private var records: [UserInputRecord] = []
    private var currentSession: Session?
    private var idleFlushTask: Task<Void, Never>?
    private var delayedProfileTask: Task<Void, Never>?
    private var cotypistImportTask: Task<Void, Never>?
    private var cotypistImportGeneration: UInt64 = 0
    private var writesSinceProfileRebuild = 0
    private var profileUpdateHandler: ProfileUpdateHandler?
    private var cancellables = Set<AnyCancellable>()

    private struct Session {
        let key: String
        var record: UserInputRecord
    }

    nonisolated deinit {}

    init(
        settings: PersonalizationSettingsModel,
        keyStore: (any PersonalizationKeyStoring)? = nil,
        databaseURL: URL? = nil
    ) {
        self.settings = settings
        self.keyStore = keyStore ?? KeychainPersonalizationKeyStore()
        self.databaseURL = databaseURL ?? Self.defaultDatabaseURL()

        settings.$isEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled {
                    self.activateIfNeeded()
                } else {
                    self.idleFlushTask?.cancel()
                    self.delayedProfileTask?.cancel()
                    self.delayedProfileTask = nil
                    self.cancelCotypistImport()
                    self.currentSession = nil
                    self.profileUpdateHandler?([], .off)
                }
            }
            .store(in: &cancellables)

        settings.$storesInputsWithoutAcceptedCompletions
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.settings.isEnabled else { return }
                self.rebuildProfile()
            }
            .store(in: &cancellables)

        settings.$strength
            .removeDuplicates()
            .sink { [weak self] strength in
                guard let self, self.settings.isEnabled else { return }
                self.profileUpdateHandler?(self.profileCorpus, strength)
            }
            .store(in: &cancellables)

        if settings.isEnabled {
            activateIfNeeded()
        }
    }

    func setProfileUpdateHandler(_ handler: @escaping ProfileUpdateHandler) {
        profileUpdateHandler = handler
        guard settings.isEnabled else {
            handler([], .off)
            return
        }
        handler(profileCorpus, settings.strength)
    }

    func observe(context: FocusedInputContext, screenshotText: String?) {
        guard settings.isEnabled,
              !context.isSecure,
              context.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }
        activateIfNeeded()
        guard database != nil else { return }

        let sessionKey = sessionKey(for: context)

        if currentSession?.key != sessionKey {
            persistCurrentSession()
            currentSession = Session(
                key: sessionKey,
                record: makeRecord(context: context, screenshotText: screenshotText)
            )
        } else if var session = currentSession {
            session.record = updatedRecord(
                session.record,
                context: context,
                screenshotText: screenshotText
            )
            currentSession = session
        }
        scheduleIdleFlush()
    }

    func observe(snapshot: FocusedInputSnapshot, screenshotText: String? = nil) {
        observe(
            context: FocusedInputContext(snapshot: snapshot, generation: 0),
            screenshotText: screenshotText
        )
    }

    func promptContext(for context: FocusedInputContext) -> PersonalizationPromptContext? {
        guard settings.isEnabled, !context.isSecure else { return nil }
        let snapshot = settings.snapshot
        let contextKey = PersonalizationContextResolver.key(for: context)
        let currentRecordID = currentSession?.record.id
        let examples = WritingExampleRetriever.select(
            from: learningRecords.filter { $0.id != currentRecordID },
            currentContext: contextKey,
            before: Date(),
            includesCrossApp: snapshot.includesCrossAppExamples
        )
        return PersonalizationPromptContext(
            writingContextKey: contextKey,
            instructions: snapshot.instructions(for: context.bundleIdentifier),
            previousWritingExamples: examples,
            strength: snapshot.strength
        )
    }

    func recordAcceptedCompletion(context: FocusedInputContext) {
        guard settings.isEnabled,
              !context.isSecure,
              context.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }
        let expectedSessionKey = sessionKey(for: context)
        if currentSession?.key != expectedSessionKey {
            observe(context: context, screenshotText: nil)
        }
        guard currentSession?.key == expectedSessionKey else { return }
        currentSession?.record.hasAcceptedCompletion = true
        currentSession?.record.updatedAt = Date()
        persistCurrentSession()
    }

    func flush() {
        persistCurrentSession()
    }

    var isCotypistImportAvailable: Bool {
        CotypistDatabaseImporter.sourceDatabaseExists()
    }

    func importCotypistHistory() {
        guard settings.isEnabled else {
            cotypistImportError = "Enable personalization before importing Cotypist history."
            return
        }
        guard isCotypistImportAvailable else {
            cotypistImportError = CotypistImportError.sourceDatabaseMissing(
                CotypistDatabaseImporter.defaultSourceDatabaseURL.path
            ).localizedDescription
            return
        }
        activateIfNeeded()
        guard let database else {
            cotypistImportError = lastError ?? "Cotabbist personalization storage is unavailable."
            return
        }

        cancelCotypistImport()
        cotypistImportGeneration &+= 1
        let generation = cotypistImportGeneration
        isImportingCotypistHistory = true
        lastCotypistImportCount = nil
        lastCotypistImportSkippedCount = nil
        cotypistImportError = nil

        let worker = Task.detached(priority: .utility) {
            try CotypistDatabaseImporter.importHistory(into: database)
        }
        cotypistImportTask = Task { @MainActor [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self,
                      generation == self.cotypistImportGeneration,
                      self.settings.isEnabled
                else { return }
                self.records = result.destinationRecords
                self.recordCount = result.destinationRecords.count
                self.lastCotypistImportCount = result.importedRecordCount
                self.lastCotypistImportSkippedCount = result.skippedRecordCount
                self.isImportingCotypistHistory = false
                self.cotypistImportTask = nil
                self.lastError = nil
                self.rebuildProfile()
            } catch is CancellationError {
                guard let self, generation == self.cotypistImportGeneration else { return }
                self.isImportingCotypistHistory = false
                self.cotypistImportTask = nil
            } catch {
                guard let self, generation == self.cotypistImportGeneration else { return }
                self.isImportingCotypistHistory = false
                self.cotypistImportTask = nil
                self.cotypistImportError = error.localizedDescription
                CotabbyLogger.app.error("Unable to import Cotypist history: \(error.localizedDescription)")
            }
        }
    }

    func disableAndErase() {
        settings.setEnabled(false)
        idleFlushTask?.cancel()
        delayedProfileTask?.cancel()
        cancelCotypistImport()
        currentSession = nil
        records = []
        recordCount = 0
        profileUpdateHandler?([], .off)

        try? database?.deleteAll()
        database = nil
        for url in [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm")
        ] {
            try? FileManager.default.removeItem(at: url)
        }
        do {
            try keyStore.deleteKey()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func cancelCotypistImport() {
        cotypistImportGeneration &+= 1
        cotypistImportTask?.cancel()
        cotypistImportTask = nil
        isImportingCotypistHistory = false
    }

    private func activateIfNeeded() {
        guard settings.isEnabled else { return }
        if database != nil {
            rebuildProfile()
            return
        }
        do {
            let key = try keyStore.loadOrCreateKey()
            let database = try PersonalizationDatabase(url: databaseURL, key: key)
            try database.prune()
            records = try database.fetchRecent()
            self.database = database
            recordCount = records.count
            lastError = nil
            rebuildProfile()
        } catch {
            database = nil
            lastError = error.localizedDescription
            CotabbyLogger.app.error("Unable to open personalization storage: \(error.localizedDescription)")
        }
    }

    private func makeRecord(
        context: FocusedInputContext,
        screenshotText: String?
    ) -> UserInputRecord {
        let now = Date()
        let key = PersonalizationContextResolver.key(for: context)
        return UserInputRecord(
            id: UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            appBundleIdentifier: context.bundleIdentifier,
            applicationName: context.applicationName,
            windowTitle: sanitizedMetadata(context.windowTitle),
            url: sanitizedURL(context.focusedURLString),
            domain: key.domain,
            typingContext: key.typingContext,
            fieldIdentifier: context.elementIdentifier,
            fieldDescription: sanitizedMetadata(context.fieldDescription),
            fieldTitle: sanitizedMetadata(context.fieldTitle),
            fieldPlaceholder: sanitizedMetadata(context.fieldPlaceholder),
            fieldHelp: sanitizedMetadata(context.fieldHelp),
            fieldLanguage: sanitizedMetadata(context.fieldLanguage),
            textUpToCursor: PersonalizationSecretSanitizer.sanitize(context.precedingText),
            selectedText: PersonalizationSecretSanitizer.sanitize(context.selectedText),
            textAfterCursor: PersonalizationSecretSanitizer.sanitize(context.trailingText),
            screenshotText: sanitizedScreenshot(screenshotText),
            hasAcceptedCompletion: false
        )
    }

    private func updatedRecord(
        _ record: UserInputRecord,
        context: FocusedInputContext,
        screenshotText: String?
    ) -> UserInputRecord {
        var updated = record
        let key = PersonalizationContextResolver.key(for: context)
        updated.updatedAt = Date()
        updated.windowTitle = sanitizedMetadata(context.windowTitle)
        updated.url = sanitizedURL(context.focusedURLString)
        updated.domain = key.domain
        updated.typingContext = key.typingContext
        updated.fieldDescription = sanitizedMetadata(context.fieldDescription)
        updated.fieldTitle = sanitizedMetadata(context.fieldTitle)
        updated.fieldPlaceholder = sanitizedMetadata(context.fieldPlaceholder)
        updated.fieldHelp = sanitizedMetadata(context.fieldHelp)
        updated.fieldLanguage = sanitizedMetadata(context.fieldLanguage)
        updated.textUpToCursor = PersonalizationSecretSanitizer.sanitize(context.precedingText)
        updated.selectedText = PersonalizationSecretSanitizer.sanitize(context.selectedText)
        updated.textAfterCursor = PersonalizationSecretSanitizer.sanitize(context.trailingText)
        if let screenshotText {
            updated.screenshotText = sanitizedScreenshot(screenshotText)
        }
        return updated
    }

    private func persistCurrentSession() {
        idleFlushTask?.cancel()
        guard let session = currentSession,
              session.record.assembledText.count >= 5,
              settings.storesInputsWithoutAcceptedCompletions || session.record.hasAcceptedCompletion,
              let database
        else {
            return
        }

        do {
            try database.save(session.record)
            try database.prune()
            if let index = records.firstIndex(where: { $0.id == session.record.id }) {
                records[index] = session.record
            } else {
                records.append(session.record)
            }
            records.sort { $0.updatedAt > $1.updatedAt }
            if records.count > PersonalizationDatabase.maximumRows {
                records.removeLast(records.count - PersonalizationDatabase.maximumRows)
            }
            recordCount = records.count
            writesSinceProfileRebuild += 1
            scheduleProfileRebuild()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            CotabbyLogger.app.error("Unable to save personalization context: \(error.localizedDescription)")
        }
    }

    private func scheduleIdleFlush() {
        idleFlushTask?.cancel()
        idleFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.persistCurrentSession()
        }
    }

    private func scheduleProfileRebuild() {
        guard settings.isEnabled else { return }
        if writesSinceProfileRebuild >= 20 {
            rebuildProfile()
            return
        }
        guard delayedProfileTask == nil else { return }
        delayedProfileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard !Task.isCancelled else { return }
            self?.delayedProfileTask = nil
            self?.rebuildProfile()
        }
    }

    private func rebuildProfile() {
        delayedProfileTask?.cancel()
        delayedProfileTask = nil
        writesSinceProfileRebuild = 0
        guard settings.isEnabled else {
            profileUpdateHandler?([], .off)
            return
        }
        lastProfileRebuildAt = Date()
        profileUpdateHandler?(profileCorpus, settings.strength)
    }

    private var profileCorpus: [String] {
        var remainingCharacters = 500_000
        var corpus: [String] = []
        for record in learningRecords.prefix(1_000) where remainingCharacters > 0 {
            let text = record.assembledText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 5 else { continue }
            let bounded = String(text.prefix(remainingCharacters))
            corpus.append(bounded)
            remainingCharacters -= bounded.count
        }
        return corpus
    }

    private var learningRecords: [UserInputRecord] {
        guard !settings.storesInputsWithoutAcceptedCompletions else { return records }
        return records.filter(\.hasAcceptedCompletion)
    }

    private func sanitizedMetadata(_ value: String?) -> String? {
        guard let value else { return nil }
        let sanitized = PersonalizationSecretSanitizer.sanitize(value, maxCharacters: 300)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? nil : sanitized
    }

    private func sessionKey(for context: FocusedInputContext) -> String {
        [
            context.bundleIdentifier,
            String(context.processIdentifier),
            context.elementIdentifier,
            String(context.focusChangeSequence)
        ].joined(separator: ":")
    }

    private func sanitizedURL(_ value: String?) -> String? {
        guard let value,
              var components = URLComponents(string: value)
        else { return nil }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string.map { String($0.prefix(500)) }
    }

    private func sanitizedScreenshot(_ value: String?) -> String {
        guard let value else { return "" }
        let ocr = PromptContextSanitizer.sanitizeOCR(value, maxCharacters: 5_114)
        return PersonalizationSecretSanitizer.sanitize(ocr, maxCharacters: 5_114)
    }

    private static func defaultDatabaseURL() -> URL {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.terrimsh.cotabbist"
        return applicationSupport
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("personalization.sqlite")
    }
}
