import XCTest
@testable import Keroseen

/// The `multipart/form-data` body of `POST /api/app/reports`: `data`,
/// `screenshot`, `video`, `audio` and repeated `attachments` parts.
final class MultipartTests: XCTestCase {
    struct ParsedPart: Equatable {
        var name: String
        var filename: String?
        var contentType: String?
        var body: Data
    }

    /// A small parser, enough to read back what the SDK writes.
    static func parse(_ body: Data, boundary: String) -> [ParsedPart] {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [ParsedPart] = []
        var ranges: [Range<Data.Index>] = []
        var search = body.startIndex..<body.endIndex
        while let r = body.range(of: delimiter, in: search) {
            ranges.append(r)
            search = r.upperBound..<body.endIndex
        }
        for (i, r) in ranges.enumerated() where i + 1 < ranges.count {
            var chunk = body[r.upperBound..<ranges[i + 1].lowerBound]
            chunk = chunk.dropFirst(2) // CRLF after the delimiter
            chunk = chunk.dropLast(2) // CRLF before the next one
            guard let split = chunk.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let head = String(decoding: chunk[chunk.startIndex..<split.lowerBound], as: UTF8.self)
            let content = Data(chunk[split.upperBound...])
            var name = "", filename: String?, type: String?
            for line in head.components(separatedBy: "\r\n") {
                if line.hasPrefix("Content-Disposition:") {
                    name = Self.attribute("name", in: line) ?? ""
                    filename = Self.attribute("filename", in: line)
                } else if line.hasPrefix("Content-Type:") {
                    type = line.replacingOccurrences(of: "Content-Type: ", with: "")
                }
            }
            parts.append(ParsedPart(name: name, filename: filename, contentType: type, body: content))
        }
        return parts
    }

