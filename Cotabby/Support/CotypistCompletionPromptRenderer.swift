import Foundation

/// Prompt shape used when local personalization is explicitly enabled. It reproduces the useful
/// parts recovered from Cotypist while preserving Cotabby's raw-continuation invariant: supporting
/// facts precede the document and the exact text nearest the caret is the final prompt bytes.
nonisolated enum CotypistCompletionPromptRenderer {
    static func prompt(
        context: FocusedInputContext,
        prefixText: String,
        trailingText: String,
        userName: String?,
        customRules: [String],
        extendedContext: String?,
        languageInstruction: String?,
        clipboardContext: String?,
        visualContextSummary: String?,
        surfaceContext: SurfaceContext?,
        personalizationContext: PersonalizationPromptContext,
        tokenBudget: Int,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let trimmedPrefix = prefixText.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [PromptSection] = []

        let situationalFacts = contextLines(
            context: context,
            surfaceContext: surfaceContext,
            languageInstruction: languageInstruction,
            now: now,
            locale: locale,
            timeZone: timeZone
        )
        if !situationalFacts.isEmpty {
            sections.append(section(
                name: "situation",
                text: "Writing situation: " + situationalFacts.joined(separator: " "),
                priority: 75,
                maxChars: 700
            ))
        }

        let instructions = instructionLines(
            userName: userName,
            customRules: customRules,
            extendedContext: extendedContext,
            personalizationInstructions: personalizationContext.instructions
        )
        if !instructions.isEmpty {
            sections.append(section(
                name: "instructions",
                text: "The writer's preferences: " + instructions.joined(separator: " "),
                priority: 85,
                maxChars: 1_600
            ))
        }

        let examples = personalizationContext.previousWritingExamples
            .map(\.text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !examples.isEmpty {
            let rendered = examples.enumerated().map { index, text in
                "Previous writing example \(index + 1):\n\(text)"
            }.joined(separator: "\n\n")
            sections.append(section(
                name: "examples",
                text: "Use these only to match the same author's wording and style.\n" + rendered,
                priority: 70,
                maxChars: 2_400
            ))
        }

        if let clipboard = nonEmpty(clipboardContext) {
            sections.append(section(
                name: "clipboard",
                text: "Relevant clipboard text: \(clipboard)",
                priority: 45,
                maxChars: 1_200
            ))
        }
        if let screen = nonEmpty(visualContextSummary) {
            sections.append(section(
                name: "screen",
                text: "Relevant text visible near the field: \(screen)",
                priority: 40,
                maxChars: 1_200
            ))
        }
        if let suffix = nonEmpty(trailingText) {
            sections.append(PromptSection(
                name: "suffix",
                content: "Text already present immediately after the caret: \(suffix)",
                priority: 60,
                minChars: 20,
                maxChars: 500,
                truncation: .preserveStart
            ))
        }

        sections.append(PromptSection(
            name: "prefix",
            content: trimmedPrefix,
            priority: 100,
            minChars: 1,
            maxChars: max(1, trimmedPrefix.count),
            truncation: .preserveEnd
        ))

        // Reserve space for separators, whose bytes are not represented by PromptSection.content.
        let allocated = PromptSectionBudget.allocate(
            sections,
            totalTokens: max(1, tokenBudget - 64),
            estimate: TokenCountEstimator.estimate
        )
        return allocated.map { section in
            section.name == "prefix" ? section.content : section.content + "\n\n"
        }.joined()
    }

    private static func contextLines(
        context: FocusedInputContext,
        surfaceContext: SurfaceContext?,
        languageInstruction: String?,
        now: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> [String] {
        var lines = ["The active application is \(context.applicationName)."]
        if let surfaceContext {
            lines.append(contentsOf: SurfaceContextComposer.prefaceLines(for: surfaceContext))
        }
        appendFieldFact("Field title", value: context.fieldTitle, to: &lines)
        appendFieldFact("Field description", value: context.fieldDescription, to: &lines)
        appendFieldFact("Field help", value: context.fieldHelp, to: &lines)
        appendFieldFact("Field language", value: context.fieldLanguage, to: &lines)
        if let language = nonEmpty(languageInstruction) {
            lines.append(language)
        }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        lines.append("The local date and time are \(formatter.string(from: now)).")
        return lines
    }

    private static func instructionLines(
        userName: String?,
        customRules: [String],
        extendedContext: String?,
        personalizationInstructions: [String]
    ) -> [String] {
        var lines: [String] = []
        if let name = nonEmpty(userName) {
            lines.append("The writer's name is \(name).")
        }
        lines.append(contentsOf: customRules.compactMap { nonEmpty($0) })
        lines.append(contentsOf: personalizationInstructions.compactMap { nonEmpty($0) })
        if let notes = nonEmpty(extendedContext) {
            lines.append("Reference notes: \(notes)")
        }
        return lines
    }

    private static func appendFieldFact(_ label: String, value: String?, to lines: inout [String]) {
        guard let value = nonEmpty(value) else { return }
        let promptSafe = PromptContextSanitizer.sanitize(value)
        let redacted = PersonalizationSecretSanitizer.sanitize(
            promptSafe,
            maxCharacters: 300
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !redacted.isEmpty else { return }
        lines.append("\(label): \(redacted).")
    }

    private static func section(
        name: String,
        text: String,
        priority: Int,
        maxChars: Int
    ) -> PromptSection {
        PromptSection(
            name: name,
            content: text,
            priority: priority,
            minChars: 20,
            maxChars: maxChars,
            truncation: .preserveEnd
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
