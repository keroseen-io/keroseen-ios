import Foundation

/// A `multipart/form-data` body, written to a file so a 50 MB recording is
/// streamed from disk rather than held in memory.
struct MultipartForm: Sendable {
    enum Part: Sendable {
        /// A text field (no filename), as the widget sends `data`.
        case field(name: String, value: String)
        /// A file read from disk when the body is written.
        case file(name: String, filename: String, contentType: String, url: URL)
    }

    let boundary: String
    var parts: [Part] = []

    init(boundary: String = "keroseen-" + UUID().uuidString.lowercased()) {
        self.boundary = boundary
    }

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    /// Writes the body to `url` and returns its length in bytes.
    @discardableResult
    func write(to url: URL) throws -> Int {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        var written = 0
        func put(_ data: Data) throws {
            try out.write(contentsOf: data)
            written += data.count
        }
        func put(_ text: String) throws { try put(Data(text.utf8)) }

        for part in parts {
            try put("--\(boundary)\r\n")
            switch part {
            case let .field(name, value):
                try put("Content-Disposition: form-data; name=\"\(Self.escape(name))\"\r\n\r\n")
                try put(value)
            case let .file(name, filename, contentType, fileURL):
                try put("Content-Disposition: form-data; name=\"\(Self.escape(name))\"; filename=\"\(Self.escape(filename))\"\r\n")
                try put("Content-Type: \(contentType)\r\n\r\n")
                let input = try FileHandle(forReadingFrom: fileURL)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
                    try put(chunk)
                }
            }
            try put("\r\n")
        }
        try put("--\(boundary)--\r\n")
        return written
    }

    /// Quotes and line breaks can't appear in a header's quoted string.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