    static func attribute(_ key: String, in line: String) -> String? {
        guard let r = line.range(of: " \(key)=\"") else { return nil }
        let rest = line[r.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }

    func testTheBodyIsWrittenExactly() throws {
        let dir = temporaryDirectory()
        let file = dir.appendingPathComponent("shot.jpg")
        try Data("JPEG".utf8).write(to: file)
        var form = MultipartForm(boundary: "B")
        form.parts = [.field(name: "data", value: #"{"comment":"hi"}"#), .file(name: "screenshot", filename: "screenshot.jpg", contentType: "image/jpeg", url: file)]
        let out = dir.appendingPathComponent("body")
        let length = try form.write(to: out)
        let expected = "--B\r\nContent-Disposition: form-data; name=\"data\"\r\n\r\n{\"comment\":\"hi\"}\r\n"
            + "--B\r\nContent-Disposition: form-data; name=\"screenshot\"; filename=\"screenshot.jpg\"\r\nContent-Type: image/jpeg\r\n\r\nJPEG\r\n"
            + "--B--\r\n"
        XCTAssertEqual(String(decoding: try Data(contentsOf: out), as: UTF8.self), expected)
        XCTAssertEqual(length, expected.utf8.count)
        XCTAssertEqual(form.contentType, "multipart/form-data; boundary=B")
    }

    func testQuotesInFilenamesCantBreakTheHeader() {
        XCTAssertEqual(MultipartForm.escape("a\"b\r\nc.pdf"), "a%22b%0D%0Ac.pdf")
    }

    private func queuedReportParts(video: Bool, audio: Bool, attachments: Int, after413: Bool = false, screenshot: Bool = true) async throws -> (parts: [ParsedPart], id: UUID, input: AppReportInput) {
        let h = QueueHarness(name)
        defer { h.cleanUp() }
        if after413 { MockURLProtocol.reset([.status(413), .json(201, QueueHarness.created)]) } else { MockURLProtocol.reset([.json(201, QueueHarness.created)]) }
        let queue = await h.makeQueue()
        let prepared = try h.prepared(video: video, audio: audio, attachments: attachments, recordingSeconds: video ? 42 : nil, screenshot: screenshot)
        let report = try await queue.enqueue(prepared)
        await queue.processDue()
        let seen = try XCTUnwrap(MockURLProtocol.seen.last)
        let contentType = try XCTUnwrap(seen.header("Content-Type"))
        let boundary = String(contentType.split(separator: "=", maxSplits: 1).last!)
        XCTAssertFalse(seen.body.isEmpty, "the server receives the body")
        return (Self.parse(seen.body, boundary: boundary), report.id, prepared.input)
    }

    func testAFullReportHasEveryPart() async throws {
        let (parts, _, input) = try await queuedReportParts(video: true, audio: true, attachments: 2)
        XCTAssertEqual(parts.map(\.name), ["data", "screenshot", "video", "audio", "attachments", "attachments"])
        XCTAssertEqual(parts.map(\.filename), [nil, "screenshot.jpg", "recording.mp4", "voice.m4a", "log-0.zip", "log-1.zip"])
        XCTAssertEqual(parts.map(\.contentType), [nil, "image/jpeg", "video/mp4", "audio/mp4", "application/zip", "application/zip"])

        let data = try XCTUnwrap(parts.first)
        let decoded = try JSONDecoder().decode(AppReportInput.self, from: data.body)
        XCTAssertEqual(decoded.comment, input.comment, "the data part is the AppReportInput JSON")
        XCTAssertEqual(decoded.appContext, input.appContext)
        XCTAssertEqual(try WireJSON.encoder().encode(decoded), try WireJSON.encoder().encode(input))
        XCTAssertEqual(Set(try jsonObject(data.body).keys), WireEncodingTests.reportInputKeys)
        XCTAssertEqual(parts[1].body.prefix(3), Data([0xFF, 0xD8, 0xFF]), "a JPEG")
        XCTAssertEqual(parts[4].body, Data("file 0".utf8))
    }

    func testAPlainReportHasDataAndScreenshotOnly() async throws {
        let (parts, _, _) = try await queuedReportParts(video: false, audio: false, attachments: 0)
        XCTAssertEqual(parts.map(\.name), ["data", "screenshot"])
    }

    func testAfter413TheRetryHasNoVideoAndNoRecordingLength() async throws {
        let (parts, _, _) = try await queuedReportParts(video: true, audio: true, attachments: 0, after413: true)
        XCTAssertEqual(parts.map(\.name), ["data", "screenshot", "audio"])
        let json = try jsonObject(parts[0].body)
        XCTAssertNil(json["recording_seconds"])
        XCTAssertEqual(json["voice_seconds"] as? Double, 18)
    }

    func testAScreenshotSwitchedOffIsNotSent() async throws {
        let (parts, _, _) = try await queuedReportParts(video: false, audio: true, attachments: 0, screenshot: false)
        XCTAssertEqual(parts.map(\.name), ["data", "audio"], "no screenshot part, not a grey placeholder")
    }

    func testAQueuedReportWithoutAScreenshotSurvivesARelaunch() async throws {
        let h = QueueHarness(name)
        defer { h.cleanUp() }
        let queue = await h.makeQueue()
        let report = try await queue.enqueue(h.prepared(screenshot: false))
        let relaunched = await h.makeQueue()
        await relaunched.load()
        let reports = await relaunched.reports
        XCTAssertEqual(reports.map(\.id), [report.id])
        XCTAssertNil(reports.first?.screenshot)
    }

    func testAtMostFiveAttachments() async throws {
        let (parts, _, _) = try await queuedReportParts(video: false, audio: false, attachments: 7)
        XCTAssertEqual(parts.filter { $0.name == "attachments" }.count, 5)
    }

    func testRedirectsAreNotFollowed() async throws {
        MockURLProtocol.reset([MockURLProtocol.Reply(status: 302, headers: ["Location": "https://login.example.com/"])])
        let client = APIClient(base: URL(string: "https://api.test.keroseen")!, projectKey: "k", bundleId: "b", configuration: MockURLProtocol.configuration())
        let file = temporaryDirectory().appendingPathComponent("body")
        try Data("x".utf8).write(to: file)
        let result = await client.uploadReport(bodyFile: file, contentType: "multipart/form-data; boundary=x", idempotencyKey: UUID())
        XCTAssertEqual(MockURLProtocol.seen.count, 1, "the login page is never requested")
        if case let .response(status, _, _) = result { XCTAssertEqual(status, 302) } else { XCTFail("\(result)") }
        XCTAssertEqual(ResponsePolicy.decide(result, hasVideo: false), .retryWithBackoff(reason: "status 302"))
    }
}
