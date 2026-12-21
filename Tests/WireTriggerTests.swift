import SwiftUI

enum WireTriggerTests {
    static func run() {
        let suite = "whycode.Triggers." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = folder.appendingPathComponent("workflow.json")
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = HarnessModel(id: "dummy", name: "Test")
        let paid = HarnessModel(id: "anthropic/claude-test", name: "API")
        let infos = HarnessKind.allCases.map { HarnessInfo(kind: $0, path: "/fake", models: [model]) }
        store.set(try! JSONEncoder().encode(infos), forKey: "harnesses.v3")
        let router = RouterConnection(store: store, read: { "test" }, write: { _ in }, inspect: { _, _ in
            (RouterAccount(remaining: 1, expires: nil), [paid])
        })
        let h = Harnesses(store: store, router: router)
        let desk = TaskDesk()
        desk.openWorkflow(file)
        desk.runs.folder = folder
        let member = SupportMember(.codex, model)
        let a = NodeTemplate.orchestrator.make(desk, member: member)
        desk.saveNode(a)
        let b = NodeTemplate.orchestrator.make(desk, member: member)
        desk.saveNode(b)
        let review = NodeTemplate.review.make(desk, member: member)
        desk.saveNode(review)
        let report = NodeTemplate.report.make(desk, member: member)
        desk.saveNode(report)
        var calls = [(String, SupportBook.Completion)]()
        desk.support.runMember = { _, prompt, finish in
            calls.append((prompt, finish))
            return {}
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        func start(_ request: String) -> AgentTurn {
            desk.nodes[0].message = request
            desk.askAgent(a.id, harnesses: h)
            flush()
            return desk.conversations[a.id]!
        }
        let spec = #"{"name":"Check","event":"answer","assignment":"Verify claims."}"#
        let planner = start("Create a trigger")
        precondition(!calls[0].0.contains("@trigger:"))
        let unsupported = "@trigger:\(planner.id.uuidString) " + spec
        _ = desk.proposeTrigger(unsupported, turn: planner.id)
        calls[0].1(.success(unsupported))
        flush()
        precondition(desk.triggers.proposals.isEmpty)
        calls.removeAll()
        desk.openTriggerCreator(h)
        precondition(desk.support.panel == .compose(.triggerCreator) && desk.agents.count == 2 && calls.isEmpty)
        let creator = NodeTemplate.triggerCreator.make(desk, member: member)
        desk.saveNode(creator)
        precondition(creator.rights == AgentPolicy(link: .reply) && creator.tools.isEmpty && calls.isEmpty)
        precondition(!desk.canSetWire(from: creator.id, to: a.id))
        let i = desk.nodes.firstIndex { $0.id == creator.id }!
        desk.openTriggerCreator(h, draft: "Keep my draft")
        desk.openTriggerCreator(h, draft: "Do not replace it")
        precondition(desk.chat == creator.id && desk.nodes[i].message == "Keep my draft" && calls.isEmpty)
        desk.nodes[i].message = "Create a trigger to check replies."
        desk.askAgent(creator.id, harnesses: h)
        flush()
        let turn = desk.conversations[creator.id]!
        let prefix = "@trigger:\(turn.id.uuidString) "
        precondition(calls[0].0.contains(prefix) && !calls[0].0.contains(turn.createPrefix))
        precondition(WireTrigger.parse(#"{"event":"shell","name":"Unsafe","assignment":"Run"}"#) == nil)
        precondition(WireTrigger.parse(#"{"name":"Check","event":"answer","assignment":"OK","to":"id"}"#) == nil)
        precondition(WireTrigger.parse(#"{"name":"Check","event":"answer","assignment":"hello\nworld"}"#) == nil)
        _ = desk.proposeTrigger("@trigger:wrong " + spec, turn: turn.id)
        precondition(desk.triggers.proposals.isEmpty)
        calls[0].1(.success(prefix + spec))
        flush()
        let rule = desk.triggers.proposals[0]
        precondition(desk.triggers.library.isEmpty && desk.triggers.bindings.isEmpty)
        let explorer = NodeTemplate.explorer.make(desk, member: member)
        desk.saveNode(explorer)
        precondition(desk.setWire(from: a.id, to: creator.id, both: false))
        precondition(desk.triggerEvent(from: a.id, to: creator.id) == nil)
        var partial = NodeTemplate.explorer.make(desk, member: member)
        partial.name = "Expl"
        desk.saveNode(partial)
        let request = start("Ask Trigger Creator to link me with Explorer to review answers")
        calls.last!.1(.success(request.sendPrefix + creator.id + " Ask Explorer to check my answers."))
        flush()
        let marker = "@trigger:\(request.id.uuidString) "
        precondition(calls.last!.0.contains(marker) && !calls.last!.0.contains(request.createPrefix))
        let linked = #"{"name":"Check answers","event":"answer","assignment":"Check facts","from":"sender","to":"Explorer"}"#
        _ = desk.proposeTrigger(marker + linked.replacingOccurrences(of: "sender", with: b.id), turn: request.id)
        _ = desk.proposeTrigger(marker + linked.replacingOccurrences(of: "Explorer", with: b.id), turn: request.id)
        _ = desk.proposeTrigger(marker + linked.replacingOccurrences(of: "Explorer", with: partial.name), turn: request.id)
        precondition(desk.triggers.proposals.count == 1)
        calls.last!.1(.success(marker + linked))
        flush()
        precondition(desk.triggers.proposals.count == 2 && !desk.permits(a.id, explorer.id))
        let candidate = desk.triggers.proposals.last!
        precondition(candidate.link?.from == a.id && candidate.link?.to == explorer.id)
        precondition(!calls.last!.0.contains(request.createPrefix))
        calls.last!.1(.success("Please review the proposal."))
        flush()
        let access = desk.wires.first { $0.to == creator.id }!
        desk.removeWire(access)
        precondition(!desk.confirmTriggerLink(candidate.id) && !desk.permits(a.id, explorer.id))
        precondition(desk.setWire(from: a.id, to: creator.id, both: false))
        let recipient = desk.nodes.firstIndex { $0.id == explorer.id }!
        desk.nodes[recipient].policy?.link = .off
        precondition(!desk.confirmTriggerLink(candidate.id))
        desk.nodes[recipient].policy?.link = .reply
        precondition(desk.confirmTriggerLink(candidate.id))
        precondition(!desk.confirmTriggerLink(candidate.id) && desk.permits(a.id, explorer.id))
        let added = desk.wires.first { $0.to == explorer.id }!
        precondition(desk.triggers.has(added.id) && desk.triggers.library.last?.link == nil)
        desk.removeWire(added)
        desk.removeWire(access)
        calls.removeAll(keepingCapacity: true)
        precondition(desk.setWire(from: a.id, to: b.id, both: true))
        let wire = desk.wires[0]
        precondition(!desk.attachTrigger(rule.id, wire: wire, from: a.id))
        desk.triggers.confirm(rule.id)
        precondition(desk.attachTrigger(rule.id, wire: wire, from: a.id))
        precondition(!desk.attachTrigger(rule.id, wire: wire, from: a.id))
        precondition(desk.attachTrigger(rule.id, wire: wire, from: b.id))

        let source = start("Explain this change.")
        calls.last!.1(.success("Evidence from source"))
        flush()
        precondition(calls.count == 2 && calls[1].0.contains("Verify claims.") && calls[1].0.contains("Evidence from source"))
        precondition(!calls[1].0.contains("@trigger:"))
        let peer = "@trigger:\(source.id.uuidString) " + spec
        calls[1].1(.success(peer))
        calls[1].1(.success("duplicate"))
        flush()
        desk.didAnswerOwner(source, answer: "duplicate", harnesses: h)
        flush()
        precondition(calls.count == 2 && desk.conversations.isEmpty && desk.triggers.proposals.isEmpty)
        precondition(desk.agent(a.id)?.conversation?.last?.answer == peer && desk.agent(b.id)?.conversation?.last?.answer == peer)
        desk.toggleTrigger(desk.triggers.bindings[0].id)
        desk.didAnswerOwner(AgentTurn(a.id, "skip"), answer: "disabled", harnesses: h)
        precondition(desk.conversations.isEmpty)
        desk.toggleTrigger(desk.triggers.bindings[0].id)
        desk.nodes[1].policy?.link = .off
        desk.didAnswerOwner(AgentTurn(a.id, "skip"), answer: "denied", harnesses: h)
        precondition(desk.conversations.isEmpty && desk.triggers.bindings[0].notice?.contains("Skipped") == true)
        desk.nodes[1].policy?.link = .send

        let task = TaskSamples.samples[1]
        desk.tasks = [task]
        let index = task.chat.count - 1
        let handoff = WireTrigger.parse(#"{"name":"Review","event":"handoff","assignment":"Check coverage."}"#)!
        desk.triggers.proposals.append(handoff)
        desk.triggers.confirm(handoff.id)
        for node in [review, report] {
            precondition(desk.setWire(from: task.id, to: node.id, both: false))
            let link = desk.wires.first { $0.to == node.id }!
            precondition(!desk.attachTrigger(rule.id, wire: link, from: task.id))
            precondition(desk.attachTrigger(handoff.id, wire: link, from: task.id))
        }
        let json = #"{"goal":"Fix login","done":["Fixed"],"checks":[{"criterion":"Login","result":"Passed"}],"scenario":["Sign in"],"artifacts":[]}"#
        desk.tasks[0].receiveWorker(index, final: json, fallback: "")
        desk.gitJobs[task.id] = "Publishing"
        desk.didPrepareHandoff(task.id, index: index, harnesses: h)
        precondition(desk.triggers.waitingForGit.count == 2 && desk.nodeJobs.isEmpty)
        desk.flushWorkflow()
        let restored = TaskDesk()
        restored.openWorkflow(file)
        restored.resumeHandoffTriggers()
        precondition(restored.triggers.bindings.count == 4 && restored.triggers.waitingForGit.isEmpty)
        precondition(restored.nodeJobs.isEmpty && restored.conversations.isEmpty)
        desk.gitJobs[task.id] = nil
        desk.resumeHandoffTriggers()
        desk.didPrepareHandoff(task.id, index: index, harnesses: h)
        flush()
        precondition(calls.count == 4 && desk.nodeJobs.count == 2)
        for (prompt, finish) in calls.suffix(2) {
            precondition(prompt.contains("Check coverage.") && prompt.contains("Fix login"))
            finish(.success(prompt.contains("APPROVED") ? #"{"verdict":"APPROVED","evidence":"Tested","fixes":""}"# :
                            #"{"findings":"OK","evidence":"Tested"}"#))
        }
        flush()
        precondition(desk.nodes[2].approved(desk.tasks[0]) && desk.nodes[3].results[task.id]?.status == .report)

        // Fake provider and consent only. No Keychain, network or real harness.
        Task { @MainActor in try await router.connect("fake") }
        let deadline = Date().addingTimeInterval(2)
        while router.account == nil && Date() < deadline { flush() }
        precondition(router.account != nil)
        let api = SupportMember(.claude, paid)
        desk.nodes[1].member = api
        desk.didAnswerOwner(AgentTurn(a.id, "ask"), answer: "paid", harnesses: h)
        let pending = desk.conversations[a.id]!
        let stale = pending.approve
        precondition(pending.pendingCost != nil && stale != nil)
        desk.removeWire(wire)
        stale?()
        flush()
        precondition(calls.count == 4 && desk.conversations.isEmpty && !desk.triggers.has(wire.id))
        desk.nodes[2].member = api
        desk.removeWire(desk.wires.first { $0.to == report.id }!)
        desk.tasks[0].chat.append(.init(request: "Another check"))
        desk.tasks[0].receiveWorker(index + 1, final: json, fallback: "")
        desk.didPrepareHandoff(task.id, index: index + 1, harnesses: h)
        let item = desk.triggers.bindings[0]
        let single = desk.triggers.approvals[item.id]!
        precondition(single.member == api && single.colleague == nil && desk.nodeJobs.isEmpty)
        desk.skipHandoffTrigger(item)
        desk.didPrepareHandoff(task.id, index: index + 1, harnesses: h)
        desk.approveHandoffTrigger(item, node: single, harnesses: h)
        precondition(desk.nodeJobs.isEmpty && desk.triggers.approvals.isEmpty)

        // Consent covers one event and both exact models. A subscription leader
        // does not implicitly authorize a paid second opinion.
        func proposeCheck() -> (TriggerBinding, WorkflowNode) {
            desk.tasks[0].chat.append(.init(request: "Inspect again"))
            let i = desk.tasks[0].chat.count - 1
            desk.tasks[0].receiveWorker(i, final: json, fallback: "")
            desk.didPrepareHandoff(task.id, index: i, harnesses: h)
            let check = desk.triggers.bindings.first { $0.to == review.id }!
            precondition(desk.nodeJobs.isEmpty && desk.triggers.approvals.count == 1)
            return (check, desk.triggers.approvals[check.id]!)
        }
        desk.nodes[2].member = member
        desk.nodes[2].colleague = api
        let (old, pair) = proposeCheck()
        precondition(pair.assessmentCost == "API × 1" && pair.assessmentParticipants.contains(member.name))
        desk.runAssessment(pair, for: desk.tasks[0], harnesses: h)
        precondition(desk.nodeJobs.isEmpty && calls.count == 4)
        let saved = try! JSONEncoder().encode(desk.triggers)
        let reopened = try! JSONDecoder().decode(WireTriggers.self, from: saved)
        precondition(reopened.approvals.isEmpty)
        desk.nodes[2].colleague = nil
        desk.approveHandoffTrigger(old, node: pair, harnesses: h)
        desk.runAssessment(pair, for: desk.tasks[0], harnesses: h, confirmed: true)
        precondition(desk.nodeJobs.isEmpty && desk.triggers.approvals.isEmpty && calls.count == 4)

        desk.nodes[2].member = api
        desk.nodes[2].colleague = member
        let (current, team) = proposeCheck()
        precondition(team.assessmentCost == "API × 2")
        desk.approveHandoffTrigger(old, node: pair, harnesses: h)
        precondition(desk.triggers.approvals[current.id] == team && desk.nodeJobs.isEmpty)
        desk.approveHandoffTrigger(current, node: team, harnesses: h)
        desk.approveHandoffTrigger(current, node: team, harnesses: h)
        func wait(_ done: () -> Bool) {
            let until = Date().addingTimeInterval(3)
            while !done() && Date() < until { flush() }
            precondition(done())
        }
        wait { calls.count == 6 }
        precondition(!desk.canFinish(desk.tasks[0]))
        for (prompt, finish) in calls.suffix(2) {
            precondition(prompt.contains("Check coverage.") && prompt.contains("Fix login"))
            finish(.success("Independent report"))
        }
        wait { calls.count == 7 }
        precondition(calls[6].0.contains("Independent report") && calls[6].0.contains("APPROVED"))
        calls[6].1(.success(#"{"verdict":"APPROVED","evidence":"Compared","fixes":""}"#))
        wait { desk.nodeJobs.isEmpty }
        precondition(desk.nodes[2].approved(desk.tasks[0]) && desk.nodes[2].results[task.id]?.details != nil)
        let (revoked, requestNode) = proposeCheck()
        desk.removeWire(desk.wires.first { $0.to == review.id }!)
        desk.approveHandoffTrigger(revoked, node: requestNode, harnesses: h)
        desk.runAssessment(requestNode, for: desk.tasks[0], harnesses: h, confirmed: true)
        precondition(desk.nodeJobs.isEmpty && desk.triggers.approvals.isEmpty && calls.count == 7)
        desk.closeWorkers()
        groupChecks(folder, h, member, api, json)
        phaseChecks(folder, h, member, api, json)
        // Cover implicit Design Review alongside the explicit before/after rules above.
        designChecks(folder, h, member, api, json)
    }

    private static func checkSkillRenames(_ folder: URL, _ task: BoardTask, _ member: SupportMember,
                                          _ design: BoardSkill) throws {
        let file = folder.appendingPathComponent("rename-skills.json")
        let board = TaskDesk()
        board.support.skills = SkillLibrary(file: file)
        let qa = BoardSkill(name: "QA", instructions: "Check correctness.")
        try board.support.skills.save(design)
        try board.support.skills.save(qa)
        let visual = WorkflowNode(id: "visual", mark: 11, member: member, tools: [design.tool], links: [task.id])
        var check = WorkflowNode(id: "qa", mark: 12, name: "QA", member: member, tools: [qa.tool], links: [task.id])
        check.results[task.id] = .init(id: UUID(), revision: task.chat.count, status: .changes)
        var service = NodeTemplate.service.make(board, member: member)
        service.conversation = [.init(request: "Rename design"), .init(request: "Rename QA")]
        board.tasks = [task]
        board.nodes = [visual, check, service]
        func update(_ original: BoardSkill, _ name: String, _ index: Int) throws {
            let request = SkillRequest(turn: UUID(), original: original)
            let line = "@skill:" + request.turn.uuidString + " " +
                #"{"action":"update","name":"\#(name)","instructions":"Updated instructions."}"#
            guard case .draft(let draft) = try request.reply(line, library: board.support.skills) else { preconditionFailure() }
            board.skillDrafts[service.id, default: [:]][index] = draft
            try board.saveSkillDraft(draft.item, from: service.id, at: index)
        }
        func verify() {
            precondition(board.isDesignReview(visual) && !board.isDesignReview(check))
            precondition(!board.canFinish(task) && board.mergeBlocker(task)?.contains("QA · Needs work") == true)
        }
        verify()
        try update(design, "Mobile UX", 0)
        verify()
        try update(qa, "Design Review", 1)
        verify()
        board.support.skills = SkillLibrary(file: file)
        verify()
        precondition(board.support.skills.guidance(visual.tools).contains("Updated instructions."))
    }

    private static func designChecks(_ folder: URL, _ h: Harnesses, _ member: SupportMember,
                                     _ api: SupportMember, _ json: String) {
        let board = TaskDesk()
        board.openWorkflow(folder.appendingPathComponent("design.json"))
        board.runs.folder = folder
        defer { board.closeWorkers() }
        let skill = BoardSkill(name: "Design Review", instructions: "Inspect the interface.")
        board.support.skills = SkillLibrary(file: folder.appendingPathComponent("design-skills.json"))
        try! board.support.skills.save(skill)
        let group = TaskDesk.tasksPortID
        let task = TaskSamples.samples[1], id = task.id
        board.tasks = [task]
        var review = WorkflowNode(id: "visual", mark: 11, name: "Visual QA", member: member, tools: [skill.tool])
        review.links = [group]
        board.nodes = [review]
        let rule = WireTrigger(id: UUID(), name: "Check", event: .handoff, assignment: "Explicit check")
        board.triggers.library = [rule]
        var calls = [(String, SupportBook.Completion)]()
        board.support.runMember = { _, request, done in calls.append((request, done)); return {} }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        func prepare(ui: Bool = true, worker: HarnessChoice? = nil) {
            let report = String(json.dropLast()) + ",\"uiChanged\":\(ui)}"
            let index = board.tasks[0].chat.count
            board.tasks[0].chat.append(.init(request: "Adjust the UI", worker: worker))
            board.tasks[0].receiveWorker(index, final: report, fallback: "")
            board.didPrepareHandoff(id, index: index, harnesses: h)
            flush()
        }
        let approved = #"{"verdict":"APPROVED","evidence":"Verified","fixes":""}"#
        board.gitJobs[id] = "Publishing"
        prepare()
        precondition(board.tasks[0].handoff == nil && board.tasks[0].phase == .reviewing && calls.isEmpty)
        board.gitJobs[id] = nil
        for _ in 0..<2 { board.resumeHandoffTriggers() }
        flush()
        precondition(calls.count == 1 && calls[0].0.contains("Inspect the interface.") && !calls[0].0.contains(rule.assignment))
        precondition(board.tasks[0].handoff == nil && !board.canFinish(board.tasks[0]))
        calls[0].1(.success(approved))
        flush()
        precondition(board.tasks[0].handoff != nil && board.canFinish(board.tasks[0]))
        precondition(board.reviewActivity(board.tasks[0]) == nil)
        prepare()
        precondition(calls.count == 2 && board.tasks[0].handoff == nil)
        calls[1].1(.success(#"{"verdict":"CHANGES","evidence":"Missing hover","fixes":"Show hover"}"#))
        flush()
        // A saved Handoff without a worker route remains actionable. No fake approval.
        precondition(board.tasks[0].handoff != nil && board.canFinish(board.tasks[0]))
        precondition(board.nodes[0].results[id]?.status == .changes && board.mergeBlocker(board.tasks[0]) == nil)
        try! checkSkillRenames(folder, board.tasks[0], member, skill)
        precondition(!board.canRunCheck(review.id, task: id, harnesses: h))
        precondition(!board.canRunCheck(review.id, task: id, harnesses: h, automatic: true))
        precondition(HandoffPlan(board.tasks[0], desk: board, harnesses: h).actions == [.finish])
        precondition(board.reviewActivity(board.tasks[0]) == nil)
        prepare(ui: false)
        precondition(board.tasks[0].handoff != nil && calls.count == 2)
        board.nodes[0].member = api
        prepare()
        precondition(board.tasks[0].handoff != nil && calls.count == 2 && board.canFinish(board.tasks[0]))
        precondition(board.reviewActivity(board.tasks[0]) == nil)
        board.nodes[0].name = "Design Review"
        board.nodes[0].tools = []
        board.nodes[0].member = member
        prepare()
        precondition(board.tasks[0].handoff != nil && calls.count == 2)
        board.nodes[0] = review
        board.gitJobs[id] = "Publishing"
        prepare()
        board.removeWire(board.wires[0])
        board.gitJobs[id] = nil
        board.resumeHandoffTriggers()
        flush()
        precondition(board.tasks[0].handoff != nil && calls.count == 2 && board.triggers.bindings.isEmpty)
        board.nodes[0] = review
        precondition(board.attachTrigger(rule.id, wire: board.wires[0], from: group))
        prepare()
        precondition(board.tasks[0].handoff == nil && calls.count == 3 && calls[2].0.contains(rule.assignment))
        calls[2].1(.success(approved))
        flush()
        board.toggleTrigger(board.triggers.bindings[0].id)
        prepare()
        precondition(board.tasks[0].handoff != nil && calls.count == 3)
        board.toggleTrigger(board.triggers.bindings[0].id)
        board.managesWorktrees = false
        let route = TaskDesk.workerChoice(id, h, h.store)!
        var sent = [String]()
        board.workers[id] = OrchestratorRun { _, _, prompt, _, _ in
            sent.append(prompt)
            return Process()
        }
        let file = folder.appendingPathComponent("private-draft.png")
        board.tasks[0].draft = "Unsent feedback"
        board.tasks[0].attached = [file]
        prepare(worker: route)
        precondition(calls.count == 4 && board.tasks[0].handoff == nil)
        let first = board.tasks[0].chat.count - 1
        calls[3].1(.success(#"{"verdict":"CHANGES","evidence":"Clipped label","fixes":"Increase padding"}"#))
        flush()
        board.resumeHandoffTriggers()
        precondition(sent.count == 1 && sent[0].contains("Increase padding") && sent[0].contains("Adjust the UI"))
        precondition(sent[0].contains("[1] Fixed"))
        precondition(!sent[0].contains("Unsent feedback") && board.tasks[0].draft == "Unsent feedback")
        precondition(board.tasks[0].attached == [file] && board.tasks[0].chat.last?.files == [])
        precondition(board.tasks[0].handoff == nil && board.tasks[0].chat[first].preparedHandoff == nil)
        precondition(board.tasks[0].chat.count == first + 2 && board.tasks[0].chat.last?.worker == route)
        let corrected = String(json.dropLast()).replacingOccurrences(of: "Fixed", with: "Padding adjusted") + ",\"uiChanged\":true}"
        board.tasks[0].receiveWorker(first + 1, final: corrected, fallback: "")
        board.didPrepareHandoff(id, index: first + 1, harnesses: h)
        board.resumeHandoffTriggers()
        flush()
        precondition(calls.count == 4 && sent.count == 1 && board.tasks[0].handoff != nil)
        precondition(board.tasks[0].handoff?.done == ["Fixed", "Padding adjusted"])
        // Retrying a failed publication rechecks the same corrected revision.
        board.didPrepareHandoff(id, index: first + 1, harnesses: h, recovered: true)
        flush()
        precondition(calls.count == 4 && sent.count == 1 && board.tasks[0].handoff != nil)
        precondition(board.triggers.events.first?.notice == "Worker addressed feedback")
        precondition(!board.canFinish(board.tasks[0]))
        board.tasks[0].draft = ""
        board.tasks[0].attached = []
        precondition(board.canFinish(board.tasks[0]))
        prepare()
        precondition(calls.count == 5 && board.tasks[0].handoff == nil)
        calls[4].1(.success(approved))
        flush()
        precondition(board.tasks[0].handoff != nil && sent.count == 1)
        // A code-only assessment remains readable, but does not certify the visual.
        // A missing file and a picture from an earlier turn cannot provide that evidence.
        let output = HandoffOutput(in: folder)!
        let stale = HandoffOutput(in: folder)!
        let stalePath = stale.name + "/result.png"
        let currentPath = output.name + "/result.png"
        try! Data([1]).write(to: folder.appendingPathComponent(stalePath))
        let report = String(json.dropLast()) + ",\"uiChanged\":true}"
        let turn = board.tasks[0].chat.count
        board.tasks[0].chat.append(.init(request: "Adjust the UI"))
        board.tasks[0].chat[turn].handoffOutput = output
        board.tasks[0].receiveWorker(turn, final: report, fallback: "")
        board.didPrepareHandoff(id, index: turn, harnesses: h)
        flush()
        precondition(calls.count == 6)
        calls[5].1(.success(approved))
        flush()
        precondition(board.nodes[0].results[id]?.status == .report && board.canFinish(board.tasks[0]))
        precondition(!output.includesPreview(in: [stalePath]))
        precondition(!output.includesPreview(in: output.files(in: folder, removeEmpty: false).filter { $0 == currentPath }))
        precondition(sent.count == 1)
        print("Linked Design Review passed: before Handoff, one correction, drafts, approval, scope, disconnect and explicit rules")
    }

    private static func phaseChecks(_ folder: URL, _ h: Harnesses, _ member: SupportMember,
                                    _ api: SupportMember, _ json: String) {
        let board = TaskDesk()
        let file = folder.appendingPathComponent("phases.json")
        board.openWorkflow(file)
        board.runs.folder = folder
        defer { board.closeWorkers() }
        let review = WorkflowNode(id: "review", mark: 11, name: "Design Review", member: member)
        let report = WorkflowNode(id: "report", mark: 12, name: "Report", role: .report, member: member)
        board.saveNode(review)
        board.saveNode(report)
        let group = TaskDesk.tasksPortID
        let visual = WireTrigger.parse(#"{"event":"handoff","name":"Design","assignment":"Inspect visuals","timing":"before","scope":"ui"}"#)!
        let legacy = WireTrigger(id: UUID(), name: "Summary", event: .handoff, assignment: "Summarize")
        let restored = try! JSONDecoder().decode(WireTrigger.self, from: JSONEncoder().encode(legacy))
        precondition(!restored.uiOnly && !restored.beforeHandoff && visual.uiOnly && visual.beforeHandoff)
        precondition(WireTrigger.parse(#"{"event":"handoff","name":"X","assignment":"Y","scope":"other"}"#) == nil)
        precondition(WireTrigger.parse(#"{"event":"answer","name":"X","assignment":"Y","timing":"before"}"#) == nil)
        board.triggers.library = [visual, legacy]
        let task = TaskSamples.samples[1]
        let id = task.id
        board.tasks = [task]
        var calls = [(String, SupportBook.Completion)]()
        board.support.runMember = { _, request, done in calls.append((request, done)); return {} }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        func prepare(_ flag: Bool? = true) {
            let text = flag.map { String(json.dropLast()) + ",\"uiChanged\":\($0)}" } ?? json
            board.tasks[0].chat.append(.init(request: "Test change"))
            let index = board.tasks[0].chat.count - 1
            board.tasks[0].receiveWorker(index, final: text, fallback: "")
            for _ in 0..<2 { board.didPrepareHandoff(id, index: index, harnesses: h) }
        }
        let ok = #"{"verdict":"APPROVED","evidence":"Checked","fixes":""}"#
        func event() -> TriggerBinding { board.triggers.events.first { $0.to == review.id }! }
        func status() -> WorkflowNode.Result.Status? { board.nodes[0].results[id]?.status }
        func finish(_ output: Result<String, ExplorerRun.Failure>) { calls.last!.1(output); flush() }
        prepare()
        board.runAssessment(board.nodes[0], for: board.tasks[0], harnesses: h)
        precondition(board.nodeJobs.isEmpty && board.tasks[0].handoff != nil)
        for (node, rule) in [(review, visual), (report, legacy)] {
            precondition(board.setWire(from: group, to: node.id, both: false))
            let wire = board.wires.first { $0.to == node.id }!
            precondition(board.attachTrigger(rule.id, wire: wire, from: group))
        }
        board.gitJobs[id] = "Publishing"
        prepare()
        precondition(board.tasks[0].handoff == nil && board.tasks[0].flow == .checking)
        precondition(board.tasks[0].chat.last?.answer?.contains("Fix login") == false)
        precondition(board.triggers.waitingForGit.count == 2 && board.nodeJobs.isEmpty)
        board.gitJobs[id] = nil
        board.resumeHandoffTriggers()
        flush()
        precondition(calls.count == 1 && calls[0].0.contains("Inspect visuals") && calls[0].0.contains("Fix login"))
        precondition(calls[0].0.contains("APPROVED") && board.tasks[0].handoff == nil && !board.canFinish(board.tasks[0]))
        finish(.success(ok))
        precondition(status() == .approved && board.tasks[0].handoff?.uiChanged == true && calls.count == 2)
        precondition(calls[1].0.contains("Summarize") && !board.canFinish(board.tasks[0]))
        finish(.success(#"{"findings":"OK","evidence":"Tested"}"#))
        precondition(board.canFinish(board.tasks[0]))
        board.removeWire(board.wires.first { $0.to == report.id }!)
        prepare(false)
        precondition(event().notice == "Skipped · No UI changes." && board.tasks[0].handoff != nil && board.nodeJobs.isEmpty)
        board.runAssessment(board.nodes[0], for: board.tasks[0], harnesses: h)
        flush()
        precondition(calls.count == 3)
        finish(.success(ok))
        prepare(nil)
        precondition(event().notice == "Skipped · Worker did not report UI impact." && board.nodeJobs.isEmpty)
        board.tasks[0].gitFailure = "Publish failed"
        prepare()
        precondition(event().notice == "Skipped · Git failed · Publish failed" && board.tasks[0].handoff != nil)
        board.tasks[0].gitFailure = nil
        board.nodes[0].member = nil
        prepare()
        precondition(event().notice == "Skipped · No check model selected." && board.tasks[0].handoff != nil)
        board.nodes[0].member = api
        prepare()
        precondition(board.tasks[0].handoff == nil && board.nodeJobs.isEmpty && board.triggers.approvals.count == 1)
        precondition(!board.triggers.canConfigure(visual))
        board.flushWorkflow()
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(reopened.tasks[0].handoff != nil && reopened.triggers.approvals.isEmpty && reopened.nodeJobs.isEmpty)
        precondition(reopened.triggers.events.first?.notice?.contains("Restart") == true)
        board.skipHandoffTrigger(event())
        precondition(board.tasks[0].handoff != nil && board.nodeJobs.isEmpty)
        board.runAssessment(board.nodes[0], for: board.tasks[0], harnesses: h)
        precondition(board.nodeJobs.isEmpty)
        prepare()
        let request = event(), model = board.triggers.approvals[request.id]!
        for _ in 0..<2 { board.approveHandoffTrigger(request, node: model, harnesses: h) }
        flush()
        precondition(board.tasks[0].handoff == nil && calls.count == 4)
        finish(.success(#"{"verdict":"CHANGES","evidence":"Checked","fixes":"Fix hover"}"#))
        precondition(status() == .changes && board.tasks[0].handoff != nil && !board.canFinish(board.tasks[0]))
        board.nodes[0].member = member
        for (error, expected) in [(ExplorerRun.Failure.timeout, WorkflowNode.Result.Status.timedOut),
                                  (.interrupted, .stopped), (.unavailable, .failed)] {
            prepare()
            flush()
            finish(.failure(error))
            precondition(status() == expected && board.tasks[0].handoff != nil && !board.canFinish(board.tasks[0]))
        }
        prepare()
        flush()
        finish(.success("Invalid verdict"))
        precondition(status() == .failed && board.nodes[0].results[id]!.text.contains("Invalid Review response"))
        for timedOut in [true, false] {
            prepare()
            flush()
            board.stopNode(board.nodes[0].results[id]!.id, timedOut: timedOut)
            finish(.success(ok)) // late arrival
            precondition(status() == (timedOut ? .timedOut : .stopped) && board.tasks[0].handoff != nil)
        }
        board.triggers.configure(visual, timing: .after)
        prepare()
        precondition(board.tasks[0].handoff != nil && status() == .running)
        flush()
        finish(.success(ok))
        board.toggleTrigger(board.triggers.bindings.first!.id)
        prepare()
        precondition(board.tasks[0].handoff != nil && board.nodeJobs.isEmpty)
        print("Trigger phases passed: before, after, UI scope, retries, approval, restart, skips, failures and timeouts")
    }

    private static func groupChecks(_ folder: URL, _ h: Harnesses, _ member: SupportMember,
                                    _ api: SupportMember, _ json: String) {
        let file = folder.appendingPathComponent("group-checks.json")
        let group = TaskDesk.tasksPortID
        let empty = TaskDesk()
        empty.openWorkflow(file)
        let review = WorkflowNode(id: "design", mark: 11, name: "Design Review", member: member)
        empty.saveNode(review)
        precondition(empty.setWire(from: group, to: review.id, both: false, fromSide: .right, toSide: .top))
        let wire = empty.wires[0]
        precondition(!empty.canRunCheck(review.id, task: group, harnesses: h))
        let board = TaskDesk()
        board.openWorkflow(file)
        board.runs.folder = folder
        board.restoreSupport(folder.appendingPathComponent("group-history.json"))
        precondition(board.tasks.isEmpty && board.wires == [wire] && wire.fromSide == .right && wire.toSide == .top)
        var calls = [(String, SupportBook.Completion)]()
        board.support.runMember = { _, request, done in calls.append((request, done)); return {} }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        func add(_ title: String) -> BoardTask {
            board.deliver(.create(title: title, request: "Work"))
            let i = board.tasks.count - 1
            board.tasks[i].receiveWorker(0, final: json, fallback: "")
            return board.tasks[i]
        }
        let a = add("First task")
        precondition(board.connect(review.token, to: a.id) && board.wires == [wire])
        precondition(board.permits(a.id, review.id) && !board.canContact(a.id, review.id))
        precondition(!board.permits("missing", review.id) && !board.permits(review.id, a.id))
        let report = WorkflowNode(id: "report", mark: 12, name: "Summary", role: .report, member: member)
        board.saveNode(report)
        precondition(board.setWire(from: group, to: report.id, both: false))
        let summary = board.wires.last!
        let rule = WireTrigger(id: UUID(), name: "Check", event: .handoff, assignment: "Panel assignment")
        let direct = WireTrigger(id: UUID(), name: "Check one", event: .handoff, assignment: "Individual assignment")
        board.triggers.library = [rule, direct]
        precondition(board.attachTrigger(rule.id, wire: wire, from: group))
        let b = add("Second task")
        precondition(board.setWire(from: a.id, to: review.id, both: false))
        let one = board.wires.first { $0.from == a.id }!
        precondition(board.attachTrigger(direct.id, wire: one, from: a.id))
        for task in [a, b] {
            precondition(!board.canFinish(task) && board.handoffReviews(task, h).map(\.id) == [review.id])
            board.completeTask(task.id, accepted: true)
            precondition(board.task(task.id) != nil)
            board.gitJobs[task.id] = "Publishing"
            for _ in 0..<2 { board.didPrepareHandoff(task.id, index: 0, harnesses: h) }
        }
        precondition(board.triggers.waitingForGit.count == 2 && board.nodeJobs.isEmpty)
        board.gitJobs = [:]
        board.resumeHandoffTriggers()
        board.runAssessment(board.nodes[0], for: a, harnesses: h)
        flush()
        precondition(calls.count == 2 && board.nodeJobs.count == 2 && board.wires.count == 3)
        precondition(calls.contains { $0.0.contains("Individual assignment") && $0.0.contains(a.title) })
        precondition(calls.contains { $0.0.contains("Panel assignment") && $0.0.contains(b.title) })
        precondition(board.traffic.trips.contains { $0.route == .workflow(review.id, group) })
        precondition(board.traffic.trips.contains { $0.route == .workflow(review.id, a.id) })
        board.removeWire(wire)
        board.removeWire(one)
        board.deleteNode(review.id)
        precondition(board.wires.count == 3 && board.nodes.count == 2)
        for (_, done) in calls { done(.success(#"{"verdict":"APPROVED","evidence":"Tested","fixes":""}"#)) }
        flush()
        precondition(board.canFinish(a) && board.canFinish(b))
        board.removeWire(one)
        precondition(board.canFinish(a) && board.wires.count == 2)
        precondition(board.setWire(from: a.id, to: review.id, both: false))
        board.removeWire(wire)
        precondition(board.nodes[0].approved(a) && board.nodes[0].results[b.id] == nil)
        board.nodes[1].member = api
        precondition(board.attachTrigger(rule.id, wire: summary, from: group))
        for task in [a, b] { board.didPrepareHandoff(task.id, index: 0, harnesses: h) }
        board.runNode(report.id, task: a.id, harnesses: h)
        precondition(board.triggers.approvals.count == 2 && board.nodeJobs.isEmpty)
        let pending = board.triggers.events.first { $0.from == a.id }!
        let stale = board.triggers.events.first { $0.from == b.id }!
        let paid = board.triggers.approvals[pending.id]!
        board.flushWorkflow()
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(reopened.triggers.approvals.isEmpty && reopened.triggers.bindings == board.triggers.bindings)
        precondition(reopened.wires == board.wires && reopened.canFinish(a))
        for _ in 0..<2 { board.approveHandoffTrigger(pending, node: paid, harnesses: h) }
        flush()
        precondition(calls.count == 3 && !board.canFinish(a) && board.canFinish(b))
        board.removeWire(summary)
        precondition(board.wires.contains(summary))
        board.stopNode(board.nodes[1].results[a.id]!.id)
        board.removeWire(summary)
        board.approveHandoffTrigger(stale, node: paid, harnesses: h)
        precondition(board.nodeJobs.isEmpty && board.triggers.approvals.isEmpty && calls.count == 3)
        precondition(board.setWire(from: group, to: review.id, both: false))
        board.completeTask(a.id, accepted: true)
        precondition(board.support.done.first?.reviews?.count == 1 && board.task(a.id) == nil)
        precondition(board.nodes[0].results.isEmpty && board.wires.count == 1 && !board.canFinish(b))
        board.closeWorkers()
        print("Group checks passed: empty panel, future tasks, routes, direct precedence, consent, Done and restore")
    }
}
