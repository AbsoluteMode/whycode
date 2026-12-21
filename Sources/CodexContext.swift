import Foundation

/// A snapshot, never a sum of the calls in a turn. Cached input is already included.
struct CodexContext: Codable, Equatable {
    let used: Int
    let model: String
    let window: Int

    static func usage(_ object: [String:Any]) -> Int? {
        guard let last = object["last_token_usage"] as? [String:Any] else { return nil }
        if let n = last["total_tokens"] as? Int, n >= 0 { return n }
        guard let input = last["input_tokens"] as? Int, input >= 0,
              let output = last["output_tokens"] as? Int, output >= 0, input <= Int.max - output else { return nil }
        return input + output
    }

    static func compactLimit(used: Int?, size: Int) -> Int? {
        guard size > 0, let used, used >= size else { return nil }
        return max(1, size - size / 10)
    }
}

/// codex exec reports cumulative usage. Only the exact thread's token_count carries
/// the size of the active context. Read a bounded tail, never the chat as a whole.
final class CodexUsageReader {
    private let sessions: URL
    private var thread = ""
    private var file: URL?
    private var offset: UInt64 = 0

    init(home: URL? = nil) {
        let custom = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0)
        }
        let root = home ?? custom ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        sessions = root.appendingPathComponent("sessions")
    }

    private func locate(_ id: String) -> URL? {
        guard let uuid = UUID(uuidString: id), uuid.uuid.6 >> 4 == 7,
              let milliseconds = Int64(id.prefix(13).filter { $0 != "-" }, radix: 16) else { return nil }
        let when = Date(timeIntervalSince1970: Double(milliseconds)/1000)
        var calendar = Calendar(identifier: .gregorian)
        for zone in [TimeZone.current, TimeZone.gmt] {
            calendar.timeZone = zone
            let dir = sessions.appendingPathComponent(String(format: "%04d/%02d/%02d",
                calendar.component(.year,from:when), calendar.component(.month,from:when), calendar.component(.day,from:when)))
            let suffix = "-" + id.lowercased() + ".jsonl"
            if let name = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.first(where: {
                $0.hasPrefix("rollout-") && $0.hasSuffix(suffix)
            }) {
                let found = dir.appendingPathComponent(name)
                guard (try? found.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
                return found
            }
        }
        return nil
    }

    func update(thread id: String) -> Int? {
        if thread != id { thread = id; file = nil; offset = 0 }
        if file == nil { file = locate(id) }
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > offset else { return nil }
        let start = max(offset, end > 262144 ? end - 262144 : 0)
        do {
            try handle.seek(toOffset: start)
            guard let data = try handle.read(upToCount: Int(end - start)),
                  let last = data.lastIndex(of: 10) else { return nil }
            offset = start + UInt64(last + 1)
            for line in data[..<last].split(separator: 10).reversed() {
                guard line.range(of: Data("\"token_count\"".utf8)) != nil,
                      let obj = try? JSONSerialization.jsonObject(with: line) as? [String:Any],
                      obj["type"] as? String == "event_msg",
                      let payload = obj["payload"] as? [String:Any], payload["type"] as? String == "token_count",
                      let info = payload["info"] as? [String:Any], let used = CodexContext.usage(info) else { continue }
                return used
            }
        } catch { return nil }
        return nil
    }
}
