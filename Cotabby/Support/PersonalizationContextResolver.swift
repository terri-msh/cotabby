import Foundation

/// Derives the app/domain/document routing key used by history retrieval. URL credentials, query,
/// and fragment are deliberately excluded: they are unstable cache keys and frequently contain
/// sensitive identifiers.
enum PersonalizationContextResolver {
    static func key(for context: FocusedInputContext) -> WritingContextKey {
        let domain = context.focusedURLString.flatMap(BrowserDomain.host(fromURLString:))
        let typingContext = normalizedURLContext(context.focusedURLString)
            ?? normalizedLabel(context.fieldTitle)
            ?? normalizedLabel(context.windowTitle)
            ?? domain
            ?? context.bundleIdentifier

        return WritingContextKey(
            appBundleIdentifier: context.bundleIdentifier,
            domain: domain,
            typingContext: typingContext
        )
    }

    private static func normalizedURLContext(_ rawValue: String?) -> String? {
        guard let rawValue,
              var components = URLComponents(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }

        components.scheme = nil
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        components.port = nil
        let path = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let value = path.isEmpty ? host : "\(host)/\(path)"
        return String(value.prefix(300))
    }

    private static func normalizedLabel(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let value = rawValue.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return value.isEmpty ? nil : String(value.prefix(200))
    }
}
