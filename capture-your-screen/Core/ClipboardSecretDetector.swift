import Foundation

/// Recognizes text that looks like an API key, token or private key.
///
/// Deliberately pattern based: it catches credentials with a known shape and
/// `NAME_KEY=value` style assignments, and nothing else. A password someone
/// made up has no shape to match.
nonisolated enum ClipboardSecretDetector {
    struct Finding: Equatable {
        /// User-facing name of what was found, e.g. "GitHub token".
        let label: String
        /// The whole text with every recognized secret replaced by a masked form.
        let masked: String
    }

    private struct Rule {
        let label: String
        let regex: NSRegularExpression
        /// Capture group holding the secret itself (0 = the whole match).
        let group: Int
        /// How many leading characters identify the kind and may stay visible.
        let visiblePrefix: Int
        /// How many trailing characters may stay visible on a long secret.
        let visibleSuffix: Int
    }

    private static func rule(_ label: String, _ pattern: String, group: Int = 0, prefix: Int = 0, suffix: Int = 4) -> Rule {
        // Patterns are compile-time constants, covered by the unit tests.
        Rule(label: label, regex: try! NSRegularExpression(pattern: pattern), group: group,
             visiblePrefix: prefix, visibleSuffix: suffix)
    }

    /// Most specific first: when two rules match the same characters, the first names it.
    private static let rules: [Rule] = [
        rule("Private key",
             #"-----BEGIN ([A-Z0-9 ]*)PRIVATE KEY( BLOCK)?-----([\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----|\z))"#,
             group: 3, suffix: 0),
        rule("Anthropic API key", #"(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{16,}"#, prefix: 7),
        rule("Stripe key", #"(?<![A-Za-z0-9_-])(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#, prefix: 8),
        rule("API key", #"(?<![A-Za-z0-9_-])sk-(?=[A-Za-z0-9_-]*[0-9])(?=[A-Za-z0-9_-]*[A-Z])[A-Za-z0-9_-]{20,}"#, prefix: 3),
        rule("GitHub token", #"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{30,}"#, prefix: 4),
        rule("GitHub token", #"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{30,}"#, prefix: 11),
        rule("AWS access key", #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Za-z0-9])"#, prefix: 4),
        rule("Google API key", #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}"#, prefix: 4),
        rule("Slack token", #"(?<![A-Za-z0-9])xox[abeprs]-[A-Za-z0-9-]{10,}"#, prefix: 5),
        rule("Access token (JWT)", #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#, prefix: 3),
        rule("Bearer token", #"(?i:bearer)[ \t]+((?=[A-Za-z._~+/-]*[0-9])[A-Za-z0-9._~+/-]{20,}=*)"#, group: 1),
        rule("Token in a link", #"[?&](?i:access_token|api_key|apikey|auth_token|client_secret|token|secret)=([^&#\s]{16,})"#, group: 1),
        rule("Secret value",
             #"(?m)(?<![A-Za-z0-9_])(?:[A-Z][A-Z0-9_]*_)?(?:KEY|SECRET|TOKEN|PASSWORD|PASSWD)["']?[ \t]*[=:][ \t]*["']?((?![$<{])[^\s"',;]{8,})"#,
             group: 1),
    ]

    static let bullets = "••••••"

    static func detect(in text: String) -> Finding? {
        guard !text.isEmpty else { return nil }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)

        var spans: [(range: NSRange, rule: Rule)] = []
        for rule in rules {
            rule.regex.enumerateMatches(in: text, range: whole) { match, _, _ in
                guard let range = match?.range(at: rule.group), range.location != NSNotFound, range.length > 0 else { return }
                guard !spans.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return }
                spans.append((range, rule))
            }
        }
        guard !spans.isEmpty else { return nil }
        spans.sort { $0.range.location < $1.range.location }

        let masked = NSMutableString(string: text)
        for span in spans.reversed() {
            masked.replaceCharacters(in: span.range, with: mask(ns.substring(with: span.range), rule: span.rule))
        }
        return Finding(label: spans[0].rule.label, masked: masked as String)
    }

    private static func mask(_ secret: String, rule: Rule) -> String {
        let length = secret.count
        let prefix = length > rule.visiblePrefix + 8 ? String(secret.prefix(rule.visiblePrefix)) : ""
        // A short value's last four characters would be a large share of it.
        let suffix = length >= 20 ? String(secret.suffix(rule.visibleSuffix)) : ""
        return prefix + bullets + suffix
    }
}
