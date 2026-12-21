import SwiftUI

/// A harness is an agent program on this Mac that runs models: Codex, Claude Code, Antigravity.
enum HarnessKind: String, CaseIterable, Codable, Identifiable {
    case codex, claude, antigravity

    var id: String { rawValue }
    var name: String { self == .codex ? "Codex" : self == .claude ? "Claude Code" : "Antigravity" }
    /// The program's name in the owner's shell.
    var command: String { self == .codex ? "codex" : self == .claude ? "claude" : "agy" }
}

/// A faster way to run a model, at a price: Codex's "Fast" tier, Claude Code's fast mode.
struct HarnessSpeed: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var note = ""
}

struct HarnessModel: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// Reasoning levels, weakest first. Empty where the model has none to choose.
    var efforts: [String] = []
    var defaultEffort: String?
    /// Ways to run it faster than standard. Empty where there are none.
    var speeds: [HarnessSpeed] = []
    /// False for models the harness keeps out of its own picker: older or internal ones.
    var listed = true
    /// The context window it runs with unless told otherwise, and the largest it can be given,
    /// in tokens. Nil where the harness does not say.
    var window: Int?
    var maxWindow: Int?

    /// The window sizes it can be set to: from 256K, or its own size where that is smaller, up to
    /// the largest. Nil where the harness gives no room to choose.
    var windowRange: ClosedRange<Int>? {
        guard let window, window > 0, let maxWindow else { return nil }
        let low = min(256_000, window)
        return maxWindow > low ? low...maxWindow : nil
    }
}

/// What one harness reported the last time it was asked.
struct HarnessInfo: Codable, Equatable {
    var kind: HarnessKind
    /// Where the program is; nil when it is not installed.
    var path: String?
    var version: String?
    var models: [HarnessModel] = []
    var checked: Date?
    /// Why the models could not be read, in words for the owner.
    var problem: String?

    var signedIn: Bool?
    var installed: Bool { path != nil }
}

/// What the owner chose for an agent: which harness runs it, on which model, how hard it thinks, how fast.
struct HarnessChoice: Equatable, Codable {
    var harness: HarnessKind?
    var model = ""
    var effort = ""
    /// Empty is standard speed.
    var speed = ""
    /// Context window in tokens; 0 is the model's own.
    var window = 0

    // OpenRouter IDs include the provider. Native Claude IDs never have this prefix.
    // The full ID travels with the model through defaults, drafts and in-flight requests.
    var usesAPI: Bool { harness == .claude && model.hasPrefix("anthropic/claude-") }
    var label: String { usesAPI ? "Claude API" : harness?.name ?? "No harness" }

    /// The same choice, made to fit what the harnesses offer now: a model that is gone, a level
    /// the model does not have or a speed it lost fall back to the harness's own defaults.
    func fitted(to infos: [HarnessKind: HarnessInfo]) -> HarnessChoice {
        var choice = self
        let usable = HarnessKind.allCases.filter { infos[$0]?.models.isEmpty == false }
        if choice.harness.map({ !usable.contains($0) }) ?? true { choice.harness = usable.first }
        guard let harness = choice.harness, let models = infos[harness]?.models else { return HarnessChoice() }
        let model = models.first { $0.id == choice.model } ?? models.first { $0.listed } ?? models[0]
        choice.model = model.id
        if !model.efforts.contains(choice.effort) {
            choice.effort = model.defaultEffort.flatMap { model.efforts.contains($0) ? $0 : nil } ?? model.efforts.first ?? ""
        }
        if !model.speeds.contains(where: { $0.id == choice.speed }) { choice.speed = "" }
        if choice.window != 0 {
            choice.window = model.windowRange.map { min(max(choice.window, $0.lowerBound), $0.upperBound) } ?? 0
            if choice.window == model.window { choice.window = 0 }
        }
        return choice
    }
}

/// Reads what the harnesses on this Mac offer, and keeps the last answer so the board has it at once.
@Observable final class Harnesses {
    private(set) var native: [HarnessKind: HarnessInfo] = [:]
    let router: RouterConnection
    // An open Handoff can outlive a change of destination on the worker card.
    private(set) var selectionVersion = 0
    func selectionChanged() { selectionVersion += 1 }

    func catalog(api: Bool) -> [HarnessKind: HarnessInfo] {
        if api {
            guard var claude = native[.claude], claude.installed else { return [:] }
            claude.models = router.account != nil && router.problem == nil ? router.models : []
            claude.signedIn = router.account != nil
            claude.problem = router.problem?.rawValue
            claude.checked = router.checked
            return [.claude: claude]
        }
        var current = native
        for (kind, info) in native where info.signedIn == false { current[kind]?.models = [] }
        return current
    }

    /// The default in Settings only applies before an agent chooses its own model.
    var infos: [HarnessKind: HarnessInfo] {
        var current = catalog(api: false)
        if router.active { current[.claude] = catalog(api: true)[.claude] }
        return current
    }

    func info(for choice: HarnessChoice) -> HarnessInfo? {
        guard let kind = choice.harness else { return nil }
        return catalog(api: choice.usesAPI)[kind]
    }

