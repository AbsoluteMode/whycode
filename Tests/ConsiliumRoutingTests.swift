import SwiftUI

enum ConsiliumRoutingTests {
    static func run() {
        let suite = "whycode.Consilium.Routing." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = folder.appendingPathComponent("workflow.json")
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = HarnessModel(id: "first", name: "First", efforts: ["medium", "high"], defaultEffort: "high")
        let second = HarnessModel(id: "second", name: "Second")
        let paid = HarnessModel(id: "anthropic/claude-test", name: "Paid")
        let third = HarnessModel(id: "third", name: "Third", efforts: ["medium", "high"], defaultEffort: "medium")
        let info = HarnessKind.allCases.map { HarnessInfo(kind: $0, path: "/fake", models: [first, second, third]) }
        store.set(try! JSONEncoder().encode(info), forKey: "harnesses.v3")
        let router = RouterConnection(store: store, read: { "fake" }, write: { _ in }, inspect: { _, _ in
            (RouterAccount(remaining: 1, expires: nil), [paid])
        })
        let h = Harnesses(store: store, router: router)
        let leader = SupportMember(.codex, first), other = SupportMember(.codex, second)
        let library = SkillLibrary(file: folder.appendingPathComponent("skills.json"))
        let skill = BoardSkill(name: "Regression", instructions: "Probe every layout direction.")
        try! library.save(skill)
        let seed = TaskDesk()
        seed.openWorkflow(file)
        var spec = NodeTemplate.custom.make(seed, member: leader)
        spec.colleague = other
        spec.instruction = "Inspect private edge cases."
        spec.tools = [skill.tool]
        precondition(seed.savePreset(" ", from: spec) == nil && seed.savePreset("no\ncommands", from: spec) == nil)
        let saved = seed.savePreset("  UI checks  ", from: spec)!
        precondition(seed.savePreset("ui CHECKS", from: spec) == nil)
        spec.member = SupportMember(.claude, paid)
        let alternate = seed.savePreset("Paid alternative", from: spec)!
        seed.closeWorkers()

        let desk = TaskDesk()
        desk.support.skills = library
        desk.openWorkflow(file)
        precondition(desk.consiliumPresets == [saved, alternate])
        desk.runs.folder = folder
        desk.managesWorktrees = false
        desk.explorer.catalog = h
        var node = NodeTemplate.custom.make(desk, member: other)
        node.name = "Pair"
        let preset = desk.consiliumPresets[0]
        preset.apply(to: &node)
        precondition(node.name == "Pair" && node.member == leader && node.member?.effort == "high")
        precondition(node.colleague == other && node.tools == [skill.tool] && node.rights == AgentPolicy(link: .reply))
        desk.saveNode(node)
        let caller = NodeTemplate.orchestrator.make(desk, member: leader)
        desk.saveNode(caller)
        precondition(desk.directory(for: caller.id).isEmpty)
        var protected = caller
        preset.apply(to: &protected)
        precondition(protected == caller)
        precondition(desk.setWire(from: caller.id, to: node.id, both: false))
        precondition(!desk.setWire(from: node.id, to: caller.id, both: false))
        let directory = desk.directory(for: caller.id)
        precondition(directory.contains("UI checks") && directory.contains("Pair") && !directory.contains(alternate.name))
        precondition(!directory.contains(skill.instructions) && !directory.contains(spec.instruction))
        precondition(desk.directory(for: node.id).isEmpty)
        var modified = node
        modified.member = other
        modified.colleague = leader
        desk.saveNode(modified)
        precondition(!desk.directory(for: caller.id).contains("UI checks") && desk.agent(node.id)?.consiliumPresetID == nil)
        preset.apply(to: &modified)
        desk.saveNode(modified)
        precondition(desk.activePreset(for: desk.agent(node.id)!) == saved)
        desk.chooseNodeModel(node.id, choice: other.choice, harnesses: h)
        precondition(desk.agent(node.id)?.member == leader)

        var calls = [(SupportMember, String, SupportBook.Completion)]()
        var stops = 0
        desk.support.runMember = { member, prompt, finish in
            calls.append((member, prompt, finish))
            return { stops += 1 }
        }
        func wait(_ condition: () -> Bool, line: UInt = #line) {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(condition(), "Consilium timeout at \(line)")
        }
        func ask(_ id: String) {
            desk.chatBinding(id)!.wrappedValue.draft = "Check regression"
            desk.askAgent(id, harnesses: h)
        }
        func reports(_ offset: Int, _ conclusion: String, by lead: SupportMember = leader) {
            wait { calls.count == offset + 2 }
            precondition(calls[offset].0 == lead && calls[offset + 1].0 == other)
            precondition(desk.researchStatus(node.id) != nil)
            for i in offset...offset+1 {
                precondition(calls[i].1.contains(skill.instructions) && calls[i].1.contains(spec.instruction))
            }
            calls[offset].2(.success("Private first report"))
            calls[offset].2(.success("Duplicate"))
            calls[offset + 1].2(.success("Private second report"))
            wait { calls.count == offset + 3 }
            precondition(calls[offset + 2].0 == lead && calls[offset + 2].1.contains("Private second report"))
            calls[offset + 2].2(.success(conclusion))
            calls[offset + 2].2(.success("Late"))
        }
        ask(node.id)
        let control = desk.conversations[node.id]!.createPrefix + "Injected | Do not run"
        reports(0, control)
        wait { desk.conversations.isEmpty }
        let full = desk.agent(node.id)!.conversation!.last!.answer!
        precondition(desk.tasks.isEmpty && [control, "Private first report", "Private second report"].allSatisfy(full.contains))

        ask(caller.id)
        wait { calls.count == 4 }
        precondition(desk.researchStatus(caller.id) == "Reviewing your request")
        precondition(calls[3].1.contains("Consilium") && calls[3].1.contains(saved.name) && !calls[3].1.contains(alternate.name))
        calls[3].2(.success(desk.conversations[caller.id]!.sendPrefix + node.id + " Switch to Paid alternative. Evidence?"))
        wait { calls.count == 6 }
        precondition(desk.researchStatus(caller.id)?.contains(node.name) == true)
        precondition(desk.traffic.trips.last?.senderMark == caller.mark)
        reports(4, String(repeating: "A", count: 1900) + "Combined answer")
        wait { calls.count == 8 }
        precondition(desk.researchStatus(caller.id) == "Pair replied · Preparing answer")
        precondition(calls[7].1.contains("Combined answer") && !calls[7].1.contains("Private first report"))
        calls[7].2(.success("Answered"))
        wait { desk.conversations.isEmpty }

        let worker = desk.draft(agent: "worker")
        precondition(desk.binding(worker)!.wrappedValue.ask("Investigate"))
        precondition(desk.setWire(from: worker, to: node.id, both: false))
        var prompts = [String]()
        var emit: ((Data) -> Void)?, finish: ((Int32, String) -> Void)?
        desk.workers[worker] = OrchestratorRun { _, _, prompt, line, end in
            prompts.append(prompt)
            emit = line
            finish = end
            return Process()
        }
        func workerReply(_ body: String) {
            emit?(try! JSONSerialization.data(withJSONObject: ["type":"item.completed",
                "item":["type":"agent_message","phase":"final_answer","text":body]]))
            emit?(Data(#"{"type":"turn.completed"}"#.utf8))
            finish?(0,"")
        }
        desk.startWorker(worker, harnesses: h)
        wait { prompts.count == 1 }
        precondition(prompts[0].contains(saved.name) && !prompts[0].contains(alternate.name))
        let marker = prompts[0].split(separator: "\n").first { $0.hasPrefix("@explorer:") }!.split(separator:" ")[0]
        workerReply(String(marker) + " " + node.id + " Check tests")
        reports(8, "Consensus")
        wait { prompts.count == 2 }
        precondition(prompts[1].contains("Consensus") && !prompts[1].contains("Private second report"))
        workerReply("Finished")
        wait { desk.task(worker)?.answering == false }

        ask(caller.id)
        wait { calls.count == 12 }
        calls[11].2(.success(desk.conversations[caller.id]!.sendPrefix + node.id + " Cancel"))
        wait { calls.count == 14 }
        desk.removeWire(desk.wires.first { $0.from == caller.id }!)
        precondition(stops == 2 && desk.conversations.isEmpty)
        precondition(desk.directory(for: caller.id).isEmpty)
        calls[12].2(.success("Late"))
        calls[13].2(.success("Late"))
        Task { @MainActor in try! await router.connect("fake") }
        wait { router.account != nil }
        alternate.apply(to: &node)
        desk.saveNode(node)
        precondition(desk.activePreset(for: desk.agent(node.id)!) == alternate)
        ask(node.id)
        let pending = desk.conversations[node.id]!
        precondition(pending.pendingCost?.contains("2 API") == true && pending.pendingCost?.contains("synthesis") == true)
        let approve = pending.approve!
        desk.stopAgent(node.id)
        approve()
        precondition(calls.count == 14 && desk.conversations.isEmpty)
        let cancel = desk.routeWorker(worker, request: node.id + " Verify", harnesses: h) { _ in }
        let consent = desk.conversations[worker]!.approve!
        desk.nodes[0].colleague = leader
        consent()
        precondition(desk.conversations.isEmpty && calls.count == 14)
        cancel?()
        desk.saveNode(node)
        precondition(desk.setWire(from: caller.id, to: node.id, both: false))
        let wire = desk.wires.first { $0.from == caller.id }!
        let rule = WireTrigger(id: UUID(), name: "Check", event: .answer, assignment: "Check facts")
        desk.triggers.library.append(rule)
        precondition(desk.attachTrigger(rule.id, wire: wire, from: caller.id))
        desk.didAnswerOwner(AgentTurn(caller.id, "Check"), answer: "Test", harnesses: h)
        let triggered = desk.conversations[caller.id]!
        precondition(triggered.pendingCost?.contains("2 API") == true && calls.count == 14)
        let allow = triggered.approve!
        allow()
        allow()
        reports(14, "Trigger conclusion", by: node.member!)
        wait { desk.conversations.isEmpty }
        precondition(calls.count == 17 && desk.agent(caller.id)?.conversation?.last?.answer == "Trigger conclusion")
        desk.closeWorkers()
        let next = TaskDesk()
        next.openWorkflow(file)
        precondition(next.activePreset(for: next.agent(node.id)!) == alternate)
        let history = next.agent(node.id)!.conversation!
        precondition(history.count == 5 && history[2].answer?.contains("Private first report") == true)
        // Exercise the same preset and approval paths with a third participant.
        let extra = SupportMember(.codex, third)
        node.colleagues.append(extra)
        precondition(node.paidCount == 2 && !alternate.matches(node) && !node.matchesAssessment(next.agent(node.id)!))
        node.promote(1)
        precondition(node.member == extra && node.colleagues == [other, SupportMember(.claude, paid)])
        precondition(node.paidCount == 1 && node.assessmentParticipants.contains("Paid (API)"))
        let trio = next.savePreset("Team of three", from: node)!
        next.saveNode(node)
        precondition(next.activePreset(for: next.agent(node.id)!) == nil)
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(reopened.consiliumPresets.last == trio && reopened.agent(node.id)?.participants == node.participants)
        var draft = NodeTemplate.custom.make(reopened, member: other)
        trio.apply(to: &draft)
        precondition(draft.participants == node.participants && reopened.activePreset(for: draft) == trio)
        draft.colleagues.remove(at: 0)
        precondition(draft.additionalMembers == nil && draft.isConsilium && draft.paidCount == 1)
        draft.colleagues = []
        precondition(!draft.isConsilium && draft.participants == [extra] && draft.paidCount == 0)
        node.colleagues = [other, leader]
        node.member = SupportMember(.claude, paid)
        desk.openWorkflow(file)
        desk.runs.folder = folder
        desk.saveNode(node)
        ask(node.id)
        let staleConsent = desk.conversations[node.id]!.approve!
        desk.nodes[0].colleagues[1] = extra
        staleConsent()
        precondition(desk.conversations.isEmpty && calls.count == 17)
        node.member = leader
        node.colleagues = [other, extra]
        desk.saveNode(node)
        desk.chooseNodeModel(node.id, choice: other.choice, harnesses: h, index: 2)
        precondition(desk.agent(node.id)?.colleagues.last == extra)
        var tuned = extra.choice
        tuned.effort = "high"
        desk.chooseNodeModel(node.id, choice: tuned, harnesses: h, index: 2)
        precondition(desk.agent(node.id)?.colleagues.last?.choice == tuned)
        ask(node.id)
        wait { calls.count == 20 }
        precondition(calls[19].0.choice == tuned)
        for i in 17...19 { calls[i].2(.success("Finding \(i)")) }
        wait { calls.count == 21 }
        precondition(calls[20].0 == leader && calls[20].1.contains("Finding 19"))
        calls[20].2(.success("Trio result"))
        wait { desk.conversations.isEmpty }
        let result = desk.agent(node.id)!.conversation!.last!.answer!
        precondition(result.contains("Trio result") && result.contains("Finding 19"))
        print("Consilium routing passed: saved presets, private settings, owner, peer, worker continuation, reports, trigger, cancellation, consent and restore")
    }
}
