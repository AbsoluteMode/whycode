import SwiftUI

/// One weekly limit of a harness, as the harness itself reports it.
struct WeeklyLimit: Equatable {
    /// Which models it covers, where a harness has several limits; empty for the only one.
    var group = ""
    /// Percent of the week's limit used, 0...100.
    var used: Double
    var resets: Date?
}

/// How much of its weekly limit each harness has used. Read-only: Claude Code's own saved reading,
/// Codex's latest session log, Antigravity's `/usage` command. No model is called, no token is read.
@Observable final class WeeklyLimits {
    static let shared = WeeklyLimits(credits: {
        (try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude.json"))).flatMap(WeeklyLimits.claudeCredits)
    })
    private(set) var limits: [HarnessKind: [WeeklyLimit]] = [:]
    private(set) var checked: Date?
    /// Whether the Claude account has extra usage credits turned on; Claude Code's fast mode
    /// is paid from them. Nil while unknown.
    private(set) var claudeCredits: Bool?
    @ObservationIgnored private let credits: () -> Bool?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private let read: (HarnessKind, Date) -> [WeeklyLimit]

    init(read: @escaping (HarnessKind, Date) -> [WeeklyLimit] = WeeklyLimits.read, credits: @escaping () -> Bool? = { nil }) {
        self.read = read
        self.credits = credits
    }

    /// Reads again unless the last reading is fresher than `age`.
    func refresh(_ kinds: [HarnessKind], olderThan age: TimeInterval = 0, now: Date = Date()) {
        if reading || kinds.isEmpty { return }
        if let checked, now.timeIntervalSince(checked) < age, kinds.allSatisfy({ limits[$0] != nil }) { return }
        reading = true
        let read = read, credits = credits
        DispatchQueue.global(qos: .utility).async {
            let found = Dictionary(uniqueKeysWithValues: kinds.map { ($0, read($0, now)) })
            let paid = kinds.contains(.claude) ? credits() : nil
            DispatchQueue.main.async {
                self.claudeCredits = paid
                self.limits = found
                self.checked = now
                self.reading = false
            }
        }
    }

    static func read(_ kind: HarnessKind, now: Date) -> [WeeklyLimit] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch kind {
        case .claude:
            return (try? Data(contentsOf: home.appending(path: ".claude.json"))).map { claude($0, now: now) } ?? []
        case .codex:
            return codexLatest(home.appending(path: ".codex/sessions"), now: now).map { [$0] } ?? []
        case .antigravity:
            return antigravity(Harnesses.shell("agy -p /usage --output-format json", timeout: 30).output, now: now)
        }
    }

    /// Claude Code keeps its last `/usage` reading in ~/.claude.json.
    static func claude(_ data: Data, now: Date) -> [WeeklyLimit] {
        guard let cached = object(data)?["cachedUsageUtilization"] as? [String: Any],
              let week = (cached["utilization"] as? [String: Any])?["seven_day"] as? [String: Any],
              let used = (week["utilization_precise"] as? Double) ?? (week["utilization"] as? Double),
              let resets = (week["resets_at"] as? String).flatMap(date), resets > now else { return [] }
        return [WeeklyLimit(used: percent(used), resets: resets)]
    }

    /// From the same saved reading: whether extra usage is on and still has room. Nil when the
    /// reading does not say.
    static func claudeCredits(_ data: Data) -> Bool? {
        guard let extra = ((object(data)?["cachedUsageUtilization"] as? [String: Any])?["utilization"] as? [String: Any])?["extra_usage"] as? [String: Any],
              let enabled = extra["is_enabled"] as? Bool else { return nil }
        return enabled && extra["spend_limit_reached"] as? Bool != true
    }

