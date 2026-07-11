import Foundation
import GRDB
import Security

nonisolated struct CotypistImportResult: Sendable {
    let sourceRecordCount: Int
    let importedRecordCount: Int
    let skippedRecordCount: Int
    let destinationRecords: [UserInputRecord]
}

/// One-way, local migration from Cotypist's read-only SQLCipher database into Cotabbist's own
/// encrypted schema. Source records are sanitized again and receive deterministic IDs, so repeated
/// imports update existing rows instead of duplicating personal history.
nonisolated enum CotypistDatabaseImporter {
    private static let sourceKeychainService = "app.cotypist.Cotypist.database"
    private static let sourceKeychainAccount = "database-key"

    static var defaultSourceDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("app.cotypist.Cotypist", isDirectory: true)
            .appendingPathComponent("cotypist.db")
    }

    static func sourceDatabaseExists(at url: URL = defaultSourceDatabaseURL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func importHistory(
        from sourceURL: URL = defaultSourceDatabaseURL,
        into destination: PersonalizationDatabase
    ) throws -> CotypistImportResult {
        guard sourceDatabaseExists(at: sourceURL) else {
            throw CotypistImportError.sourceDatabaseMissing(sourceURL.path)
        }
        guard !Task.isCancelled else { throw CancellationError() }

        let passphrase = try sourcePassphrase()
        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "CotypistImportSource"
        configuration.prepareDatabase { db in
            try db.usePassphrase(passphrase)
        }
        let source = try DatabaseQueue(path: sourceURL.path, configuration: configuration)
        defer { try? source.close() }

        let mapped: (sourceCount: Int, records: [UserInputRecord]) = try source.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, createdAt, updatedAt, appBundleIdentifier,
                           appProperties, textFieldProperties, screenshotText,
                           textUpToCursor, selectedText, textAfterCursor,
                           domain, typingContext
                    FROM user_inputs
                    ORDER BY updatedAt ASC
                    """
            )
            let dateFormatter = makeDateFormatter()
            return (rows.count, rows.compactMap { mapRecord($0, dateFormatter: dateFormatter) })
        }

        guard !Task.isCancelled else { throw CancellationError() }
        try destination.save(mapped.records)
        try destination.prune()
        let destinationRecords = try destination.fetchRecent()
        return CotypistImportResult(
            sourceRecordCount: mapped.sourceCount,
            importedRecordCount: mapped.records.count,
            skippedRecordCount: mapped.sourceCount - mapped.records.count,
            destinationRecords: destinationRecords
        )
    }

    private static func sourcePassphrase() throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sourceKeychainService,
            kSecAttrAccount as String: sourceKeychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            throw CotypistImportError.sourceKeyUnavailable(status)
        }
        guard let passphrase = String(data: data, encoding: .utf8),
              Data(base64Encoded: passphrase)?.count == 32
        else {
            throw CotypistImportError.sourceKeyMalformed
        }
        return passphrase
    }

    private static func mapRecord(_ row: Row, dateFormatter: DateFormatter) -> UserInputRecord? {
        guard let sourceID: String = row["id"],
              let createdAt = parseDate(row["createdAt"] as String?, formatter: dateFormatter),
              let updatedAt = parseDate(row["updatedAt"] as String?, formatter: dateFormatter),
              let bundleIdentifier: String = row["appBundleIdentifier"],
              let textUpToCursor: String = row["textUpToCursor"]
        else { return nil }

        let app = jsonObject(row["appProperties"] as String?)
        let field = jsonObject(row["textFieldProperties"] as String?)
        let sourceDomain = nonEmpty(row["domain"] as String?)
        let sourceTypingContext = nonEmpty(row["typingContext"] as String?)
            ?? string("typingContext", in: app)
        let domain = sanitizeMetadata(sourceDomain, limit: 300)
        let typingContext = sanitizeTypingContext(sourceTypingContext)
            ?? domain
            ?? bundleIdentifier

        return UserInputRecord(
            id: "cotypist:\(sourceID)",
            createdAt: createdAt,
            updatedAt: updatedAt,
            appBundleIdentifier: bundleIdentifier,
            applicationName: sanitizeMetadata(string("name", in: app), limit: 300)
                ?? bundleIdentifier,
            windowTitle: sanitizeMetadata(string("windowTitle", in: app), limit: 300),
            url: sanitizeURL(string("url", in: app)),
            domain: domain,
            typingContext: typingContext,
            fieldIdentifier: sanitizeMetadata(string("identifier", in: field), limit: 300)
                ?? "cotypist:\(sourceID)",
            fieldDescription: sanitizeMetadata(string("description", in: field), limit: 300),
            fieldTitle: sanitizeMetadata(string("title", in: field), limit: 300),
            fieldPlaceholder: sanitizeMetadata(string("placeholderValue", in: field), limit: 300),
            fieldHelp: sanitizeMetadata(string("help", in: field), limit: 300),
            fieldLanguage: sanitizeMetadata(string("language", in: field), limit: 100),
            textUpToCursor: PersonalizationSecretSanitizer.sanitize(textUpToCursor),
            selectedText: PersonalizationSecretSanitizer.sanitize(
                (row["selectedText"] as String?) ?? ""
            ),
            textAfterCursor: PersonalizationSecretSanitizer.sanitize(
                (row["textAfterCursor"] as String?) ?? ""
            ),
            screenshotText: PersonalizationSecretSanitizer.sanitize(
                (row["screenshotText"] as String?) ?? "",
                maxCharacters: 5_114
            ),
            hasAcceptedCompletion: false
        )
    }

    private static func makeDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }

    private static func parseDate(_ value: String?, formatter: DateFormatter) -> Date? {
        guard let value else { return nil }
        return formatter.date(from: value)
    }

    private static func jsonObject(_ value: String?) -> [String: Any] {
        guard let value,
              let data = value.data(using: .utf8),
              let rawObject = try? JSONSerialization.jsonObject(with: data),
              let object = rawObject as? [String: Any]
        else { return [:] }
        return object
    }

    private static func string(_ key: String, in object: [String: Any]) -> String? {
        nonEmpty(object[key] as? String)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sanitizeMetadata(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let sanitized = PersonalizationSecretSanitizer.sanitize(value, maxCharacters: limit)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? nil : sanitized
    }

    private static func sanitizeTypingContext(_ value: String?) -> String? {
        guard let value = nonEmpty(value) else { return nil }
        if var components = URLComponents(string: value), components.scheme != nil {
            components.user = nil
            components.password = nil
            components.query = nil
            components.fragment = nil
            return sanitizeMetadata(components.string, limit: 300)
        }
        return sanitizeMetadata(value, limit: 300)
    }

    private static func sanitizeURL(_ value: String?) -> String? {
        guard let value,
              var components = URLComponents(string: value)
        else { return nil }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return sanitizeMetadata(components.string, limit: 500)
    }
}

nonisolated enum CotypistImportError: LocalizedError {
    case sourceDatabaseMissing(String)
    case sourceKeyUnavailable(OSStatus)
    case sourceKeyMalformed

    var errorDescription: String? {
        switch self {
        case .sourceDatabaseMissing(let path):
            return "Cotypist database was not found at \(path)."
        case .sourceKeyUnavailable(let status):
            return "Cotypist database key is unavailable (Keychain status \(status))."
        case .sourceKeyMalformed:
            return "Cotypist database key has an unexpected format."
        }
    }
}
