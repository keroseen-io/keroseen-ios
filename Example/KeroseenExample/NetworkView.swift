import Keroseen
import SwiftUI

/// The app's API client, with keroseen's network helper on its session:
/// each call's method, address (no query string), status and timing goes
/// with a report. Headers such as Authorization are never recorded.
enum ExampleAPI {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        Keroseen.instrument(configuration)
        return URLSession(configuration: configuration)
    }()

    static var base: URL { ExampleSettings.current.apiBase }

    static func get(_ path: String, query: String? = nil) async -> String {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.query = query
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer example-token-never-recorded", forHTTPHeaderField: "Authorization")
        return await run(request)
    }

    static func signIn(email: String, password: String) async -> String {
        var request = URLRequest(url: base.appendingPathComponent("api/example/sign-in"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        return await run(request)
    }

    static func run(_ request: URLRequest) async -> String {
        do {
            let (_, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Keroseen.log("\(request.httpMethod ?? "GET") \(request.url?.path ?? "") → \(status)", level: status >= 400 ? .warning : .info)
            return "\(request.httpMethod ?? "GET") \(request.url?.path ?? ""): \(status)"
        } catch {
            Keroseen.log("Request failed: \(error.localizedDescription)", level: .error)
            return "\(request.url?.path ?? ""): \(error.localizedDescription)"
        }
    }
}

struct NetworkView: View {
    @State private var results: [String] = []

    var body: some View {
        List {
            Section {
                Button("GET /api/health") { call { await ExampleAPI.get("api/health") } }
                Button("GET /api/example/orders?token=…") { call { await ExampleAPI.get("api/example/orders", query: "token=never-recorded&page=2") } }
                Button("POST /api/example/sign-in") { call { await ExampleAPI.signIn(email: "ana@example.com", password: "hunter2") } }
            } footer: {
                Text("Calls go to \(ExampleAPI.base.absoluteString). They show in the report's network list, without headers or bodies.")
            }
            if !results.isEmpty {
                Section("Results") {
                    ForEach(Array(results.enumerated()), id: \.offset) { _, line in Text(line).font(.footnote.monospaced()) }
                }
            }
        }
        .navigationTitle("Network calls")
        .keroseenScreen("Network calls")
    }

    private func call(_ work: @escaping @Sendable () async -> String) {
        Task { @MainActor in results.insert(await work(), at: 0) }
    }
}
