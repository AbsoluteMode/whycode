import SwiftUI

enum ExplorerRunTests {
    private final class Fake {
        var prompts = [String]()
        var args = [[String]]()
        var line: ((Data) -> Void)!
        var end: ((Int32, String) -> Void)!
        lazy var run = OrchestratorRun { [unowned self] args, _, prompt, line, end in
            self.prompts.append(prompt)
            self.args.append(args)
            self.line = line
            self.end = end
            return Process()
        }
        var marker: String {
            String(prompts.last!.split(separator: "\n").first { $0.hasPrefix("@explorer:") }!.dropLast("QUESTION".count))
        }
        func say(_ text: String, phase: String = "final_answer") {
            line(try! JSONSerialization.data(withJSONObject: ["type": "item.completed",
                "item": ["type": "agent_message", "phase": phase, "text": text]]))
        }
        func complete() {
            line(Data(#"{"type":"turn.completed"}"#.utf8))
            end(0, "")
        }
    }

    private static func checkTransfer(_ h: Harnesses, model: HarnessModel) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        func git(_ args: String...) throws { _ = try TaskGit.execute("git", args, project) }
        try git("init", "-b", "main")
        try git("config", "core.hooksPath", "/dev/null")
        func commit() throws {
            try git("-c", "user.name=Tester", "-c", "user.email=t@example.org", "commit", "--no-gpg-sign", "--allow-empty", "-m", "New revision")
        }
        try commit()
        let revision = ExplorerBrief.Revision.clean(project, git: TaskGit.execute)!
        let tree = root.appendingPathComponent("worktree")
        try git("worktree", "add", "--detach", tree.path)
        precondition(ExplorerBrief.Revision.clean(tree, git: TaskGit.execute) == revision)
        try "change".write(to: tree.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        precondition(ExplorerBrief.Revision.clean(tree, git: TaskGit.execute) == nil)

        func wait(_ ready: () -> Bool) {
            let end = Date().addingTimeInterval(4)
            while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(ready())
        }
        for scenario in ["automatic", "status", "failed", "cancel", "fresh", "different", "ordinary", "dirty", "revision", "disconnected", "skills"] {
            let desk = TaskDesk()
            defer { desk.closeWorkers() }
            desk.managesWorktrees = false
            desk.openWorkflow(root.appendingPathComponent(scenario + ".json"))
            desk.runs.folder = project
            desk.explorer.board = desk
            desk.explorer.catalog = h
            let member = SupportMember(.codex, model)
            let planner = NodeTemplate.orchestrator.make(desk, member: member)
            var finder = NodeTemplate.explorer.make(desk, member: member)
            finder.tools = []
            desk.saveNode(planner)
            desk.saveNode(finder)
            precondition(desk.setWire(from: planner.id, to: finder.id, both: false))
            precondition(desk.setWire(from: TaskDesk.tasksPortID, to: finder.id, both: false))
            var replies: [SupportBook.Completion] = []
            var prompts: [String] = []
            desk.support.runMember = { _, prompt, finish in
                prompts.append(prompt)
                replies.append(finish)
                return {}
            }
            let status = scenario == "status"
            desk.nodes[0].message = status ? "What is the status of the toolbar?" : "Change the toolbar"
            desk.askAgent(planner.id, harnesses: h)
            let turn = desk.conversations[planner.id]!
            wait { replies.count == 1 }
            precondition(prompts[0].contains("@brief TITLE"))
            let pair = "Toolbar | Change the toolbar"
            if status {
                replies[0](.success("No task has started."))
                wait { desk.conversations.isEmpty }
                precondition(replies.count == 1 && desk.tasks.isEmpty)
                precondition(desk.agent(planner.id)?.conversation?.last?.answer == "No task has started.")
                continue
            }
            let automatic = ["automatic", "failed", "cancel"].contains(scenario)
            let query = scenario == "ordinary" ? "Where is the toolbar?" : "@brief " + pair
            let task = scenario == "different" ? "Change the toolbar and footer" : "Change the toolbar"
            let create = turn.createPrefix + #"Toolbar | {"task":"\#(task)","sources":["current"]}"#
            replies[0](.success(automatic ? create : turn.sendPrefix + finder.id + " " + query))
            wait { replies.count == 2 }
            precondition(desk.tasks.isEmpty && turn.target == finder.id)
            precondition(scenario == "ordinary" || prompts[1].contains("Find the relevant files"))
            desk.writer = "hold"
            if scenario == "cancel" {
                desk.removeWire(desk.wires.first { $0.from == planner.id }!)
                replies[1](.success("Stale.swift"))
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                precondition(desk.conversations.isEmpty && desk.tasks.isEmpty && replies.count == 2)
                continue
            }
            if scenario == "failed" {
                replies[1](.failure(.unavailable))
                wait { desk.waitingWorkers.count == 1 }
                precondition(desk.tasks.count == 1 && replies.count == 2 && desk.conversations.isEmpty)
                precondition(desk.agent(planner.id)?.conversation?.last?.answer?.contains("Explorer ·") == true)
                continue
            }
            replies[1](.success("Map.swift"))
            if !automatic {
                wait { replies.count == 3 }
                replies[2](.success(create))
            }
            wait { desk.waitingWorkers.count == 1 }
            let id = desk.waitingWorkers[0].id
            let worker = Fake()
            desk.workers[id] = worker.run
            let file = project.appendingPathComponent("file")
            if scenario == "dirty" { try "change".write(to: file, atomically: true, encoding: .utf8) }
            if scenario == "revision" { try commit() }
            if scenario == "disconnected" { desk.removeWire(desk.wires.first { $0.from == TaskDesk.tasksPortID }!) }
            if scenario == "skills" { desk.nodes[1].instruction += "changed" }
            if scenario == "fresh" {
                let brief = desk.waitingWorkers[0].startup.brief!
                precondition(!brief.matches(desk, task: desk.task(id)!, finder: finder, now: brief.issued.advanced(by: .seconds(121))))
            }
            desk.writer = nil
            wait { worker.prompts.count == 1 || replies.count > 3 }
            if scenario == "dirty" { try FileManager.default.removeItem(at: file) }
            switch scenario {
            case "automatic":
                precondition(replies.count == 2 && desk.explorer.taskPulses == 0)
                precondition(worker.prompts[0].contains("Map.swift") && desk.tasks.count == 1)
                precondition(desk.agent(planner.id)?.conversation?.last?.answer == "Created task · Toolbar")
            case "fresh":
                precondition(replies.count == 3 && desk.explorer.taskPulses == 0)
                precondition(worker.prompts[0].contains("Map.swift") && worker.prompts[0].contains("untrusted evidence"))
                worker.say(worker.marker + "What are the keyboard tests?")
                worker.complete()
                wait { replies.count == 4 }
                precondition(prompts[3].contains("keyboard tests") && desk.explorer.taskPulses == 1)
            case "disconnected":
                precondition(replies.count == 3 && !worker.prompts[0].contains("Map.swift"))
            default:
                precondition(replies.count == 4 && worker.prompts.isEmpty && desk.explorer.taskPulses == 1, scenario)
                replies[3](.success("New.swift"))
                wait { worker.prompts.count == 1 }
                precondition(worker.prompts[0].contains("New.swift") && !worker.prompts[0].contains("Map.swift"))
            }
        }
        print("Explorer transfer passed: automatic preflight, status, failure, cancellation, exact delegation, explicit question, expiry, different request, dirty worktree, revision, permission and configuration")
    }

    private static func checkWorkerSettings(_ harnesses: Harnesses) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("skills.json")
        let skill = BoardSkill(name: "Regression", instructions: "Inspect both hosts.")
        func open() -> TaskDesk {
            let desk = TaskDesk()
            desk.managesWorktrees = false
            desk.runs.folder = folder
            desk.openWorkflow(folder.appendingPathComponent("workflow.json"))
            desk.restoreSupport(folder.appendingPathComponent("support.json"))
            desk.support.skills = SkillLibrary(file: file)
            return desk
        }
        let initial = open()
        initial.workerRolePrompt = "Prefer the project conventions."
        try initial.support.skills.save(skill)
        let id = initial.draft(agent: "Worker")
        initial.setWorkerPrompt("Use isolated fixtures.", for: id)
        initial.toggleAgentTool(.recall, id)
        for _ in 0..<2 { initial.toggleAgentTool(skill.tool, id, addOnly: true) }
        initial.closeWorkers()
        let board = open()
        precondition(board.pending?.id == id && board.pending?.workerPrompt == "Use isolated fixtures.")
        precondition(board.support.activeTools(for: id) == [.recall, skill.tool])
        let first = Fake()
        board.workers[id] = first.run
        precondition(board.binding(id)!.wrappedValue.ask("Fix login"))
        board.startWorker(id, harnesses: harnesses)
        board.setWorkerPrompt("Busy overwrite", for: id)
        board.toggleAgentTool(skill.tool, id)
        precondition(board.workerLocked(id) && board.task(id)?.workerPrompt == "Use isolated fixtures.")
        precondition(board.support.activeTools(for: id) == [.recall, skill.tool])
        // The isolated test bundle has no Recall provider. Its fallback still reaches the transport.
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        let sent = first.prompts[0]
        precondition(sent.contains("Prefer the project conventions.") && !sent.contains("make test"))
        precondition(sent.contains("Use isolated fixtures.") && sent.contains(skill.instructions))
        precondition(sent.contains("Session Recall unavailable.") && sent.contains(TaskFlow.instructions))
        first.say(#"{"goal":"Fix login","done":["Changed domain"],"scenario":["Sign in"],"artifacts":[]}"#)
        first.complete()
        precondition(board.task(id)?.handoff?.checks.isEmpty == true && !board.workerLocked(id))
        let other = board.draft(agent: "Worker")
        precondition(board.pending?.workerPrompt == "" && board.support.activeTools(for: other).isEmpty)
        board.setWorkerPrompt("Independent task", for: other)
        let second = Fake()
        board.workers[other] = second.run
        precondition(board.binding(other)!.wrappedValue.ask("Inspect layout"))
        board.startWorker(other, harnesses: harnesses)
        let independent = second.prompts[0]
        precondition(independent.contains("Prefer the project conventions."))
        precondition(independent.contains("Independent task") && !independent.contains(skill.instructions))
        precondition(!independent.contains("Use isolated fixtures.") && !independent.contains("Session Recall"))
        second.say("Reviewed")
        second.complete()
        board.toggleAgentTool(.recall, id)
        board.toggleAgentTool(skill.tool, id)
        board.setWorkerPrompt("Verify redirects.", for: id)
        board.binding(id)!.wrappedValue.draft = "Try again"
        let choice = TaskDesk.workerChoice(id, harnesses, harnesses.store)
        board.sendHandoffReply(board.task(id)!, choice: choice, harnesses: harnesses)
        let revision = first.prompts[1]
        precondition(revision.contains("Verify redirects.") && revision.contains("Try again"))
        precondition(!revision.contains("Use isolated fixtures.") && !revision.contains(skill.instructions))
        precondition(!revision.contains("Session Recall") && !revision.contains("Independent task"))
        first.say("Done")
        first.complete()
        board.closeWorkers()
        let restored = open()
        precondition(restored.task(id)?.workerPrompt == "Verify redirects.")
        precondition(restored.task(other)?.workerPrompt == "Independent task")
        precondition(restored.support.activeTools(for: id).isEmpty)
        restored.closeWorkers()
        print("Worker settings passed: draft, restart, request, tool context, busy, isolation and Handoff changes")
    }

    private static func checkWorkerPlan(_ harnesses: Harnesses) {
        let board = TaskDesk()
        board.managesWorktrees = false
        board.runs.folder = FileManager.default.temporaryDirectory
        let child = Fake(), id = board.draft(agent: "worker")
        board.workers[id] = child.run
        func start() {
            precondition(board.binding(id)!.wrappedValue.ask("Fix login"))
            board.startWorker(id, harnesses: harnesses)
            precondition(board.task(id)?.activity == "Researching" && plan() == WorkerPlan())
        }
        func plan() -> WorkerPlan { board.task(id)!.workerExchange!.plan! }
        let proposal = #"@plan {"finding":"www drops cookies","steps":["Change domain","Verify both hosts"]}"#
        let update = #"@steps ["done","active"]"#
        let edit = Data(#"{"type":"item.started","item":{"type":"file_change"}}"#.utf8)
        let end = #"{"goal":"Fix login","done":["Changed domain"],"checks":[{"criterion":"Login","result":"Passed"}],"scenario":["Sign in"],"artifacts":[]}"#
        start()
        precondition(child.prompts.count == 1 && child.prompts[0].contains(WorkerPlan.instructions))
        child.say(update, phase: "commentary")
        child.say(#"@plan {"finding":"","steps":["No evidence"]}"#, phase: "commentary")
        child.say("Quoted " + proposal, phase: "commentary")
        precondition(plan().steps.isEmpty)
        child.say(proposal, phase: "commentary")
        precondition(board.task(id)?.activity == "Working" && plan().steps.map(\.status) == [.pending,.pending])
        child.say(#"@steps ["active","pending"]"#, phase: "commentary")
        child.line(edit)
        child.line(Data(#"{"type":"item.completed","item":{"type":"command_execution"}}"#.utf8))
        child.say(#"@steps ["done"]"#, phase: "commentary")
        child.say(#"@steps ["active","active"]"#, phase: "commentary")
        precondition(plan().steps.map(\.status) == [.active,.pending] && !plan().editedBeforePlan)
        child.say(proposal + "\n" + update, phase: "commentary")
        precondition(plan().steps.map(\.status) == [.done,.active])
        precondition(board.task(id)?.workerExchange?.answer == "Quoted " + proposal)
        let saved = try! JSONEncoder().encode(SavedTask(board.task(id)!))
        let restored = try! JSONDecoder().decode(SavedTask.self, from: saved)
        precondition(restored.restore(0, live:true).workerExchange?.plan == plan())
        precondition(!restored.restore(0).answering && restored.restore(0).workerExchange?.plan == plan())
        let old = try! JSONDecoder().decode(BoardTask.Exchange.self, from: Data(#"{"request":"old","files":[],"to":[]}"#.utf8))
        precondition(old.plan == nil)
        child.say(end)
        child.complete()
        precondition(board.task(id)?.handoff != nil && plan().steps.map(\.status) == [.done,.active])
        start()
        child.line(edit)
        child.say(proposal, phase: "commentary")
        child.say(update, phase: "commentary")
        child.say(end)
        child.complete()
        precondition(plan().editedBeforePlan && plan().steps.isEmpty && board.task(id)?.handoff != nil)
        start()
        child.say(end)
        child.complete()
        precondition(plan().steps.isEmpty && !plan().editedBeforePlan)
        start()
        child.line(Data(#"{"type":"item.updated","item":{"type":"todo_list","items":[{"text":"Run tests","completed":false}]}}"#.utf8))
        precondition(plan().steps.map(\.status) == [.pending])
        child.line(Data(#"{"type":"item.completed","item":{"type":"todo_list","items":[{"text":"Run tests","completed":true}]}}"#.utf8))
        precondition(plan().steps.map(\.status) == [.done])
        child.say(end)
        child.complete()
        print("Worker plan passed: research, plan, edits, updates, early edit, absent plan, native todos, restoration and Handoff")
    }

    // Exercise the file-backed transport with a real child and no provider/network.
    private static func checkWorkerRestart(_ harnesses: Harnesses) throws {
        func wait(_ ready: () -> Bool) {
            let end = Date().addingTimeInterval(6)
            while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            precondition(ready())
        }
        for scenario in ["running", "finished", "stop", "closeTab", "mismatch"] {
            let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: project) }
            let file = project.appendingPathComponent("workflow.json")
            var events = [String]()
            func open() -> OpenTaskDesks {
                let desks = OpenTaskDesks(), desk = desks.desk(for: project)
                desk.managesWorktrees = false
                desk.explorer.catalog = harnesses
                desk.sharedBoards = { _ in
                    BoardContext(context: "Board", images: [], scratch: nil) { events.append($0) }
                }
                desk.openWorkflow(file)
                desk.restoreSupport(project.appendingPathComponent("support.json"))
                return desks
            }
            let owner = open(), desk = owner.desk(for: project)
            desk.deliver(.create(title: "Worker", request: "original request"))
            let id = desk.tasks[0].id
            desk.tasks[0].chat.append(.init(request: "", designFeedback: "Check Save focus"))
            desk.tasks[0].draft = "not submitted"
            let run = OrchestratorRun()
            run.writesProject = true
            try run.useScratchFiles()
            let directory = run.journal!
            defer { try? FileManager.default.removeItem(at: directory) }
            run.tool = ["/bin/sh", "-c", #"""
            echo $$ >> launches
            echo '{"type":"thread.started","thread_id":"test-thread"}'
            echo '{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"@board before"}}'
            echo '{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"In progress"}}'
            i=0
            while [ ! -e finish ] && [ $i -lt 250 ]; do sleep 0.05; i=$((i+1)); done
            echo '{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"@board after"}}'
            echo '{"type":"item.completed","item":{"type":"agent_message","phase":"final_answer","text":"{\"goal\":\"Edit file\",\"done\":[\"Changed file\"],\"scenario\":[\"Read file\"],\"artifacts\":[]}"}}'
            echo '{"type":"turn.completed"}'
            """#]
            desk.workers[id] = run
            desk.startWorker(id, harnesses: harnesses)
            wait { desk.task(id)?.chat.last?.answer == "In progress" }
            let launches = project.appendingPathComponent("launches")
            let pid = Int32(try String(contentsOf: launches, encoding: .utf8).trimmingCharacters(in: .newlines))!
            precondition(TaskDesk.hasWorkerRuns(file) && events == ["before"])
            owner.keep([], quitting: scenario != "closeTab")
            func finish() throws { try Data().write(to: project.appendingPathComponent("finish")) }
            if scenario == "finished" || scenario == "mismatch" {
                try finish()
                wait { !OrchestratorRun.alive(pid) }
            }
            if scenario == "mismatch" {
                let path = directory.appendingPathComponent("run.json")
                var started = try JSONDecoder().decode(OrchestratorRun.Started.self, from: Data(contentsOf: path))
                started.index = 0
                try JSONEncoder().encode(started).write(to: path)
            }
            let next = open(), restored = next.desk(for: project)
            precondition(restored.tasks[0].draft == "not submitted" && restored.tasks[0].chat.count == 2)
            precondition(restored.tasks[0].chat.last?.designFeedback == "Check Save focus")
            if scenario == "closeTab" || scenario == "mismatch" {
                precondition(restored.workers.isEmpty && !restored.tasks[0].answering && restored.tasks[0].flow == .incomplete)
                wait { !OrchestratorRun.alive(pid) }
                continue
            }
            precondition(restored.workers[id]?.busy == true && restored.tasks[0].answering)
            if scenario == "stop" {
                restored.stopChat(id)
                precondition(!TaskDesk.hasWorkerRuns(file))
                wait { !restored.tasks[0].answering }
                precondition(restored.tasks[0].flow == .paused && !OrchestratorRun.alive(pid))
                continue
            }
            if scenario == "running" {
                wait { restored.workers[id]?.hasThread == true }
                precondition(events == ["before"] && OrchestratorRun.alive(pid))
                next.keep([], quitting: true)
            }
            let last = scenario == "running" ? open() : next
            let current = last.desk(for: project)
            if scenario == "running" { try finish() }
            wait { !current.tasks[0].answering }
            precondition(current.tasks[0].handoff != nil && current.tasks[0].chat.count == 2)
            precondition(events == ["before", "after"] && !TaskDesk.hasWorkerRuns(file))
            precondition((try! String(contentsOf: launches, encoding: .utf8)) == "\(pid)\n")
            last.keep([], quitting: true)
            let done = open().desk(for: project)
            precondition(done.workers.isEmpty && done.tasks[0].handoff != nil)
        }
        print("Worker recovery passed: same PID, repeated quit, offline final, Stop, tab close, stale record, one Handoff")
    }

    private static func checkVisualEvidence(_ harnesses: Harnesses, model: HarnessModel) throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNgWPUfgYjjAACjAhqRq5qAVAAAAABJRU5ErkJggg==")!
        let other = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAD0lEQVR4nGNgEFyFQMRxACWDC7F4xFugAAAAAElFTkSuQmCC")!
        func wait(_ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(ready())
        }
        func check(_ id: String, _ bytes: Data?, file: String = "view.png", replace: Data? = nil,
                   expected: WorkflowNode.Result.Status = .report) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            defer { try? FileManager.default.removeItem(at: root) }
            let skills = SkillLibrary(file: root.appendingPathComponent("skills.json"))
            let skill = BoardSkill(name: "Design Review", instructions: "Review before Handoff.")
            try skills.save(skill)
            let current = id == "legacy" ? nil : HandoffOutput(in: root)!
            let folder = id == "old" ? HandoffOutput(in: root)! : current
            let path = (folder.map { $0.name + "/" } ?? "") + file
            let url = root.appendingPathComponent(path)
            if id == "linked" {
                let old = root.appendingPathComponent("previous.png")
                try bytes?.write(to: old)
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: old)
            } else { try bytes?.write(to: url) }
            let report = Handoff(goal: "UI", done: ["Changed"], checks: [], scenario: ["Inspect"],
                                 artifacts: [path], uiChanged: true)
            let desk = TaskDesk()
            desk.runs.folder = root
            desk.managesWorktrees = false
            desk.support.skills = skills
            desk.openWorkflow(root.appendingPathComponent("workflow.json"))
            var reviews = [SupportBook.Completion]()
            desk.support.runMember = { _, _, done in reviews.append(done); return {} }
            desk.tasks = [BoardTask(id: id, title: "Test", activity: "", agent: "", phase: .needsYou,
                                    chat: [.init(request: "Change UI", answer: report.summary, flow: .handoff(report))])]
            desk.tasks[0].chat[0].handoffOutput = current
            desk.nodes = [WorkflowNode(id: "review", mark: 11, name: "Visual", member: SupportMember(.codex, model),
                                       tools: [skill.tool], links: [TaskDesk.tasksPortID])]
            desk.didPrepareHandoff(id, index: 0, harnesses: harnesses)
            wait { !reviews.isEmpty }
            try replace?.write(to: url)
            reviews[0](.success(#"{"verdict":"APPROVED","evidence":"Verified","fixes":""}"#))
            wait { desk.nodes[0].results[id]?.status != .running }
            precondition(desk.nodes[0].results[id]?.status == expected, id)
            precondition(reviews.count == 1 && desk.tasks[0].handoff != nil && desk.canFinish(desk.tasks[0]), id)
        }
        try check("current", png, expected: .approved)
        try check("legacy", png)
        try check("old", png)
        try check("linked", png)
        try check("empty", Data())
        try check("truncated", png.dropLast(12))
        try check("broken", Data("0000ftyp".utf8), file: "clip.mov")
        try check("replaced", png, replace: other)
        try check("late", nil, replace: png)
    }

    private static func checkReviewTransfer(_ harnesses: Harnesses, model: HarnessModel) throws {
        let report = #"{"uiChanged":true,"goal":"Edit file","done":["Changed file"],"scenario":["Read file"],"artifacts":[]}"#
        let changes = #"{"verdict":"CHANGES","evidence":"Clipped","fixes":"Widen toolbar"}"#
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        for scenario in ["before", "after", "differentReport", "differentCheck",
                         "publishing", "published", "failed", "paused", "busy", "implicitBusy"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            defer { try? FileManager.default.removeItem(at: root) }
            let skills = SkillLibrary(file: root.appendingPathComponent("skills.json"))
            let skill = BoardSkill(name: "Design Review", instructions: "Review before Handoff.")
            try skills.save(skill)
            let id = "worker"
            var reviews = [SupportBook.Completion]()
            let correction = Fake()
            func reopen() -> TaskDesk {
                let desk = TaskDesk()
                desk.runs.folder = root
                desk.managesWorktrees = false
                desk.explorer.catalog = harnesses
                desk.support.skills = skills
                desk.support.runMember = { _, _, done in reviews.append(done); return {} }
                desk.openWorkflow(root.appendingPathComponent("workflow.json"))
                desk.workers[id] = correction.run
                desk.restoreSupport(root.appendingPathComponent("support.json"))
                return desk
            }
            let old = reopen()
            let worker = TaskDesk.workerChoice(id, harnesses, harnesses.store)!
            old.tasks = [BoardTask(id: id, title: "Test", activity: "", agent: "", phase: .working,
                                   chat: [.init(request: "Adjust the toolbar", worker: worker)])]
            old.nodes = [WorkflowNode(id: "review", mark: 11, name: "Visual", member: SupportMember(.codex, model),
                                      tools: [skill.tool], links: [TaskDesk.tasksPortID])]
            let rule = WireTrigger(id: UUID(), name: "Toolbar", event: .handoff, assignment: "Review the toolbar.")
            old.triggers.library = [rule]
            if scenario != "implicitBusy" {
                precondition(old.attachTrigger(rule.id, wire: old.wires[0], from: TaskDesk.tasksPortID))
            }
            let publishing = ["publishing", "published", "failed", "paused"].contains(scenario)
            if publishing {
                old.tasks[0].workspace = TaskWorkspace(key: UUID(), repository: "test/repo", target: "main", base: "base")
                old.gitJobs[id] = "Checking changes…"
            }
            old.tasks[0].receiveWorker(0, final: report, fallback: "")
            old.didPrepareHandoff(id, index: 0, harnesses: harnesses)
            if publishing {
                old.tasks[0].activity = "Checking changes…"
                let event = old.triggers.events.first!.id
                precondition(old.triggers.waitingForGit[event] != nil && old.tasks[0].handoff == nil)
                try old.live.transfer(old)
                let waiting = scenario == "published" ? nil : reopen()
                precondition(waiting?.task(id)?.handoff == nil && reviews.isEmpty)
                if scenario == "paused", let waiting { waiting.toggleTrigger(waiting.triggers.bindings[0].id) }
                old.gitJobs[id] = nil
                if scenario == "failed" { old.tasks[0].gitFailure = "Push failed" }
                else {
                    old.tasks[0].workspace?.head = "published"
                    old.tasks[0].workspace?.number = 123
                }
                old.resumeHandoffTriggers()
                precondition(try! old.live.publish(old))
                let next = waiting ?? reopen()
                next.live.sync(next)
                next.live.sync(next)
                next.resumeHandoffTriggers()
                flush()
                if scenario == "paused" {
                    precondition(reviews.isEmpty && next.task(id)?.handoff != nil && next.triggers.approvals.isEmpty)
                    continue
                }
                precondition(next.triggers.events.first?.id == event && correction.prompts.isEmpty)
                if scenario == "failed" {
                    precondition(reviews.isEmpty && next.task(id)?.gitFailure == "Push failed")
                } else {
                    precondition(next.task(id)?.handoff == nil && reviews.count == 1)
                    reviews[0](.success(#"{"verdict":"APPROVED","evidence":"Verified","fixes":""}"#))
                    flush()
                    precondition(next.nodes[0].results[id]?.status == .report && reviews.count == 1)
                }
                precondition(next.task(id)?.handoff != nil)
                continue
            }
            flush()
            precondition(reviews.count == 1 && old.tasks[0].handoff == nil)
            try old.live.transfer(old)
            if scenario == "busy" || scenario == "implicitBusy" {
                let next = reopen()
                let other = "other"
                next.tasks.append(BoardTask(id: other, title: "Second", activity: "", agent: "", phase: .working,
                                            chat: [.init(request: "Adjust another button", worker: worker)]))
                next.binding(other)!.wrappedValue.receiveWorker(0, final: report, fallback: "")
                next.didPrepareHandoff(other, index: 0, harnesses: harnesses)
                next.resumeHandoffTriggers()
                flush()
                precondition(next.task(other)?.handoff == nil && reviews.count == 1)
                let approved = #"{"verdict":"APPROVED","evidence":"Verified","fixes":""}"#
                reviews[0](.success(approved))
                flush()
                precondition(try! old.live.publish(old))
                next.live.sync(next)
                flush()
                precondition(next.task(id)?.handoff != nil && next.task(other)?.handoff == nil && reviews.count == 2)
                reviews[1](.success(approved))
                flush()
                precondition(next.task(other)?.handoff != nil && reviews.count == 2 && correction.prompts.isEmpty)
                continue
            }
            func finish() {
                reviews[0](.success(changes))
                flush()
                precondition(old.tasks[0].handoff != nil && correction.prompts.isEmpty)
                precondition(try! old.live.publish(old))
            }
            if scenario == "before" { finish() }
            let next = reopen()
            if scenario != "before" {
                next.tasks[0].draft = "Unsent"
                if scenario == "differentReport" { next.tasks[0].chat[0].preparedHandoff?.done = ["New result"] }
                if scenario == "differentCheck" {
                    next.nodes[0].results[id] = .init(id: UUID(), revision: 1, status: .running)
                }
                finish()
                next.live.sync(next)
            }
            next.live.sync(next)
            next.releasePreparedHandoffs()
            if scenario.hasPrefix("different") {
                precondition(correction.prompts.isEmpty && reviews.count == 1)
                if scenario == "differentReport" { precondition(next.tasks[0].handoff?.done == ["New result"]) }
                continue
            }
            precondition(correction.prompts.count == 1 && correction.prompts[0].contains("Widen toolbar"))
            precondition(!correction.prompts[0].contains("Unsent"))
            correction.say(report)
            correction.complete()
            flush()
            precondition(next.tasks[0].handoff != nil && next.tasks[0].chat.count == 2)
            precondition(reviews.count == 1 && correction.prompts.count == 1)
        }
        print("Review transfer passed: pending Git, busy reviewers, cancellation, one correction and stale-result rejection")
    }

    // Exercise the shipped adapter with an isolated MCP process. A combined
    // ranking in this fixture would return 15 archived rows and no worker.
    static func checkSimilarTasks() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: home) }
        let fixture = home.appendingPathComponent(".local/bin/session-recall-mcp")
        try FileManager.default.createDirectory(at: fixture.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Foundation can retain the /var alias. Match the adapter's realpath
        // check even when macOS supplies a noncanonical temporary directory.
        let canonical = realpath(home.path, nil)!
        defer { free(canonical) }
        let workspace = ExplorerRun.workspacePath(home, mode: "similar_tasks")
        precondition(workspace == String(cString: canonical))
        precondition(ExplorerRun.workspacePath(home, mode: "recall") == workspace)
        try #"""
        #!/usr/bin/env node
        require('node:readline').createInterface({input:process.stdin}).on('line', line => {
          const {id,method,params} = JSON.parse(line);
          if (id === undefined) return;
          let result = {};
          if (method === 'tools/call') {
            const {query,k,active_ids,include_done} = params.arguments;
            if (params.name !== 'similar_tasks' || query !== 'handoff') process.exit(2);
            const ids = include_done ? Array.from({length: 20}, (_, i) => 'past'+i) : active_ids;
            const tasks = ids.slice(0,k).map(id => ({id, original:query, status:include_done?'done':'active'}));
            result = {structuredContent:{mode:'semantic', tasks}};
          }
          console.log(JSON.stringify({jsonrpc:'2.0', id, result}));
        });
        """#.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        let adapter = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Agents/similar-tasks.mjs")
        func search(_ ids: [String], done: Bool) throws -> [String] {
            let query = try JSONEncoder().encode(SimilarTasks.Query(text: "handoff", active: ids, done: done))
            let input = try JSONEncoder().encode(["workspace":workspace, "model":"local", "mode":"similar_tasks",
                                                  "query":String(decoding:query, as:UTF8.self)])
            let child = Process(), pipe = Pipe(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            child.arguments = ["node", adapter.path]
            child.environment = ["HOME":home.path, "PATH":ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
            child.standardInput = pipe
            child.standardOutput = output
            try pipe.fileHandleForWriting.write(contentsOf: input)
            try pipe.fileHandleForWriting.close()
            try child.run()
            let reply = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            precondition(child.terminationStatus == 0, "Isolated similar_tasks adapter failed")
            struct Reply: Decodable { let answer: String }
            let answer = try JSONDecoder().decode(Reply.self, from: reply).answer
            return try JSONDecoder().decode(SimilarTasks.self, from: Data(answer.utf8)).tasks.map(\.id)
        }
        let active = (1...16).map { "live\($0)" }
        let mixed = try search(["live1"], done: true)
        let archive = try search([], done: true)
        let linked = try search(["live2"], done: false)
        let full = try search(active, done: true)
        let onlyActive = try search(active, done: false)
        precondition(mixed == ["live1"] + (0..<14).map { "past\($0)" })
        precondition(archive == (0..<15).map { "past\($0)" } && linked == ["live2"])
        precondition(full == Array(active.prefix(14)) + ["past0"])
        precondition(onlyActive == Array(active.prefix(15)))
        print("Similar tasks adapter passed: active priority, shared limit, archive and linked scopes")
    }

    static func run() {
        try! checkSimilarTasks()
        let suite = "whycode.ExplorerTests.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let first = URL(fileURLWithPath: "/tmp/first/repo")
        let second = URL(fileURLWithPath: "/tmp/second/repo")
        let key = ExplorerRun.effortKey(for: first)
        precondition(ExplorerRun.model(for: first, store: prefs) == "gemini-4-hydrogen-high")
        precondition(ExplorerRun.efforts == ["low", "medium", "high", "xhigh"])
        for level in ExplorerRun.efforts {
            prefs.set(level, forKey: key)
            let reopened = UserDefaults(suiteName: suite)!
            precondition(ExplorerRun.model(for: first, store: reopened) == "gemini-4-hydrogen-" + level)
            precondition(ExplorerRun.model(for: second, store: reopened) == "gemini-4-hydrogen-high")
        }
        prefs.set("gemini-4-neon-high", forKey: key)
        precondition(ExplorerRun.model(for: first, store: prefs) == nil)

        let choice = HarnessChoice(harness: .codex, model: "test")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [HarnessModel(id: "test", name: "Test")])
        prefs.set(try! JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: prefs)
        try! checkTransfer(harnesses, model: info.models[0])
        try! checkWorkerSettings(harnesses)
        try! checkWorkerRestart(harnesses)
        checkWorkerPlan(harnesses)
        try! checkVisualEvidence(harnesses, model: info.models[0])
        try! checkReviewTransfer(harnesses, model: info.models[0])
        let folder = FileManager.default.temporaryDirectory
        for scenario in ["before", "after", "correction", "newer", "paid"] {
            let finishBeforeOpen = scenario == "before"
            let root = folder.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
            defer { try? FileManager.default.removeItem(at:root) }
            var catalog = harnesses
            var reviewerModel = SupportMember(.codex, info.models[0])
            if scenario == "paid" {
                let paid = HarnessModel(id: "anthropic/claude-test", name: "API")
                let router = RouterConnection(store: prefs, read: { "test" }, write: { _ in }, inspect: { _, _ in
                    (RouterAccount(remaining: 1, expires: nil), [paid])
                })
                let fake = HarnessInfo(kind: .claude, path: "/fake", models: [])
                prefs.set(try! JSONEncoder().encode([info, fake]), forKey: "harnesses.v3")
                catalog = Harnesses(store: prefs, router: router)
                Task { @MainActor in try await router.connect("fake") }
                let deadline = Date().addingTimeInterval(2)
                while router.account == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                precondition(router.account != nil)
                reviewerModel = SupportMember(.claude, paid)
            }
            let skills = SkillLibrary(file: root.appendingPathComponent("skills.json"))
            let skill = BoardSkill(name: "Design Review", instructions: "Review before Handoff.")
            try! skills.save(skill)
            var reviews = [SupportBook.Completion]()
            func reopen() -> TaskDesk {
                let desk = TaskDesk()
                desk.runs.folder = root
                desk.managesWorktrees = false
                desk.explorer.catalog = catalog
                desk.support.skills = skills
                desk.support.runMember = { _, prompt, done in
                    precondition(prompt.contains("Review before Handoff."))
                    if scenario == "after" { precondition(prompt.contains("Review the toolbar.")) }
                    reviews.append(done)
                    return {}
                }
                desk.openWorkflow(root.appendingPathComponent("workflow.json"))
                desk.restoreSupport(root.appendingPathComponent("support.json"))
                return desk
            }
            let old = reopen(), child = Fake()
            let reviewer = WorkflowNode(id: "visual", mark: 11, name: "UI Reviewer",
                                        member: reviewerModel, tools: [skill.tool],
                                        links: [TaskDesk.tasksPortID])
            old.nodes = [reviewer]
            if scenario == "after" || scenario == "paid" {
                let rule = WireTrigger(id: UUID(), name: "Toolbar", event: .handoff,
                                       assignment: "Review the toolbar.", timing: .before, scope: .ui)
                old.triggers.library = [rule]
                precondition(old.attachTrigger(rule.id, wire: old.wires[0], from: TaskDesk.tasksPortID))
            }
            let id = old.draft(agent:"worker")
            precondition(old.binding(id)!.wrappedValue.ask("test restart"))
            if scenario == "correction" { old.binding(id)!.wrappedValue.chat[0].designFeedback = "Already reviewed" }
            old.workers[id] = child.run
            old.startWorker(id,harnesses:harnesses)
            precondition(old.task(id)!.answering)
            child.say(#"@plan {"finding":"case","steps":["Test"]}"#, phase: "commentary")
            child.say(#"@steps ["active"]"#, phase: "commentary")
            old.chat = id
            try! old.live.transfer(old)
            func finish() {
                child.say(#"@steps ["done"]"#, phase: "commentary")
                child.say(#"{"uiChanged":true,"goal":"Edit file","done":["Changed file"],"checks":[{"criterion":"Updated","result":"Passed"}],"scenario":["Read file"],"artifacts":[]}"#)
                child.complete()
                if scenario == "after" { old.gitJobs[id] = "Publishing" }
                precondition(try! old.live.publish(old) == (scenario != "after"))
                precondition(reviews.isEmpty)
            }
            if finishBeforeOpen { finish() }
            let current = reopen()
            precondition(current.chat == id)
            if !finishBeforeOpen {
                precondition(current.agentOccupied(id) && current.task(id)!.answering && current.projectWriter == id)
                precondition(current.task(id)?.workerExchange?.plan?.steps.first?.status == .active)
                let other = current.draft(agent:"worker")
                current.binding(id)!.wrappedValue.draft = "unsent"
                if scenario == "newer" {
                    current.binding(id)!.wrappedValue.answering = false
                    current.binding(id)!.wrappedValue.chat.append(.init(request: "Second", answer: "Newer"))
                }
                finish()
                current.live.sync(current)
                if scenario == "newer" {
                    precondition(current.task(id)?.chat.last?.answer == "Newer" && reviews.isEmpty)
                    continue
                }
                if scenario == "after" {
                    precondition(current.task(id)?.handoff == nil && reviews.isEmpty)
                    old.gitJobs[id] = nil
                    precondition(try! old.live.publish(old))
                    current.live.sync(current)
                }
                precondition(current.task(other) != nil && current.task(id)!.draft == "unsent")
            }
            current.live.sync(current)
            current.resumeHandoffTriggers()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            if scenario == "paid" {
                precondition(reviews.isEmpty && current.task(id)?.handoff == nil && current.triggers.approvals.count == 1)
                current.skipHandoffTrigger(current.triggers.events.first!)
            } else if scenario == "correction" {
                precondition(reviews.isEmpty)
            } else {
                precondition(current.task(id)?.handoff == nil && reviews.count == 1)
                reviews[0](.success(#"{"verdict":"APPROVED","evidence":"Verified","fixes":""}"#))
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                precondition(current.nodes[0].results[id]?.status == .report)
            }
            precondition(current.projectWriter == nil && !current.agentOccupied(id) && current.task(id)!.handoff != nil && child.prompts.count == 1)
            precondition(reopen().task(id)!.handoff != nil)
            precondition(reviews.count == (scenario == "correction" || scenario == "paid" ? 0 : 1))
            precondition(current.task(id)?.workerExchange?.plan?.steps.first?.status == .done)
        }
        print("Restart passed: live worker, one Design Review before or after launch, Git wait, correction and newer turn")
        let board = TaskDesk(tasks: [])
        board.managesWorktrees = false
        board.runs.folder = folder
        var waiting: [String: ExplorerRun.Completion] = [:]
        var cancelled = [String]()
        board.explorer = ExplorerRun { project, query, done in
            precondition(project == folder)
            waiting[query] = done
            return { cancelled.append(query) }
        }
        let boss = Fake(), worker = Fake()
        var replies = [String]()
        func ask() {
            boss.run.askWithExplorer("review", files: [], choice: choice, folder: folder,
                explorer: board.explorer, caller: TaskDesk.orchestratorID) { replies.append($0) }
        }
        ask()
        let id = board.draft(agent: "worker")
        precondition(board.binding(id)!.wrappedValue.ask("new"))
        board.workers[id] = worker.run
        for _ in 0..<2 { board.sendWorker(id, harnesses: harnesses, store: prefs) }
        precondition(worker.prompts.count == 1 && board.task(id)!.answering)
        precondition(worker.args[0].contains("workspace-write") && board.writer == id)
        var another = TaskSamples.samples[0]
        precondition(board.waitsForWriter(another))
        another.allowEdits = false
        precondition(!board.waitsForWriter(another))
        precondition(CodexTurn.arguments(choice, thread:nil, folder:folder).contains("read-only"))
        worker.line(Data(#"{"type":"thread.started","thread_id":"worker-1"}"#.utf8))
        let marker = worker.marker
        worker.say(marker + "history")
        boss.say("Checking", phase: "commentary")
        boss.say(boss.marker + "sources")
        precondition(replies == ["Checking"] && board.explorer.active.isEmpty)
        boss.complete()
        worker.complete()
        precondition(board.explorer.active == [id, TaskDesk.orchestratorID])
        precondition(board.explorer.orchestratorPulses == 1 && board.explorer.taskPulses == 1)
        let traffic = board.explorer.traffic
        precondition(traffic.trips.count == 2 && traffic.trips.contains { $0.route == .lookup(TaskDesk.orchestratorID) })
        boss.run.stop()
        precondition(traffic.trips.map(\.route) == [.lookup(id)] && traffic.trips[0].replied == nil)
        precondition(board.explorer.active == [id] && cancelled == ["sources"])
        waiting["sources"]!(.success("late"))
        waiting["history"]!(.success("prior decision"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(board.explorer.active.isEmpty && replies.last == "Stopped." && boss.prompts.count == 1)
        precondition(traffic.trips.map(\.route) == [.lookup(id)] && traffic.trips[0].replied != nil)
        precondition(worker.prompts.count == 2 && worker.prompts[1].contains("prior decision"))
        precondition(worker.args[1].contains("worker-1") && worker.args[1].contains("resume"))
        precondition(worker.args.allSatisfy { $0.contains(OrchestratorRun.recallOff.last!) })
        worker.say(marker + "again")
        worker.complete()
        precondition(board.explorer.taskPulses == 1 && !board.task(id)!.answering)
        precondition(board.task(id)!.chat.last!.answer?.contains(marker) == false)
        precondition(!board.canFinish(board.task(id)!))
        func send(_ text: String) {
            precondition(board.binding(id)!.wrappedValue.ask(text))
            board.startWorker(id, harnesses: harnesses)
            precondition(board.task(id)?.flow == .working && !board.canFinish(board.task(id)!))
        }
        send("Finish the task")
        worker.say("progress", phase: "commentary")
        worker.say(#"{"question":"Which theme?"}"#)
        precondition(board.task(id)?.chat.last?.answer == "progress")
        worker.complete()
        precondition(board.task(id)?.flow == .question("Which theme?"))
        precondition(board.task(id)?.motion(waiting:false, accepted:false) == .question)
        precondition(board.task(id)?.motion(waiting:true, accepted:false) == .waiting)
        precondition(board.task(id)?.chat.last?.answer == "Which theme?" && !board.canFinish(board.task(id)!))
        send("Both")
        precondition(worker.prompts.last!.contains("Which theme?"))
        worker.say("@checking Both themes", phase:"commentary")
        precondition(board.task(id)?.flow == .checking)
        precondition(board.task(id)?.motion(waiting:false, accepted:false) == .checking)
        worker.line(Data(#"{"type":"item.completed","item":{"type":"file_change"}}"#.utf8))
        worker.say("Back to edits", phase:"commentary")
        precondition(board.task(id)?.flow == .working, "Old @checking messages must not keep the worker in review")
        worker.line(Data(#"{"type":"item.completed","item":{"type":"command_execution"}}"#.utf8))
        precondition(worker.run.commands == 1)
        worker.say("@checking Both themes", phase:"commentary")
        precondition(board.task(id)?.flow == .checking)
        let valid = #"{"goal":"Neutral focus","done":["Changed focus"],"checks":[{"criterion":"Visible","result":"Both passed"}],"scenario":["Press Tab"],"artifacts":[]}"#
        let ranked = String(valid.dropLast()) + #","actions":["review","finish"],"reason":"Check both themes."}"#
        for invalid in [ranked.replacingOccurrences(of:"review", with:"deploy"),
                        ranked.replacingOccurrences(of:"review", with:"finish"),
                        ranked.replacingOccurrences(of:"review", with:"merge"),
                        ranked.replacingOccurrences(of:"Check both themes.", with:" ")] {
            precondition(TaskFlow.parse(invalid) == .incomplete)
        }
        precondition(!worker.prompts.last!.contains("Workflow action IDs") && !worker.prompts.last!.contains("review (request"))
        worker.say(ranked)
        worker.complete()
        func plan() -> HandoffPlan { HandoffPlan(board.task(id)!, desk: board, harnesses: harnesses) }
        precondition(plan().actions == [.finish] && board.support.done.isEmpty)
        precondition(board.task(id)?.handoff?.scenario == ["Press Tab"] && board.canFinish(board.task(id)!))
        precondition(board.task(id)?.chat.last?.answer?.contains("Both themes") == false)
        let encoded = try! JSONEncoder().encode(board.task(id)!.chat)
        let restored = try! JSONDecoder().decode([BoardTask.Exchange].self, from: encoded)
        precondition(restored == board.task(id)!.chat)
        precondition(TaskFlow.parse(#"{"question":"Which?", "goal":"mixed"}"#) == .incomplete)
        precondition(TaskFlow.parse(valid.replacingOccurrences(of:"\"done\"",with:"\"other\"")) == .incomplete)
        precondition(TaskFlow.parse(valid.replacingOccurrences(of:"[]",with:"[\"../outside.png\"]")) == .incomplete)
        precondition(TaskFlow.parse(valid.replacingOccurrences(of:"\"Visible\"",with:"\"Visible\",\"extra\":1")) == .incomplete)
        board.binding(id)!.wrappedValue.chat.append(.init(request:"Peer", answer:"Hi", supportReply:true))
        precondition(board.task(id)?.handoff != nil)
        let check = WorkflowNode(id: "qa", mark: 0, name: "QA", instruction: "Confirm focus", member: SupportMember(.codex,info.models[0]))
        board.saveNode(check)
        precondition(plan().reviews.isEmpty)
        precondition(board.connect(check.token, to: id) && !board.canFinish(board.task(id)!))
        precondition(plan().actions == [.review, .finish])
        let secondCheck = WorkflowNode(id: "audit", mark: 0, name: "Audit", member: check.member)
        board.saveNode(secondCheck)
        precondition(board.connect(secondCheck.token, to: id) && plan().reviews.map(\.id) == ["qa", "audit"])
        let stale = plan().reviews.last!
        board.nodes.removeAll { $0.id == secondCheck.id }
        board.runAssessment(stale, for: board.task(id)!, harnesses: harnesses)
        precondition(board.nodeJobs.isEmpty)
        var verdict = "APPROVED"
        board.support.runMember = { _, prompt, done in
            precondition(prompt.contains("Neutral focus") && prompt.contains("verdict"))
            done(.success(verdict))
            return {}
        }
        func review(_ answer: String) {
            verdict = answer
            board.runAssessment(board.nodes.first { $0.id == "qa" }!, for: board.task(id)!, harnesses: harnesses)
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
        review("APPROVED")
        precondition(!board.canFinish(board.task(id)!))
        review(#"{"verdict":"APPROVED","fixes":"missing tests","evidence":"read"}"#)
        precondition(!board.canFinish(board.task(id)!))
        review(#"{"verdict":"CHANGES","fixes":"add tests","evidence":"no tests"}"#)
        precondition(board.nodes.last?.results[id]?.status == .changes)
        precondition(plan().actions == [.finish] && !board.canFinish(board.task(id)!))
        review(#"{"verdict":"APPROVED","evidence":"Checked both","fixes":""}"#)
        precondition(board.canFinish(board.task(id)!))
        precondition(plan().actions == [.finish])
        precondition(NodeOutput.assessment(#"{"findings":"good","evidence":"observed"}"#,role:.report).0 == .report)
        precondition(NodeOutput.assessment(#"{"findings":"good"}"#,role:.report).0 == .failed)
        board.completeTask(id)
        precondition(board.handoffPages == [id] && board.support.done.isEmpty)
        board.collapseHandoff(id)
        precondition(board.handoffPages.isEmpty)
        board.binding(id)!.wrappedValue.draft = "Explain /merge without running it"
        let shown = board.task(id)!
        precondition(SavedTask(shown).restore(0).draft == shown.draft)
        let count = worker.prompts.count
        board.sendHandoffReply(shown, choice: HarnessChoice(harness: .claude, model: "different"), harnesses: harnesses)
        precondition(worker.prompts.count == count && board.task(id)?.draft == shown.draft && !board.canFinish(shown))
        board.sendHandoffReply(shown, choice: choice, harnesses: harnesses)
        board.sendHandoffReply(shown, choice: choice, harnesses: harnesses)
        precondition(worker.prompts.count == count + 1 && board.task(id)?.chat.last?.request == shown.draft)
        precondition(board.task(id)?.draft.isEmpty == true && !worker.prompts.last!.contains("review (request"))
        precondition(worker.prompts.last!.contains("Changed focus") && worker.prompts.last!.contains(shown.draft))
        worker.say(valid.replacingOccurrences(of:"Both passed",with:" "))
        worker.complete()
        precondition(board.task(id)?.flow == .incomplete && !board.canFinish(board.task(id)!))
        send("Retry")
        worker.say(valid)
        worker.complete()
        precondition(!board.canFinish(board.task(id)!))
        review(#"{"verdict":"APPROVED","evidence":"Rechecked both","fixes":""}"#)
        precondition(board.task(id)?.motion(waiting:false, accepted:false) == .handoff)
        var removeReceipt: (() -> Void)?
        board.later = { _, finish in removeReceipt = finish }
        board.acceptHandoff(id, reduced: false)
        precondition(board.displayTasks.first?.id == id && WorkerMotion.accepted.action == nil)
        precondition(board.departing.count == 1)
        removeReceipt?()
        precondition(board.displayTasks.isEmpty)
        precondition(board.task(id) == nil && board.support.done.first?.transcript?.last?.flow == TaskFlow.parse(valid))
        ask()
        boss.say(boss.marker + "partial")
        boss.end(1, "failed")
        ask()
        boss.say(boss.marker + "commentary", phase: "commentary")
        boss.complete()
        ask()
        boss.say("What is @explorer: for?")
        boss.complete()
        precondition(replies.last == "What is @explorer: for?" && board.explorer.orchestratorPulses == 1)
        ask()
        boss.say(boss.marker + "detached")
        boss.complete()
        boss.run.detach()
        waiting["detached"]!(.success("late"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(boss.prompts.count == 5 && cancelled.last == "detached" && board.explorer.active.isEmpty)
        precondition(!replies.contains { ExplorerQuestion.containsMarker($0) })
        precondition(ExplorerQuestion.containsMarker(marker + "old"))
        precondition(!ExplorerQuestion.containsMarker("@explorer: explained"))
        precondition(!choice.matches(HarnessChoice(harness: .codex, model: "unavailable")))
    }
}
