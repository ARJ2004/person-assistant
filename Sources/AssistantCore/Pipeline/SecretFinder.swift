import Foundation

/// Finds text that looks like a live password or key. Used before anything is saved or copied. It has to stay
/// quiet about ordinary words, or people learn to ignore it.
public enum SecretFinder {
    nonisolated(unsafe) private static let patterns: [(String, Regex<Substring>)] = [
        ("a private key", /-----BEGIN [A-Z ]{0,30}PRIVATE KEY-----/),
        ("an AWS key", /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/),
        ("a GitHub token", /\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})/),
        ("a Slack token", /\bxox[abeprs]-[A-Za-z0-9-]{10,}/),
        ("an API key", /\bsk-(?=[A-Za-z0-9_-]{0,60}[0-9])[A-Za-z0-9_-]{20,}/),
        ("a Google key", /\bAIza[0-9A-Za-z_-]{35}/),
        ("a sign-in token", /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/),
        ("a password in a web address", /\b[a-z][a-z0-9+.-]{1,20}:\/\/[^\s:\/@]{0,100}:[^\s@\/]{3,200}@/)
    ]
    /// A name such as DB_PASSWORD or clientSecret, then = or :, then a value.
    nonisolated(unsafe) private static let setting =
        /(?i)(?:password|passwd|pwd|passcode|secret|api[_-]?key|access[_-]?key|token)[a-z0-9_-]{0,20}["']?\s{0,3}[:=]\s{0,3}["']?([^\s"',;]{8,200})/

    public static func find(in text: String) -> String? {
        for (name, pattern) in patterns where text.firstMatch(of: pattern) != nil { return name }
        for match in text.matches(of: setting) where looksLive(match.1) { return "a password or key" }
        return nil
    }

    /// Letters mixed with digits or signs, or several words joined as in a passphrase, and not a place where the real value is looked up.
    private static func looksLive(_ value: Substring) -> Bool {
        if let first = value.first, "$<{[(%".contains(first) { return false }
        if value.contains("(") || value.contains("${") || value.contains("process.env") || value.contains("environ") { return false }
        let core = value.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?*"))
        guard core.count >= 8, core.contains(where: \.isLetter) else { return false }
        if core.contains(where: { $0.isNumber || "!@#%^&*+=".contains($0) }) { return true }
        let isStandIn = ["your", "example", "change", "placeholder"].contains { core.lowercased().contains($0) }
        return !isStandIn && core.split(whereSeparator: { "-_.".contains($0) }).count >= 3
    }
}
