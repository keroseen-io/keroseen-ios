import Foundation

/// The API's limits on `data` (`packages/api/src/contracts/app.ts`). The API
/// is strict: a field over its limit, or an unknown key, is a 400 and the
/// report is dropped. So every report is fitted to these limits before it's
/// queued, in one place (`AppReportInput.fitted()`), rather than trusting
/// each collector.
enum WireLimits {
    static let comment = 2000
    static let screenName = 200
    static let screenTitle = 200
    static let authorName = 200
    static let authorEmail = 320
    static let guestToken = 128
    static let trailSteps = 100
    static let stepText = 500
    static let url = 2000
    static let networkCalls = 200
    static let method = 16
    static let errorMessage = 1000
    static let networkBody = 4096
    static let logLines = 200
    static let logMessage = 2000
    static let timestamp = 64
    static let recordingSeconds = Double(AppRemoteConfig.maxRecordingSecondsCap + 10)
    static let voiceSeconds = 600.0
    /// The `data` part, in bytes (the API counts characters; bytes are stricter).
    static let dataBytes = 1024 * 1024

    // AppContext
    static let bundleId = 155
    static let appName = 200
    static let version = 64
    static let deviceModel = 100
    static let osText = 32
    static let locale = 35
    static let sdkVersion = 32
    static let screenPoints = 100_000.0

    /// zod's `z.email()` pattern (zod 4), which the API uses for `author_email`.
    static let emailPattern = #"^(?:[A-Za-z0-9_'+\-]+\.)*[A-Za-z0-9_'+\-]*[A-Za-z0-9_+-]@(?:[A-Za-z0-9][A-Za-z0-9\-]*\.)+[A-Za-z]{2,}$"#

    /// What the API's `stripHtml` does to `comment` and `screen_name`
    /// (`/<[^>]*>/g` removed), done first so the emptiness checks agree.
    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
    }

    static func isEmail(_ s: String) -> Bool {
        s.count <= authorEmail && s.range(of: emailPattern, options: .regularExpression) != nil
    }
}

private extension String {
    /// At most `n` characters (the API counts UTF-16 code units, as
    /// JavaScript does, so that's what's counted here).
    func cut(_ n: Int) -> String {
        guard utf16.count > n else { return self }
        var out = ""
        var count = 0
        for ch in self {
            let w = String(ch).utf16.count
            if count + w > n { break }
            out.append(ch)
            count += w
        }
        return out
    }
}

extension AppContext {
    func fitted() -> AppContext {
        var c = self
        c.bundleId = bundleId.cut(WireLimits.bundleId)
        c.appName = appName?.cut(WireLimits.appName)
        c.appVersion = appVersion.cut(WireLimits.version)
        c.appBuild = appBuild.cut(WireLimits.version)
        c.deviceModel = deviceModel.cut(WireLimits.deviceModel)
        c.osName = osName.cut(WireLimits.osText)
        c.osVersion = osVersion.cut(WireLimits.osText)
        c.locale = locale.map { $0.cut(WireLimits.locale) }
        c.screenWidth = min(max(screenWidth.isFinite ? screenWidth : 0, 0), WireLimits.screenPoints)
        c.screenHeight = min(max(screenHeight.isFinite ? screenHeight : 0, 0), WireLimits.screenPoints)
        c.screenScale = screenScale.isFinite && screenScale > 0 ? min(screenScale, 10) : 1
        c.batteryLevel = batteryLevel.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        c.memoryFreeMb = memoryFreeMb.map { max($0, 0) }
        c.diskFreeMb = diskFreeMb.map { max($0, 0) }
        c.sdkVersion = sdkVersion.cut(WireLimits.sdkVersion)
        // `framework` is fitted where it's made (BindingInfo.wire).
        return c
    }
}

extension ReproStep {
    func fitted() -> ReproStep {
        ReproStep(type: type, description: description.cut(WireLimits.stepText), target: target?.cut(WireLimits.stepText),
                  url: url.cut(WireLimits.url), timestamp: timestamp.cut(WireLimits.timestamp))
    }
}

extension NetworkRequest {
    func fitted() -> NetworkRequest {
        var n = self
        n.url = url.cut(WireLimits.url)
        n.method = method.cut(WireLimits.method)
        n.status = status.flatMap { (0...999).contains($0) ? $0 : nil }
        n.durationMs = max(durationMs, 0)
        n.errorMessage = errorMessage?.cut(WireLimits.errorMessage)
        n.requestBody = requestBody?.cut(WireLimits.networkBody)
        n.responseBody = responseBody?.cut(WireLimits.networkBody)
        n.timestamp = timestamp.cut(WireLimits.timestamp)
        return n
    }
}

extension AppReportInput {
    /// The report cut to the API's limits: long text shortened, the most
    /// recent steps, calls and lines kept, an email that the API wouldn't
    /// take left out, and the whole `data` part under 1 MB.
    func fitted() -> AppReportInput {
        var r = self
        r.comment = WireLimits.stripTags(comment).cut(WireLimits.comment)
        let name = WireLimits.stripTags(screenName).trimmingCharacters(in: .whitespacesAndNewlines).cut(WireLimits.screenName)
        r.screenName = name.isEmpty ? "Unnamed screen" : name
        r.screenTitle = screenTitle?.cut(WireLimits.screenTitle)
        r.authorName = authorName?.cut(WireLimits.authorName)
        if let email = authorEmail, !WireLimits.isEmail(email) {
            DebugLog.once("bad-email", "Keroseen.identify(email:) was given something that isn't an email address, so reports leave it out.")
            r.authorEmail = nil
        }
        r.guestToken = guestToken.flatMap { $0.isEmpty ? nil : $0.cut(WireLimits.guestToken) }
        r.appContext = appContext.fitted()
        r.screenTrail = screenTrail.map { Array($0.suffix(WireLimits.trailSteps)).map { $0.fitted() } }
        r.networkLog = networkLog.map { Array($0.suffix(WireLimits.networkCalls)).map { $0.fitted() } }
        r.appLogs = appLogs.map { lines in
            Array(lines.suffix(WireLimits.logLines)).map {
                AppLogLine(level: $0.level, message: $0.message.cut(WireLimits.logMessage), timestamp: $0.timestamp.cut(WireLimits.timestamp))
            }
        }
        r.recordingSeconds = recordingSeconds.map { min(max($0, 0), WireLimits.recordingSeconds) }
        r.voiceSeconds = voiceSeconds.map { min(max($0, 0), WireLimits.voiceSeconds) }

        // Keep the data part under 1 MB: halve the longest list until it fits.
        while let size = try? WireJSON.encoder().encode(r).count, size > WireLimits.dataBytes {
            let lists = [(r.networkLog?.count ?? 0, 0), (r.appLogs?.count ?? 0, 1), (r.screenTrail?.count ?? 0, 2)]
            guard let longest = lists.max(by: { $0.0 < $1.0 }), longest.0 > 0 else { break }
            switch longest.1 {
            case 0: r.networkLog = Array(r.networkLog!.suffix(longest.0 / 2))
            case 1: r.appLogs = Array(r.appLogs!.suffix(longest.0 / 2))
            default: r.screenTrail = Array(r.screenTrail!.suffix(longest.0 / 2))
            }
        }
        return r
    }
}
