import Foundation

/// The network calls a report carries: the most recent, metadata only
/// unless the project turns bodies on. Read and written from any thread.
final class NetworkLog: @unchecked Sendable {
    struct Settings: Equatable, Sendable {
        /// Off until `start()`, and while the SDK is quiet: the helper then
        /// steps aside entirely (`canInit` says no).
        var recording = false
        var bodies = false
        /// The project's settings are known: its answer, now or saved. Until
        /// then calls are kept whatever `recording` says (`record(_:)`): the
        /// helper's only while it's recording, a binding's from the start.
        /// (Beside the other flags, which keeps the type's layout as it was.)
        var known = false
        var maxBodyBytes = 4096
        var maxCalls = 50
    }

    static let shared = NetworkLog()

    private let lock = NSLock()
    private var current = Settings()
    private var entries: [NetworkRequest] = []

    /// When the settings are first known and keroseen is off for the project,
    /// the calls kept until then (a binding's, and the helper's while the
    /// defaults stood in) are dropped.
    var settings: Settings {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set {
            lock.lock()
            if newValue.known, !newValue.recording, !current.known { entries = [] }
            current = newValue
            lock.unlock()
        }
    }

    /// The helper's call or a binding's (`Keroseen.recordNetworkCall`): kept
    /// while recording, and until the settings are known, checked here so
    /// none lands after the first answer that says keroseen is off. The
    /// most recent `maxCalls`.
    func record(_ entry: NetworkRequest) {
        lock.lock()
        if current.recording || !current.known {
            entries.append(entry)
            let excess = entries.count - current.maxCalls
            if excess > 0 { entries.removeFirst(excess) }
        }
        lock.unlock()
    }

    func snapshot() -> [NetworkRequest] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    func clear() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }
}

