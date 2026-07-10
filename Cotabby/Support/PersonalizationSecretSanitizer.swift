import Foundation

/// Redacts common secret shapes before content reaches persistent personalization storage. This is
/// intentionally conservative: a false positive only removes one fragment from history, while a
/// false negative can preserve a credential for the full retention window.
nonisolated enum PersonalizationSecretSanitizer {
    private static let replacement = "[REDACTED]"
    private static let patterns = [
        #"-----BEGIN(?: [A-Z]+)? PRIVATE KEY-----[\s\S]*?-----END(?: [A-Z]+)? PRIVATE KEY-----"#,
        #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
        #"\b(?:sk|pk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#,
        #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#,
        #"(?i)\b(password|passwd|token|secret|api[_-]?key|authorization)\b\s*[:=]\s*[^\s,;]+"#,
        #"(?i)https?://[^\s/@:]+:[^\s/@]+@"#
    ]

    static func sanitize(_ value: String, maxCharacters: Int = 5_700) -> String {
        var result = String(value.prefix(maxCharacters))
        for pattern in patterns {
            result = result.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: .regularExpression
            )
        }
        return result
    }
}
