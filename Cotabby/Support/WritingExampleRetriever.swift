import Foundation

/// Reconstructs Cotypist's observed previous-writing policy without a vector database: recent
/// candidates, exact/same-app routing, longest/recent quotas, exact deduplication, and a hard prompt
/// budget. Input is an in-memory recent-record snapshot so request construction never blocks on SQL.
nonisolated enum WritingExampleRetriever {
    struct Configuration: Equatable, Sendable {
        let fetchSize: Int
        let minimumCharacters: Int
        let longestCount: Int
        let mostRecentCount: Int
        let acrossAppsRecentCount: Int
        let tokenBudget: Int

        static let cotypist = Configuration(
            fetchSize: 20,
            minimumCharacters: 100,
            longestCount: 1,
            mostRecentCount: 1,
            acrossAppsRecentCount: 1,
            tokenBudget: 400
        )
    }

    static func select(
        from records: [UserInputRecord],
        currentContext: WritingContextKey,
        before cutoff: Date,
        includesCrossApp: Bool,
        configuration: Configuration = .cotypist
    ) -> [WritingExample] {
        let recent = records
            .filter { $0.updatedAt < cutoff && $0.assembledText.count >= configuration.minimumCharacters }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(configuration.fetchSize)

        let exact = recent.filter {
            $0.appBundleIdentifier == currentContext.appBundleIdentifier
                && $0.typingContext == currentContext.typingContext
        }
        let sameApp = recent.filter { $0.appBundleIdentifier == currentContext.appBundleIdentifier }
        let exactIDs = Set(exact.map(\.id))
        let routedSameApp = exact.isEmpty ? Array(sameApp) : Array(exact) + sameApp.filter {
            !exactIDs.contains($0.id)
        }

        var selected: [UserInputRecord] = []
        selected.append(contentsOf: routedSameApp
            .sorted { $0.assembledText.count > $1.assembledText.count }
            .prefix(configuration.longestCount))
        selected.append(contentsOf: routedSameApp
            .filter { record in !selected.contains(where: { $0.id == record.id }) }
            .prefix(configuration.mostRecentCount))

        if includesCrossApp {
            selected.append(contentsOf: recent
                .filter { record in
                    record.appBundleIdentifier != currentContext.appBundleIdentifier
                        && !selected.contains(where: { $0.id == record.id })
                }
                .prefix(configuration.acrossAppsRecentCount))
        }

        var seenTexts = Set<String>()
        let deduplicated = selected.filter { seenTexts.insert($0.assembledText).inserted }
        let chronological = deduplicated.sorted { $0.updatedAt < $1.updatedAt }
        return budgetedExamples(chronological, tokenBudget: configuration.tokenBudget)
    }

    private static func budgetedExamples(
        _ records: [UserInputRecord],
        tokenBudget: Int
    ) -> [WritingExample] {
        var remaining = max(0, tokenBudget)
        var result: [WritingExample] = []

        for record in records where remaining > 0 {
            let rawText = record.assembledText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else { continue }
            let estimated = max(1, TokenCountEstimator.estimate(rawText))
            let text: String
            if estimated <= remaining {
                text = rawText
            } else {
                text = String(rawText.suffix(max(1, remaining * 4)))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty else { continue }
            let used = max(1, TokenCountEstimator.estimate(text))
            guard used <= remaining else { continue }
            result.append(WritingExample(
                id: record.id,
                text: text,
                updatedAt: record.updatedAt,
                contextKey: record.contextKey
            ))
            remaining -= used
        }

        return result
    }
}
