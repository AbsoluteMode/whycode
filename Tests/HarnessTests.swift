import SwiftUI

@main
struct HarnessTests {
    static func main() {
        let visible = #"{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"Checking the layout."}}"#
        precondition(CodexTurn.progress(Data(visible.utf8)) == "Checking the layout.")
        for hidden in [
            visible.replacingOccurrences(of: "commentary", with: "final_answer"),
            visible.replacingOccurrences(of: "agent_message", with: "reasoning"),
            visible.replacingOccurrences(of: "Checking the layout.", with: "@create:secret"),
            #"{"type":"item.completed","item":{"type":"agent_message","text":"no phase"}}"#
        ] { precondition(CodexTurn.progress(Data(hidden.utf8)) == nil) }
        let tool = #"{"type":"item.started","item":{"type":"command_execution","command":"hidden"}}"#
        precondition(CodexTurn.progress(Data(tool.utf8)) == "Running a command")
        try! TaskGitTests.run()
        BoardAgentTests.run()
        WireTriggerTests.run()
        ExplorerRunTests.run()
        SupportTests.run()
        ConsiliumTests.run()
        ConsiliumRoutingTests.run()
        // Codex: the catalog as `codex debug models` prints it, trimmed. Sorted by its priority;
        // hidden models are kept apart; the paid speed tier is read with its note.
        let codex = Data(#"""
        {"models":[
          {"slug":"gpt-reserve","display_name":"GPT-Reserve","visibility":"hide","priority":4,"default_reasoning_level":"medium",
           "supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}],"service_tiers":[{"id":"priority","name":"Fast","description":"1.5x speed, increased usage"}]},
          {"slug":"gpt-6.3-astra","context_window":272000,"max_context_window":872000,"display_name":"GPT-6.3-Astra","visibility":"list","priority":1,"default_reasoning_level":"medium",
           "supported_reasoning_levels":[{"effort":"low","description":"x"},{"effort":"medium"},{"effort":"high"},{"effort":"xhigh"},{"effort":"max"}],
           "service_tiers":[{"id":"priority","name":"Fast","description":"2x speed, increased usage"}]},
          {"slug":"gpt-6.2-sol","context_window":500000,"max_context_window":500000,"display_name":"GPT-6.2-Sol","visibility":"list","priority":3,"default_reasoning_level":"low",
           "supported_reasoning_levels":[{"effort":"low"}],"service_tiers":[{"id":"priority","name":"Fast"},{"id":"ultrafast","name":"Ultrafast","description":"The fastest"},{"name":"no id"}]},
          {"display_name":"No slug"}, {"slug":"bare"}
        ]}
        """#.utf8)
        let astra = Harnesses.codexModels(codex)
        precondition(astra.map(\.id) == ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-reserve", "bare"], "\(astra.map(\.id))")
        precondition(astra[0].name == "GPT-6.3-Astra" && astra[0].efforts == ["low", "medium", "high", "xhigh", "max"] && astra[0].defaultEffort == "medium")
        precondition(astra[0].speeds == [HarnessSpeed(id: "priority", name: "Fast", note: "2x speed, increased usage")] && astra[0].listed)
        precondition(astra[1].speeds.map(\.id) == ["priority", "ultrafast"] && !astra[2].listed)
        precondition(astra[3].name == "bare" && astra[3].efforts.isEmpty && astra[3].speeds.isEmpty && astra[3].listed)
        for broken in ["", "not json", "[]", #"{"models":7}"#, #"{"models":[]}"#] { precondition(Harnesses.codexModels(Data(broken.utf8)).isEmpty) }

        // Claude Code: its answer to `initialize`, among other lines.
        let claude = Data(#"""
        {"type":"system","subtype":"hook_started"}
        not json at all
        {"type":"control_response","response":{"subtype":"success","request_id":"whycode-models","response":{"models":[{"value":"default","displayName":"Default (recommended)","supportsEffort":true,"supportedEffortLevels":["low","medium","high","xhigh","max"],"supportsFastMode":true},{"value":"sonnet","displayName":"Sonnet 5.5","supportsEffort":true,"supportedEffortLevels":["low","medium"]},{"value":"claude-haiku-4-5-20251001","displayName":"Haiku 4.5","overflow":true},{"displayName":"No value"}],"fast_mode_state":"off"}}}
        """#.utf8)
        let fable = Harnesses.claudeModels(claude)
        precondition(fable.map(\.id) == ["default", "sonnet", "claude-haiku-4-5-20251001"])
        precondition(fable[0].speeds.map(\.id) == ["fast"] && fable[0].defaultEffort == "high" && fable[1].speeds.isEmpty && fable[1].defaultEffort == "low")
        precondition(fable[2].efforts.isEmpty && fable[2].defaultEffort == nil && !fable[2].listed && fable[0].listed)
        precondition(Harnesses.claudeModels(Data()).isEmpty && Harnesses.claudeModels(Data(#"{"type":"control_response","response":{"subtype":"error"}}"#.utf8)).isEmpty)

        // Antigravity: one id per level becomes one model with levels, weakest first.
        let neon = Harnesses.antigravityModels("""
        Fetching available models...
        gemini-4-neon-high\tGemini 4 Neon (High)
        gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)
        gemini-4-neon-low\tGemini 4 Neon (Low)
        gemini-4-carbon-medium\tGemini 4 Carbon (Medium)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        gemini-4-neon-high\tGemini 4 Neon (High)
        a line with spaces\tnope
        \tno id
        """)
        precondition(neon.map(\.id) == ["gemini-4-neon", "gemini-4-carbon", "gemini-pro-orchestrator"], "\(neon)")
        precondition(neon[0].name == "Gemini 4 Neon" && neon[0].efforts == ["low", "high", "xhigh"] && neon[0].defaultEffort == "high")
        precondition(neon[1].efforts == ["medium"] && neon[1].defaultEffort == "medium" && neon[2].name == "Orchestrator (Carbon)" && neon[2].efforts.isEmpty)
        precondition(Harnesses.antigravityID(model: "gemini-4-neon", effort: "xhigh") == "gemini-4-neon-xhigh" && Harnesses.antigravityID(model: "gemini-pro-orchestrator", effort: "") == "gemini-pro-orchestrator")
        precondition(Harnesses.antigravityModels("").isEmpty && Harnesses.antigravityModels("error: not signed in").isEmpty)

        precondition(Harnesses.version("codex-cli 0.178.0\n") == "0.178.0" && Harnesses.version("2.1.348 (Claude Code)") == "2.1.348" && Harnesses.version("") == nil && Harnesses.version("no digits") == nil)

        // A choice is made to fit what is offered now.
        let infos: [HarnessKind: HarnessInfo] = [
            .codex: HarnessInfo(kind: .codex, path: "/bin/codex", models: astra),
            .claude: HarnessInfo(kind: .claude, path: nil),
            .antigravity: HarnessInfo(kind: .antigravity, path: "/bin/agy", models: neon),
        ]
        let first = HarnessChoice().fitted(to: infos)
        precondition(first == HarnessChoice(harness: .codex, model: "gpt-6.3-astra", effort: "medium", speed: ""), "Nothing chosen picks the first harness with models and its defaults: \(first)")
        precondition(HarnessChoice(harness: .claude, model: "fable", effort: "max", speed: "fast").fitted(to: infos).harness == .codex, "A harness that is not installed cannot stay chosen")
        let kept = HarnessChoice(harness: .codex, model: "gpt-6.2-sol", effort: "low", speed: "ultrafast")
        precondition(kept.fitted(to: infos) == kept, "A valid choice is left alone")
        precondition(HarnessChoice(harness: .codex, model: "gpt-6.2-sol", effort: "max", speed: "nope").fitted(to: infos) == HarnessChoice(harness: .codex, model: "gpt-6.2-sol", effort: "low", speed: ""))
        precondition(HarnessChoice(harness: .codex, model: "retired", effort: "high", speed: "priority").fitted(to: infos).model == "gpt-6.3-astra")
        precondition(HarnessChoice(harness: .antigravity, model: "gemini-pro-orchestrator", effort: "high", speed: "priority").fitted(to: infos) == HarnessChoice(harness: .antigravity, model: "gemini-pro-orchestrator", effort: "", speed: ""), "A model without levels or tiers has neither")
        precondition(HarnessChoice(harness: .codex, model: "x").fitted(to: [:]) == HarnessChoice(), "With no harness there is nothing to choose")

        // The store: answers are kept between launches; one harness is refreshed on its own; a
        // harness that fails to answer keeps the models it had; one that is gone loses them.
        let suite = "whycode.HarnessTests.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        var asked: [HarnessKind] = [], answers: [HarnessKind: HarnessInfo] = infos
        let lock = NSLock()
        let store = Harnesses(store: prefs) { kind in
            lock.lock(); defer { lock.unlock() }
            asked.append(kind)
            var info = answers[kind]!
            info.checked = Date()
            return info
        }
        func wait(_ what: String, until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(10)
            while !done() {
                precondition(Date() < deadline, "Timed out: \(what)")
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        precondition(store.infos.isEmpty)
        store.refreshStale()
        precondition(store.busy.count == 3)
        wait("first check") { store.busy.isEmpty }
        precondition(Set(asked) == Set(HarnessKind.allCases) && store.infos[.codex]?.models.count == 4 && store.infos[.claude]?.installed == false)
        store.refreshStale()
        precondition(store.busy.isEmpty, "Fresh answers are not asked for again")
        store.refreshStale(now: Date().addingTimeInterval(2 * 86_400))
        wait("stale check") { store.busy.isEmpty }
        precondition(asked.count == 6)
        precondition(Harnesses(store: prefs) { _ in fatalError("Saved answers need no asking") }.infos[.antigravity]?.models.count == 3, "Answers survive a relaunch")
        answers[.codex] = HarnessInfo(kind: .codex, path: "/bin/codex", models: [], problem: "Codex did not say which models it has")
        store.refresh(.codex)
        store.refresh(.codex)
        precondition(store.busy == [.codex])
        wait("codex alone") { store.busy.isEmpty }
        precondition(asked.count == 7 && asked.last == .codex, "Only the harness asked for is checked, and once")
        precondition(store.infos[.codex]?.models.count == 4 && store.infos[.codex]?.problem != nil, "A failed check keeps the last models and says so")
        answers[.codex] = HarnessInfo(kind: .codex, path: nil)
        store.refresh(.codex)
        wait("codex gone") { store.busy.isEmpty }
        precondition(store.infos[.codex]?.models.isEmpty == true && HarnessChoice(harness: .codex, model: "gpt-6.3-astra").fitted(to: store.infos).harness == .antigravity, "An uninstalled harness is no longer offered")

        // Words on the card.
        let now = Date()
        precondition(OrchestratorCard.status(nil, nil, checking: false) == "No harness found on this Mac" && OrchestratorCard.status(nil, .codex, checking: true) == "Checking Codex…")
        precondition(OrchestratorCard.status(HarnessInfo(kind: .codex, path: "/c", models: astra, checked: now.addingTimeInterval(-130)), .codex, checking: false, now: now) == "3 models · checked 2 min ago")
        precondition(OrchestratorCard.status(HarnessInfo(kind: .codex, path: "/c", models: [astra[0]], checked: now.addingTimeInterval(-7300)), .codex, checking: false, now: now) == "1 model · checked 2 h ago")
        precondition(OrchestratorCard.status(HarnessInfo(kind: .codex, path: "/c", checked: now, problem: "Codex did not say which models it has"), .codex, checking: false) == "Codex did not say which models it has")
        precondition(OrchestratorCard.title(.claude, HarnessInfo(kind: .claude), checking: false) == "Claude Code — not installed" && OrchestratorCard.title(.codex, HarnessInfo(kind: .codex, path: "/c", version: "0.178.0", models: astra), checking: false) == "Codex 0.178.0" && OrchestratorCard.title(.antigravity, nil, checking: true) == "Antigravity — looking…")
        precondition(OrchestratorCard.label("xhigh") == "Extra high" && OrchestratorCard.label("low") == "Low" && OrchestratorCard.label("") == "")

        // Speed is drawn as bolts: none for standard, one for the first faster tier, two for the next.
        let tiers = astra[1].speeds
        precondition(OrchestratorCard.bolts("", tiers) == 0 && OrchestratorCard.bolts("priority", tiers) == 1 && OrchestratorCard.bolts("ultrafast", tiers) == 2 && OrchestratorCard.bolts("gone", tiers) == 0 && OrchestratorCard.bolts("priority", []) == 0)
        precondition(OrchestratorCard.speedWords("", []) == "Standard speed only" && OrchestratorCard.speedWords("", tiers) == "Standard speed. Click for faster" && OrchestratorCard.speedWords("ultrafast", tiers) == "Ultrafast speed: The fastest" && OrchestratorCard.speedWords("priority", tiers) == "Fast speed")
        // Every harness names the app its logo comes from; an app that is not there gives no icon and no crash.
        for kind in HarnessKind.allCases { precondition(!HarnessLogo.apps(kind).isEmpty) }
        precondition(OrchestratorCard.Look.allCases.count == 3 && OrchestratorCard.Look(rawValue: "nonsense") == nil)

        // Context window: the harness's own size and its maximum, where it says them.
        precondition(astra[0].window == 272_000 && astra[0].maxWindow == 872_000 && astra[0].windowRange == 256_000...872_000)
        precondition(astra[1].windowRange == 256_000...500_000 && astra[2].window == nil && astra[2].windowRange == nil, "No size is no control")
        precondition(HarnessModel(id: "a", name: "A", window: 200_000, maxWindow: 200_000).windowRange == nil && HarnessModel(id: "a", name: "A", window: 100_000, maxWindow: 400_000).windowRange == 100_000...400_000 && HarnessModel(id: "a", name: "A", window: 0, maxWindow: 400_000).windowRange == nil)
        let roomy = [HarnessKind.codex: HarnessInfo(kind: .codex, models: astra, checked: Date())]
        precondition(HarnessChoice(harness: .codex, model: "gpt-6.3-astra", window: 600_000).fitted(to: roomy).window == 600_000)
        precondition(HarnessChoice(harness: .codex, model: "gpt-6.3-astra", window: 272_000).fitted(to: roomy).window == 0, "The model's own size is the default")
        precondition(HarnessChoice(harness: .codex, model: "gpt-6.3-astra", window: 9_000_000).fitted(to: roomy).window == 872_000 && HarnessChoice(harness: .codex, model: "gpt-6.3-astra", window: 1).fitted(to: roomy).window == 256_000, "A size out of range is brought to the nearest end")
        precondition(HarnessChoice(harness: .codex, model: "gpt-6.2-sol", window: 872_000).fitted(to: roomy).window == 0 && HarnessChoice(harness: .codex, model: "gpt-reserve", window: 300_000).fitted(to: roomy).window == 0, "A model without a range keeps its own size")
        // The window slider: exact ends, whole 8K steps, the model's own size caught near it.
        let span = 256_000...872_000
        precondition(OrchestratorCard.window(at: 0, in: span, own: 272_000) == 256_000 && OrchestratorCard.window(at: 1, in: span, own: 272_000) == 872_000 && OrchestratorCard.window(at: -3, in: span, own: 272_000) == 256_000 && OrchestratorCard.window(at: 7, in: span, own: 272_000) == 872_000)
        precondition(OrchestratorCard.window(at: 0.03, in: span, own: 272_000) == 272_000 && OrchestratorCard.window(at: 0.5, in: span, own: 272_000) == 568_000 && OrchestratorCard.window(at: 0.999, in: 256_000...500_000, own: 500_000) == 500_000)
        precondition(OrchestratorCard.place(256_000, in: span) == 0 && OrchestratorCard.place(872_000, in: span) == 1 && OrchestratorCard.place(564_000, in: span) == 0.5 && OrchestratorCard.place(1, in: span) == 0 && OrchestratorCard.place(5, in: 5...5) == 0)
        precondition(OrchestratorCard.tokens(272_000) == "272K" && OrchestratorCard.tokens(1_000_000) == "1M" && OrchestratorCard.tokens(1_500_000) == "1.5M" && OrchestratorCard.tokens(1_048_576) == "1M" && OrchestratorCard.tokens(900) == "900" && OrchestratorCard.tokens(999_600) == "1000K")
        precondition(OrchestratorCard.contextWords(used: 0, size: 272_000, max: 872_000) == "Context window 272K, up to 872K: empty" && OrchestratorCard.contextWords(used: 436_000, size: 872_000, max: 872_000) == "Context window 872K, the maximum: 50% full" && OrchestratorCard.contextWords(used: 10, size: 0, max: nil) == "Context window 0: unavailable")

        // The value plate above a slider's knob stays within the slider: centred when there is room, held at either end when not, even when it is wider than the slider.
        precondition(TrackSlider.captionLeft(center: 50, width: 40, slider: 100) == 30 && TrackSlider.captionLeft(center: 92, width: 70, slider: 100) == 36 && TrackSlider.captionLeft(center: 8, width: 70, slider: 100) == -6 && TrackSlider.captionLeft(center: 50, width: 300, slider: 100) == -6)

        // Weekly limits, each harness's own figure.
        let weekNow = Date(timeIntervalSince1970: 1_797_000_000), later = "2026-12-18T22:00:00.764482+00:00"
        precondition(WeeklyLimits.date(later) != nil && WeeklyLimits.date("2026-12-21T08:33:07Z") != nil && WeeklyLimits.date("") == nil && WeeklyLimits.date("soon") == nil)
        let claudeWeek = WeeklyLimits.claude(Data(#"{"cachedUsageUtilization":{"fetchedAtMs":1,"utilization":{"five_hour":{"utilization":77,"resets_at":"\#(later)"},"seven_day":{"utilization":9,"utilization_precise":8.9,"resets_at":"\#(later)"}}}}"#.utf8), now: weekNow)
        precondition(claudeWeek.count == 1 && claudeWeek[0].used == 8.9 && claudeWeek[0].group.isEmpty, "Only the week counts, not the five hours")
        precondition(WeeklyLimits.claude(Data(#"{"cachedUsageUtilization":{"utilization":{"seven_day":{"utilization":140,"resets_at":"\#(later)"}}}}"#.utf8), now: weekNow).first?.used == 100)
        precondition(WeeklyLimits.claude(Data(#"{"cachedUsageUtilization":{"utilization":{"seven_day":{"utilization":9,"resets_at":"2020-01-01T00:00:00Z"}}}}"#.utf8), now: weekNow).isEmpty, "A week that is over says nothing")
        precondition(WeeklyLimits.claude(Data("{}".utf8), now: weekNow).isEmpty && WeeklyLimits.claude(Data("not json".utf8), now: weekNow).isEmpty && WeeklyLimits.claude(Data(), now: weekNow).isEmpty)
        let ahead = Int(weekNow.timeIntervalSince1970) + 3600
        let codexLog = """
        {"timestamp":"a","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":12.0,"window_minutes":10080,"resets_at":\(ahead)},"secondary":null}}}
        {"timestamp":"b","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":80.0,"window_minutes":300,"resets_at":\(ahead)},"secondary":{"used_percent":51.0,"window_minutes":10080,"resets_at":\(ahead)}}}}
        {"timestamp":"c","payload":{"type":"token_count","rate_limits":{"limit_id":"other","primary":{"used_percent":99.0,"window_minutes":10080,"resets_at":\(ahead)}}}}
        {"timestamp":"d","payload":{"type":"agent_message","text":"about \\"rate_limits\\""}}
        {"broken
        """
        precondition(WeeklyLimits.codex(Data(codexLog.utf8), now: weekNow)?.used == 51, "The last weekly window of Codex's own limit, not the 5-hour one, not another limit")
        precondition(WeeklyLimits.codex(Data(codexLog.utf8), now: weekNow.addingTimeInterval(7200)) == nil && WeeklyLimits.codex(Data(), now: weekNow) == nil && WeeklyLimits.codex(Data("\n\n{}".utf8), now: weekNow) == nil)
        let logs = FileManager.default.temporaryDirectory.appending(path: "whycode-limits-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: logs.appending(path: "2026/12/16"), withIntermediateDirectories: true)
        try! Data(codexLog.utf8).write(to: logs.appending(path: "2026/12/16/rollout-old.jsonl"))
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -500)], ofItemAtPath: logs.appending(path: "2026/12/16/rollout-old.jsonl").path)
        try! Data(#"{"payload":{"type":"token_count"}}"#.utf8).write(to: logs.appending(path: "2026/12/16/rollout-new.jsonl"))
        try! Data("x".utf8).write(to: logs.appending(path: "2026/12/16/notes.txt"))
        precondition(WeeklyLimits.codexLatest(logs, now: weekNow)?.used == 51, "A newer log without a reading falls through to the one that has it")
        precondition(WeeklyLimits.codexLatest(logs.appending(path: "missing"), now: weekNow) == nil)
        try? FileManager.default.removeItem(at: logs)
        let agyWeek = WeeklyLimits.antigravity(Data(#"warning\n{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.1},{"window":"weekly","remaining_fraction":0.9,"reset_time":"2026-12-21T08:33:07Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":1,"reset_time":""}]},{"name":"No week","buckets":[{"window":"5h","remaining_fraction":0.5}]}]}}}"#.utf8), now: weekNow)
        precondition(agyWeek.map(\.group) == ["Gemini", "Claude & GPT"] && abs(agyWeek[0].used - 10) < 0.001 && agyWeek[1].used == 0 && agyWeek[1].resets == nil && agyWeek[0].resets != nil)
        precondition(WeeklyLimits.antigravity(Data("agy: not signed in".utf8), now: weekNow).isEmpty && WeeklyLimits.antigravity(Data(), now: weekNow).isEmpty)
        precondition(WeeklyLimits.words(.codex, [WeeklyLimit(used: 50.6)]) == "Codex weekly limit: 51% used" && WeeklyLimits.words(.antigravity, agyWeek) == "Antigravity weekly limit: Gemini 10% used, Claude & GPT 0% used" && WeeklyLimits.words(.claude, nil) == "Claude Code weekly limit: no reading" && WeeklyLimits.words(.claude, []) == "Claude Code weekly limit: no reading")
        precondition(WeeklyLimits.left(until: weekNow.addingTimeInterval(3 * 86400 + 14 * 3600 + 1800), now: weekNow) == "3d 14h" && WeeklyLimits.left(until: weekNow.addingTimeInterval(3599), now: weekNow) == "0d 0h" && WeeklyLimits.left(until: weekNow.addingTimeInterval(-99999), now: weekNow) == "0d 0h" && WeeklyLimits.left(until: weekNow.addingTimeInterval(7 * 86400), now: weekNow) == "7d 0h")
        // Claude Code's fast mode is paid from extra usage credits: say so, and say when there are none.
        precondition(WeeklyLimits.claudeCredits(Data(#"{"cachedUsageUtilization":{"utilization":{"extra_usage":{"is_enabled":false,"spend_limit_reached":false}}}}"#.utf8)) == false)
        precondition(WeeklyLimits.claudeCredits(Data(#"{"cachedUsageUtilization":{"utilization":{"extra_usage":{"is_enabled":true,"spend_limit_reached":false}}}}"#.utf8)) == true)
        precondition(WeeklyLimits.claudeCredits(Data(#"{"cachedUsageUtilization":{"utilization":{"extra_usage":{"is_enabled":true,"spend_limit_reached":true}}}}"#.utf8)) == false, "Credits that are spent are no credits")
        precondition(WeeklyLimits.claudeCredits(Data(#"{"cachedUsageUtilization":{"utilization":{}}}"#.utf8)) == nil && WeeklyLimits.claudeCredits(Data("junk".utf8)) == nil && WeeklyLimits.claudeCredits(Data()) == nil)
        let fastOnly = [HarnessSpeed(id: "fast", name: "Fast")]
        precondition(OrchestratorCard.speedName("fast", fastOnly, paid: true, credits: true) == "Fast · extra credits" && OrchestratorCard.speedName("fast", fastOnly, paid: true, credits: nil) == "Fast · extra credits" && OrchestratorCard.speedName("fast", fastOnly, paid: true, credits: false) == "No extra credits" && OrchestratorCard.speedName("", fastOnly, paid: true, credits: true) == "Standard" && OrchestratorCard.speedName("fast", fastOnly, paid: false, credits: false) == "Fast")
        precondition(OrchestratorCard.speedWords("", fastOnly, paid: true, credits: true) == "Standard speed. Fast uses extra usage credits" && OrchestratorCard.speedWords("fast", fastOnly, paid: true, credits: nil) == "Fast speed. It uses extra usage credits" && OrchestratorCard.speedWords("fast", fastOnly, paid: true, credits: false).hasPrefix("Fast needs extra usage credits") && OrchestratorCard.speedWords("fast", fastOnly, paid: false, credits: false) == "Fast speed" && OrchestratorCard.speedWords("", [], paid: true, credits: false) == "Standard speed only")
        let paidWeek = WeeklyLimits(read: { _, _ in [] }, credits: { true })
        paidWeek.refresh([.claude], now: weekNow)
        let paidLimit = Date().addingTimeInterval(5)
        while paidWeek.checked == nil && Date() < paidLimit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(paidWeek.claudeCredits == true)

        // The store asks only for the harnesses it is given, off the main thread, and not again while fresh.
        var weekAsked: [HarnessKind] = []
        let weekLock = NSLock()
        let week = WeeklyLimits { kind, _ in weekLock.lock(); weekAsked.append(kind); weekLock.unlock(); return kind == .codex ? [WeeklyLimit(used: 51)] : [] }
        week.refresh([], now: weekNow)
        week.refresh([.codex, .claude], now: weekNow)
        week.refresh([.codex, .claude], now: weekNow)
        let limit = Date().addingTimeInterval(5)
        while week.checked == nil && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(week.limits[.codex] == [WeeklyLimit(used: 51)] && week.limits[.claude] == [] && week.limits[.antigravity] == nil && weekAsked.count == 2)
        week.refresh([.codex, .claude], olderThan: 240, now: weekNow.addingTimeInterval(60))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(weekAsked.count == 2, "A fresh reading is not read again")
        week.refresh([.codex, .claude, .antigravity], olderThan: 240, now: weekNow.addingTimeInterval(60))
        let limit2 = Date().addingTimeInterval(5)
        while weekAsked.count < 5 && Date() < limit2 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(weekAsked.count == 5, "A harness connected since then is read at once")

        // The orchestrator's turn on Codex: its event lines, as Codex really prints them.
        func codexEvent(_ text: String) -> CodexTurn.Event { CodexTurn.event(Data(text.utf8)) }
        precondition(codexEvent(#"{"type":"thread.started","thread_id":"01a2"}"#) == .thread("01a2"))
        precondition(codexEvent(#"{"type":"item.completed","item":{"id":"item_6","type":"agent_message","text":"ok","phase":"final_answer"}}"#) == .message("ok"))
        precondition(codexEvent(#"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"deprecated","severity":"warning"}}"#) == .other, "A warning is not an answer and not a failure")
        precondition(codexEvent(#"{"type":"turn.completed","usage":{"input_tokens":24348,"output_tokens":5}}"#) == .finished(context: nil) && codexEvent(#"{"type":"turn.completed"}"#) == .finished(context: nil))
        precondition(codexEvent(#"{"type":"turn.failed","error":{"message":"limit reached"}}"#) == .failed("limit reached") && codexEvent(#"{"type":"error","message":"no network"}"#) == .failed("no network"))
        precondition(codexEvent("") == .other && codexEvent("not json") == .other && codexEvent(#"{"type":"turn.started"}"#) == .other && codexEvent(#"{"type":"item.completed","item":{"type":"agent_message","text":""}}"#) == .other && codexEvent(#"{"type":"thread.started"}"#) == .other)
        let turnChoice = HarnessChoice(harness: .codex, model: "gpt-6.3-astra", effort: "high", speed: "priority", window: 600_000)
        let small = HarnessChoice(harness: .codex, window: 300_000)
        let reduced = CodexTurn.arguments(small, thread: "continued", folder: nil, used: 500_009)
        precondition(reduced.contains("model_auto_compact_token_limit=270000") && reduced.contains("model_auto_compact_token_limit_scope=\"total\""))
        precondition(!CodexTurn.arguments(small, thread: nil, folder: nil, used: 500_009).contains(where: { $0.contains("compact") }))
        precondition(!CodexTurn.arguments(small, thread: "continued", folder: nil, used: 12_009).contains(where: { $0.contains("compact") }))
        let standard = CodexTurn.arguments(HarnessChoice(harness: .codex), thread: "continued", folder: nil, used: 500_009, defaultWindow: 272_000)
        precondition(standard.contains("model_context_window=272000") && standard.contains("model_auto_compact_token_limit=244800"))
        precondition(CodexContext.compactLimit(used: nil, size: 300_000) == nil)
        precondition(OrchestratorCard.window(at: 44.0/616, in: span, own: 272_000) == 300_000)
        precondition(OrchestratorCard.contextWords(used: nil, size: 300_000, max: nil).hasSuffix("no reading"))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let day = home.appendingPathComponent("sessions/2026/12/17")
        try! FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let threadID = "01a2842a-ffff-7111-8111-333333333333"
        let log = day.appendingPathComponent("rollout-test-" + threadID + ".jsonl")
        let reader = CodexUsageReader(home: home)
        let snapshot = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":524000},"last_token_usage":{"input_tokens":500000,"cached_input_tokens":480000,"output_tokens":9,"total_tokens":500009}}}}"#
        let after = #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":12000,"output_tokens":9,"cached_input_tokens":10000}}}}"#
        try! Data((snapshot + "\ninvalid\n" + after).utf8).write(to: log)
        precondition(reader.update(thread: "../invalid") == nil && reader.update(thread: threadID) == 500_009)
        precondition(reader.update(thread: threadID) == nil)
        let append = try! FileHandle(forWritingTo: log)
        _ = try! append.seekToEnd()
        try! append.write(contentsOf: Data("\n".utf8))
        try! append.close()
        precondition(reader.update(thread: threadID) == 12_009)
        let turnFolder = URL(fileURLWithPath: "/tmp/a project")
        precondition(CodexTurn.arguments(turnChoice, thread: nil, folder: turnFolder) == ["exec", "--json", "--skip-git-repo-check", "-m", "gpt-6.3-astra", "-c", "model_reasoning_effort=high", "-c", "service_tier=priority", "-c", "model_context_window=600000", "-s", "read-only", "-C", "/tmp/a project", "-"], "A new conversation is read-only, in the project")
        precondition(CodexTurn.arguments(HarnessChoice(harness: .codex), thread: "01a2", folder: turnFolder, images: [URL(fileURLWithPath: "/tmp/a.png")]) == ["exec", "resume", "01a2", "--json", "--skip-git-repo-check", "-i", "/tmp/a.png", "-"], "A continued one names its thread and nothing it cannot change")
        precondition(CodexTurn.prompt("hi", files: []) == "hi" && CodexTurn.prompt("hi", files: [URL(fileURLWithPath: "/tmp/a b.txt")]) == "hi\nAttached files:\n- /tmp/a b.txt" && CodexTurn.prompt("", files: [URL(fileURLWithPath: "/tmp/a.png")]) == "Attached files:\n- /tmp/a.png")
        precondition(CodexTurn.images([URL(fileURLWithPath: "/a.PNG"), URL(fileURLWithPath: "/b.txt"), URL(fileURLWithPath: "/c")]).map(\.lastPathComponent) == ["a.PNG"])
        // One request at a time; the answer grows piece by piece; the next request continues the thread; failures are said in words.
        var turnLaunches: [[String]] = [], turnHeard: [String] = []
        var turnFeed: ((Data) -> Void)?, turnFinish: ((Int32, String) -> Void)?
        let talk = OrchestratorRun { arguments, _, _, line, end in turnLaunches.append(arguments); turnFeed = line; turnFinish = end; return Process() }
        talk.send("one", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        talk.send("ignored while busy", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        precondition(talk.busy && turnLaunches.count == 1)
        turnFeed?(Data(#"{"type":"thread.started","thread_id":"t1"}"#.utf8))
        turnFeed?(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"Looking."}}"#.utf8))
        turnFeed?(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"Done."}}"#.utf8))
        turnFeed?(Data(#"{"type":"turn.completed","usage":{"input_tokens":24401,"last_token_usage":{"total_tokens":500}}}"#.utf8))
        turnFinish?(0, "")
        precondition(turnHeard == ["Looking.", "Looking.\n\nDone.", "Looking.\n\nDone."] && !talk.busy && talk.contextUsed == 500)
        talk.send("two", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        precondition(turnLaunches.count == 2 && Array(turnLaunches[1].prefix(3)) == ["exec", "resume", "t1"])
        turnFeed?(Data(#"{"type":"turn.failed","error":{"message":"limit reached"}}"#.utf8))
        turnFinish?(1, "boom")
        precondition(turnHeard.last == "Codex could not answer: limit reached" && !talk.busy)
        talk.send("three", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        turnFinish?(2, "codex: command not found")
        precondition(turnHeard.last == "Codex stopped (exit 2). codex: command not found")
        talk.send("four", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        turnFinish?(0, "")
        precondition(turnHeard.last == "Codex finished without an answer.")
        let turnBefore = turnLaunches.count
        talk.send("five", files: [], choice: HarnessChoice(harness: .claude, model: "opus"), folder: turnFolder) { turnHeard.append($0) }
        precondition(turnLaunches.count == turnBefore && !talk.busy && turnHeard.last?.hasPrefix("Choose Codex") == true, "An unconfigured Claude connection cannot start a process")
        // Stopping keeps what has arrived, says so, and leaves the conversation usable.
        talk.stop()
        precondition(!talk.busy, "Nothing to stop is not an error")
        talk.send("six", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        turnFeed?(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"Half of it"}}"#.utf8))
        talk.stop()
        turnFinish?(15, "")
        precondition(turnHeard.last == "Half of it\n\nStopped." && !talk.busy)
        talk.send("seven", files: [], choice: turnChoice, folder: turnFolder) { turnHeard.append($0) }
        turnFeed?(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"Fine again"}}"#.utf8))
        turnFinish?(0, "")
        precondition(turnHeard.last == "Fine again", "A stop does not mark the next answer as stopped")
        precondition(OrchestratorRun { _, _, _, _, _ in nil }.busy == false)
        let dead = OrchestratorRun { _, _, _, _, _ in nil }
        dead.send("x", files: [], choice: turnChoice, folder: nil) { turnHeard.append($0) }
        precondition(turnHeard.last == "Codex could not be started." && !dead.busy)

        // Default models: a project follows the node's default until it has a choice of its own.
        let defaultsSuite = "whycode-defaults-\(UUID().uuidString)", shelf = UserDefaults(suiteName: defaultsSuite)!
        let known = Harnesses(store: shelf) { kind in HarnessInfo(kind: kind, models: kind == .codex ? astra : [], checked: Date()) }
        HarnessKind.allCases.forEach { known.refresh($0) }
        let knownLimit = Date().addingTimeInterval(5)
        while !known.busy.isEmpty && Date() < knownLimit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let place = URL(fileURLWithPath: "/tmp/some project")
        precondition(NodeDefaults.choice(NodeDefaults.task, store: shelf) == HarnessChoice() && NodeDefaults.name(NodeDefaults.task, harnesses: known, store: shelf) == "Codex · GPT-6.3-Astra", "With nothing set, the harness's own first model")
        shelf.set("codex", forKey: NodeDefaults.orchestrator + ".harness"); shelf.set("gpt-6.2-sol", forKey: NodeDefaults.orchestrator + ".model"); shelf.set("high", forKey: NodeDefaults.orchestrator + ".effort")
        precondition(OrchestratorCard.choice(for: place, harnesses: known, store: shelf).model == "gpt-6.2-sol", "A project with no choice takes the default")
        shelf.set("codex", forKey: OrchestratorCard.key(for: place) + ".harness"); shelf.set("gpt-6.3-astra", forKey: OrchestratorCard.key(for: place) + ".model")
        precondition(OrchestratorCard.choice(for: place, harnesses: known, store: shelf).model == "gpt-6.3-astra" && OrchestratorCard.choice(for: URL(fileURLWithPath: "/tmp/another"), harnesses: known, store: shelf).model == "gpt-6.2-sol", "Its own choice wins, for that project only")
        shelf.set("gone-model", forKey: NodeDefaults.task + ".model"); shelf.set("codex", forKey: NodeDefaults.task + ".harness")
        precondition(NodeDefaults.name(NodeDefaults.task, harnesses: known, store: shelf) == "Codex · GPT-6.3-Astra", "A default that no longer exists falls back")
        shelf.removePersistentDomain(forName: defaultsSuite)

        // Favourite support models: starred and unstarred, in the order starred.
        let starA = SupportFavourites.id(.codex, "gpt-6.3-astra"), starB = SupportFavourites.id(.antigravity, "gemini-4-neon")
        var stars = SupportFavourites.toggled(starA, in: "")
        stars = SupportFavourites.toggled(starB, in: stars)
        precondition(starA == "codex/gpt-6.3-astra" && SupportFavourites.list(stars) == [starA, starB])
        stars = SupportFavourites.toggled(starA, in: stars)
        precondition(SupportFavourites.list(stars) == [starB] && SupportFavourites.list(SupportFavourites.toggled(starB, in: stars)).isEmpty)
        precondition(SupportFavourites.toggled("", in: stars) == stars && SupportFavourites.toggled("a\nb", in: stars) == stars && SupportFavourites.list("").isEmpty && SupportFavourites.list("\n\nx\n") == ["x"], "Nothing broken is stored")

        // A project is a repository: found from any folder inside it; a new private one is made
        // locally with a first commit and offered to GitHub.
        precondition(Repository.valid("my-repo_1.0") && !Repository.valid("") && !Repository.valid("has space") && !Repository.valid("a/b") && !Repository.valid("..") && !Repository.valid("x.git") && !Repository.valid("имя") && !Repository.valid(String(repeating: "a", count: 101)))
        let yard = FileManager.default.temporaryDirectory.appendingPathComponent("whycode-repo-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: yard, withIntermediateDirectories: true)
        precondition(Repository.root(of: yard) == nil, "A plain folder is not a project")
        var ghCalls: [[String]] = [], ghWorks = true
        let quietRun: Repository.Run = { tool, arguments, folder in
            if tool == "gh" { ghCalls.append(arguments); return (ghWorks, ghWorks ? "" : "warning\nYou are not logged into any GitHub hosts.") }
            let identity = tool == "git" && arguments.first == "commit" ? ["-c", "user.name=t", "-c", "user.email=t@t"] : []
            return Repository.tool(tool, identity + arguments, folder)
        }
        guard case .published(let born) = Repository.create("fresh-one", in: yard, run: quietRun) else { fatalError("A new repository must be made") }
        precondition(born.lastPathComponent == "fresh-one" && FileManager.default.fileExists(atPath: born.appendingPathComponent("README.md").path))
        precondition(ghCalls == [["repo", "create", "fresh-one", "--private", "--source", born.path, "--remote", "origin", "--push"]], "Private, from this folder, pushed")
        precondition(Repository.tool("git", ["log", "--oneline"], born).out.contains("Start fresh-one") && Repository.tool("git", ["branch", "--show-current"], born).out.contains("main"))
        let inner = born.appendingPathComponent("deep/er", isDirectory: true)
        try! FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        precondition(Repository.root(of: inner)?.resolvingSymlinksInPath().path == born.resolvingSymlinksInPath().path, "A folder inside opens the repository it is in")
        precondition(Repository.create("fresh-one", in: yard, run: quietRun) == .failed("\(born.path) already exists.") && Repository.create("bad name", in: yard, run: quietRun) != .published(yard) && ghCalls.count == 1, "Nothing is made over what exists or under a bad name")
        ghWorks = false
        guard case .local(let alone, let why) = Repository.create("offline", in: yard, run: quietRun) else { fatalError("Without GitHub the local repository stays") }
        precondition(why == "You are not logged into any GitHub hosts." && Repository.root(of: alone) != nil)
        // With no name for commits there is no first commit, and nothing is pushed.
        ghWorks = true
        let noCommit: Repository.Run = { tool, arguments, folder in
            if tool == "git" && arguments.first == "commit" { return (false, "") }
            return quietRun(tool, arguments, folder)
        }
        guard case .published = Repository.create("no-identity", in: yard, run: noCommit) else { fatalError() }
        precondition(ghCalls.last?.contains("--push") == false)
        try? FileManager.default.removeItem(at: yard)

        // A run that outlives whycode: Codex writes to a file; a new whycode finds the run and reads it.
        let shelfRoot = FileManager.default.temporaryDirectory.appendingPathComponent("whycode-journal-\(UUID().uuidString)", isDirectory: true)
        let runBook = OrchestratorRun.journal(for: URL(fileURLWithPath: "/tmp/My Project"), in: shelfRoot)
        precondition(runBook.lastPathComponent.hasPrefix("My Project-") && runBook != OrchestratorRun.journal(for: URL(fileURLWithPath: "/other/My Project"), in: shelfRoot) && runBook == OrchestratorRun.journal(for: URL(fileURLWithPath: "/tmp/My Project"), in: shelfRoot), "One folder per project, the same every time")
        // A stand-in for Codex: says one thing, waits, says the rest and that it has finished.
        let slowTool = shelfRoot.appendingPathComponent("slow.sh")
        try! FileManager.default.createDirectory(at: shelfRoot, withIntermediateDirectories: true)
        try! "#!/bin/sh\ncat > /dev/null\necho '{\"type\":\"thread.started\",\"thread_id\":\"th-9\"}'\necho '{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"First half\"}}'\nsleep 1.2\necho '{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Second half\"}}'\necho '{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":999999,\"last_token_usage\":{\"total_tokens\":4321}}}'\n".write(to: slowTool, atomically: true, encoding: .utf8)
        func runSpin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
            let limit = Date().addingTimeInterval(seconds)
            while !done() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        var runBefore: OrchestratorRun? = OrchestratorRun()
        runBefore!.tool = ["/bin/sh", slowTool.path]
        precondition(runBefore!.open(runBook).chat.isEmpty && runBefore!.open(runBook).pending == nil, "Nothing kept yet")
        var runEarly = ""
        let keptAsked = [BoardTask.Exchange(request: "old", answer: "old answer"), BoardTask.Exchange(request: "now")]
        runBefore!.send("now", files: [], choice: turnChoice, folder: nil, index: 1) { runEarly = $0 }
        runBefore!.remember(keptAsked)
        runSpin(3) { runEarly == "First half" }
        precondition(runEarly == "First half" && runBefore!.busy, "The answer is read from the file as it grows")
        // whycode goes away in the middle of the answer. The run goes on by itself.
        runBefore = nil
        let runAfter = OrchestratorRun()
        let runFound = runAfter.open(runBook)
        precondition(runFound.pending == 1 && runFound.chat.count == 2 && runFound.chat[0].answer == "old answer" && runFound.chat[1].answer == nil, "The chat is back and the run is found")
        var runLate = ""
        runAfter.follow { runLate = $0 }
        precondition(runAfter.busy)
        runSpin(6) { !runAfter.busy }
        precondition(!runAfter.busy && runLate == "First half\n\nSecond half" && runAfter.contextUsed == 4321, "The whole answer, read runAfter the restart: got \(runLate)")
        precondition(!FileManager.default.fileExists(atPath: runBook.appendingPathComponent("run.json").path), "A finished run is no longer waited for")
        runAfter.remember([keptAsked[0], BoardTask.Exchange(request: "now", answer: runLate)])
        // Started a runThird time: nothing is under way, the chat and the conversation to resume are there.
        let runThird = OrchestratorRun()
        runThird.tool = ["/bin/sh", slowTool.path]
        let runCalm = runThird.open(runBook)
        precondition(runCalm.pending == nil && runCalm.chat.last?.answer == "First half\n\nSecond half" && runThird.contextUsed == 4321)
        // A run that ended while whycode was away is read whole at once.
        var runQuick = ""
        runThird.send("again", files: [], choice: turnChoice, folder: nil, index: 2) { runQuick = $0 }
        runThird.remember(runCalm.chat + [BoardTask.Exchange(request: "again")])
        runSpin(6) { !runThird.busy }
        precondition(runQuick == "First half\n\nSecond half")
        // Stopped runAfter a restart: the process is ended by its number, what arrived stays.
        let runFourth = OrchestratorRun()
        runFourth.tool = ["/bin/sh", "-c", "cat > /dev/null; echo '{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"Begun\"}}'; exec sleep 30"]
        _ = runFourth.open(runBook)
        var runCut = ""
        runFourth.send("long", files: [], choice: turnChoice, folder: nil, index: 0) { runCut = $0 }
        runFourth.remember([BoardTask.Exchange(request: "long")])
        runSpin(3) { runCut == "Begun" }
        let runFifth = OrchestratorRun()
        precondition(runFifth.open(runBook).pending == 0)
        runFifth.follow { runCut = $0 }
        runSpin(1)
        precondition(runFifth.busy, "Still running runAfter the restart")
        runFifth.stop()
        runSpin(5) { !runFifth.busy }
        precondition(!runFifth.busy && runCut == "Begun\n\nStopped.", "got \(runCut)")
        // A broken note of a run, or one for a request that is not in the chat, is dropped.
        try! Data("not json".utf8).write(to: runBook.appendingPathComponent("run.json"))
        precondition(OrchestratorRun().open(runBook).pending == nil)
        try! JSONEncoder().encode(OrchestratorRun.Started(id: "x", pid: 1, index: 99)).write(to: runBook.appendingPathComponent("run.json"))
        precondition(OrchestratorRun().open(runBook).pending == nil && !FileManager.default.fileExists(atPath: runBook.appendingPathComponent("run.json").path))
        try? FileManager.default.removeItem(at: shelfRoot)

        // The shell helper: output, a command that is not there, a timeout, stopping once enough has come.
        precondition(String(decoding: Harnesses.shell("printf hello", timeout: 10).output, as: UTF8.self) == "hello")
        precondition(Harnesses.shell("whycode_no_such_harness_xyz --version", timeout: 10).status != 0)
        let started = Date()
        _ = Harnesses.shell("sleep 30", timeout: 1)
        precondition(Date().timeIntervalSince(started) < 8, "A harness that hangs is given up on")
        let early = Harnesses.shell("read line; echo \"got $line\"; sleep 30", input: "ping\n", timeout: 10) { String(decoding: $0, as: UTF8.self).contains("got ping") }
        precondition(early.status == 0 && String(decoding: early.output, as: UTF8.self).contains("got ping"))

        var routerDone = false
        Task { @MainActor in
            try! await RouterTests.run()
            routerDone = true
        }
        wait("OpenRouter") { routerDone }

        // The real harnesses on this Mac, if any: asked the way the app asks them.
        if CommandLine.arguments.contains("--live") {
            for kind in HarnessKind.allCases {
                let info = Harnesses.ask(kind)
                let model = info.models.first { $0.listed }
                print("live \(kind.name): \(info.installed ? "v\(info.version ?? "?")" : "not installed"), \(info.models.count) models, first \(model?.name ?? "—") levels \(model?.efforts ?? []) speeds \(model?.speeds.map(\.name) ?? [])\(info.problem.map { ", problem: \($0)" } ?? "")")
            }
        }
        print("Harnesses passed: Codex, Claude Code and Antigravity catalogs, broken answers, fitting a choice, keeping and refreshing answers, card wording, speed bolts, logos, context window, weekly limits, orchestrator turn, shell helper")
    }
}
