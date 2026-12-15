import Foundation

/// Takes out of an error's text what could identify someone or let them in,
/// before it's written to disk or sent: the API's own patterns
/// (`redactString` in keroseen's `packages/api/src/utils/redact.ts`), which
/// it runs again, plus an address's query string and fragment, which core's
/// network log never sends either. Tuned, as the API's are, for precision:
/// names and phone numbers aren't caught, so the README asks apps to keep
/// them out of errors.
enum Scrub {
    static let rules: [(pattern: String, template: String)] = [
        // A user name and password in an address: dropped.
        (#"://[^\s/?#@]+@"#, "://"),
        // An address's query string and fragment: dropped (tokens, emails).
        (#"(\b[A-Za-z][A-Za-z0-9+.-]*://[^\s?#]*)[?#][^\s]*"#, "$1"),
        (#"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, "[redacted:jwt]"),
        (#"(Bearer\s+)[A-Za-z0-9._=+/-]{20,}"#, "$1[redacted:token]"),
        (#"\b(?:[sp]k_(?:live|test)_[A-Za-z0-9]{24,}|gh[opsu]_[A-Za-z0-9]{36,}|ghr_[A-Za-z0-9]{76}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}|sk-ant-[A-Za-z0-9_-]{20,}|kmcp_(?:ac|at|rt)_[A-Za-z0-9_-]{20,})"#,
         "[redacted:key]"),
        (#"\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis)://\S+"#, "[redacted:db-url]"),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, "[redacted:ssn]"),
        // Starting only where a run of its characters does: from anywhere in
        // a long run without `@`, it's quadratic (20,000 characters, 4 s).
        (#"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[redacted:email]"),
    ]

    /// `text` scrubbed and cut to `max` UTF-16 code units, or nil if nothing's
    /// left. Cut to four times `max` first, without the word cut through (a
    /// token or address half there), so no rule runs over a long text.
    static func text(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let head = text.prefix(4 * max)
        var out = head.endIndex == text.endIndex ? text
            : String(head).replacingOccurrences(of: #"\S*$"#, with: "", options: .regularExpression)
        for rule in rules {
            out = out.replacingOccurrences(of: rule.pattern, with: rule.template, options: .regularExpression)
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines).cut(max)
        return out.isEmpty ? nil : out
    }
}
