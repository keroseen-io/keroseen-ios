import Foundation
import os

enum SDKInfo {
    /// The SDK's version, sent as `X-Keroseen-SDK: ios/<version>` and in
    /// `app_context.sdk_version`.
    static let version = "0.1.0"
    static var headerValue: String { "ios/\(version)" }
}

/// Is this a debug build of the host app? A source package is compiled with
/// the app's configuration, so `DEBUG` here is the app's `DEBUG`.
enum BuildFlags {
    #if DEBUG
    static let isDebug = true
    #else
    static let isDebug = false
    #endif

    #if targetEnvironment(simulator)
    static let isSimulator = true
    #else
    static let isSimulator = false
    #endif
}

/// ISO 8601 with milliseconds and `Z`, as JavaScript's `toISOString()` writes.
enum ISOTime {
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: TimeZone(secondsFromGMT: 0)!)

    // Not inlined: each inlined copy (five callers) costs about 150 bytes.
    @inline(never)
    static func string(_ date: Date) -> String { date.formatted(style) }
}

/// The SDK's own console output: debug builds only, through `os.Logger`,
/// and never the host's stdout or stderr.
enum DebugLog {
    private static let logger = Logger(subsystem: "io.keroseen.sdk", category: "keroseen")
    private static let said = LockedValue(Set<String>())
    /// Set from `Options.debugLogging`; read on any thread.
    private static let enabledFlag = LockedValue(true)

    static func setEnabled(_ enabled: Bool) { enabledFlag.set(enabled) }

    static func info(_ message: @autoclosure () -> String) {
        guard BuildFlags.isDebug, enabledFlag.get() else { return }
        let text = message()
        logger.notice("[keroseen] \(text, privacy: .public)")
    }

    /// Logs a message once per launch (for "going quiet" and the like).
    static func once(_ key: String, _ message: @autoclosure () -> String) {
        guard BuildFlags.isDebug, enabledFlag.get() else { return }
        let first = said.update { $0.insert(key).inserted }
        if first { info(message()) }
    }
}

/// A value behind a lock, for the few bits of state read from any thread
/// (the network helper's switch, the log buffer's settings).
final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock(); defer { lock.unlock() }
        value = newValue
    }

    @discardableResult
    func update<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&value)
    }
}

/// Where the SDK keeps its files: `Application Support/io.keroseen.sdk/`,
/// excluded from backups, readable after first unlock so queued reports can
/// send from the background. Only ever touched off the main thread.
struct SDKPaths: Sendable {
    let root: URL

    var configCache: URL { root.appendingPathComponent("config.json") }
    var logFile: URL { root.appendingPathComponent("logs.jsonl") }
    var guestToken: String { root.appendingPathComponent("guest_token").path }
    var queue: URL { root.appendingPathComponent("queue", isDirectory: true) }
    var drafts: URL { root.appendingPathComponent("drafts", isDirectory: true) }

    static func standard() throws -> SDKPaths {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return SDKPaths(root: base.appendingPathComponent("io.keroseen.sdk", isDirectory: true))
    }

    /// Creates the folders if needed. Safe to call more than once.
    func prepare() throws {
        let fm = FileManager.default
        let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        for dir in [root, queue, drafts] where !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attributes)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var rootURL = root
        try rootURL.setResourceValues(values)
    }
}

extension Data {
    /// Atomic write with the SDK's file protection.
    func writeProtected(to url: URL) throws {
        try write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