/// What's kept of a call, and what never is.
enum NetworkRedaction {
    /// `scheme://host[:port]/path`. The query string, fragment, any
    /// user:password and any `;name=value` path parameters (`;jsessionid=…`)
    /// are dropped: tokens often travel in them. As keroseen-android's.
    static func sanitizedURL(_ url: URL?) -> String {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return replace(components.string ?? "", #";[^/]*"#, "")
    }

    /// A binding's address (`Keroseen.recordNetworkCall`), trimmed, and kept
    /// as `sanitizedURL(_:)` keeps a `URLSession` call's: nil unless it's
    /// http or https, as the helper steps aside for any other scheme (checked
    /// first, so a long `data:` address costs nothing), or `URL` can't read
    /// it. The query, fragment, user name and password come off before it's
    /// parsed, so one `URL` would misread loses them too.
    static func bindingURL(_ text: String) -> String? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = address.prefix(8).lowercased()
        guard scheme.hasPrefix("http://") || scheme.hasPrefix("https://") else { return nil }
        let kept = sanitizedURL(URL(string: replace(replace(address, #"(?s)[?#].*"#, ""), #"^([^:/]+://)[^/]*@"#, "$1")))
        return replace(kept, #"^(?i)https?://[^/]+"#, "") == kept ? nil : kept
    }

    /// A binding's error, for `error_message`: on one line, without any query
    /// string or fragment (an address's, or a bare path's: "redirect to
    /// /verify?code=771204 failed"), an address's user name and password, or
    /// an email address, as keroseen-android's `errorText`. Nil if nothing's
    /// left. (The helper's is the system's `localizedDescription`.) Cut to
    /// four times the limit first, without the word cut through, so no
    /// pattern runs over a long text; the email pattern starts only where a
    /// run of its characters does, or a long run without `@` is quadratic.
    static func errorText(_ text: String) -> String? {
        let head = text.prefix(4 * WireLimits.errorMessage)
        var t = replace(head.endIndex == text.endIndex ? text : replace(String(head), #"\S*$"#, ""), #"\s+"#, " ")
        t = replace(t, #"(?<=\S)[?#][^\s"'<>]*"#, "")
        t = replace(t, #"(?<=://)[^\s/"'<>]*@"#, "")
        t = replace(t, #"(?<![A-Za-z0-9._%+'-])[A-Za-z0-9._%+'-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[email]")
        t = String(t.trimmingCharacters(in: .whitespaces).prefix(WireLimits.errorMessage))
        return t.isEmpty ? nil : t
    }

    /// `text` with the pattern's matches replaced. Not inlined: each inlined
    /// `replacingOccurrences` costs about 190 bytes of code, this call 20.
    @inline(never)
    private static func replace(_ text: String, _ pattern: String, _ with: String) -> String {
        text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }

    private static let sensitiveKeyParts = [
        "password", "passwd", "secret", "token", "authorization", "auth", "cookie", "session",
        "apikey", "api_key", "card", "cvc", "cvv", "pin", "otp", "ssn", "iban", "account_number",
    ]

    static func isSensitiveKey(_ key: String) -> Bool {
        let k = key.lowercased()
        return sensitiveKeyParts.contains { k.contains($0) }
    }

    static func isTextual(_ contentType: String?) -> Bool {
        guard let type = contentType?.lowercased() else { return false }
        return type.hasPrefix("text/") || type.contains("json") || type.contains("xml")
            || type.contains("x-www-form-urlencoded") || type.contains("graphql")
    }

    /// A binding's body, as `body(_:contentType:cap:complete:)` keeps one.
    /// Not inlined: its two callers would each have a copy.
    @inline(never)
    static func body(_ body: Keroseen.NetworkBody?, cap: Int) -> String? {
        guard let body else { return nil }
        return self.body(body.data, contentType: body.contentType, cap: cap, complete: body.complete)
    }

    /// A body as it may be sent: textual only, sensitive keys replaced, and
    /// nothing at all if it was cut short (a truncated body can't be
    /// redacted reliably, so it fails closed).
    static func body(_ data: Data?, contentType: String?, cap: Int, complete: Bool) -> String? {
        guard let data, !data.isEmpty, cap > 0 else { return nil }
        guard isTextual(contentType) else { return "[\(data.count) bytes, \(contentType ?? "unknown type"), not kept]" }
        guard complete, data.count <= cap else { return "[over \(cap) bytes, not kept]" }
        let type = contentType?.lowercased() ?? ""
        if type.contains("json"), let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            let clean = redact(object)
            if let out = try? JSONSerialization.data(withJSONObject: clean, options: [.fragmentsAllowed, .sortedKeys]) {
                return String(data: out, encoding: .utf8)
            }
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        if type.contains("x-www-form-urlencoded") { return redactForm(text) }
        return text
    }

    static func redact(_ object: Any) -> Any {
        if let dict = object as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, value) in dict {
                out[key] = isSensitiveKey(key) ? "[redacted]" : redact(value)
            }
            return out
        }
        if let array = object as? [Any] { return array.map(redact) }
        return object
    }

    static func redactForm(_ text: String) -> String {
        text.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first else { return String(pair) }
            let name = String(key).removingPercentEncoding ?? String(key)
            return isSensitiveKey(name) ? "\(key)=[redacted]" : String(pair)
        }.joined(separator: "&")
    }
}

/// The `URLSession` helper. `Keroseen.instrument(_:)` puts it first in a
/// configuration's `protocolClasses`, and tags the configuration with an
/// internal header naming its own forwarding session (a copy of that
/// configuration, minus the helper). Each request is forwarded through its
/// configuration's session with the tag removed, so it reaches the server
/// exactly as before, with the same timeouts, cookies, cache and TLS
/// policy. Responses, data, redirects and authentication challenges go
/// straight back, so certificate pinning and client certificates still
/// reach your delegate.
///
/// While keroseen is on it records method, address, status and timing.
/// Headers are never recorded, so `Authorization` and `Cookie` can't be.
final class KeroseenURLProtocol: URLProtocol, @unchecked Sendable {
    static let handledKey = "io.keroseen.forwarded"
    /// Names the forwarding session; removed before the request is sent.
    static let tokenHeader = "X-Keroseen-Forward"

    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              URLProtocol.property(forKey: handledKey, in: request) == nil else { return false }
        guard let token = request.value(forHTTPHeaderField: tokenHeader), ForwardingSessions.shared.knows(token) else {
            if request.value(forHTTPHeaderField: tokenHeader) == nil {
                DebugLog.once("instrument-headers", "A session instrumented with Keroseen.instrument(_:) lost its tag: set httpAdditionalHeaders before calling instrument, not after. Its calls aren't recorded.")
            }
            return false
        }
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let state = NSLock()
    private var innerTask: URLSessionDataTask?
    private var stopped = false
    private var redirected = false
    private var finished = false
    private var clientThread: Thread?
    private var runLoopModes: [String] = [RunLoop.Mode.default.rawValue]
    private var startedAt = Date()
    private var startedUptime: TimeInterval = 0
    private var settings = NetworkLog.Settings()
    private var requestBody: Data?
    private var requestBodyComplete = true
    private var responseBody = Data()
    private var responseBodyComplete = true
    private var response: URLResponse?

    override func startLoading() {
        clientThread = Thread.current
        if let mode = RunLoop.current.currentMode, mode != .default {
            runLoopModes.append(mode.rawValue)
        }
        settings = NetworkLog.shared.settings
        startedAt = Date()
        startedUptime = ProcessInfo.processInfo.systemUptime

        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest,
              let token = request.value(forHTTPHeaderField: Self.tokenHeader) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        mutable.setValue(nil, forHTTPHeaderField: Self.tokenHeader)
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
        if settings.recording, settings.bodies { captureRequestBody(mutable) }
        let task = ForwardingSessions.shared.makeTask(mutable as URLRequest, token: token, for: self)
        state.lock()
        innerTask = task
        let cancelled = stopped
        state.unlock()
        if cancelled { task?.cancel() } else { task?.resume() }
        if task == nil { client?.urlProtocol(self, didFailWithError: URLError(.unknown)) }
    }

    override func stopLoading() {
        state.lock()
        stopped = true
        let task = innerTask
        state.unlock()
        task?.cancel()
    }

    /// True once the client mustn't hear from this protocol again.
    private var isDone: Bool {
        state.lock(); defer { state.unlock() }
        return stopped || redirected || finished
    }

    /// Bodies are opt-in. With them on, a streamed body is read so it can be
    /// both kept and forwarded, but only when it's declared small.
    private func captureRequestBody(_ request: NSMutableURLRequest) {
        if let body = request.httpBody {
            requestBody = body
            return
        }
        guard let stream = request.httpBodyStream else { return }
        let declared = request.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init) ?? -1
        guard declared >= 0, declared <= 1_048_576 else {
            requestBodyComplete = false
            return
        }
        var data = Data()
        stream.open()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        stream.close()
        request.httpBodyStream = nil
        request.httpBody = data
        requestBody = data
    }

    // MARK: From the inner session (on its delegate queue)

    func received(_ response: URLResponse) {
        guard !isDone else { return }
        self.response = response
        onClient { $0.client?.urlProtocol($0, didReceive: response, cacheStoragePolicy: .notAllowed) }
    }

    func received(_ data: Data) {
        guard !isDone else { return }
        if settings.bodies, responseBodyComplete {
            let room = settings.maxBodyBytes + 1 - responseBody.count
            if room > 0 { responseBody.append(data.prefix(room)) }
            if responseBody.count > settings.maxBodyBytes { responseBodyComplete = false }
        }
        onClient { $0.client?.urlProtocol($0, didLoad: data) }
    }

    func redirect(_ response: HTTPURLResponse, to newRequest: URLRequest) {
        guard !isDone else { return }
        record(status: response.statusCode, error: nil)
        let next = ((newRequest as NSURLRequest).mutableCopy() as? NSMutableURLRequest) ?? NSMutableURLRequest(url: newRequest.url ?? URL(string: "about:blank")!)
        URLProtocol.removeProperty(forKey: Self.handledKey, in: next)
        // Keep the tag, so the redirected request is forwarded the same way.
        if let token = request.value(forHTTPHeaderField: Self.tokenHeader) { next.setValue(token, forHTTPHeaderField: Self.tokenHeader) }
        state.lock()
        redirected = true
        let task = innerTask
        state.unlock()
        onClient { proto in
            proto.client?.urlProtocol(proto, wasRedirectedTo: next as URLRequest, redirectResponse: response)
            proto.client?.urlProtocol(proto, didFailWithError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        task?.cancel()
    }

    func challenge(_ challenge: URLAuthenticationChallenge, completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard !isDone else {
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        let sender = ChallengeSender(completion)
        let forwarded = URLAuthenticationChallenge(authenticationChallenge: challenge, sender: sender)
        onClient { $0.client?.urlProtocol($0, didReceive: forwarded) }
    }

    func completed(_ error: Error?) {
        state.lock()
        let skip = redirected || finished || stopped
        finished = true
        state.unlock()
        guard !skip else { return }
        let status = (response as? HTTPURLResponse)?.statusCode
        record(status: error == nil ? status : nil, error: error)
        onClient { proto in
            if let error {
                proto.client?.urlProtocol(proto, didFailWithError: error)
            } else {
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }
    }

    private func record(status: Int?, error: Error?) {
        guard settings.recording, NetworkLog.shared.settings.recording else { return }
        let duration = max(0, ProcessInfo.processInfo.systemUptime - startedUptime)
        var entry = NetworkRequest(
            url: NetworkRedaction.sanitizedURL(request.url),
            method: (request.httpMethod ?? "GET").uppercased(),
            status: status,
            durationMs: Int((duration * 1000).rounded()),
            ok: status.map { (200...299).contains($0) } ?? false,
            errorMessage: error.map { ($0 as NSError).localizedDescription },
            timestamp: ISOTime.string(startedAt)
        )
        if settings.bodies {
            entry.requestBody = NetworkRedaction.body(requestBody, contentType: request.value(forHTTPHeaderField: "Content-Type"),
                                                      cap: settings.maxBodyBytes, complete: requestBodyComplete)
            entry.responseBody = NetworkRedaction.body(responseBody, contentType: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                                                       cap: settings.maxBodyBytes, complete: responseBodyComplete)
        }
        NetworkLog.shared.record(entry)
    }

    // MARK: Client thread

    /// URL loading expects its client to be called on the thread (and run
    /// loop modes) that called `startLoading`, and never after `stopLoading`.
    private func onClient(_ body: @escaping (KeroseenURLProtocol) -> Void) {
        let run: (KeroseenURLProtocol) -> Void = { proto in
            proto.state.lock()
            let stopped = proto.stopped
            proto.state.unlock()
            if !stopped { body(proto) }
        }
        guard let thread = clientThread, thread != Thread.current else {
            run(self)
            return
        }
        let box = BlockBox { [self] in run(self) }
        perform(#selector(runBox(_:)), on: thread, with: box, waitUntilDone: false, modes: runLoopModes)
    }

    @objc private func runBox(_ box: BlockBox) { box.block() }
}

private final class BlockBox: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}

/// Answers a forwarded challenge back to the inner session, once.
private final class ChallengeSender: NSObject, URLAuthenticationChallengeSender, @unchecked Sendable {
    private let lock = NSLock()
    private var completion: ((URLSession.AuthChallengeDisposition, URLCredential?) -> Void)?

    init(_ completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        self.completion = completion
    }

    private func finish(_ disposition: URLSession.AuthChallengeDisposition, _ credential: URLCredential?) {
        lock.lock()
        let c = completion
        completion = nil
        lock.unlock()
        c?(disposition, credential)
    }

    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) { finish(.useCredential, credential) }
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) { finish(.useCredential, nil) }
    func cancel(_ challenge: URLAuthenticationChallenge) { finish(.cancelAuthenticationChallenge, nil) }
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) { finish(.performDefaultHandling, nil) }
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) { finish(.rejectProtectionSpace, nil) }
}

/// One forwarding session per instrumented configuration, each a copy of
/// that configuration as it was when `Keroseen.instrument(_:)` was called,
/// minus the helper. Created on first use.
final class ForwardingSessions: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = ForwardingSessions()

    private let lock = NSLock()
    private var configurations: [String: URLSessionConfiguration] = [:]
    private var sessions: [String: URLSession] = [:]
    private var handlers: [ObjectIdentifier: KeroseenURLProtocol] = [:]
    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.name = "io.keroseen.forwarding"
        return q
    }()

    /// Keeps a copy of `configuration` (before the helper is added to it)
    /// and returns its tag.
    func register(_ configuration: URLSessionConfiguration) -> String? {
        guard let copy = configuration.copy() as? URLSessionConfiguration else { return nil }
        copy.protocolClasses = (copy.protocolClasses ?? []).filter { $0 != KeroseenURLProtocol.self }
        if var headers = copy.httpAdditionalHeaders {
            headers.removeValue(forKey: KeroseenURLProtocol.tokenHeader)
            copy.httpAdditionalHeaders = headers
        }
        let token = UUID().uuidString.lowercased()
        lock.lock()
        configurations[token] = copy
        lock.unlock()
        return token
    }

    func knows(_ token: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return configurations[token] != nil
    }

    /// A task (not yet resumed) on the token's session.
    func makeTask(_ request: URLRequest, token: String, for proto: KeroseenURLProtocol) -> URLSessionDataTask? {
        lock.lock()
        defer { lock.unlock() }
        let session: URLSession
        if let existing = sessions[token] {
            session = existing
        } else if let configuration = configurations[token] {
            session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
            sessions[token] = session
        } else {
            return nil
        }
        let task = session.dataTask(with: request)
        handlers[ObjectIdentifier(task)] = proto
        return task
    }

    private func handler(_ task: URLSessionTask, remove: Bool = false) -> KeroseenURLProtocol? {
        lock.lock(); defer { lock.unlock() }
        let key = ObjectIdentifier(task)
        return remove ? handlers.removeValue(forKey: key) : handlers[key]
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        handler(dataTask)?.received(response)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(dataTask)?.received(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        handler(task)?.redirect(response, to: request)
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let proto = handler(task) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        proto.challenge(challenge, completion: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse, completionHandler: @escaping (CachedURLResponse?) -> Void) {
        completionHandler(proposedResponse)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        handler(task, remove: true)?.completed(error)
    }
}
