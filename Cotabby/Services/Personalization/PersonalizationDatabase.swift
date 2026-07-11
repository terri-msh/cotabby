import Foundation
import GRDB

nonisolated extension UserInputRecord: FetchableRecord, PersistableRecord, TableRecord {
    nonisolated static let databaseTableName = "userInputs"
}

/// SQLCipher-backed content store. Request-time retrieval reads the service's memory snapshot and
/// never waits for this database; synchronous calls are limited to activation and session
/// checkpoints.
nonisolated final class PersonalizationDatabase: @unchecked Sendable {
    static let maximumRows = 10_000
    static let retentionDays = 90

    let url: URL
    private let pool: DatabasePool

    init(url: URL, key: Data) throws {
        self.url = url
        let directoryURL = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )

        var configuration = Configuration()
        configuration.label = "CotabbistPersonalization"
        configuration.maximumReaderCount = 2
        configuration.busyMode = .timeout(2)
        configuration.prepareDatabase { db in
            try db.usePassphrase(key)
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }
        pool = try DatabasePool(path: url.path, configuration: configuration)
        try Self.restrictStorageFilePermissions(at: url)
        try Self.migrator.migrate(pool)
        try Self.restrictStorageFilePermissions(at: url)
    }

    func save(_ record: UserInputRecord) throws {
        try pool.write { db in
            try record.save(db)
        }
    }

    func save(_ records: [UserInputRecord]) throws {
        guard !records.isEmpty else { return }
        try pool.write { db in
            for record in records {
                guard !Task.isCancelled else { throw CancellationError() }
                try record.save(db)
            }
            guard !Task.isCancelled else { throw CancellationError() }
        }
    }

    func fetchRecent(limit: Int = maximumRows) throws -> [UserInputRecord] {
        try pool.read { db in
            try UserInputRecord
                .order(Column("updatedAt").desc)
                .limit(max(0, limit))
                .fetchAll(db)
        }
    }

    func count() throws -> Int {
        try pool.read { db in
            try UserInputRecord.fetchCount(db)
        }
    }

    func prune(now: Date = Date()) throws {
        let cutoff = Calendar(identifier: .gregorian).date(
            byAdding: .day,
            value: -Self.retentionDays,
            to: now
        ) ?? now
        try pool.write { db in
            try db.execute(
                sql: "DELETE FROM userInputs WHERE updatedAt < ?",
                arguments: [cutoff]
            )
            try db.execute(
                sql: """
                    DELETE FROM userInputs
                    WHERE id NOT IN (
                        SELECT id FROM userInputs ORDER BY updatedAt DESC LIMIT ?
                    )
                    """,
                arguments: [Self.maximumRows]
            )
        }
    }

    func deleteAll() throws {
        try pool.write { db in
            _ = try UserInputRecord.deleteAll(db)
        }
    }

    func close() throws {
        try pool.close()
    }

    private static func restrictStorageFilePermissions(at databaseURL: URL) throws {
        for url in [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm")
        ] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("createUserInputs") { db in
            try db.create(table: UserInputRecord.databaseTableName) { table in
                table.column("id", .text).primaryKey()
                table.column("createdAt", .datetime).notNull()
                table.column("updatedAt", .datetime).notNull()
                table.column("appBundleIdentifier", .text).notNull()
                table.column("applicationName", .text).notNull()
                table.column("windowTitle", .text)
                table.column("url", .text)
                table.column("domain", .text)
                table.column("typingContext", .text).notNull()
                table.column("fieldIdentifier", .text).notNull()
                table.column("fieldDescription", .text)
                table.column("fieldTitle", .text)
                table.column("fieldPlaceholder", .text)
                table.column("fieldHelp", .text)
                table.column("fieldLanguage", .text)
                table.column("textUpToCursor", .text).notNull()
                table.column("selectedText", .text).notNull()
                table.column("textAfterCursor", .text).notNull()
                table.column("screenshotText", .text).notNull()
                table.column("hasAcceptedCompletion", .boolean).notNull().defaults(to: false)
            }
            try db.create(
                index: "userInputs_on_app_updatedAt",
                on: UserInputRecord.databaseTableName,
                columns: ["appBundleIdentifier", "updatedAt"]
            )
            try db.create(
                index: "userInputs_on_domain_updatedAt",
                on: UserInputRecord.databaseTableName,
                columns: ["domain", "updatedAt"]
            )
            try db.create(
                index: "userInputs_on_typingContext_updatedAt",
                on: UserInputRecord.databaseTableName,
                columns: ["typingContext", "updatedAt"]
            )
        }
        return migrator
    }
}
