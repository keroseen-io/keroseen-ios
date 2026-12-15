import Foundation

/// keroseen's crash reports and handled errors, for the project's Errors tab:
/// a separate library in the keroseen package, so an app that doesn't add it
/// links, collects and declares nothing new.
///
/// ```swift
/// import Keroseen
/// import KeroseenDiagnostics
///
/// Keroseen.start(projectKey: "YOUR_PROJECT_KEY")
/// KeroseenDiagnostics.start(requireConsent: true) // or false: your app says which
///
/// do { try checkout() } catch {
///     KeroseenDiagnostics.record(error, context: "Checkout")
/// }
/// ```
///
/// Nothing is collected unless the project turns it on in keroseen (Settings
/// › iOS app › Crash reports, an admin's switch, off by default), and only the
/// kinds it turns on. When it turns them off, or pauses reporting, the
/// library deletes what it had waiting and sends nothing more.
///
/// Every call is safe from any thread, and none blocks: the work happens on
/// a utility queue of the library's own.
public enum KeroseenDiagnostics {
    /// Starts the library: call it once, before or after
    /// `Keroseen.start(projectKey:)`, and before your first `record` (an
    /// error recorded before it isn't kept). It waits for keroseen's settings
    /// on a utility queue; nothing runs on the main thread but reading them.
    ///
    /// With crash or hang reports on for the project, on iOS 16.1 or later, it
    /// subscribes to Apple's MetricKit, which hands the app each crash and hang
    /// at its next launch; the library sends those from while it was
    /// collecting them. It installs no crash or signal handler.
    ///
    /// - Parameter requireConsent: true when your app asks its users first:
    ///   nothing is recorded or sent until you call
    ///   `setCollectionAllowed(true)`, which is remembered across launches.
    ///   false: it collects what the project turns on, until you call
    ///   `setCollectionAllowed(false)`. There's no default, so each app
    ///   decides: one with users in the EU should pass true. If `start` is
    ///   called again, consent is required if any call asks for it.
    public static func start(requireConsent: Bool) {
        Diagnostics.shared.start(requireConsent: requireConsent)
    }

    /// Records a handled error, for the project's Errors tab (grouped there
    /// by its domain, code and where it was recorded; nothing on the board):
    /// the error's domain and code, its `localizedDescription` with emails,
    /// tokens, keys and addresses' query strings taken out, `context`, the
    /// screen your app named last (`.keroseenScreen`, `Keroseen.trackScreen`;
    /// never a view controller's title), and this thread's call stack as
    /// addresses. Never the error's `userInfo`.
    ///
    /// At most 20 a launch, and the same error from the same place again
    /// within a minute isn't kept. Sent within seconds; offline, it waits on
    /// disk (50 at most, for 7 days).
    ///
    /// - Parameters:
    ///   - error: What your code caught.
    ///   - context: What the app was doing ("Checkout"), up to 200
    ///     characters. Don't put personal data in it.
    @inline(never) // so the stack's first frame is this one, which is left out
    public static func record(_ error: Error, context: String? = nil) {
        let addresses = Thread.callStackReturnAddresses
        let ns = error as NSError
        Diagnostics.shared.record(Recorded(domain: ns.domain, code: ns.code, description: error.localizedDescription, context: context,
                                           addresses: addresses.dropFirst().map(\.uintValue), at: Date()))
    }

    /// Your app's own switch for its users, remembered across launches: false
    /// stops collecting, deletes what was waiting, and sends nothing until it's
    /// true again. With `start(requireConsent: true)`, nothing is collected
    /// until it's true.
    public static func setCollectionAllowed(_ allowed: Bool) {
        Diagnostics.shared.setAllowed(allowed)
    }
}