    func fit(_ saved: HarnessChoice) -> HarnessChoice {
        if saved.harness == .claude, !saved.model.isEmpty {
            let available = catalog(api: saved.usesAPI)
            guard available[.claude]?.models.contains(where: { $0.id == saved.model }) == true else {
                return saved // Preserve the unavailable selection. Dispatch verifies the exact route.
            }
            return saved.fitted(to: available)
        }
        var available = infos
        if saved.harness == .claude {
            guard let models = available[.claude]?.models, !models.isEmpty else { return HarnessChoice(harness: .claude) }
        } else if router.active {
            available.removeValue(forKey: .claude)
        }
        return saved.fitted(to: available)
    }

    func subscriptionKinds() -> [HarnessKind] {
        let subscriptions = catalog(api: false)
        return HarnessKind.allCases.filter { subscriptions[$0]?.models.isEmpty == false }
    }
    private(set) var busy: Set<HarnessKind> = []
    @ObservationIgnored let store: UserDefaults
    @ObservationIgnored private let probe: (HarnessKind) -> HarnessInfo
    private static let key = "harnesses.v3"

    static let shared = Harnesses()

    init(store: UserDefaults = .standard, router: RouterConnection? = nil, probe: @escaping (HarnessKind) -> HarnessInfo = Harnesses.ask) {
        self.store = store
        self.router = router ?? RouterConnection(store: store)
        self.probe = probe
        if let data = store.data(forKey: Self.key), let saved = try? JSONDecoder().decode([HarnessInfo].self, from: data) {
            for info in saved { native[info.kind] = info }
        }
    }

    /// Asks one harness again. The old answer stays on screen until the new one is in.
    func refresh(_ kind: HarnessKind, then done: (() -> Void)? = nil) {
        guard !busy.contains(kind) else { return }
        busy.insert(kind)
        let probe = probe
        DispatchQueue.global(qos: .userInitiated).async {
            var info = probe(kind)
            DispatchQueue.main.async {
                // A harness that is there but did not answer this time keeps the models it had.
                if info.installed, info.models.isEmpty, let old = self.native[kind], !old.models.isEmpty {
                    info.models = old.models
                }
                self.native[kind] = info
                self.busy.remove(kind)
                let all = HarnessKind.allCases.compactMap { self.native[$0] }
                self.store.set(try? JSONEncoder().encode(all), forKey: Self.key)
                done?()
            }
        }
    }

    /// Asks every harness that has never answered, or last answered more than a day ago.
    func refreshStale(now: Date = Date()) {
        for kind in HarnessKind.allCases where native[kind]?.checked.map({ now.timeIntervalSince($0) > 86_400 }) ?? true {
            refresh(kind)
        }
    }

    // MARK: Asking a harness

