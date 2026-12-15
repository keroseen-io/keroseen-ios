import Foundation

/// What came back from the API, reduced to what the SDK acts on.
enum HTTPResult: Sendable {
    case response(status: Int, retryAfter: String?, body: Data)
    /// No answer: offline, timed out, TLS failure, cancelled.
    case failure(String)
}

enum ConfigFetchResult: Sendable {
    case ok(AppRemoteConfig)
    /// `401`: the key or bundle ID was refused.
    case unauthorized
    case failed(String)
}

/// Talks to keroseen's API. Every request carries the three identity
/// headers; the session is ephemeral (no cookies, no cache) and never
/// follows redirects, so a login page in front of an API (Cloudflare Access
/// on staging, a captive portal) is never mistaken for an answer.
final class APIClient: Sendable {
    static let productionBase = URL(string: "https://api.keroseen.io")!

    let base: URL
    let projectKey: String
    let bundleId: String
    /// `X-Keroseen-SDK`: `SDKInfo.headerValue`, or a binding's (`BindingInfo.header`).
    let sdk: String
    let session: URLSession

    init(base: URL, projectKey: String, bundleId: String, sdk: String = SDKInfo.headerValue, configuration: URLSessionConfiguration = .ephemeral) {
        self.base = base
        self.projectKey = projectKey
        self.bundleId = bundleId
        self.sdk = sdk
        let config = configuration
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 15 * 60
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    func url(_ path: String) -> URL {
        var url = base
        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    func request(_ path: String, method: String) -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.setValue(projectKey, forHTTPHeaderField: "X-Keroseen-Key")
        request.setValue(bundleId, forHTTPHeaderField: "X-Keroseen-Bundle-Id")
        request.setValue(sdk, forHTTPHeaderField: "X-Keroseen-SDK")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// `GET /api/app/config`.
    func fetchConfig() async -> ConfigFetchResult {
        let request = request("api/app/config", method: "GET")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("not HTTP") }
            switch http.statusCode {
            case 200:
                do {
                    return .ok(try WireJSON.decoder().decode(AppRemoteConfig.self, from: data))
                } catch {
                    return .failed("malformed config")
                }
            case 401:
                return .unauthorized
            default:
                return .failed("status \(http.statusCode)")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// `POST /api/app/reports` with a multipart body already written to disk.
    func uploadReport(bodyFile: URL, contentType: String, idempotencyKey: UUID) async -> HTTPResult {
        var request = request("api/app/reports", method: "POST")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        do {
            let (data, response) = try await session.upload(for: request, fromFile: bodyFile)
            guard let http = response as? HTTPURLResponse else { return .failure("not HTTP") }
            return .response(status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: data)
        } catch {
            return .failure((error as NSError).localizedDescription)
        }
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
