import Foundation

/// The SDK's strings, from `Resources/en.lproj/Localizable.strings` (and
/// `.stringsdict` for counts) in the package's own bundle.
enum L10n {
    /// Not inlined: it's called from over a hundred places, and each inlined
    /// copy (the bundle's lazy load and the lookup's arguments) costs binary.
    @inline(never)
    static func string(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .module, value: key, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: arguments)
    }

    /// "4 screens", "1 tap".
    static func count(_ key: String, _ n: Int) -> String {
        String.localizedStringWithFormat(string(key), n)
    }

    /// "3 minutes", "45 seconds".
    static func span(seconds: Int) -> String {
        seconds >= 60 && seconds % 60 == 0 ? count("count.minutes", seconds / 60) : count("count.seconds", seconds)
    }
}
