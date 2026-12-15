import Foundation

/// The reporter, as `Keroseen.identify(email:name:)` set them. Kept in
/// memory only: the app calls `identify` again after each launch (once the
/// user has signed in), and nothing personal waits on disk.
final class IdentityStore: @unchecked Sendable {
    struct Reporter: Equatable, Sendable {
        var email: String?
        var name: String?
    }

    static let shared = IdentityStore()
    private let value = LockedValue(Reporter())

    var current: Reporter { value.get() }

    func set(email: String?, name: String?) {
        func clean(_ s: String?, _ limit: Int) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.prefix(limit))
        }
        value.set(Reporter(email: clean(email, 254), name: clean(name, 120)))
    }
}

/// The reporter's random on-device id (`guest_token`), so they can follow
/// their reports and the API can limit how many one reporter sends. Kept in
/// the app's own container, as keroseen-android does: a file in the SDK's
/// folder (excluded from backups, readable after first unlock). It goes when
/// the app is deleted, and no other app or extension can read it. Made at the
/// first report; read when a report is made, off the main thread.
enum GuestToken {
    /// So two first reports at once get the same id.
    private static let lock = NSLock()

    static func get(_ path: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        do {
            // Latin-1 decodes any bytes: what isn't an id is made again.
            let token = try String(contentsOfFile: path, encoding: .isoLatin1)
            if UUID(uuidString: token) != nil { return token }
        } catch {
            // Only a missing file gets an id: one that can't be read (the app
            // launched before the first unlock) holds one already.
            guard (error as NSError).code == NSFileReadNoSuchFileError else { return nil }
        }
        let token = UUID().uuidString.lowercased()
        do { try Data(token.utf8).writeProtected(to: URL(fileURLWithPath: path)) } catch { return nil }
        return token
    }
}