    /// Finds the program and reads its models. Runs no model and sends no prompt.
    static func ask(_ kind: HarnessKind) -> HarnessInfo {
        var info = HarnessInfo(kind: kind, checked: Date())
        let found = shell("command -v \(kind.command)", timeout: 15)
        let path = String(decoding: found.output, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        guard found.status == 0, path.hasPrefix("/") else { return info }
        info.path = path
        let version = String(decoding: shell("\(kind.command) --version", timeout: 15).output, as: UTF8.self)
        info.version = Self.version(version)
        switch kind {
        case .codex:
            info.signedIn = shell("codex login status", timeout: 10).status == 0
            info.models = codexModels(shell("codex debug models", timeout: 40).output)
        case .antigravity:
            info.models = antigravityModels(String(decoding: shell("agy models", timeout: 40).output, as: UTF8.self))
        case .claude:
            let auth = shell("claude auth status --json", timeout: 10)
            if let state = try? JSONSerialization.jsonObject(with: auth.output) as? [String: Any] {
                info.signedIn = state["loggedIn"] as? Bool == true && state["authMethod"] as? String == "claude.ai"
            } else { info.signedIn = false }
            guard info.signedIn == true else {
                info.problem = "Sign in to Claude Code"
                return info
            }
            // Claude Code has no command that lists models; its own control protocol does, on
            // start, before any prompt. Hooks are off and nothing is saved: this is only a question.
            let request = #"{"type":"control_request","request_id":"whycode-models","request":{"subtype":"initialize"}}"# + "\n"
            let answer = shell(#"claude -p --input-format stream-json --output-format stream-json --verbose --no-session-persistence --settings '{"disableAllHooks":true}'"#,
                               input: request, timeout: 40) { $0.range(of: Data(#""type":"control_response""#.utf8)) != nil && $0.last == 10 }
            info.models = claudeModels(answer.output)
        }
        if info.signedIn == false { info.problem = "Sign in to \(kind.name)" }
        else if info.models.isEmpty { info.problem = "\(kind.name) did not say which models it has" }
        return info
    }

    /// The first thing in a version line that looks like a version: "codex-cli 0.178.0" gives "0.178.0".
    static func version(_ text: String) -> String? {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .first { $0.first?.isNumber == true && $0.contains(".") }
            .map { String($0.prefix(24)) }
    }

    /// Codex's catalog: `codex debug models`.
    static func codexModels(_ data: Data) -> [HarnessModel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else { return [] }
        return models
            .sorted { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }
            .compactMap { model in
                guard let id = model["slug"] as? String, !id.isEmpty else { return nil }
                let efforts = (model["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { $0["effort"] as? String }
                let speeds = (model["service_tiers"] as? [[String: Any]] ?? []).compactMap { tier -> HarnessSpeed? in
                    guard let id = tier["id"] as? String, !id.isEmpty else { return nil }
                    return HarnessSpeed(id: id, name: tier["name"] as? String ?? id.capitalized, note: tier["description"] as? String ?? "")
                }
                return HarnessModel(id: id, name: model["display_name"] as? String ?? id, efforts: efforts,
                                    defaultEffort: model["default_reasoning_level"] as? String, speeds: speeds,
                                    listed: (model["visibility"] as? String ?? "list") == "list",
                                    window: model["context_window"] as? Int, maxWindow: model["max_context_window"] as? Int)
            }
    }

    /// Claude Code's answer to `initialize`: one JSON object per line, one of them the response.
    static func claudeModels(_ data: Data) -> [HarnessModel] {
        for line in data.split(separator: 10) {
            guard let message = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  message["type"] as? String == "control_response",
                  let outer = message["response"] as? [String: Any],
                  let models = (outer["response"] as? [String: Any] ?? outer)["models"] as? [[String: Any]] else { continue }
            return models.compactMap { model in
                guard let id = model["value"] as? String, !id.isEmpty else { return nil }
                let efforts = model["supportsEffort"] as? Bool == true ? model["supportedEffortLevels"] as? [String] ?? [] : []
                return HarnessModel(id: id, name: model["displayName"] as? String ?? id, efforts: efforts,
                                    defaultEffort: efforts.contains("high") ? "high" : efforts.first,
                                    speeds: model["supportsFastMode"] as? Bool == true ? [HarnessSpeed(id: "fast", name: "Fast", note: "Faster output, increased usage")] : [],
                                    listed: model["overflow"] as? Bool != true)
            }
        }
        return []
    }

    private static let levels = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// Antigravity's list: `agy models`, one "id<TAB>Name (Level)" per line. It sells a model's
    /// reasoning levels as separate ids; here they are one model with levels.
    static func antigravityModels(_ text: String) -> [HarnessModel] {
        var models: [HarnessModel] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[0].contains(" ") else { continue }
            var id = parts[0], name = parts[1], effort: String?
            if let level = levels.first(where: { id.hasSuffix("-" + $0) }) {
                effort = level
                id = String(id.dropLast(level.count + 1))
                if name.hasSuffix(")"), let open = name.lastIndex(of: "(") { name = name[..<open].trimmingCharacters(in: .whitespaces) }
            }
            if let index = models.firstIndex(where: { $0.id == id }) {
                if let effort, !models[index].efforts.contains(effort) { models[index].efforts.append(effort) }
            } else {
                models.append(HarnessModel(id: id, name: name, efforts: effort.map { [$0] } ?? []))
            }
        }
        return models.map { model in
            var model = model
            model.efforts.sort { (levels.firstIndex(of: $0) ?? 0) < (levels.firstIndex(of: $1) ?? 0) }
            model.defaultEffort = model.efforts.contains("high") ? "high" : model.efforts.last
            return model
        }
    }

    /// The id Antigravity itself knows a model at a level by.
    static func antigravityID(model: String, effort: String) -> String { effort.isEmpty ? model : "\(model)-\(effort)" }

    /// Runs a command in the owner's login shell, so their PATH applies even when the app was
    /// opened from the Finder. Returns what it printed; ends it at the timeout or once `enough`.
    static func shell(_ command: String, input: String? = nil, timeout: TimeInterval,
                      enough: ((Data) -> Bool)? = nil) -> (status: Int32, output: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let out = Pipe(), into = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = into
        let lock = NSLock(), finished = DispatchSemaphore(value: 0)
        var output = Data(), stopped = false
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock()
            defer { lock.unlock() }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                finished.signal()
                return
            }
            if output.count < 8_000_000 { output.append(chunk) }
            if !stopped, enough?(output) == true {
                stopped = true
                process.terminate()
            }
        }
        do { try process.run() } catch { return (127, Data()) }
        if let input { into.fileHandleForWriting.write(Data(input.utf8)) }
        // A command that reads until its input ends would end at once if the input were closed
        // now; one that waits for an answer keeps it open until it is stopped.
        if enough == nil { try? into.fileHandleForWriting.close() }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            lock.lock()
            stopped = true
            lock.unlock()
            process.terminate()
            _ = finished.wait(timeout: .now() + 3)
        }
        try? into.fileHandleForWriting.close()
        process.waitUntilExit()
        lock.lock()
        defer { lock.unlock() }
        return (stopped && enough != nil ? 0 : process.terminationStatus, output)
    }
}
