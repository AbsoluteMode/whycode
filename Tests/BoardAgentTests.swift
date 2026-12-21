import SwiftUI

enum BoardAgentTests {
    static func run() {
        let suite = "whycode.Nodes." + UUID().uuidString
        let store = UserDefaults(suiteName:suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = folder.appendingPathComponent("workflow.json")
        defer {
            store.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:folder)
        }
        let model = HarnessModel(id:"dummy",name:"Test")
        let infos = HarnessKind.allCases.map { HarnessInfo(kind:$0,path:"/fake",models:[model]) }
        store.set(try! JSONEncoder().encode(infos),forKey:"harnesses.v3")
        let h = Harnesses(store:store)
        let desk = TaskDesk()
        desk.openWorkflow(file)
        desk.managesWorktrees = false
        desk.runs.folder = folder
        precondition(desk.nodes.isEmpty && desk.tasks.isEmpty && desk.wires.isEmpty)
        let a = SupportMember(.codex,model), b = SupportMember(.antigravity,model)
        var planner = NodeTemplate.orchestrator.make(desk,member:a)
        let finder = NodeTemplate.explorer.make(desk,member:b)
        planner.instruction = "Сначала уточни у меня цель. Выбор задачи оставь мне."
        precondition(!planner.rights.write && planner.rights.orchestration && planner.rights.createTask && planner.rights.link == .send)
        precondition(!finder.rights.write && !finder.rights.createTask && finder.rights.link == .reply && finder.tools == [.recall])
        let icons = TaskDesk()
        var custom = NodeTemplate.custom.make(icons, member: a)
        custom.mark = 52
        icons.saveNode(custom)
        var check = NodeTemplate.review.make(icons, member: b)
        precondition(check.role == .review && check.policy == nil && check.mark != 52)
        check.mark = 52 // An icon was taken while the draft was open.
        icons.saveNode(check)
        precondition(icons.nodes[0].mark == 52 && icons.nodes[1].mark != 52)
        custom.mark = icons.freeMark(for: custom.id)
        icons.saveNode(custom)
        precondition(icons.nodes[0].mark == custom.mark && icons.occupiedMarks(except: custom.id) == [icons.nodes[1].mark])
        precondition(NodeTemplate.report.make(icons, member:nil).role == .report)
        // A different drawing in an occupied color is available. The ID is checked again on click.
        custom.mark = 52
        icons.nodes = [custom, WorkflowNode(id: "other", mark: 4)]
        icons.tasks = [TaskSamples.samples[0]]
        icons.pending = TaskSamples.samples[1]
        precondition(icons.setAgentMark(10, for: custom.id))
        precondition(!icons.setAgentMark(4, for: custom.id) && !icons.setAgentMark(101, for: custom.id))
        precondition(!icons.setAgentMark(icons.pending!.shownMark, for: custom.id))
        let iconWorker = icons.tasks[0].id
        precondition(!icons.setAgentMark(10, for: iconWorker))
        precondition(!icons.setAgentMark(icons.tasks[0].shownMark, for: custom.id))
        icons.traffic.send(.message(iconWorker, custom.id), senderMark: icons.tasks[0].shownMark)
        let trip = icons.traffic.trips[0]
        precondition(icons.setAgentMark(29, for: iconWorker))
        precondition(icons.displayTrip(trip, from: iconWorker).senderMark == 29)
        precondition(icons.setAgentMark(39, for: icons.pending!.id))
        precondition(icons.pending?.mark == 39 && icons.tasks[0].mark == 29 && icons.nodes[0].mark == 10)
        // No real process, history or API in this fixture.
        var receiver = finder
        receiver.tools = [.git, .review, .research, .tests]
        desk.saveNode(planner)
        desk.saveNode(receiver)
        precondition(desk.agents.count == 2 && desk.agents[0].origin != desk.agents[1].origin)
        precondition(desk.directory(for: planner.id).isEmpty && desk.researcher(h, from: planner.id) == nil)
        precondition(!desk.setWire(from: receiver.id, to: planner.id, both: false))
        precondition(!desk.setWire(from: planner.id, to: receiver.id, both: true))
        precondition(desk.setWire(from: planner.id, to: receiver.id, both: false))
        precondition(desk.directory(for: planner.id).contains(receiver.id) && desk.directory(for: receiver.id).isEmpty)
        for tool in receiver.tools {
            desk.toggleAgentTool(tool, receiver.id)
            precondition(!desk.directory(for: planner.id).contains(tool.rawValue))
        }
        precondition(desk.agent(receiver.id)?.tools == receiver.tools)
        desk.toggleAgentTool(.recall, receiver.id)
        precondition(desk.directory(for: planner.id).contains("Session Recall") && !desk.directory(for: planner.id).contains("Git changes"))
        desk.toggleAgentTool(.recall, receiver.id)
        precondition(desk.agent(receiver.id)?.tools == receiver.tools)
        desk.support.skills = SkillLibrary(file: folder.appendingPathComponent("skills.json"))
        let skill = BoardSkill(name: "Spacing", instructions: "Inspect the toolbar spacing.")
        try! desk.support.skills.save(skill)
        precondition(!desk.directory(for: planner.id).contains(skill.name))
        desk.toggleAgentTool(skill.tool, receiver.id)
        precondition(desk.directory(for: planner.id).contains(skill.name))
        precondition(desk.support.panel == nil)
        let view = desk.chatBinding(planner.id)!
        view.wrappedValue.draft = "Keep this draft"
        view.wrappedValue.attached = [folder.appendingPathComponent("notes.md")]
        try! Data("notes".utf8).write(to: view.wrappedValue.attached[0])
        precondition(view.wrappedValue.solo && view.wrappedValue.draft == "Keep this draft" && view.wrappedValue.attached.count == 1)
        precondition(desk.tasks.isEmpty && desk.agent(receiver.id)?.message == nil && desk.pending == nil)
        var sent = [(String,String)]()
        var replies = [SupportBook.Completion]()
        var stopped = 0
        desk.support.runMember = { member, prompt, finish in
            sent.append((member.id,prompt))
            replies.append(finish)
            return { stopped += 1 }
        }
        func flush() { RunLoop.main.run(until:Date().addingTimeInterval(0.06)) }
        func start(_ n: WorkflowNode) -> AgentTurn {
            let i = desk.nodes.firstIndex { $0.id == n.id }!
            desk.nodes[i].message = "Plan a task"
            desk.askAgent(n.id,harnesses:h)
            let turn = desk.conversations[n.id]!
            desk.askAgent(n.id,harnesses:h)
            flush()
            return turn
        }
        let turn = start(planner)
        let channels = sent[0].1.components(separatedBy: "\n\nUser:\n")
        precondition(channels.count == 2 && channels[0].hasPrefix("System:\n"))
        precondition(channels[0].contains(BoardTool.catalogDescription))
        precondition(channels[0].contains("Built-in tools attached to this node: none"))
        precondition(channels[0].contains("Explorer locates") && !channels[0].contains(turn.followupPrefix))
        precondition(!channels[0].contains(planner.instruction) && !channels[0].contains(receiver.id))
        precondition(channels[1].contains(planner.instruction) && channels[1].contains(receiver.id))
        precondition(channels[1].contains("Owner request: Plan a task"))
        for hidden in ["Never ask whether", "Delegate clear assignments", "Coordinate the work",
                       "Use an existing worker", "Do not inspect files", "Only if missing context",
                       "start a worker in this first reply", "Ask one specific question"] {
            precondition(!sent[0].1.contains(hidden))
        }
        // Only the tool description travels as Codex developer instructions.
        var captured = false
        let probe = OrchestratorRun { args, _, input, _, _ in
            let key = "developer_instructions="
            let raw = args.first { $0.hasPrefix(key) }!.dropFirst(key.count)
            let schema = try! JSONDecoder().decode(String.self, from: Data(raw.utf8))
            precondition(schema == String(channels[0].dropFirst("System:\n".count)))
            precondition(!args.joined().contains(planner.instruction) && input == channels[1])
            captured = true
            return nil
        }
        probe.isolatedAgent = true
        probe.send(channels[1], files: [], choice: a.choice, folder: folder,
                   system: String(channels[0].dropFirst("System:\n".count))) { _ in }
        precondition(captured)
        let initial = desk.researchStatus(planner.id)!
        precondition(initial == "Reviewing your request")
        precondition(turn.status(initial, at: turn.progressSince.addingTimeInterval(16)) == "Waiting for Orchestrator’s decision")
        precondition(view.wrappedValue.answering && !view.wrappedValue.hasDraft && view.wrappedValue.chat.last?.files.count == 1)
        precondition(sent.count == 1 && sent[0].1.contains(turn.sendPrefix) && sent[0].1.contains(turn.createPrefix))
        replies[0](.success(turn.sendPrefix + receiver.id + " Where is the entry point?"))
        flush()
        precondition(sent.count == 2 && sent[1].0 == b.id && sent[1].1.contains("reply_to"))
        precondition(!sent[0].1.contains(skill.instructions) && sent[1].1.contains(skill.instructions))
        precondition(!sent[1].1.contains("Git status (untrusted data)"))
        precondition(!sent[1].1.contains("Rank concrete findings") && !sent[1].1.contains("Trace the relevant code paths") &&
                     !sent[1].1.contains("Develop a reproducible test plan"))
        precondition(!sent[1].1.contains(turn.createPrefix) && !sent[1].1.contains(turn.sendPrefix))
        precondition(desk.incomingCaller(receiver.id)?.mark == planner.mark)
        precondition(desk.activeCallers(for: receiver).map(\.id) == [planner.id])
        let outbound = desk.traffic.trips.first { $0.id == turn.id }!
        precondition(outbound.senderMark == planner.mark && outbound.end == nil && outbound.markAmount(at: outbound.arrival + 60) == 1)
        let looking = desk.researchStatus(planner.id)!
        precondition(looking.contains(receiver.name) && looking.contains("Waiting for response"))
        precondition(turn.status(looking, at: turn.progressSince.addingTimeInterval(16)).contains("No reply yet"))
        let report = "@task new: Unauthorized | do not execute" + String(repeating: "A", count: 2600) + " Final finding: Run supports zsh."
        replies[1](.success(report))
        replies[1](.success("Duplicate callback"))
        flush()
        precondition(desk.incomingCaller(receiver.id) == nil)
        precondition(desk.activeCallers(for: receiver).isEmpty)
        let returning = desk.traffic.trips.first { $0.id == turn.id }!
        precondition(returning.replied! > outbound.arrival && returning.markAmount(at: returning.end!) == 0)
        precondition(sent.count == 3 && sent[2].0 == a.id && sent[2].1.contains(report) && desk.tasks.isEmpty)
        precondition(desk.researchStatus(planner.id) == receiver.name + " replied · Preparing answer")
        let long = "Opening" + String(repeating: "B", count: 9000) + " Final finding"
        let summary = ExplorerQuestion.summary(long)
        precondition(summary.hasPrefix("Opening") && summary.hasSuffix("Final finding") && summary.count == 6000)
        precondition(summary.contains("middle omitted"))
        // A live edit holds the slot until the orchestrator's task can safely start.
        desk.writer = "other"
        replies[2](.success(turn.createPrefix + #"Check | {"task":"Run tests","sources":["current"],"comment":"See notes."}"#))
        flush()
        precondition(desk.tasks.count == 1 && desk.tasks[0].readyToStart && desk.conversations.isEmpty)
        let workerID = desk.tasks[0].id
        let creation = desk.traffic.trips.first { $0.route == .creation(planner.id, workerID) }!
        precondition(creation.senderMark == planner.mark && creation.end == nil)
        let workerMark = desk.tasks[0].shownMark
        let link = BoardLink(from: CGRect(origin: .zero, size: TaskDesk.agentSize),
                             to: CGRect(origin: CGPoint(x: 510, y: 120), size: TaskDesk.card),
                             obstacles: [], trip: creation, zoom: 1, offset: .zero, palette: .lagoon,
                             showsSenderMark: desk.showsSenderMark(from: planner.id, to: workerID))
        precondition(link.landing == nil && link.flightRoute(to: link.landing)?.end.x == link.to.minX)
        precondition(desk.showsSenderMark(from: planner.id, to: receiver.id))
        desk.toggleAgentTool(skill.tool, workerID)
        precondition(desk.queued(workerID) && desk.waitingWorkers.count == 1)
        var prompts = [String]()
        var finish: ((Int32, String) -> Void)?
        var emit: ((Data) -> Void)?
        desk.workers[workerID] = OrchestratorRun { args, _, prompt, line, end in
            precondition(args.contains("workspace-write"))
            prompts.append(prompt)
            emit = line
            finish = end
            return Process()
        }
        precondition(!desk.hasContacts(workerID) && !desk.permits(planner.id, workerID))
        precondition(desk.setWire(from: workerID, to: receiver.id, both: false))
        desk.explorer.board = desk
        desk.explorer.catalog = h
        desk.writer = nil
        flush()
        precondition(desk.incomingCaller(receiver.id)?.id == workerID)
        replies.last!(.success("Worker-only evidence"))
        flush()
        desk.startWorker(workerID, harnesses: h)
        precondition(prompts.count == 1 && prompts[0].contains("Run tests") && desk.writer == workerID)
        let receivedAssignment = desk.tasks[0].chat[0].assignment!
        precondition(receivedAssignment == desk.agent(planner.id)?.conversation?.last?.assignment)
        precondition(prompts[0].contains(receivedAssignment.prompt) && prompts[0].contains("Owner:\nPlan a task"))
        precondition(receivedAssignment.comment == "See notes." && receivedAssignment.task == "Run tests")
        precondition(desk.traffic.trips.first { $0.id == creation.id }?.end == nil)
        precondition(!desk.showsSenderMark(from: planner.id, to: workerID))
        precondition(desk.tasks[0].shownMark == workerMark && desk.showsSenderMark(from: workerID, to: receiver.id))
        precondition(prompts[0].contains(skill.instructions))
        precondition(!prompts[0].contains("Unauthorized") && desk.explorer.taskPulses == 1)
        precondition(!prompts[0].contains(planner.id))
        let marker = prompts[0].split(separator:"\n").first { $0.hasPrefix("@explorer:") }!
        let request = String(marker.dropLast("QUESTION".count)) + "Where are tests?"
        emit?(try! JSONSerialization.data(withJSONObject: ["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":request]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        flush()
        precondition(desk.incomingCaller(receiver.id)?.id == workerID)
        replies.last!(.failure(.unavailable))
        flush()
        precondition(prompts.count == 2 && prompts[1].contains("Continue the original task independently"))
        emit?(Data(#"{"type":"item.completed","item":{"type":"agent_message","phase":"final_answer","text":"Passed"}}"#.utf8))
        emit?(Data(#"{"type":"turn.completed","usage":{"input_tokens":800000,"last_token_usage":{"total_tokens":25200}}}"#.utf8))
        finish?(0,"")
        flush()
        precondition(desk.writer == nil && !desk.tasks[0].answering && desk.tasks[0].phase == .needsYou)
        precondition(desk.traffic.trips.first { $0.id == creation.id }?.replied != nil)
        precondition(prompts[0].contains("notes.md") && prompts[0].contains(TaskFlow.instructions))
        precondition(desk.tasks[0].flow == .incomplete && !desk.canFinish(desk.tasks[0]))
        let replyOnly = start(receiver)
        precondition(sent.last!.1.contains(skill.instructions))
        precondition(!sent.last!.1.contains(replyOnly.sendPrefix))
        replies.last!(.success(replyOnly.sendPrefix + planner.id + " Escalate"))
        flush()
        precondition(sent.count == 6 && desk.conversations.isEmpty)
        // A failed Explorer lookup returns to the sender exactly once. No new
        // capability is exposed, and the original question stays in this turn.
        precondition(ExplorerRun.adapterFailure(Data(#"{"error":"region"}"#.utf8)) == .region)
        precondition(ExplorerRun.adapterFailure(Data(#"{"error":"private text"}"#.utf8)) == .unavailable)
        precondition(ExplorerRun.adapterFailure(Data("broken".utf8)) == .unavailable)
        let before = sent.count
        let image = folder.appendingPathComponent("evidence.png")
        view.wrappedValue.attached = [image]
        let failed = start(planner)
        replies.last!(.success(failed.sendPrefix + receiver.id + " Check the project"))
        flush()
        let late = replies.last!
        late(.failure(.region))
        flush()
        precondition(desk.incomingCaller(receiver.id) == nil && !desk.agentOccupied(receiver.id))
        precondition(sent.count == before + 3 && sent.last!.0 == a.id)
        precondition(failed.files == [image] && failed.target == nil)
        precondition(sent.last!.1.contains("Owner request: Plan a task") && sent.last!.1.contains("Explorer returned no evidence"))
        precondition(!sent.last!.1.contains(failed.sendPrefix))
        late(.success("Late reply"))
        replies.last!(.success("Checked locally"))
        flush()
        precondition(view.wrappedValue.chat.last?.answer == "Checked locally\n\nExplorer · Antigravity is unavailable in this region.")
        precondition(sent.count == before + 3 && desk.conversations.isEmpty)
        let repeated = start(planner)
        replies.last!(.success(repeated.sendPrefix + receiver.id + " Try"))
        flush()
        replies.last!(.failure(.timeout))
        flush()
        let countBeforeReplay = sent.count
        replies.last!(.success(repeated.sendPrefix + receiver.id + " Again"))
        flush()
        precondition(desk.conversations.isEmpty && sent.count == countBeforeReplay)
        let cancelled = start(planner)
        replies.last!(.success(cancelled.sendPrefix + receiver.id + " Cancel"))
        flush()
        let countBeforeCancel = sent.count
        desk.stopAgent(planner.id)
        replies.last!(.failure(.region))
        flush()
        precondition(sent.count == countBeforeCancel && view.wrappedValue.chat.last?.answer == "Stopped.")
        precondition(!desk.traffic.trips.contains { $0.id == cancelled.id })
        let direct = start(receiver)
        let countBeforeDirect = sent.count
        replies.last!(.failure(.signIn))
        flush()
        precondition(sent.count == countBeforeDirect && desk.conversations[direct.source] == nil)
        precondition(desk.agent(receiver.id)?.conversation?.last?.answer?.contains("Sign in to Antigravity") == true)
        print("Explorer fallback passed: cause, files, no replay, cancellation, direct failures")
        planner.policy?.createTask = false
        planner.policy?.link = .off
        desk.saveNode(planner)
        let denied = start(planner)
        precondition(!sent.last!.1.contains(denied.createPrefix))
        precondition(!sent.last!.1.contains(denied.sendPrefix) && !sent.last!.1.contains(denied.followupPrefix))
        precondition(!sent.last!.1.components(separatedBy: "\n\nUser:\n")[0].contains("Explorer"))
        replies.last!(.success(denied.createPrefix + "Unexpected | changes"))
        flush()
        precondition(desk.tasks.count == 1)
        let stopsBefore = stopped
        let pending = start(receiver)
        desk.stopChat(receiver.id)
        replies.last!(.success("Late"))
        flush()
        precondition(stopped == stopsBefore + 1 && desk.agent(pending.source)?.conversation?.last?.answer == "Stopped.")
        let task = desk.tasks[0]
        var received = ""
        let cancel = desk.routeWorker(task.id,request:receiver.id + " Check tests",harnesses:h) { result in
            received = (try? result.get()) ?? ""
        }
        flush()
        precondition(cancel != nil && sent.last!.0 == b.id)
        precondition(desk.incomingCaller(receiver.id) == ExplorerCaller(id: task.id, name: task.shownTitle, mark: task.shownMark))
        precondition(desk.incomingCaller(planner.id) == nil)
        replies.last!(.success("Checked"))
        flush()
        precondition(received == "Checked" && desk.conversations.isEmpty)
        precondition(desk.incomingCaller(receiver.id) == nil)
        let cancelAgain = desk.routeWorker(task.id,request:receiver.id + " More",harnesses:h) { _ in }
        flush()
        precondition(desk.incomingCaller(receiver.id)?.mark == task.shownMark)
        cancelAgain?()
        replies.last!(.success("Too late"))
        flush()
        precondition(desk.incomingCaller(receiver.id) == nil)
        desk.closeWorkers()
        let next = TaskDesk()
        next.openWorkflow(file)
        precondition(next.wires == desk.wires && next.permits(task.id, receiver.id) && !next.permits(planner.id, receiver.id))
        precondition(next.agent(planner.id)?.rights.link == AgentPolicy.Link.off && next.agent(planner.id)?.rights.createTask == false)
        precondition(next.agent(receiver.id)?.conversation?.last?.answer == "Checked" && next.tasks.count == 1)
        precondition(next.tasks[0].workerExchange?.context?.used == 25_200)
        precondition(next.tasks[0].phase == .needsYou && next.waitingWorkers.isEmpty && next.workers.isEmpty)
        let research = TaskDesk()
        research.managesWorktrees = false
        research.runs.folder = folder
        research.openWorkflow(folder.appendingPathComponent("research.json"))
        research.explorer.board = research
        research.explorer.catalog = h
        research.support.runMember = desk.support.runMember
        var legacy = receiver
        legacy.explorerFace = nil
        legacy.tools = [.recall]
        research.saveNode(legacy)
        precondition(research.agents.first?.isExplorer == true)
        research.saveNode(receiver)
        var requests = [String]()
        func submit(_ title: String, linked: Bool = true) -> String {
            let id = research.draft(agent: "worker")
            let binding = research.binding(id)!
            binding.wrappedValue.allowEdits = false
            binding.wrappedValue.title = title
            precondition(binding.wrappedValue.ask("Find \(title)\npassword=do-not-forward"))
            research.workers[id] = OrchestratorRun { _, _, prompt, _, _ in
                requests.append(prompt)
                return Process()
            }
            if linked {
                precondition(research.setWire(from: id, to: receiver.id, both: false))
                precondition(research.researcher(h, from: id)?.id == receiver.id)
            }
            research.startWorker(id,harnesses:h)
            return id
        }
        let count = sent.count
        let first = submit("One"), second = submit("Two"), third = submit("Three")
        flush()
        precondition(research.incomingCaller(receiver.id)?.id == first && research.researchStatus(second) == "Waiting for Explorer")
        precondition(sent.count == count + 1 && sent.last!.1.contains("Find One") && !sent.last!.1.contains("do-not-forward"))
        precondition(requests.isEmpty && research.researchStatus(first) == "Explorer gathering context")
        research.stopChat(third)
        replies.last!(.success("One.swift " + String(repeating:"A",count:2000) + "truncated-tail"))
        flush()
        precondition(requests.count == 1 && requests[0].contains("One.swift") && requests[0].contains("truncated-tail"))
        precondition(requests[0].contains(receiver.id + " QUESTION") && sent.count == count + 2 && sent.last!.1.contains("Find Two"))
        precondition(research.incomingCaller(receiver.id)?.id == second && research.task(third)?.flow == .paused)
        research.stopChat(second)
        replies.last!(.success("Late reply"))
        flush()
        precondition(requests.count == 1 && research.explorer.active.isEmpty && research.conversations.isEmpty)
        let fourth = submit("Four")
        flush()
        replies.last!(.failure(.unavailable))
        flush()
        precondition(requests.count == 2 && requests.last!.contains("Continue independently") && research.task(fourth)?.answering == true)
        let disconnected = submit("No lookup", linked: false)
        flush()
        precondition(requests.count == 3 && !requests.last!.contains("@explorer:") && !requests.last!.contains(receiver.id))
        precondition(research.researcher(h, from: disconnected) == nil && research.explorer.active.isEmpty)
        let active = submit("Active"), waiting = submit("Waiting")
        flush()
        precondition(research.conversations[waiting]?.waitingFor == receiver.id)
        let beforeDisconnect = sent.count
        research.removeWire(research.wires.first { $0.from == waiting }!)
        research.removeWire(research.wires.first { $0.from == active }!)
        replies.last!(.success("Stale evidence"))
        flush()
        precondition(sent.count == beforeDisconnect && research.conversations.isEmpty)
        precondition(requests.count == 5 && requests.suffix(2).allSatisfy { !$0.contains("Stale evidence") && !$0.contains(receiver.id) })
        precondition(research.setWire(from: TaskDesk.tasksPortID, to: receiver.id, both: false))
        let groupActive = submit("Group active", linked: false), groupWaiting = submit("Group waiting", linked: false)
        flush()
        precondition(research.incomingCaller(receiver.id)?.id == groupActive)
        precondition(research.conversations[groupWaiting]?.waitingFor == receiver.id)
        let beforeGroupRemoval = sent.count
        research.removeWire(research.wires.first { $0.from == TaskDesk.tasksPortID }!)
        replies.last!(.success("Revoked group evidence"))
        flush()
        precondition(research.conversations.isEmpty && sent.count == beforeGroupRemoval)
        precondition(requests.count == 7 && requests.suffix(2).allSatisfy { !$0.contains("Revoked group evidence") && !$0.contains(receiver.id) })
        receiver.policy?.link = .off
        research.saveNode(receiver)
        precondition(research.researcher(h, from: fourth) == nil)
        research.closeWorkers()
        print("Explorer preflight passed: legacy boards, routing, queue, redaction, bounded context, cancellation, fallback")
        testSimilarTasks(folder, h, a)
        testWorkerStates(h, a)
        testWorkerFollowups(folder, h, a)
        testPendingLookupDuringUpdate(folder, h, a, b)
        try! testRecovery(folder, h, a)
        testOwnerQueue(folder, h, a, b)
        testQueueEditing(folder, h, a)
        testAssignment(folder, h, a)
        testTasksPort(folder, h, a)
        testWires(folder, h, a)
        let fresh = TaskDesk()
        fresh.runs.folder = folder
        fresh.openWorkflow(folder.appendingPathComponent("immediate.json"))
        // Missing exact model must surface a launch error, never run another model.
        store.set("codex",forKey:"defaults.task.harness")
        store.set("unavailable",forKey:"defaults.task.model")
        fresh.deliver(.create(title:"Test",request:"Check"),startWith:h)
        precondition(!fresh.tasks[0].readyToStart && fresh.tasks[0].chat[0].answer?.contains("available model") == true)
        precondition(fresh.workers.isEmpty && fresh.tasks[0].phase == .needsYou)
        fresh.closeWorkers()
        print("Agents passed: blank board, independent rights, roster, one-hop request and reply, forged actions, cancellation, restore")
    }

    private static func testWorkerStates(_ h: Harnesses, _ member: SupportMember) {
        let desk = TaskDesk()
        let owner = NodeTemplate.orchestrator.make(desk, member: member)
        var peer = NodeTemplate.custom.make(desk, member: member)
        peer.policy = AgentPolicy(link: .send)
        desk.nodes = [owner, peer]
        let report = Handoff(goal: "Summary", done: ["Checked"], checks: [], scenario: ["Open"], artifacts: [])
        // A ready Handoff with no PR used to appear as a bare worker even
        // after the owner opened acceptance and asked "Кто сейчас работает?".
        desk.tasks = [
            BoardTask(id: "summary", title: "Summary", activity: "Ready for acceptance", agent: "", phase: .needsYou,
                      chat: [.init(request: "Private request", answer: "Done", flow: .handoff(report)),
                             .init(request: "Status?", answer: "Ready", supportReply: true)]),
            BoardTask(id: "hidden", title: "Hidden", activity: "", agent: "", phase: .working)
        ]
        for node in [owner, peer] { precondition(desk.setWire(from: node.id, to: "summary", both: false)) }
        func check(_ expected: String) {
            let question = "Кто сейчас работает?"
            let prompt = desk.orchestratorPrompt(AgentTurn(owner.id, question), user: question,
                                                 harnesses: h, canAsk: true, write: false)
            precondition(prompt.user.contains(#""state":"\#(expected)""#) && prompt.user.contains("summary"))
            for forbidden in ["hidden", "Private", #""pr":"#, "afterMerge"] {
                precondition(!prompt.user.contains(forbidden))
            }
        }
        check("awaiting acceptance")
        let directory = desk.directory(for: peer.id)
        precondition(directory.contains("summary") && !directory.contains(#""state":"#))
        desk.tasks[0].activity = "Private tool output"
        desk.tasks[0].chat = [.init(request: "Private follow-up")]
        check("waiting to start")
        desk.tasks[0].answering = true
        check("working")
        desk.tasks[0].answering = false
        desk.tasks[0].chat = [.init(request: "Private", answer: "Waiting", flow: .checking, preparedHandoff: report)]
        check("in review")
        desk.tasks[0].chat[0].flow = .paused
        check("stopped")
        desk.tasks[0].chat[0].flow = .question("Private question")
        check("needs owner")
    }

    private static func testSimilarTasks(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let desk = TaskDesk()
        desk.openWorkflow(folder.appendingPathComponent("similar.json"))
        desk.runs.folder = folder
        desk.managesWorktrees = false
        desk.gitCommand = { _, _, _ in preconditionFailure("Task search must not invoke Git") }
        var planner = NodeTemplate.orchestrator.make(desk, member: member)
        planner.instruction = "Choose by the original assignment."
        desk.saveNode(planner)
        desk.tasks = [BoardTask(id: "live", title: "Current", activity: "", agent: "", phase: .working,
                                chat: [.init(request: "First task"), .init(request: "Unrelated follow-up")])]
        let link = "https://github.com/test-org/example.repo/pull/42"
        desk.support.records = [SupportRecord(id: "closed", title: "Accepted", mark: 2, completed: Date(),
                                             pullRequestURL: URL(string: link), transcript: [.init(request: "Past task")])]
        for invalid in [link + "?secret=1", link.replacingOccurrences(of: "github.com", with: "github.com.example"),
                        link + String(repeating: "9", count: 200)] {
            precondition(SimilarTasks.pullRequest(URL(string: invalid)) == nil)
        }
        let source = planner.id
        precondition(desk.taskSearchScope(AgentTurn(source, "test"), query: "test") == nil)
        precondition(desk.setWire(from: source, to: TaskDesk.tasksPortID, both: false))
        let safe = desk.taskSearchScope(AgentTurn(source, "test"), query: "UI\npassword=unshared")
        precondition(safe?.text == "UI\n[redacted]")
        var queries = [SimilarTasks.Query]()
        var results = [ExplorerRun.Completion]()
        var sent = [String]()
        var replies = [SupportBook.Completion]()
        var cancelled = 0
        desk.searchTasks = { root, request, finish in
            precondition(root == folder)
            queries.append(try! JSONDecoder().decode(SimilarTasks.Query.self, from: Data(request.utf8)))
            results.append(finish)
            return { cancelled += 1 }
        }
        desk.support.runMember = { _, input, finish in
            sent.append(input)
            replies.append(finish)
            return {}
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func ask() -> AgentTurn {
            desk.chatBinding(source)!.wrappedValue.draft = "Owner question"
            desk.askAgent(source, harnesses: h)
            return desk.conversations[source]!
        }
        let matches = #"{"mode":"semantic","tasks":[{"id":"closed","status":"done","original":"Past task"},{"id":"live","status":"active","original":"First task","matches":[{"kind":"request","text":"New correction"}]},{"id":"hidden","status":"active","original":"Never shown"}]}"#
        let turn = ask()
        precondition(queries.count == 1 && queries[0].done && queries[0].active == ["live"])
        precondition(sent.isEmpty && queries[0].text == "Owner question")
        results[0](.success(matches))
        flush()
        let channels = sent[0].components(separatedBy: "\n\nUser:\n")
        precondition(channels.count == 2 && !channels[0].contains("Past task"))
        precondition(channels[1].contains("Past task") && channels[1].contains("First task"))
        precondition(channels[1].contains("New correction") && !channels[1].contains("Never shown"))
        precondition(channels[1].contains(#""archiveID":"closed""#) && !channels[1].contains(#""id":"closed""#))
        precondition(channels[1].replacingOccurrences(of: #"\/"#, with: "/").contains(link))
        precondition(!sent[0].contains("Unrelated follow-up"))
        precondition(sent[0].contains(turn.createPrefix) && sent[0].contains(turn.followupPrefix))
        replies[0](.success(turn.followupPrefix + #"closed {"task":"Do work","sources":["current"]}"#))
        flush()
        precondition(desk.agent(source)?.conversation?.last?.agentFailed == true && desk.followups.isEmpty)
        _ = ask()
        desk.stopAgent(source)
        results[1](.success(matches))
        flush()
        precondition(cancelled == 1 && sent.count == 1)
        _ = ask()
        desk.removeWire(desk.wireForContact(source, TaskDesk.tasksPortID)!)
        results[2](.success(matches))
        flush()
        precondition(!sent[1].contains("Past task") && !sent[1].contains("First task") && !sent[1].contains("New correction"))
        replies[1](.success("OK"))
        flush()
        desk.tasks = []
        precondition(desk.setWire(from: source, to: TaskDesk.tasksPortID, both: false))
        let archived = ask()
        precondition(queries[3].active.isEmpty && queries[3].done)
        results[3](.success(matches))
        flush()
        precondition(sent[2].contains("Past task") && !sent[2].contains(archived.followupPrefix))
        replies[2](.success("OK"))
        flush()
        let unavailable = ask()
        results[4](.failure(.unavailable))
        flush()
        precondition(sent[3].contains("similar_tasks (unavailable") && sent[3].contains(unavailable.createPrefix))
        replies[3](.success("OK"))
        flush()
        desk.tasks = [BoardTask(id: "live", title: "Current", activity: "", agent: "", phase: .working,
                                chat: [.init(request: "First task")])]
        for text in ["Привет!", "Давай проверим, кто работает?", "Что сейчас в работе?", "STATUS?"] {
            desk.chatBinding(source)!.wrappedValue.draft = text
            desk.askAgent(source, harnesses: h)
            flush()
            precondition(queries.count == 5 && !sent.last!.contains("similar_tasks (") && sent.last!.contains("live"))
            replies.last!(.success("OK"))
            flush()
        }
        for text in ["Привет! Исправь Handoff", "Покажи статус и добавь проверку", "Давай", "Ещё левее"] {
            desk.chatBinding(source)!.wrappedValue.draft = text
            desk.askAgent(source, harnesses: h)
            precondition(queries.last?.text == text && queries.last?.active == ["live"])
            results.last!(.success(matches))
            flush()
            precondition(sent.last!.contains("New correction"))
            replies.last!(.success("OK"))
            flush()
        }
        desk.closeWorkers()
        print("Similar tasks passed: original assignments, corrections, archive, permissions, cancellation, fallback")
    }

    private static func testWorkerFollowups(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let file = folder.appendingPathComponent("followups.json")
        let image = folder.appendingPathComponent("current screenshot.png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try! png.write(to: image)
        let other = folder.appendingPathComponent("other.txt")
        try! Data("draft".utf8).write(to: other)
        var calls = [(args: [String], cwd: URL?, prompt: String)]()
        var emit: ((Data) -> Void)!, finish: ((Int32, String) -> Void)!
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func complete() {
            emit(Data(#"{"type":"item.completed","item":{"type":"agent_message","phase":"final_answer","text":"{\"question\":\"Next?\"}"}}"#.utf8))
            emit(Data(#"{"type":"turn.completed"}"#.utf8))
            finish(0, "")
            flush()
        }
        let id = "task-worker"
        var respond: SupportBook.Completion!
        var lastPrompt = ""
        func open() -> TaskDesk {
            let desk = TaskDesk()
            desk.openWorkflow(file)
            desk.runs.folder = folder
            desk.managesWorktrees = false
            desk.workers[id] = OrchestratorRun { args, cwd, prompt, line, end in
                calls.append((args, cwd, prompt))
                emit = line
                finish = end
                return Process()
            }
            desk.support.runMember = { _, prompt, done in
                lastPrompt = prompt
                respond = done
                return {}
            }
            return desk
        }
        var desk = open()
        var planner = NodeTemplate.orchestrator.make(desk, member: member)
        planner.tools = []
        desk.saveNode(planner)
        desk.tasks = [BoardTask(id: id, title: "Worker", activity: "", agent: "", phase: .working,
                                chat: [.init(request: "Start")], draft: "Worker draft", attached: [other], workerPrompt: "Keep policy")]
        precondition(desk.setWire(from: planner.id, to: TaskDesk.tasksPortID, both: false))
        // A worker's Explorer is not a contact of its orchestrator.
        let explorer = NodeTemplate.explorer.make(desk, member: member)
        desk.saveNode(explorer)
        precondition(desk.setWire(from: TaskDesk.tasksPortID, to: explorer.id, both: false))
        let schema = desk.orchestratorPrompt(AgentTurn(planner.id, "Question"), user: "Question",
                                             harnesses: h, canAsk: true, write: false)
        precondition(!schema.text.contains("Explorer") && !schema.text.contains(explorer.id))
        precondition(schema.text.contains("@followup:") && schema.user.contains(id))
        desk.removeWire(desk.wireForContact(id, explorer.id)!)
        func submit(_ text: String, files: [URL] = [], ask: Bool = false, mode: String? = nil) {
            let b = desk.chatBinding(planner.id)!
            b.wrappedValue.draft = text
            b.wrappedValue.attached = files
            desk.askAgent(planner.id, harnesses: h)
            let turn = desk.conversations[planner.id]!
            flush()
            precondition(lastPrompt.contains(turn.followupPrefix) == desk.canDelegateFollowup(planner.id))
            precondition(!lastPrompt.contains("Explorer") && !lastPrompt.contains(explorer.id))
            precondition(!lastPrompt.contains("@brief") && !lastPrompt.contains("related assignment"))
            var selection: [String: Any] = ["task": "Do: " + text, "sources": ["current"]]
            selection["mode"] = mode
            let json = String(decoding: try! JSONSerialization.data(withJSONObject: selection), as: UTF8.self)
            let command = (ask ? turn.sendPrefix : turn.followupPrefix) + id + " " + (ask ? text : json)
            respond(.success(command))
            respond(.success(command))
            flush()
        }
        func receipt() -> BoardTask.Exchange { desk.agent(planner.id)!.conversation!.last! }
        desk.startWorker(id, harnesses: h)
        flush()
        submit("Status?", ask: true)
        precondition(receipt().agentFailed == true && desk.followups.isEmpty)
        submit("Adjust width", files: [image])
        let queued = receipt().assignment!
        precondition(queued.task == "Do: Adjust width" && queued.sources[0].text == "Adjust width")
        precondition(receipt().answer == "Queued · Worker" && calls.count == 1 && desk.tasks[0].chat.count == 1)
        submit("Then compare")
        precondition(desk.followups.count == 2)
        desk.chatBinding(planner.id)!.wrappedValue.draft = "Later owner draft"
        complete()
        desk.deliverFollowups()
        precondition(calls.count == 2 && desk.followups.count == 1)
        let sent = calls[1]
        precondition(sent.prompt.contains(queued.prompt) && desk.tasks[0].chat.last?.assignment == queued)
        precondition(sent.args.filter { $0 == image.path }.count == 1 && sent.args.contains("-i"))
        precondition(sent.prompt.contains("Adjust width") && sent.prompt.contains("Keep policy") && !sent.prompt.contains("Then compare"))
        precondition(!sent.prompt.contains(other.path) && desk.tasks[0].chat.last?.files == [image])
        precondition(desk.tasks[0].draft == "Worker draft" && desk.tasks[0].attached == [other])
        precondition(desk.agent(planner.id)?.message == "Later owner draft")
        desk.writer = "busy"
        complete()
        let held = Handoff(goal: "Resize", done: ["Width adjusted"], checks: [], scenario: ["Open"], artifacts: [])
        desk.tasks[0].chat[1].preparedHandoff = held
        desk.tasks[0].chat[1].flow = .checking
        desk.writer = nil
        desk.deliverFollowups()
        precondition(calls.count == 2 && desk.followups.count == 1)
        desk.releasePreparedHandoffs()
        flush()
        precondition(calls.count == 3 && calls[2].prompt.contains("Then compare") && !calls[2].args.contains("-i"))
        precondition(calls[2].prompt.contains("[1] Width adjusted") && desk.tasks[0].chat[1].preparedHandoff == nil)
        precondition(receipt().answer == "Delivered · Worker" && desk.followups.isEmpty)
        complete()

        desk.writer = "busy"
        desk.tasks[0].draft = ""
        desk.tasks[0].attached = []
        desk.tasks[0].chat[2].flow = TaskFlow.parse(#"{"goal":"G","done":["D"],"checks":[{"criterion":"C","result":"R"}],"scenario":["S"],"artifacts":[]}"#)
        precondition(desk.tasks[0].handoff != nil && desk.canFinish(desk.tasks[0]))
        submit("After restart", files: [image])
        precondition(!desk.canFinish(desk.tasks[0]))
        desk.acceptHandoff(id, reduced: true)
        precondition(desk.task(id) != nil)
        // A crash leaves a pending entry on disk. A reopened board keeps the
        // original message and files but must never launch a stale command.
        let saved = try! Data(contentsOf: file)
        desk.closeWorkers()
        try! saved.write(to: file)
        desk = open()
        desk.deliverFollowups()
        flush()
        precondition(desk.followups.isEmpty && desk.followupDelivery.isEmpty && calls.count == 3)
        precondition(receipt().files == [image] && receipt().request == "After restart")
        precondition(receipt().agentFailed == true && receipt().answer!.contains("Interrupted"))
        submit("Send now", files: [image])
        precondition(calls.count == 4 && calls[3].args.contains(image.path) && desk.followups.isEmpty)
        submit("Cancel this")
        desk.failFollowup(desk.followups[0], "Cancelled.")
        precondition(receipt().agentFailed == true)
        submit("Revoked")
        precondition(desk.setWire(from: id, to: planner.id, both: false))
        precondition(desk.followups.isEmpty && receipt().agentFailed == true)
        desk.removeWire(desk.wireForContact(id, planner.id)!)
        submit("File missing", files: [image])
        try! FileManager.default.removeItem(at: image)
        complete()
        precondition(calls.count == 4 && receipt().agentFailed == true && receipt().answer!.contains("Attachment"))
        planner.policy?.createTask = false
        desk.saveNode(planner)
        submit("Forged")
        precondition(desk.followups.isEmpty && receipt().agentFailed == true && calls.count == 4)
        planner.policy?.createTask = true
        desk.saveNode(planner)

        let w = TaskWorkspace(key: UUID(), repository: "test/repo", target: "main", base: String(repeating: "a", count: 40))
        desk.tasks[0].workspace = w
        desk.managesWorktrees = true
        desk.gitCommand = { _, args, _ in
            if args.first == "remote" { return "https://github.com/test/repo.git" }
            if args.contains("--show-toplevel") { return w.folder.path }
            if args.first == "branch" { return w.branch }
            return ""
        }
        let validate = desk.gitCommand
        let gate = DispatchSemaphore(value: 0)
        desk.gitCommand = { name, args, folder in
            if args.first == "branch" { _ = gate.wait(timeout: .now() + 2) }
            return try validate(name, args, folder)
        }
        submit("Revoke during preparation")
        precondition(desk.gitJobs[id] != nil)
        desk.removeWire(desk.wireForContact(planner.id, id)!)
        gate.signal()
        for _ in 0..<20 where !desk.gitJobs.isEmpty { flush() }
        precondition(desk.followups.isEmpty && receipt().agentFailed == true && calls.count == 4)
        precondition(desk.setWire(from: planner.id, to: id, both: false))
        desk.gitCommand = validate
        submit("Same workspace")
        for _ in 0..<20 where calls.count < 5 { flush() }
        precondition(calls.count == 5 && calls[4].cwd == w.folder && calls[4].args.contains("workspace-write"))
        complete()
        submit("Transport error")
        for _ in 0..<20 where calls.count < 6 { flush() }
        precondition(calls.count == 6)
        finish(1, "Disconnected")
        flush()
        precondition(receipt().agentFailed == true && receipt().answer!.contains("Worker failed"))
        desk.gitCommand = { _, _, _ in throw TaskGit.Failure("Invalid worktree") }
        submit("Blocked")
        for _ in 0..<20 where !desk.gitJobs.isEmpty { flush() }
        precondition(receipt().agentFailed == true && calls.count == 6 && desk.followups.isEmpty)
        // A PR at Handoff needs an explicit choice. Waiting work must not
        // change its transcript or make the current PR impossible to accept.
        desk.managesWorktrees = false
        var pull = w
        pull.number = 201
        pull.head = String(repeating: "b", count: 40)
        desk.tasks[0].workspace = pull
        desk.tasks[0].chat[desk.tasks[0].chat.count - 1].flow = .handoff(held)
        desk.tasks[0].gitFailure = nil
        let before = desk.tasks[0].chat
        submit("Ambiguous")
        precondition(receipt().agentFailed == true && desk.followups.isEmpty)
        submit("Bad mode", mode: "invalid")
        precondition(receipt().agentFailed == true && desk.followups.isEmpty)
        submit("After PR", files: [other], mode: "queue")
        precondition(lastPrompt.contains("interrupt") && lastPrompt.contains("handoff"))
        precondition(receipt().answer == "Queued after PR #201 · Worker" && desk.followups.count == 1)
        let pendingTurn = AgentTurn(planner.id, "What is next?")
        pendingTurn.similarTasks = .unavailable
        let scope = desk.taskSearchScope(pendingTurn, query: pendingTurn.question)!
        let pending = desk.taskSearchData(pendingTurn, scope: scope)
        precondition(pending.contains("Do: After PR") && pending.contains("queue") && !pending.contains(other.path))
        submit("Second deferred task", mode: "queue")
        precondition(desk.canAcceptHandoff(desk.tasks[0]) && desk.tasks[0].chat == before && calls.count == 6)
        desk.closeWorkers()
        desk = open()
        flush()
        precondition(desk.followups.count == 2 && desk.followups[0].afterMerge == .pull(pull.key, 201) && calls.count == 6)
        precondition(desk.canAcceptHandoff(desk.tasks[0]))
        submit("Fix first", mode: "interrupt")
        precondition(calls.count == 7 && calls.last!.prompt.contains("Fix first"))
        precondition(!calls.last!.prompt.contains("After PR") && desk.task(id)?.handoff == nil)
        complete()
        desk.tasks[0].chat[desk.tasks[0].chat.count - 1].flow = .handoff(held)
        desk.tasks[0].workspace = pull
        desk.finishAccepted(id, reduced: true, merged: pull, harnesses: h)
        precondition(desk.support.record(id)?.pullRequestURL?.lastPathComponent == "201")
        precondition(desk.task(id) == nil && desk.tasks.count == 1)
        let next = desk.tasks[0]
        precondition(next.workspace == nil && next.workerPrompt == "Keep policy")
        precondition(desk.canContact(planner.id, next.id) && desk.followups[0].target == next.id)
        desk.workers[next.id] = OrchestratorRun { args, cwd, prompt, line, end in
            calls.append((args, cwd, prompt))
            emit = line
            finish = end
            return Process()
        }
        flush()
        precondition(calls.count == 8 && calls.last!.prompt.contains("After PR") && desk.followups.count == 1)
        precondition(desk.followups[0].afterMerge == .nextTask && !calls.last!.prompt.contains("Second deferred task"))
        precondition(calls.last!.prompt.contains("test/repo/pull/201") && desk.tasks[0].chat[0].assignment?.predecessor == id)
        precondition(desk.tasks[0].chat.count == 1 && desk.tasks[0].chat[0].files == [other])
        complete()
        let nextPull = TaskWorkspace(key: UUID(), repository: pull.repository, target: pull.target,
                                     base: pull.head!, number: 202, head: String(repeating: "c", count: 40))
        desk.tasks[0].workspace = nextPull
        desk.tasks[0].chat[0].flow = .handoff(held)
        precondition(desk.canAcceptHandoff(desk.tasks[0]))
        testQueuedResearch(folder, h, task: desk.tasks[0], owner: desk.agent(planner.id)!, deferred: desk.followups[0])
        testQueueContinuation(folder, h, member)
        desk.finishAccepted(next.id, reduced: true, merged: nextPull, harnesses: h)
        precondition(desk.followups.count == 1 && desk.followups[0].afterMerge == nil)
        precondition(desk.tasks.count == 1 && desk.tasks[0].title == "Do: Second deferred task")
        print("PR follow-ups passed: explicit mode, interrupt ahead of queue, restore, Done, fresh task and files")
        desk.closeWorkers()
        print("Worker follow-ups passed: busy FIFO, screenshot, drafts, restart, Handoff, cancellation, permissions, worktree")
    }

    // Branch off the real post-merge queue above. The first queued task
    // finishes with a clean checkout and no PR. The next still needs a turn.
    private static func testQueuedResearch(_ folder: URL, _ h: Harnesses, task: BoardTask,
                                           owner: WorkflowNode, deferred: WorkerFollowup) {
        var research = task.workspace!
        research.number = nil
        research.head = research.base
        for group in [false, true] {
            let desk = TaskDesk()
            defer { desk.closeWorkers() }
            desk.openWorkflow(folder.appendingPathComponent("queued-research-\(group).json"))
            desk.runs.folder = folder
            desk.managesWorktrees = false
            desk.writer = "hold" // Install the fake worker after its new ID is known.
            desk.tasks = [task]
            desk.tasks[0].workspace = research
            desk.nodes = [owner]
            desk.support.tools[task.id] = [.git]
            precondition(desk.setWire(from: owner.id, to: group ? TaskDesk.tasksPortID : task.id, both: false))
            var item = deferred
            item.wire = desk.wireForContact(owner.id, task.id)!.id
            desk.followups = [item]
            func finish(dirty: Bool, transfer: Bool = false) {
                let ready = DispatchSemaphore(value: 0)
                desk.gitCommand = { name, args, _ in
                    precondition(name == "git")
                    if args.first == "remote" { return "https://github.com/test/repo.git" }
                    if args.last == "--show-toplevel" { return research.folder.path }
                    if args.first == "branch" { return research.branch }
                    if args.last == "HEAD" { return research.head! }
                    if transfer && args.first == "status" { _ = ready.wait(timeout: .now() + 3) }
                    if dirty && args.first == "status" { return " M file" }
                    return ""
                }
                desk.acceptHandoff(task.id, reduced: true, harnesses: h)
                desk.acceptHandoff(task.id, reduced: true, harnesses: h)
                if transfer { try! desk.live.transfer(desk) }
                ready.signal()
                let until = Date().addingTimeInterval(2)
                while desk.gitJobs[task.id] != nil && Date() < until {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            }
            finish(dirty: true)
            precondition(desk.task(task.id)?.gitFailure != nil && desk.followups == [item] && desk.support.done.isEmpty)
            finish(dirty: false, transfer: true)
            precondition(desk.task(task.id)?.handoff != nil && desk.followups == [item] && desk.support.done.isEmpty)
            desk.live.rollback(desk)
            desk.approvedFollowups.insert(item.id)
            finish(dirty: false)
            precondition(desk.support.record(task.id)?.researchWorkspace == research && desk.tasks.count == 1)
            let next = desk.tasks[0]
            precondition(next.id != task.id && next.workspace == nil && next.workerPrompt == task.workerPrompt)
            precondition(desk.canContact(owner.id, next.id) && desk.support.tools[next.id] == [.git])
            precondition(desk.followups.count == 1 && desk.followups[0].target == next.id)
            precondition(desk.followups[0].afterMerge == nil && desk.approvedFollowups.isEmpty)
            var launches = 0
            desk.workers[next.id] = OrchestratorRun { _, _, _, _, _ in launches += 1; return Process() }
            desk.writer = nil
            desk.deliverFollowups()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            precondition(launches == 1 && desk.followups.isEmpty && desk.tasks[0].chat.count == 1)
            precondition(desk.tasks[0].chat[0].assignment?.predecessor == task.id && desk.tasks[0].chat[0].request == item.request)
        }
        print("Queued research passed: dirty retry, double Finish, direct and group routes, fresh worker, single delivery")
    }

    private static func testPendingLookupDuringUpdate(_ folder: URL, _ h: Harnesses, _ a: SupportMember, _ b: SupportMember) {
        let root = folder.appendingPathComponent("update").resolvingSymlinksInPath()
        var calls = [SupportBook.Completion]()
        func reopen() -> TaskDesk {
            let board = TaskDesk()
            board.runs.folder = root
            board.openWorkflow(root.appendingPathComponent("workflow.json"))
            board.restoreSupport(root.appendingPathComponent("support.json"))
            board.support.runMember = { _, _, done in calls.append(done); return {} }
            return board
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        let old = reopen()
        let owner = NodeTemplate.orchestrator.make(old, member: a)
        old.saveNode(owner)
        var finder = NodeTemplate.explorer.make(old, member: b)
        finder.explorerFace = nil // Existing board predates explicit Explorer presets.
        finder.tools = [.recall, .git]
        old.saveNode(finder)
        precondition(old.setWire(from: owner.id, to: finder.id, both: false))
        precondition(old.setWire(from: TaskDesk.tasksPortID, to: finder.id, both: false))
        old.deliver(.create(title: "Handoff", request: "Work"))
        let worker = AgentTurn(old.tasks[0].id, "Gather context")
        worker.target = finder.id
        worker.reply = { _ in }
        old.begin(worker)
        let chat = old.chatBinding(owner.id)!
        let photo = root.appendingPathComponent("card.png")
        chat.wrappedValue.draft = "Change the icon"
        chat.wrappedValue.attached = [photo]
        old.askAgent(owner.id, harnesses: h)
        flush()
        let turn = old.conversations[owner.id]!
        let request = turn.sendPrefix + finder.id + " Where is the icon?"
        calls[0](.success(request))
        flush()
        precondition(old.researchStatus(owner.id) == "Waiting for Explorer" && turn.waitingFor == finder.id)
        precondition(calls.count == 1 && old.agentOccupied(finder.id))
        try! old.live.transfer(old)
        let current = reopen()
        let view = current.chatBinding(owner.id)!
        precondition(current.agentOccupied(owner.id) && current.researchStatus(owner.id) == "Waiting for Explorer")
        let original = current.agent(owner.id)!
        let occupied = current.occupiedMarks(except: owner.id)
        let mark = (1...AgentMark.count).first { $0 != original.mark && !occupied.contains($0) }!
        let workerID = current.tasks[0].id
        let replacement = (1...AgentMark.count).first { $0 != mark &&
            $0 != current.tasks[0].shownMark && !current.occupiedMarks(except: workerID).contains($0) }!
        precondition(current.setAgentMark(replacement, for: workerID))
        precondition(!old.setAgentMark(mark, for: owner.id))
        precondition(!current.setAgentMark(finder.mark, for: owner.id) && !current.setAgentMark(0, for: owner.id))
        precondition(current.setAgentMark(mark, for: owner.id))
        var expected = original
        expected.mark = mark
        precondition(current.agent(owner.id) == expected && view.wrappedValue.mark == mark)
        expected.member = b
        current.saveNode(expected)
        precondition(current.agent(owner.id)?.member == a)
        view.wrappedValue.draft = "Still typing"
        old.end(worker, "Context ready")
        calls[0](.success(request)) // A late duplicate must not launch another lookup.
        flush()
        precondition(old.conversations.isEmpty && (try! old.live.publish(old)))
        current.live.sync(current)
        flush()
        let failure = view.wrappedValue.chat.last!
        precondition(failure.answer?.contains("whycode updated") == true && failure.agentFailed == true)
        precondition(failure.request == "Change the icon" && failure.files == [photo] && calls.count == 1)
        precondition(view.wrappedValue.mark == mark && !current.agentOccupied(owner.id))
        precondition(view.wrappedValue.draft == "Still typing" && view.wrappedValue.attached.isEmpty)
        current.flushWorkflow()
        let restored = reopen()
        precondition(restored.task(workerID)?.shownMark == replacement)
        let saved = restored.agent(owner.id)!
        precondition(saved.message == "Still typing" && saved.attachments?.isEmpty != false && saved.mark == mark)
        precondition(saved.conversation == [failure] && calls.count == 1 && current.messageDelivery.isEmpty)
        print("Update passed: pending Explorer lookup, live icon edit, preserved settings, files and draft, no replay")
    }

    private static func testOwnerQueue(_ folder: URL, _ h: Harnesses, _ a: SupportMember, _ b: SupportMember) {
        let file = folder.appendingPathComponent("owner-queue.json")
        let board = TaskDesk()
        board.runs.folder = folder
        board.openWorkflow(file)
        var owner = NodeTemplate.orchestrator.make(board, member: a)
        owner.policy?.write = true
        board.saveNode(owner)
        var finder = NodeTemplate.explorer.make(board, member: b)
        finder.tools = []
        board.saveNode(finder)
        precondition(board.setWire(from: owner.id, to: finder.id, both: false))
        var calls = [SupportBook.Completion](), prompts = [String](), stops = 0
        board.support.runMember = { _, prompt, done in
            prompts.append(prompt)
            calls.append(done)
            return { stops += 1 }
        }
        let chat = board.chatBinding(owner.id)!
        func send(_ text: String, _ files: [URL] = []) {
            chat.wrappedValue.draft = text
            chat.wrappedValue.attached = files
            board.askAgent(owner.id, harnesses: h)
            precondition(!chat.wrappedValue.hasDraft)
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        let photo = folder.appendingPathComponent("photo.png")
        send("First")
        flush()
        let first = board.conversations[owner.id]!, phase = first.phase!
        send("Second", [photo])
        send("Third")
        board.askAgent(owner.id, harnesses: h) // Repeated Return with an empty editor.
        precondition(board.conversations[owner.id] === first && first.phase == phase && board.writer == owner.id)
        precondition(calls.count == 1 && stops == 0 && chat.wrappedValue.chat.count == 1)
        calls[0](.success(first.sendPrefix + finder.id + " Evidence?"))
        flush()
        let lookup = first.phase!
        send("", [photo])
        chat.wrappedValue.draft = "Still typing"
        let queue = board.agent(owner.id)!.queuedMessages!
        precondition(queue.map(\.text) == ["Second", "Third", ""] && queue[0].files == [photo])
        precondition(first.phase == lookup && first.target == finder.id && first.files.isEmpty && stops == 0)
        let other = board.chatBinding(finder.id)!
        other.wrappedValue.draft = "Unsent"
        board.askAgent(finder.id, harnesses: h)
        precondition(other.wrappedValue.hasDraft && board.agent(finder.id)?.queuedMessages == nil)
        calls[1](.success("Found"))
        flush()
        precondition(calls.count == 3 && board.conversations[owner.id] === first && board.nodes.count == 2)
        precondition(!prompts[2].contains("Second") && !prompts[2].contains("Still typing"))
        for (i, request) in ["First", "Second", "Third", ""].enumerated() {
            let active = board.conversations[owner.id]!
            precondition(active.question == request && active.files == (i.isMultiple(of: 2) ? [] : [photo]))
            precondition(calls.count == i + 3 && chat.wrappedValue.chat.count == i + 1)
            if i > 0 { precondition(prompts.last!.contains("Answer \(i - 1)")) }
            let reply = calls.last!
            reply(.success("Answer \(i)"))
            reply(.success("Duplicate"))
            flush()
        }
        precondition(chat.wrappedValue.chat.map(\.request) == ["First", "Second", "Third", ""])
        precondition(chat.wrappedValue.chat.map(\.answer) == (0..<4).map { "Answer \($0)" })
        precondition(board.conversations.isEmpty && board.writer == nil && board.messageDelivery.isEmpty)
        precondition(calls.count == 6 && stops == 0 && chat.wrappedValue.draft == "Still typing")
        // Equal text is two deliberate submissions. A late completion of the
        // failed request must not consume the next one.
        send("Same")
        send("Same")
        flush()
        let failed = calls.last!
        failed(.failure(.unavailable))
        flush()
        failed(.success("Late"))
        calls.last!(.success("Second reply"))
        flush()
        precondition(calls.count == 8 && board.conversations.isEmpty)
        precondition(chat.wrappedValue.chat.suffix(2).map(\.request) == ["Same", "Same"])
        precondition(chat.wrappedValue.chat.last?.answer == "Second reply")
        let beforeStop = calls.count
        send("Stop this")
        flush()
        send("Keep", [photo])
        send("Remove")
        board.removeMessage(board.agent(owner.id)!.queuedMessages!.last!.id, from: owner.id)
        board.stopChat(owner.id)
        calls.last!(.success("Too late"))
        flush()
        precondition(stops == 1 && calls.count == beforeStop + 1 && chat.wrappedValue.chat.last?.answer == "Stopped.")
        board.closeWorkers()
        let reopened = TaskDesk()
        reopened.runs.folder = folder
        reopened.openWorkflow(file)
        reopened.support.runMember = board.support.runMember
        reopened.sendQueuedMessages()
        flush()
        precondition(calls.count == beforeStop + 1 && reopened.agent(owner.id)?.queuedMessages?.map(\.text) == ["Keep"])
        reopened.writer = "other"
        reopened.resumeMessages(owner.id, harnesses: h)
        precondition(reopened.conversations.isEmpty)
        reopened.writer = nil
        flush()
        precondition(calls.count == beforeStop + 2 && reopened.conversations[owner.id]?.files == [photo])
        calls.last!(.success("Resumed"))
        flush()
        precondition(reopened.agent(owner.id)?.conversation?.last?.answer == "Resumed")
        precondition(reopened.agent(owner.id)?.queuedMessages?.isEmpty == true)
        reopened.closeWorkers()
        print("Owner queue passed: active turn and Explorer, FIFO, files, draft, duplicate callbacks, stop, removal, restore, writer")
    }

    private static func testAssignment(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let board = TaskDesk()
        let file = folder.appendingPathComponent("assignment.json")
        board.openWorkflow(file)
        board.runs.folder = folder
        board.managesWorktrees = false
        board.gitCommand = { _, _, _ in preconditionFailure("Assignment must not invoke Git") }
        board.searchTasks = { _, _, _ in nil }
        board.writer = "hold"
        var node = NodeTemplate.orchestrator.make(board, member: member)
        node.tools = []
        board.saveNode(node)
        let a = folder.appendingPathComponent("first.txt")
        let b = folder.appendingPathComponent("unrelated.txt")
        let last = folder.appendingPathComponent("last.txt")
        for url in [a, b, last] { try! Data("file".utf8).write(to: url) }
        var reply: SupportBook.Completion!
        var sent = ""
        board.support.runMember = { _, prompt, finish in
            sent = prompt
            reply = finish
            return {}
        }
        func send(_ text: String, _ files: [URL], _ answer: String) {
            board.nodes[0].message = text
            board.nodes[0].attachments = files
            board.askAgent(node.id, harnesses: h)
            let turn = board.conversations[node.id]!
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            reply(.success(answer.hasPrefix("{") ? turn.createPrefix + "Workflow | " + answer : answer))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
        let first = "  Внутри Workflow | А\n" + String(repeating: "слово ", count: 800) + "конец  "
        send(first, [a], "Одну ноду?")
        send("Б", [b], "Посторонняя тема")
        send("Да, одну.", [], "Понял")
        for i in 1...4 { send("Отступление \(i)", [], "Ответ \(i)") }
        precondition(board.tasks.isEmpty)
        send("Сделай первое", [last], #"{"task":"Добавь одну ноду в Workflow.","sources":["current","U3","A1","U1"]}"#)
        precondition(sent.contains("[U1]") && sent.contains("[A1]") && sent.contains("[U3]"))
        precondition(board.tasks.count == 1)
        let exchange = board.tasks[0].chat[0]
        let receipt = board.nodes[0].conversation!.last!.assignment!
        precondition(receipt == exchange.assignment && receipt.task == exchange.request)
        precondition(receipt.sources.map(\.text) == [first, "Одну ноду?", "Да, одну.", "Сделай первое"])
        precondition(receipt.sources.map(\.owner) == [true, false, true, true])
        precondition(exchange.files == [a, last] && receipt.sources[0].files == [a] && receipt.sources[3].files == [last])
        precondition(exchange.workerRequest.contains(first) && !exchange.workerRequest.contains(b.path))
        precondition(!exchange.workerRequest.contains("Отступление") && !exchange.workerRequest.contains("Посторонняя тема"))
        let saved = try! JSONDecoder().decode(BoardTask.Exchange.self, from: JSONEncoder().encode(exchange))
        precondition(saved == exchange)
        for refs in ["[]", #"["A1"]"#, #"["U1","U1"]"#, #"["current","U999"]"#, #"["A8","U1"]"#] {
            send("Проверка", [], #"{"task":"Подмена","sources":\#(refs)}"#)
            precondition(board.tasks.count == 1 && board.nodes[0].conversation!.last?.agentFailed == true)
        }
        try! FileManager.default.removeItem(at: a)
        send("Ещё раз", [], #"{"task":"Файл удалён","sources":["U1","current"]}"#)
        precondition(board.tasks.count == 1 && board.nodes[0].conversation!.last?.answer?.contains("Attachment") == true)
        // Interrupt a long request, then send both messages to an existing worker.
        let worker = board.tasks[0].id
        precondition(board.setWire(from: node.id, to: worker, both: false))
        board.nodes[0].message = first
        board.nodes[0].attachments = [last]
        board.askAgent(node.id, harnesses: h)
        let ref = board.nodes[0].conversation!.count
        let clarification = "  Сохрани иконку.\n"
        board.nodes[0].message = clarification
        board.askAgent(node.id, harnesses: h)
        let item = board.nodes[0].queuedMessages!.first!
        board.sendMessageNow(item.id, from: node.id, harnesses: h)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        let turn = board.conversations[node.id]!
        precondition(turn.isClarification && sent.contains(first))
        reply(.success(turn.followupPrefix + worker + #" {"task":"Сохрани иконку.","sources":["U\#(ref)","current"]}"#))
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        precondition(board.followups.count == 1 && board.followups[0].target == worker)
        let followup = board.nodes[0].conversation!.last!.assignment!
        precondition(followup.sources.map(\.text) == [first, clarification] && followup.files == [last])
        // A lookup consumes only the question. A worker assignment can still
        // use the selected originals and the current correction with its file.
        var finder = NodeTemplate.explorer.make(board, member: member)
        finder.tools = []
        board.saveNode(finder)
        precondition(board.setWire(from: node.id, to: finder.id, both: false))
        let current = folder.appendingPathComponent("correction.txt")
        try! Data("correction".utf8).write(to: current)
        let correction = "Проверь отступ и исправь по образцу."
        board.nodes[0].message = correction
        board.nodes[0].attachments = [current]
        board.askAgent(node.id, harnesses: h)
        let lookup = board.conversations[node.id]!
        func respond(_ answer: String) {
            reply(.success(answer))
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        respond(lookup.sendPrefix + finder.id + " Где меняется отступ?")
        precondition(lookup.target == finder.id)
        respond("Отступ в Workflow.")
        precondition(sent.contains("Отступ в Workflow.") && sent.contains(worker))
        precondition(sent.contains(lookup.followupPrefix) && !sent.contains(lookup.sendPrefix))
        respond(lookup.followupPrefix + worker + #" {"task":"Исправь отступ.","sources":["U\#(ref)"]}"#)
        precondition(board.tasks.count == 1 && board.followups.count == 2 && board.followups.last?.target == worker)
        let revised = board.nodes[0].conversation!.last!.assignment!
        precondition(revised.sources.map(\.text) == [first, correction] && revised.files == [last, current])
        // Two workers can receive different attachments from the same message.
        // The indices are local to the original message, not the combined chat.
        let latest = AgentTurn(node.id, "Сохрани отступ. Первый файл для А, второй для Б.")
        latest.files = [current, b]
        let history: [BoardTask.Exchange] = [.init(request: first, files: [b, last]), .init(request: "В", files: [b])]
        let conversation = WorkerAssignment.Conversation(history[...], current: latest)
        precondition(conversation.history.contains(#"[current] (files: ["correction.txt", "unrelated.txt"])"#))
        let onlyA = conversation.resolve(#"{"task":"А","sources":["U1","current"],"files":{"U1":[2],"current":[1]}}"#)!
        let onlyB = conversation.resolve(#"{"task":"Б","sources":["current"],"files":{"current":[2]}}"#)!
        precondition(onlyA.files == [last, current] && !onlyA.prompt.contains(b.path))
        precondition(onlyB.files == [b] && !onlyB.prompt.contains(current.path))
        let correctionOnly = conversation.resolve(#"{"task":"А","sources":["U1"],"files":{"U1":[]}}"#)!
        precondition(correctionOnly.sources.last?.text == latest.question && correctionOnly.files.isEmpty)
        precondition(conversation.resolve(#"{"task":"А","sources":["current"]}"#)?.files == latest.files)
        for files in [#"{"U2":[1]}"#, #"{"U1":[0]}"#, #"{"U1":[3]}"#, #"{"current":[1,1]}"#,
                      #"{"current":[-1]}"#, #"{"current":["file"]}"#] {
            precondition(conversation.resolve(#"{"task":"А","sources":["U1","current"],"files":\#(files)}"#) == nil)
        }
        board.closeWorkers()
        print("Assignment passed: nonadjacent turns, exact originals, receipt, attachments, invalid references and Send now")
    }

    private static func testQueueEditing(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let board = TaskDesk()
        let file = folder.appendingPathComponent("queue-edits.json")
        board.runs.folder = folder
        board.openWorkflow(file)
        let owner = NodeTemplate.orchestrator.make(board, member: member)
        board.saveNode(owner)
        let id = owner.id
        board.chat = id
        let chat = board.chatBinding(id)!
        let photo = folder.appendingPathComponent("image.png")
        var calls = [SupportBook.Completion]()
        board.support.runMember = { _, _, done in calls.append(done); return {} }
        func send(_ text: String, _ files: [URL] = []) {
            chat.wrappedValue.draft = text
            chat.wrappedValue.attached = files
            board.askAgent(id, harnesses: h)
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func queue() -> [WorkflowNode.QueuedMessage] { board.agent(id)!.queuedMessages ?? [] }

        send("Running")
        flush()
        let running = board.conversations[id]!
        send("Before")
        send("Typo", [photo])
        send("After")
        let items = queue()
        chat.wrappedValue.draft = "Separate draft"
        board.beginMessageEdit(items[1].id, from: id)
        let edit = board.messageEdit!
        edit.text = "  Corrected\nsecond line  "
        precondition(board.conversations[id] === running && queue() == items)
        calls[0](.success("OK"))
        flush()
        precondition(board.conversations[id]?.question == "Before")
        calls[1](.success("OK"))
        flush()
        precondition(calls.count == 2 && board.conversations.isEmpty && queue().first == items[1])
        board.finishMessageEdit(edit, save: true)
        board.finishMessageEdit(edit, save: true)
        flush()
        precondition(calls.count == 3 && board.conversations[id]?.question == "  Corrected\nsecond line  ")
        precondition(board.conversations[id]?.files == [photo] && chat.wrappedValue.draft == "Separate draft")
        board.beginMessageEdit(items[1].id, from: id)
        precondition(board.messageEdit == nil)
        board.beginMessageEdit(items[2].id, from: id)
        let cancel = board.messageEdit!
        cancel.text = "Never send"
        calls[2](.success("OK"))
        flush()
        precondition(calls.count == 3 && board.conversations.isEmpty)
        board.finishMessageEdit(cancel, save: false)
        flush()
        precondition(calls.count == 4 && board.conversations[id]?.question == "After")
        precondition(chat.wrappedValue.chat.map(\.request) == ["Running", "Before", "  Corrected\nsecond line  ", "After"])

        send("Remove")
        send("Keep file", [photo])
        let pending = queue()
        board.beginMessageEdit(pending[0].id, from: id)
        board.messageEdit!.text = "  "
        calls[3](.success("OK"))
        flush()
        board.beginMessageEdit(pending[1].id, from: id)
        precondition(queue() == [pending[1]] && board.conversations.isEmpty)
        board.messageEdit!.text = ""
        board.closeChat()
        flush()
        precondition(calls.count == 5 && board.conversations[id]?.files == [photo])
        precondition(board.conversations[id]?.question == "" && queue().isEmpty)

        send("Paused", [photo])
        board.stopChat(id)
        let kept = queue()[0].id
        board.beginMessageEdit(kept, from: id)
        let stale = board.messageEdit!
        board.finishMessageEdit(stale, save: false)
        board.beginMessageEdit(kept, from: id)
        board.messageEdit!.text = "Saved"
        board.finishMessageEdit(stale, save: true)
        board.finishMessageEdit(board.messageEdit!, save: true)
        flush()
        precondition(calls.count == 5 && board.messageDelivery.isEmpty && queue()[0].id == kept)
        board.closeWorkers()
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(reopened.agent(id)?.queuedMessages == [.init(id: kept, text: "Saved", files: [photo])])
        reopened.closeWorkers()
        print("Queue edits passed: FIFO barrier, files, separate draft, cancel, empty, stale saves, pause and restore")
    }

    private static func testTasksPort(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let file = folder.appendingPathComponent("group.json")
        let board = TaskDesk()
        board.runs.folder = folder
        board.openWorkflow(file)
        let group = TaskDesk.tasksPortID
        var caller = NodeTemplate.orchestrator.make(board, member: member)
        caller.name = "Planner"
        board.saveNode(caller)
        let check = NodeTemplate.review.make(board, member: member)
        board.saveNode(check)
        precondition(!board.setWire(from: group, to: check.id, both: true))
        precondition(!board.setWire(from: check.id, to: group, both: false))
        precondition(board.setWire(from: group, to: check.id, both: false))
        precondition(board.wires == [check.checkWire(from: group)] && board.peerWires.isEmpty)
        board.removeWire(board.wires[0])
        precondition(board.setWire(from: caller.id, to: group, both: true, fromSide: .bottom, toSide: .top))
        precondition(!board.hasContacts(caller.id) && !board.canContact(caller.id, group))
        let panel = board.wires[0]
        func add(_ title: String) -> String {
            board.deliver(.create(title: title, request: "Work"))
            board.tasks[board.tasks.count - 1].chat[0].answer = "Ready"
            return board.tasks.last!.id
        }
        let one = add("One")
        precondition(board.directory(for: caller.id).contains(one))
        precondition(board.wireForContact(one, caller.id) == panel)
        precondition(!board.setWire(from: one, to: group, both: true))
        let two = add("Two")
        precondition(board.permits(two, caller.id) && board.permits(caller.id, two))
        precondition(!board.permits(two, one) && !board.permits(one, two))
        precondition(board.setWire(from: one, to: caller.id, both: false, fromSide: .left, toSide: .right))
        precondition(board.permits(one, caller.id) && !board.permits(caller.id, one))
        precondition(!board.directory(for: caller.id).contains(one) && board.directory(for: caller.id).contains(two))
        precondition(board.setWire(from: caller.id, to: one, both: false))
        precondition(!board.permits(one, caller.id) && board.permits(caller.id, one))
        let direct = board.wireForContact(caller.id, one)!
        precondition(direct.fromSide == .right && direct.toSide == .left)
        precondition(board.setWire(from: two, to: check.id, both: false, fromSide: .bottom, toSide: .left))
        precondition(board.connect(check.token, to: two))
        let restored = TaskDesk()
        restored.openWorkflow(file)
        precondition(restored.wires == board.wires && restored.wires.last?.fromSide == .bottom)
        precondition(!restored.permits(one, caller.id) && restored.permits(two, caller.id))
        restored.removeWire(.init(from: two, to: check.id, both: false))
        precondition(restored.wires == [panel, direct])
        let legacy = try! JSONDecoder().decode(NodeWire.self, from: Data(#"{"from":"a","to":"b","both":false}"#.utf8))
        precondition(legacy.fromSide == nil && legacy.toSide == nil)

        let skill = BoardSkill(name: "Worker skill", instructions: "Inspect both workspaces.")
        board.support.skills = SkillLibrary(file: folder.appendingPathComponent("contact-skills.json"))
        try! board.support.skills.save(skill)
        board.toggleAgentTool(skill.tool, two)
        board.setWorkerPrompt("Focus on login.", for: two)
        var calls = [SupportBook.Completion]()
        var prompts = [String]()
        board.support.runMember = { _, prompt, done in prompts.append(prompt); calls.append(done); return {} }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func ask(_ id: String) {
            board.chatBinding(caller.id)!.wrappedValue.draft = "Ask one worker"
            board.askAgent(caller.id, harnesses: h)
            flush()
            calls.last!(.success(board.conversations[caller.id]!.sendPrefix + id + " Evidence?"))
            flush()
        }
        ask(group)
        precondition(calls.count == 1 && board.conversations.isEmpty)
        precondition(board.agent(caller.id)?.conversation?.last?.answer?.contains("link permissions") == true)
        ask(two)
        precondition(prompts.last!.contains(skill.instructions) && prompts.last!.contains("Focus on login."))
        precondition(prompts.last!.contains("Read-only") && board.workerLocked(two) && !board.workerLocked(one))
        precondition(calls.count == 3 && board.incomingCaller(two)?.id == caller.id && board.incomingCaller(one) == nil)
        precondition(!board.showsSenderMark(from: caller.id, to: two))
        precondition(board.showsSenderMark(from: one, to: two))
        calls.last!(.success("Found"))
        flush()
        calls.last!(.success("Finished"))
        flush()
        precondition(board.task(two)?.chat.count == 2 && board.task(one)?.chat.count == 1 && board.conversations.isEmpty)
        board.tasks[0].answering = true
        ask(one)
        let rejected = board.agent(caller.id)!.conversation!.last!
        precondition(rejected.agentFailed == true && rejected.answer?.contains("busy") == true)
        precondition(calls.count == 5 && board.conversations.isEmpty && board.tasks[0].chat.count == 1)
        board.tasks[0].answering = false
        board.completeTask(one)
        precondition(board.task(one) == nil && board.wires.contains(panel))
        precondition(board.wireForContact(caller.id, add("Future")) == panel)
        print("Tasks port passed: empty and future tasks, per-task overrides, one recipient, sides, restore and Done")
    }

    private static func testWires(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let file = folder.appendingPathComponent("links.json")
        let board = TaskDesk()
        board.runs.folder = folder
        board.openWorkflow(file)
        board.restoreSupport(folder.appendingPathComponent("wire-history.json"))
        for title in ["Source", "Receiver"] {
            board.deliver(.create(title: title, request: "Work"))
            board.tasks[board.tasks.count - 1].chat[0].answer = "Ready"
        }
        let a = board.tasks[0].id, b = board.tasks[1].id
        let caller = NodeTemplate.orchestrator.make(board, member: member)
        var creator = NodeTemplate.orchestrator.make(board, member: member)
        creator.name = "Trigger Creator"
        creator.triggerCreator = true
        creator.policy?.write = true
        creator.tools = [.recall]
        board.saveNode(caller)
        board.saveNode(creator)
        board.toggleAgentTool(.recall, creator.id)
        precondition(board.agent(creator.id)?.rights == AgentPolicy(link: .reply) && board.agent(creator.id)?.tools == [])
        precondition(!board.setWire(from: creator.id, to: caller.id, both: false))
        precondition(board.setWire(from: caller.id, to: creator.id, both: false))
        board.removeWire(board.wires[0])
        precondition(!board.setWire(from: a, to: a, both: false))
        precondition(!board.setWire(from: a, to: TaskDesk.slotID, both: false))

        var prompts = [String](), answers = [String]()
        var respond: SupportBook.Completion?
        board.support.runMember = { _, prompt, done in
            prompts.append(prompt)
            respond = done
            return {}
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func route(_ from: String, _ to: String) -> Bool {
            board.routeWorker(from, request: to + " Evidence?", harnesses: h) {
                answers.append((try? $0.get()) ?? "Cancelled")
            } != nil
        }
        precondition(!route(a, b) && prompts.isEmpty)
        precondition(board.setWire(from: a, to: b, both: false))
        let first = board.wires[0]
        precondition(!route(b, a) && route(a, b))
        flush()
        precondition(prompts.count == 1 && prompts[0].contains("Read-only") && !prompts[0].contains(caller.id))
        respond?(.success("Evidence"))
        flush()
        precondition(answers == ["Evidence"] && board.tasks[1].chat.last?.supportReply == true)
        precondition(board.setWire(from: b, to: a, both: true))
        precondition(board.wires.count == 1 && board.wires[0].id == first.id && route(b, a))
        flush()
        precondition(board.setWire(from: a, to: b, both: false))
        respond?(.success("Too late"))
        flush()
        precondition(answers == ["Evidence", "Cancelled"] && !route(b, a) && board.conversations.isEmpty)
        precondition(board.setWire(from: caller.id, to: a, both: true))
        precondition(!board.directory(for: caller.id).contains(b) && !board.directory(for: caller.id).contains(creator.id))
        board.chatBinding(caller.id)!.wrappedValue.draft = "Ask"
        board.askAgent(caller.id, harnesses: h)
        flush()
        let ask = board.conversations[caller.id]!.sendPrefix
        precondition(prompts.last!.contains(ask) && !prompts.last!.contains("@trigger:"))
        let count = prompts.count
        board.removeWire(board.wires.last!)
        respond?(.success(ask + a + " Is it ready?"))
        flush()
        precondition(board.conversations.isEmpty && prompts.count == count && board.wires == [first])
        board.chatBinding(caller.id)!.wrappedValue.draft = "Still here?"
        board.askAgent(caller.id, harnesses: h)
        flush()
        precondition(!prompts.last!.contains(a) && !prompts.last!.contains("@ask:"))
        respond?(.success("Yes"))
        flush()
        precondition(board.agent(caller.id)?.conversation?.last?.answer == "Yes")
        board.removeWire(first)
        precondition(!route(a, b) && board.wires.isEmpty)

        precondition(board.setWire(from: TaskDesk.tasksPortID, to: creator.id, both: false))
        precondition(route(a, creator.id))
        flush()
        let marker = "@trigger:" + board.conversations[a]!.id.uuidString
        precondition(prompts.last!.contains(marker) && !prompts.last!.contains("@create:"))
        respond?(.success(marker + " {}"))
        flush()
        precondition(board.triggers.proposals.isEmpty && !answers.last!.contains(marker))
        precondition(answers.last == board.agent(creator.id)?.conversation?.last?.answer)
        let review = NodeTemplate.review.make(board, member: member)
        board.saveNode(review)
        board.tasks[0].chat[0].request = "Ask Review to check the handoff"
        precondition(route(a, creator.id))
        flush()
        let proposal = "@trigger:" + board.conversations[a]!.id.uuidString +
            #" {"name":"Inspect","event":"handoff","assignment":"Verify tests","from":"sender","to":"Review"}"#
        respond?(.success(proposal))
        respond?(.success(proposal))
        flush()
        precondition(board.triggers.proposals.count == 1 && board.triggers.bindings.isEmpty)
        let draft = board.triggers.proposals[0]
        precondition(draft.link?.from == a && draft.link?.to == review.id && board.canConfirmTriggerLink(draft))
        precondition(!board.permits(a, review.id) && answers.last == board.agent(creator.id)?.conversation?.last?.answer)
        board.removeWire(board.wires[0])
        precondition(!board.canConfirmTriggerLink(draft))
        board.tasks[0].chat[0].flow = .incomplete
        precondition(!board.setWire(from: a, to: review.id, both: true))
        precondition(board.connect(review.token, to: a))
        precondition(board.canRunCheck(review.id, task: a, harnesses: h) && !board.canFinish(board.tasks[0]))
        precondition(!route(a, review.id) && !board.hasContacts(a))
        board.closeWorkers()
        // A pre-wires file stores only task membership on Review and Report.
        var old = try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String:Any]
        old["wires"] = nil
        old["triggers"] = nil
        try! JSONSerialization.data(withJSONObject: old).write(to: file)
        let next = TaskDesk()
        next.openWorkflow(file)
        precondition(next.saveError == nil && next.wires == [NodeWire(from: a, to: review.id, both: false)])
        precondition(next.permits(a, review.id) && !next.permits(review.id, a) && !next.hasContacts(caller.id))
        next.deleteNode(review.id)
        precondition(next.wires.isEmpty)
        precondition(next.setWire(from: b, to: caller.id, both: true))
        precondition(next.setWire(from: a, to: b, both: true))
        next.completeTask(b)
        precondition(next.task(b) == nil && next.wires.isEmpty)
        print("Links passed: direct only, creator isolation, worker reply, reversal, deletion, legacy checks and Done")
    }
}

private extension BoardAgentTests {
    static func testRecovery(_ folder: URL, _ h: Harnesses, _ member: SupportMember) throws {
        let root = folder.appendingPathComponent("recovery").resolvingSymlinksInPath()
        let attachment = root.appendingPathComponent("image.png")
        var launches = 0, builds = [AppBuild]()
        var respond: SupportBook.Completion!
        func open() -> TaskDesk {
            let desk = TaskDesk()
            desk.runs.folder = root
            desk.managesWorktrees = false
            desk.enqueueBuild = { builds.append($0) }
            desk.support.runMember = { _, _, done in launches += 1; respond = done; return {} }
            desk.openWorkflow(root.appendingPathComponent("workflow.json"))
            desk.restoreSupport(root.appendingPathComponent("support.json"))
            return desk
        }
        let old = open()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("test".utf8).write(to: attachment)
        var owner = NodeTemplate.orchestrator.make(old, member: member)
        owner.tools = []
        let id = owner.id
        old.saveNode(owner)
        old.saveNode(NodeTemplate.review.make(old, member: member))
        old.tasks = [BoardTask(id: "worker", title: "Worker", activity: "Working", agent: "", phase: .working,
                               chat: [.init(request: "Start", flow: .working)], answering: true)]
        old.writer = "worker"
        precondition(old.setWire(from: id, to: TaskDesk.tasksPortID, both: false))
        func ask(_ text: String) {
            old.nodes[0].message = text
            old.nodes[0].attachments = [attachment]
            old.askAgent(id, harnesses: h)
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
        ask("First")
        respond(.success(old.conversations[id]!.followupPrefix + #"worker {"task":"Fix the width","sources":["current"]}"#))
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        precondition(old.followups.count == 1)
        old.approvedFollowups.insert(old.followups[0].id)
        ask("Second")
        let answer = old.conversations[id]!.followupPrefix + #"worker {"task":"Fix the height","sources":["current"]}"#
        ask("Queued")
        old.beginMessageEdit(old.nodes[0].queuedMessages![0].id, from: id)
        old.messageEdit!.text = "Edited while queued"
        old.nodes[0].message = "Agent draft"
        old.support.questionDrafts["done"] = "One more question"
        try old.live.transfer(old)
        let next = open()
        next.tasks[0].draft = "New worker draft"
        next.tasks[0].attached = [attachment]
        precondition(old.approvedFollowups.isEmpty && old.followups.isEmpty)
        respond(.success(answer))
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        try old.live.publish(old)
        next.live.sync(next)
        let agent = next.agent(id)!
        let chat = agent.conversation!
        precondition(chat.count == 2 && chat.allSatisfy { $0.agentFailed == true && $0.answer!.contains("Not delivered") && $0.files == [attachment] })
        precondition(chat[0].answer!.contains("Fix the width") && chat[1].answer!.contains("Fix the height"))
        precondition(agent.queuedMessages?.first?.text == "Edited while queued" && agent.message == "Agent draft")
        precondition(next.support.questionDrafts["done"] == "One more question")
        precondition(next.messageDelivery.isEmpty && next.followups.isEmpty && launches == 2)

        // An orphaned publisher must release the writer, queued worker, review,
        // pending consent and git claims. Its last partial output is still useful.
        old.tasks[0].chat[0].answer = "Progress"
        let waiting = old.draft(agent: "worker")
        old.binding(waiting)!.wrappedValue.ask("Wait for writer")
        old.startWorker(waiting, harnesses: h)
        let merging = old.draft(agent: "worker")
        old.binding(merging)!.wrappedValue.ask("Merge")
        let report = #"{"goal":"Merge","done":["D"],"checks":[{"criterion":"C","result":"R"}],"scenario":["S"],"artifacts":[]}"#
        old.binding(merging)!.wrappedValue.receiveWorker(0, final: report, fallback: "")
        old.binding(merging)!.wrappedValue.activity = TaskDesk.mergingStatus
        old.gitJobs[merging] = TaskDesk.mergingStatus
        let cookie = UUID()
        old.nodes[1].results[merging] = .init(id: cookie, revision: 1, status: .running)
        old.nodeJobs[cookie] = {}
        let turn = AgentTurn(id, "Approve?")
        old.nodes[0].conversation?.append(.init(request: turn.question))
        turn.pendingCost = "API"
        old.begin(turn)
        try old.live.publish(old)
        next.live.sync(next)
        precondition(next.queued(waiting) && next.merging(merging) && next.live.consent?.source == id)
        precondition(next.nodes[1].busy && next.tasks[0].answering)
        let layout = HandoffLayout(size: CGSize(width: 684, height: 452))
        next.binding(merging)!.wrappedValue.handoffLayout = layout
        next.binding(merging)!.wrappedValue.draft = "Feedback on the Handoff"
        next.binding(merging)!.wrappedValue.attached = [attachment]
        // A dead publisher may have been ignored for several launches. Its
        // interrupted revision must not reopen Done or overwrite a later turn.
        var stale = BoardTask(id: "old", title: "Older", activity: "Working", agent: "", phase: .working,
                              chat: [.init(request: "First", flow: .working)], answering: true)
        let done = SupportRecord(id: stale.id, title: "Accepted", mark: 76, completed: Date(),
                                 transcript: [.init(request: "First", answer: "Accepted"), .init(request: "Second", answer: "Done")])
        next.support.records.append(done)
        next.support.save()
        var newer = BoardTask(id: "newer", title: "Newer", activity: "Ready", agent: "", phase: .needsYou, mark: 77,
                              chat: [.init(request: "First", answer: "A"), .init(request: "Second", answer: "B")])
        newer.draft = "My draft"
        newer.attached = [attachment]
        next.tasks.append(newer)
        next.flushWorkflow()
        next.live.disconnect()
        let fm = FileManager.default
        let directory = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("live-") }!
        let frame = directory.appendingPathComponent("frame.json")
        var data = try JSONSerialization.jsonObject(with: Data(contentsOf: frame)) as! [String:Any]
        data["began"] = "another process with the same pid"
        func append<T: Encodable>(_ value: T, to key: String) throws {
            var entries = data[key] as! [Any]
            entries.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)))
            data[key] = entries
        }
        try append(SavedTask(stale), to: "tasks")
        try append(SupportRecord(id: stale.id, title: "Older", mark: 76), to: "records")
        stale = BoardTask(id: newer.id, title: "Old", activity: "Working", agent: "", phase: .working,
                          chat: [.init(request: "First", flow: .working)], answering: true)
        try append(SavedTask(stale), to: "tasks")
        data["busy"] = (data["busy"] as! [String]) + [done.id, newer.id]
        try JSONSerialization.data(withJSONObject: data).write(to: frame, options: .atomic)
        let recovered = open()
        precondition(recovered.task(done.id) == nil && recovered.support.done.contains(done))
        precondition(recovered.task(newer.id)?.chat == newer.chat && recovered.task(newer.id)?.draft == newer.draft)
        precondition(recovered.task(newer.id)?.attached == newer.attached && recovered.task(newer.id)?.answering == false)
        print("Stale publisher ignored: completed transcript, newer active task, draft and files preserved")
        precondition(recovered.projectWriter == nil && recovered.live.consent == nil && !recovered.agentOccupied(id))
        precondition(recovered.agent(id)?.conversation?.last?.agentFailed == true && recovered.live.status(id) == nil)
        precondition(!recovered.tasks[0].answering && recovered.tasks[0].chat[0].answer!.contains("Progress"))
        precondition(recovered.tasks[0].draft == "New worker draft" && recovered.tasks[0].attached == [attachment])
        precondition(!recovered.queued(waiting) && recovered.task(waiting)?.readyToStart == true)
        precondition(!recovered.merging(merging) && recovered.task(merging)?.gitFailure?.contains("Merge unknown") == true)
        let handoff = recovered.task(merging)!
        precondition(handoff.handoff?.goal == "Merge" && handoff.handoffLayout == layout)
        precondition(handoff.draft == "Feedback on the Handoff" && handoff.attached == [attachment])
        let result = recovered.nodes[1].results[merging]!
        precondition(result.status == .stopped && result.text.contains("interrupted") && !fm.fileExists(atPath: frame.path))
        precondition(builds.isEmpty && launches == 2)

        let timed = AgentTurn(id, "Timeout")
        recovered.nodes[0].conversation?.append(.init(request: timed.question))
        recovered.begin(timed)
        timed.timeout!.perform()
        precondition(!recovered.agentOccupied(id) && recovered.agent(id)?.conversation?.last?.answer?.contains("timed out") == true)
        let running = AgentTurn(id, "Stop")
        var stopped = 0
        running.cancel = { stopped += 1 }
        recovered.nodes[0].conversation?.append(.init(request: running.question))
        recovered.begin(running)
        let merge = String(repeating: "a", count: 40)
        let caller = ExplorerCaller(id: merging, name: "Original task", mark: 72)
        recovered.live.mergeCaller = caller
        recovered.live.nextMerge = merge
        try recovered.live.transfer(recovered)
        let current = open()
        current.stopChat(id)
        current.stopChat(id)
        try recovered.live.publish(recovered)
        current.live.sync(current)
        precondition(current.agent(id)?.conversation?.last?.answer == "Stopped." && stopped == 1)
        precondition(!current.agentOccupied(id) && builds.map(\.merge) == [merge] && launches == 2)
        precondition(builds[0].caller == caller)
        let work = current.activeWork(buildCaller: builds[0].caller).filter { $0.target == TaskDesk.buildID }
        precondition(work.count == 1 && work[0].sender == caller)
        current.closeWorkers()
        print("Recovery passed: pending and late follow-ups, edit, drafts, owner loss, consent, queue, git, review, timeout, one build")
    }
}

extension BoardAgentTests {
    static func testQueueContinuation(_ folder: URL, _ h: Harnesses, _ member: SupportMember) {
        let id = "task-queue-continuation"
        let w = TaskWorkspace(key: UUID(), repository: "test/repo", target: "main",
            base: String(repeating: "a", count: 40), number: 31, head: String(repeating: "b", count: 40))
        let held = Handoff(goal: "Done", done: ["Checked"], checks: [], scenario: ["Open"], artifacts: [])
        let chosen = TaskDesk.workerChoice(id, h, h.store)!
        let original = BoardTask(id: id, title: "Worker", activity: "", agent: "", phase: .needsYou,
            chat: [.init(request: "Test", answer: "Ready", flow: .handoff(held), worker: chosen)], workspace: w)
        func board(_ name: String, _ mode: WorkerAssignment.Mode = .queue, catalog: Harnesses? = nil) -> TaskDesk {
            let catalog = catalog ?? h
            let desk = TaskDesk()
            desk.openWorkflow(folder.appendingPathComponent(name + "/workflow.json"))
            desk.runs.folder = folder
            desk.mergeQueue = AppMergeQueue()
            desk.gitCommand = { _,_,_ in throw TaskGit.Failure("Offline") }
            desk.tasks = [original]
            var owner = NodeTemplate.orchestrator.make(desk, member: member)
            owner.conversation = []
            desk.nodes = [owner]
            precondition(desk.setWire(from: owner.id, to: id, both: false))
            let wire = desk.wireForContact(owner.id, id)!.id
            for index in 0..<(mode == .queue ? 2 : 1) {
                let text = "Next \(index)"
                let assignment = WorkerAssignment(task: text, sources: [], comment: nil, mode: mode)
                desk.nodes[0].conversation?.append(.init(request: text, answer: "Queued", assignment: assignment))
                let item = WorkerFollowup(id: UUID(), source: owner.id, exchange: index, target: id,
                    wire: wire, request: text, choice: TaskDesk.workerChoice(id, catalog, catalog.store)!,
                    mode: mode, afterMerge: mode == .queue ? .pull(w.key, 31) : nil)
                desk.followups.append(item)
                desk.followupDelivery[item.id] = catalog
            }
            return desk
        }
        func wait(_ done: () -> Bool) {
            let until = Date().addingTimeInterval(3)
            while !done() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(done())
        }
        let failed = board("prepare-failed")
        failed.gitCommand = { _,_,_ in
            // Hold the writer so the second request can be inspected before delivery.
            DispatchQueue.main.sync { failed.managesWorktrees = false; failed.writer = "hold" }
            throw TaskGit.Failure("Offline")
        }
        failed.finishAccepted(id, reduced: true, merged: w, harnesses: h)
        wait { failed.followups.count == 1 && failed.gitJobs.isEmpty }
        precondition(failed.nodes[0].conversation?[0].agentFailed == true && failed.tasks[0].title == "Next 1")
        precondition(failed.followups[0].afterMerge == nil && failed.followups[0].predecessorWorkspace == w)
        precondition(!failed.canFinish(failed.tasks[0]) && failed.followupDelivery.count == 1)
        failed.closeWorkers()

        let suite = "whycode.Declined." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "anthropic/claude-test", name: "Test")
        store.set(try! JSONEncoder().encode([HarnessInfo(kind: .claude, path: "/fake", models: [model])]), forKey: "harnesses.v3")
        store.set(HarnessKind.claude.rawValue, forKey: "task." + id + ".harness")
        store.set(model.id, forKey: "task." + id + ".model")
        let router = RouterConnection(store: store, read: { "test" }, write: { _ in }, inspect: { _,_ in
            (RouterAccount(remaining: 1, expires: nil), [model])
        })
        let catalog = Harnesses(store: store, router: router)
        Task { @MainActor in try await router.connect("fake") }
        wait { router.account != nil }
        let declined = board("declined", catalog: catalog)
        declined.finishAccepted(id, reduced: true, merged: w, harnesses: catalog)
        let first = declined.followupConsent!
        declined.failFollowup(first, "API request cancelled.")
        precondition(declined.followupConsent?.request == "Next 1" && declined.followupConsent?.id != first.id)
        precondition(declined.approvedFollowups.isEmpty && declined.tasks[0].chat.isEmpty)
        declined.closeWorkers()

        let missing = board("missing-file")
        missing.managesWorktrees = false
        missing.writer = "hold"
        let file = folder.appendingPathComponent("queue-source.txt")
        try! Data("temporary".utf8).write(to: file)
        missing.nodes[0].conversation?[0].assignment = WorkerAssignment(task: "Next 0",
            sources: [.init(owner: true, text: "Next 0", files: [file])], comment: nil, mode: .queue)
        missing.finishAccepted(id, reduced: true, merged: w, harnesses: h)
        try! FileManager.default.removeItem(at: file)
        missing.deliverFollowups()
        precondition(missing.nodes[0].conversation?[0].agentFailed == true && missing.followups.count == 1)
        precondition(missing.followups[0].request == "Next 1" && missing.followups[0].afterMerge == nil)
        missing.closeWorkers()

        let old = board("merging-update")
        var report = held
        report.artifacts = ["preview.png"]
        old.tasks[0].chat[0].flow = .handoff(report)
        old.tasks[0].chat[0].answer = report.summary
        old.handoffSnapshot = { task in
            guard task.id == id else { return task }
            var result = task
            result.chat[0].answer = task.chat[0].answerForAgent
            return result
        }
        old.gitJobs[id] = TaskDesk.mergingStatus
        try! old.live.transfer(old)
        let fresh = TaskDesk()
        fresh.managesWorktrees = false
        fresh.writer = "hold"
        fresh.explorer.catalog = h
        fresh.runs.folder = folder
        fresh.handoffSnapshot = old.handoffSnapshot
        fresh.openWorkflow(old.workflowURL!)
        let support = folder.appendingPathComponent("merging-update/support.json")
        fresh.support.load(support)
        fresh.live.sync(fresh)
        precondition(fresh.live.owns(id) && fresh.tasks[0].chat[0].answer?.contains("preview.png") == true)
        old.gitJobs[id] = nil
        old.finishAccepted(id, reduced: true, merged: w, harnesses: h)
        try! old.live.publish(old)
        // A directory at the support file denies this write even as an administrator.
        try! FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        fresh.live.sync(fresh)
        precondition(fresh.support.failure != nil && fresh.support.done.isEmpty && fresh.task(id) != nil)
        precondition(fresh.tasks.count == 1 && fresh.followups.allSatisfy { $0.target == id } && fresh.followupDelivery.isEmpty)
        try! FileManager.default.removeItem(at: support)
        fresh.live.sync(fresh)
        fresh.live.sync(fresh)
        precondition(fresh.support.done.count == 1 && fresh.task(id) == nil && fresh.tasks.count == 1)
        precondition(fresh.support.done.first?.transcript?.first?.answer?.contains("preview.png") == false)
        precondition(fresh.followups.count == 2 && fresh.followups.allSatisfy { $0.target == fresh.tasks[0].id })
        precondition(fresh.followups[0].predecessor == id && fresh.followups[1].afterMerge == .nextTask)
        precondition(fresh.followupDelivery.count == 1 && fresh.approvedFollowups.isEmpty)
        fresh.closeWorkers()

        let active = board("review-running", .interrupt)
        active.managesWorktrees = false
        var launches = 0
        active.workers[id] = OrchestratorRun { _,_,_,_,_ in launches += 1; return Process() }
        var reviewer = WorkflowNode(id: "review", mark: 2, member: member, links: [id])
        reviewer.results[id] = .init(id: UUID(), revision: 1, status: .running)
        active.nodes.append(reviewer)
        active.deliverFollowups()
        precondition(active.tasks[0].chat.count == 1 && launches == 0)
        active.nodes[1].results[id]?.status = .approved
        active.resumeHandoffTriggers()
        wait { launches == 1 }
        precondition(active.followups.isEmpty)
        active.closeWorkers()

        let paid = board("review-consent", .interrupt)
        paid.tasks[0].workspace = TaskWorkspace(key: w.key, repository: AppBuild.repository, target: w.target,
            base: w.base, number: w.number, head: w.head)
        reviewer.member = SupportMember(.claude, HarnessModel(id: "anthropic/claude-test", name: "Test"))
        reviewer.results[id]?.status = .approved
        paid.nodes.append(reviewer)
        let owner = AppMergeQueue.Entry(paid, task: paid.tasks[0], harnesses: h, reduced: true)
        let delivered = paid.followups.removeFirst()
        paid.followupDelivery.removeAll()
        paid.tasks[0].workspace?.head = String(repeating: "c", count: 40)
        paid.tasks[0].chat.append(.init(request: delivered.request, answer: "Fixed", flow: .handoff(held),
            worker: chosen, assignment: paid.nodes[0].conversation?[0].assignment))
        paid.reworkMerges[id] = ReworkMerge(owner: owner, last: delivered, turn: 1)
        paid.nodes[1].results[id] = nil
        let trigger = TriggerBinding(wire: reviewer.checkWire(from: id).id, from: id, to: reviewer.id,
            trigger: UUID(), lastEvent: "1")
        paid.triggers.bindings = [trigger]
        paid.triggers.approvals[trigger.id] = paid.nodes[1]
        paid.resumeHandoffTriggers()
        precondition(paid.reworkMerges[id] != nil && paid.mergeQueue.current == nil && paid.nodeJobs.isEmpty)
        paid.triggers.approvals[trigger.id] = nil
        paid.nodes[1].results[id] = .init(id: UUID(), revision: 2, status: .approved)
        paid.saveConflictHandoff = { _ in ConflictBoard(present: { true }, archiveIfMissing: {}) }
        paid.resumeHandoffTriggers()
        precondition(paid.reworkMerges.isEmpty && paid.mergeQueue.owns(paid, id))
        wait { paid.mergeQueue.current == nil }
        paid.closeWorkers()
        print("Queue continuation passed: failed checkout, declined API, lost attachment, two-frame transfer, Done retry, running Review and paid consent")
    }
}
