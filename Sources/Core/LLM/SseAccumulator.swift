import Foundation

/// Incremental parser for Server-Sent Events carrying OpenAI-compatible chat deltas.
/// Bytes are buffered until a full line is available, so multi-byte UTF-8 sequences split
/// across chunks are decoded safely. Blank lines dispatch the accumulated `data:` lines.
struct SseAccumulator {
    private var buffer = Data()
    private var dataLines: [String] = []
    private(set) var isDone = false

    /// Feeds a raw chunk and returns content deltas parsed from completed events.
    mutating func feed(_ chunk: Data) throws -> [String] {
        guard !isDone, !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var deltas: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8) {
                deltas += try process(line: line)
            }
            if isDone { return deltas }
        }
        return deltas
    }

    /// Flushes a trailing line (stream ended without a final newline) and dispatches pending data.
    mutating func finish() throws -> [String] {
        guard !isDone else { return [] }
        var deltas: [String] = []
        if !buffer.isEmpty {
            if let line = String(data: buffer, encoding: .utf8) {
                deltas += try process(line: line)
            }
            buffer.removeAll()
        }
        if !isDone {
            deltas += try dispatch()
        }
        return deltas
    }

    private mutating func process(line: String) throws -> [String] {
        var line = line
        if line.hasSuffix("\r") { line.removeLast() }
        if line.isEmpty {
            return try dispatch()
        }
        if line.hasPrefix(":") {
            return []
        }
        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }
        guard field == "data" else { return [] }
        if value.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            isDone = true
            dataLines.removeAll()
            return []
        }
        dataLines.append(value)
        return []
    }

    private mutating func dispatch() throws -> [String] {
        guard !dataLines.isEmpty else { return [] }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll()
        guard !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let data = payload.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any] else {
            // Non-JSON lines (keep-alives, provider noise) are ignored rather than failing the stream.
            return []
        }
        guard let choices = object["choices"] as? [[String: Any]],
              let delta = choices.first?["delta"] as? [String: Any],
              let content = delta["content"] as? String,
              !content.isEmpty else {
            return []
        }
        return [content]
    }
}
