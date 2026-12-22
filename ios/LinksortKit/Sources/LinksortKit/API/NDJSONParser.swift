import Foundation

/// Incremental parser for newline-delimited JSON. Feed it chunks of bytes as they
/// arrive; it yields complete lines and buffers partial ones.
public struct NDJSONLineBuffer: Sendable {
    private var buffer = Data()

    public init() {}

    /// Appends a chunk and returns all complete (non-empty) lines.
    public mutating func append(_ chunk: Data) -> [Data] {
        buffer.append(chunk)
        var lines: [Data] = []
        while let idx = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<idx]
            lines.append(Data(line))
            buffer.removeSubrange(buffer.startIndex...idx)
        }
        return lines.filter { !$0.trimmedWhitespace.isEmpty }
    }

    /// Returns any trailing line left without a newline.
    public mutating func flush() -> Data? {
        defer { buffer.removeAll() }
        let trimmed = buffer.trimmedWhitespace
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension Data {
    var trimmedWhitespace: Data {
        var s = startIndex
        var e = endIndex
        let ws: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        while s < e, ws.contains(self[s]) { s = index(after: s) }
        while e > s, ws.contains(self[index(before: e)]) { e = index(before: e) }
        return Data(self[s..<e])
    }
}

public enum NDJSONParser {
    /// Decodes every complete line in `data` into `ConverseEvent`s. Lines that fail
    /// to decode are skipped, like the web client does.
    public static func parseConverseEvents(_ data: Data, decoder: JSONDecoder = JSONDecoder()) -> [ConverseEvent] {
        var buf = NDJSONLineBuffer()
        var lines = buf.append(data)
        if let tail = buf.flush() { lines.append(tail) }
        return lines.compactMap { try? decoder.decode(ConverseEvent.self, from: $0) }
    }
}
