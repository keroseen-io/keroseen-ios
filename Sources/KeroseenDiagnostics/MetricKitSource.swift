import Foundation
import KeroseenDiagnosticsShim
import MetricKit

/// Crash and hang reports from Apple's MetricKit (docs/crash-reports.md § 1 in
/// the keroseen repo): made by the system outside the app's process and
/// handed to it at a later launch, so the library installs no crash or signal
/// handler and works beside Crashlytics' and Sentry's. A subscriber to
/// `MXMetricManager` from `start` to `stop` (the library starts it on iOS 16.1
/// or later only). Each payload goes to the library with its times and hang
/// durations; the library reads its `dictionaryRepresentation()` only if those
/// times say it can hold a report from while it was collecting, through the
/// shim's catch (`DiagnosticPayload.dictionary(of:)`), and reduces it.
///
/// Only this file and the shim (`KeroseenDiagnosticsShim`, whose header
/// imports MetricKit) use MetricKit, so only an app with the library links it.
/// Nothing here runs on the main thread: `start` and `stop` on the library's
/// queue, `didReceive` on MetricKit's.
final class MetricKitSource: NSObject, MXMetricManagerSubscriber, DiagnosticSource, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: (@Sendable (DiagnosticPayload) -> Void)?
    #if DEBUG
    /// The library's log, which follows the app's choice; debug builds only.
    var log: (String) -> Void = { _ in }
    #endif

    func start(deliver: @escaping @Sendable (DiagnosticPayload) -> Void) {
        lock.lock()
        self.deliver = deliver
        lock.unlock()
        MXMetricManager.shared.add(self)
        // What MetricKit handed over while nothing of the library's subscribed
        // (earlier this launch, or a launch that didn't subscribe), oldest
        // first, through the shim's catch: the library keeps those from while
        // it was collecting, and each report once.
        var thrown: NSString?
        let past = KeroseenPastDiagnosticPayloads(&thrown) ?? []
        #if DEBUG
        if let thrown { log("MetricKit couldn't list its past payloads (\(thrown)).") }
        #endif
        hand(past, past: true)
    }

    func stop() {
        lock.lock()
        deliver = nil
        lock.unlock()
        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        hand(payloads, past: false)
    }

    /// `past`: from `pastDiagnosticPayloads`, not delivered as it came.
    private func hand(_ payloads: [MXDiagnosticPayload], past: Bool) {
        lock.lock()
        let deliver = self.deliver
        lock.unlock()
        guard let deliver else { return }
        for payload in payloads {
            let hangs = payload.hangDiagnostics?.map { $0.hangDuration.converted(to: .milliseconds).value } ?? []
            deliver(DiagnosticPayload(begin: payload.timeStampBegin, end: payload.timeStampEnd, hangs: hangs, past: past) {
                try DiagnosticPayload.dictionary(of: payload)
            })
        }
    }
}