    /// Codex writes its rate limits into the session log with every turn; the last one counts.
    /// A reading whose week is over says nothing about this week.
    static func codex(_ log: Data, now: Date) -> WeeklyLimit? {
        let mark = Data(#""rate_limits""#.utf8)
        for line in log.split(separator: 10).reversed() where line.range(of: mark) != nil {
            guard let limits = (object(Data(line))?["payload"] as? [String: Any])?["rate_limits"] as? [String: Any] else { continue }
            if let id = limits["limit_id"] as? String, id != "codex" { continue }
            for key in ["primary", "secondary"] {
                guard let window = limits[key] as? [String: Any], window["window_minutes"] as? Double == 10080,
                      let used = window["used_percent"] as? Double, let at = window["resets_at"] as? Double else { continue }
                let resets = Date(timeIntervalSince1970: at)
                return resets > now ? WeeklyLimit(used: percent(used), resets: resets) : nil
            }
        }
        return nil
    }

    /// The newest session logs, newest first, until one has a weekly reading.
    static func codexLatest(_ root: URL, now: Date) -> WeeklyLimit? {
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        var logs: [(URL, Date)] = []
        for case let file as URL in walk where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
            if let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate { logs.append((file, changed)) }
        }
        for (file, _) in logs.sorted(by: { $0.1 > $1.1 }).prefix(12) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
            if let tail = try? handle.readToEnd(), let limit = codex(tail, now: now) { return limit }
        }
        return nil
    }

    /// `agy -p /usage --output-format json`: each model group's weekly bucket.
    static func antigravity(_ data: Data, now: Date) -> [WeeklyLimit] {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let groups = ((object(data[start...])?["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]] else { return [] }
        return groups.compactMap { group in
            guard let week = (group["buckets"] as? [[String: Any]])?.first(where: { $0["window"] as? String == "weekly" }),
                  let left = week["remaining_fraction"] as? Double else { return nil }
            let name = (group["name"] as? String ?? "")
                .replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: " and ", with: " & ")
            return WeeklyLimit(group: name, used: percent((1 - left) * 100), resets: (week["reset_time"] as? String).flatMap(date))
        }
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func percent(_ value: Double) -> Double { min(100, max(0, value)) }

    /// ISO time with any number of fraction digits, or none.
    static func date(_ text: String) -> Date? {
        ISO8601DateFormatter().date(from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    /// The time left until a reset, in days and hours: "3d 14h". Never negative.
    static func left(until reset: Date, now: Date) -> String {
        let hours = max(0, Int(reset.timeIntervalSince(now) / 3600))
        return "\(hours / 24)d \(hours % 24)h"
    }

    static func words(_ kind: HarnessKind, _ limits: [WeeklyLimit]?) -> String {
        guard let limits, !limits.isEmpty else { return "\(kind.name) weekly limit: no reading" }
        return "\(kind.name) weekly limit: " + limits.map { ($0.group.isEmpty ? "" : "\($0.group) ") + "\(Int($0.used.rounded()))% used" }.joined(separator: ", ")
    }
}

/// A harness's weekly limits in the dark pickers' ink: a bar, the percent used and the time left
/// until the limit resets ("3d 14h"). Every line has the same columns, so the lines of all
/// harnesses stand in one grid; where a harness has several limits, each is named above its bar.
struct WeeklyBars: View {
    /// Nil while the first reading is on its way; empty when the harness gave none.
    let limits: [WeeklyLimit]?
    var now: Date?

    var body: some View {
        let shown = limits.flatMap { $0.isEmpty ? nil : $0 } ?? [WeeklyLimit(used: 0)]
        let known = limits?.isEmpty == false
        // The time left is counted again every minute; the figures themselves every five.
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, limit in
                    VStack(alignment: .leading, spacing: 4) {
                        if shown.count > 1 {
                            Text(limit.group).font(.system(size: 11)).foregroundStyle(.white.opacity(0.68))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 8) {
                            // Reserve space for the values and selection mark before sizing the track.
                            GeometryReader { area in
                                let width = min(area.size.width, max(limit.used > 0 ? 4 : 0, area.size.width * limit.used / 100))
                                Capsule().fill(.white.opacity(0.16))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(limit.used >= 85 ? Color(red: 0.95, green: 0.4, blue: 0.33) : .white.opacity(0.9))
                                            .frame(width: width)
                                    }
                            }.frame(height: 4)
                            Text(known ? "\(Int(limit.used.rounded()))%" : "–").font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(known ? 0.86 : 0.4)).frame(width: 32, alignment: .trailing)
                            Text(limit.resets.map { WeeklyLimits.left(until: $0, now: now ?? clock.date) } ?? "")
                                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.66)).frame(minWidth: 46, alignment: .trailing).fixedSize()
                        }
                        .monospacedDigit()
                    }
                }
            }
        }
    }
}
