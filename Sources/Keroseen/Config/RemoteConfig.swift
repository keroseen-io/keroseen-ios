import Foundation

/// The last answer from `GET /api/app/config`, kept on disk.
struct CachedConfig: Codable, Equatable, Sendable {
    var fetchedAt: Date
    /// Quiet: the API refused the key or bundle ID (`401`), or the project is
    /// paused or off (`enabled: false`). `refused` says which.
    var quiet: Bool
    var config: AppRemoteConfig?
    /// Quiet because the key or bundle ID was refused (`401`, from the config
    /// or a report), not because the project is paused or off. A fix for
    /// that is made in the app, which is then reopened, so the next launch
    /// asks again. Nil in a cache written before it was kept: not refused.
    var refused: Bool?
}

/// What the SDK runs with.
enum ConfigState: Equatable, Sendable {
    case active(AppRemoteConfig)
    case quiet

    var isQuiet: Bool { self == .quiet }
    var config: AppRemoteConfig? {
        if case let .active(config) = self { return config }
        return nil
    }
}

/// The contract's caching rules, as pure functions:
/// - the answer is cached for an hour;
/// - if the call fails, the cached copy (of any age) is used, else
///   `DEFAULT_APP_CONFIG`;
/// - on `401` or `enabled: false` the SDK goes quiet, and stays quiet for
///   the hour within a run. A paused or switched-off project stays quiet for
///   the hour across launches too, rather than asking at every one; a
///   refused key or bundle ID is asked about again at the next launch, since
///   its fix (the app's key, the project's bundle IDs) comes with one.
enum ConfigRules {
    static let maxAge: TimeInterval = 60 * 60

    /// At start: what to run with until the API answers, and whether to ask.
    static func initial(cache: CachedConfig?, now: Date) -> (state: ConfigState, shouldFetch: Bool) {
        guard let cache else { return (.active(.fallback), true) }
        let fresh = now.timeIntervalSince(cache.fetchedAt) < maxAge && now >= cache.fetchedAt && cache.refused != true
        return (state(from: cache), !fresh)
    }

    /// After asking: what to run with, and what to cache (nil: keep the cache).
    static func afterFetch(_ result: ConfigFetchResult, cache: CachedConfig?, now: Date) -> (state: ConfigState, cache: CachedConfig?) {
        switch result {
        case let .ok(config):
            let entry = CachedConfig(fetchedAt: now, quiet: !config.isOn, config: config)
            return (state(from: entry), entry)
        case .unauthorized:
            return (.quiet, CachedConfig(fetchedAt: now, quiet: true, config: cache?.config, refused: true))
        case .failed:
            if let cache { return (state(from: cache), nil) }
            return (.active(.fallback), nil)
        }
    }

    static func state(from cache: CachedConfig) -> ConfigState {
        if cache.quiet { return .quiet }
        guard let config = cache.config else { return .active(.fallback) }
        return config.isOn ? .active(config) : .quiet
    }
}

/// Reads and writes the cache file. Off the main thread only.
struct ConfigCacheFile: Sendable {
    let url: URL
    /// The project and API it's for. Another's masking rules never apply, and
    /// a wrong key that went quiet doesn't silence the corrected one.
    let owner: String

    init(url: URL, projectKey: String, apiBase: URL) {
        self.url = url
        owner = "\(apiBase.absoluteString) \(projectKey)"
    }

    private struct Stored: Codable {
        var owner: String
        var cache: CachedConfig
    }

    // Neither is inlined: each is used from more than one place, and each
    // inlined copy of the decoding or encoding costs binary.
    @inline(never)
    func load() -> CachedConfig? {
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.owner == owner else { return nil }
        return stored.cache
    }

    @inline(never)
    func save(_ cache: CachedConfig) {
        guard let data = try? JSONEncoder().encode(Stored(owner: owner, cache: cache)) else { return }
        try? data.writeProtected(to: url)
    }
}
