import Foundation

/// `Keroseen.log(_:level:)`'s buffer: the last 200 lines, kept in memory
/// and appended to a file as they arrive, so the lines before a crash or a
/// relaunch are still there for the next report.
///
/// Every write happens on a serial utility queue, never on the caller's
/// thread. A line is on disk a moment after `log()` returns; a crash in
/// that moment can lose it.
final class LogBuffer: @unchecked Sendable {
    static let shared = LogBuffer()

    static let maxMessageLength = 1000

    let capacity: Int
    private let queue = DispatchQueue(label: "io.keroseen.logs", qos: .utility)
    private var lines: [AppLogLine] = [] { didSet { published.set(lines) } }
    /// A copy for `snapshot()`, so opening the reporter never waits behind
    /// pending writes.
    private let published = LockedValue<[AppLogLine]>([])
    private var fileURL: URL?
    private var handle: FileHandle?
    private var linesInFile = 0

    init(capacity: Int = 200) {
        self.capacity = max(1, capacity)
    }

    func append(_ message: String, level: AppLogLine.Level, date: Date = Date()) {
        let text = message.count > Self.maxMessageLength ? String(message.prefix(Self.maxMessageLength)) + "…" : message
        let line = AppLogLine(level: level, message: text, timestamp: ISOTime.string(date))
        queue.async {
            self.lines.append(line)
            if self.lines.count > self.capacity { self.lines.removeFirst(self.lines.count - self.capacity) }
            self.writeLine(line)
        }
    }

    /// Starts persisting to `url`, after reading what an earlier launch left
    /// there. Lines logged before this call are kept, after the old ones.
    func attach(file url: URL) {
        queue.async {
            let earlier = Self.read(url)
            let pending = self.lines
            self.lines = Array((earlier + pending).suffix(self.capacity))
            self.fileURL = url
            self.rewrite()
        }
    }

    /// The lines for a report, oldest first.
    func snapshot() -> [AppLogLine] {
        published.get()
    }

    /// Waits for pending writes (tests).
    func flush() { queue.sync {} }

    func clear() {
        queue.async {
            self.lines.removeAll()
            self.rewrite()
        }
    }

    // MARK: File

    private func writeLine(_ line: AppLogLine) {
        guard fileURL != nil else { return }
        if linesInFile >= capacity * 2 {
            rewrite()
            return
        }
        guard let handle, var data = try? JSONEncoder().encode(line) else { return }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            linesInFile += 1
        } catch {
            self.handle = nil
        }
    }

    /// Writes the in-memory lines as the whole file (compaction).
    private func rewrite() {
        guard let url = fileURL else { return }
        try? handle?.close()
        handle = nil
        var data = Data()
        let encoder = JSONEncoder()
        for line in lines {
            if let json = try? encoder.encode(line) {
                data.append(json)
                data.append(0x0A)
            }
        }
        do {
            try data.writeProtected(to: url)
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            handle = h
            linesInFile = lines.count
        } catch {
            handle = nil
        }
    }

    private static func read(_ url: URL) -> [AppLogLine] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(AppLogLine.self, from: Data($0)) }
    }
}
