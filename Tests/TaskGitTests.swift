import Foundation

/// Real, disposable Git repositories. No network, GitHub credentials or user checkout.
enum TaskGitTests {
    static func run() throws {
        try checkFailures()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        var trees = [TaskWorkspace]()
        defer {
            for w in trees {
                if fm.fileExists(atPath:w.folder.path) {
                    _ = try? TaskGit.execute("git",["worktree","remove",w.folder.path],dir)
                }
                let parent = w.folder.deletingLastPathComponent()
                if (try? fm.contentsOfDirectory(atPath:parent.path))?.isEmpty == true { try? fm.removeItem(at:parent) }
            }
            try? fm.removeItem(at:dir)
        }
        let git = { (args: [String]) in try TaskGit.execute("git",args,dir) }
        _ = try git(["init","-b","main"])
        _ = try git(["config","user.name","Task test"])
        _ = try git(["config","user.email","task@example.org"])
        _ = try git(["config","commit.gpgSign","false"])
        _ = try git(["config","core.hooksPath","/dev/null"])
        _ = try git(["init","--bare","-b","main","remote.git"])
        let file = dir.appendingPathComponent("file")
        try "original\n".write(to:file, atomically:true, encoding:.utf8)
        _ = try git(["add","file"])
        _ = try git(["commit","-m","Initial"])
        _ = try git(["remote","add","origin",dir.appendingPathComponent("remote.git").path])
        _ = try git(["push","origin","main"])
        try "owner WIP\n".write(to:file, atomically:true, encoding:.utf8)

        var created = 0, merged = false, draft = true, reject = true, wrong = false
        var branch = ""
        var delayedHeads = [String]()
        var pushes = 0, views = 0
        var service = TaskGit(project:dir) { name, args, folder in
            if name == "git" {
                if args.first == "remote" { return "https://github.com/test/repo.git" }
                if args.first == "push" { pushes += 1 }
                return try TaskGit.execute(name,args,folder)
            }
            precondition(name == "gh" && args.contains("test/repo"))
            switch args[1] {
            case "create":
                created += 1
                precondition(args.contains("--draft"))
                branch = args[args.firstIndex(of:"--head")!+1]
            case "view":
                guard created > 0 else { throw TaskGit.Failure("No PR") }
                views += 1
                let sha = try delayedHeads.isEmpty ? git(["rev-parse","origin/" + branch]) : delayedHeads.removeFirst()
                let data = try JSONSerialization.data(withJSONObject:[
                    "headRefOid": wrong ? "changed" : sha, "headRefName":branch, "baseRefName":"main",
                    "mergeable":"MERGEABLE", "mergeStateStatus":draft ? "DRAFT" : "CLEAN", "statusCheckRollup":[] as [String],
                    "state":merged ? "MERGED" : "OPEN", "isDraft":draft,"number":23,"isCrossRepository":false])
                return String(decoding:data,as:UTF8.self)
            case "ready": draft = false
            case "merge":
                let head = try git(["rev-parse","origin/" + branch])
                precondition(!draft && args.contains("--match-head-commit") && args.contains(head))
                if reject { throw TaskGit.Failure("Protected") }
                _ = try git(["push","origin",head + ":refs/heads/main"])
                merged = true
            default: preconditionFailure("Unexpected GitHub command")
            }
            return ""
        }
        let a = try service.prepare(nil)
        trees.append(a)
        let b = try service.prepare(nil)
        trees.append(b)
        let again = try service.prepare(a)
        precondition(a == again && a.folder != b.folder && a.branch != b.branch)
        let empty = try service.publish(b, title: "Inspect")
        precondition(empty.research && !empty.hasPR && created == 0)
        let extra = b.folder.appendingPathComponent("notes")
        try "local".write(to: extra, atomically: true, encoding: .utf8)
        precondition((try? service.verifyResearch(empty)) == nil)
        try "notes\n".write(to: dir.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        try service.removeEmptyResearch(empty)
        precondition(fm.fileExists(atPath: extra.path))
        try fm.removeItem(at: extra)
        let path = a.folder.appendingPathComponent("file")
        try "first\n".write(to:path,atomically:true,encoding:.utf8)
        let first = try service.publish(a,title:"Change")
        precondition(first.number == 23 && first.added == 1 && first.removed == 1 && draft)
        try "intermediate\n".write(to:path,atomically:true,encoding:.utf8)
        precondition((try? service.merge(first)) == nil && draft)
        var editing = first
        editing.beginEditing()
        precondition(service.confirmationDelays.reduce(0,+) >= 30)
        service.confirmationDelays = service.confirmationDelays.map { _ in 0 }
        delayedHeads = Array(repeating: first.head!, count: 10)
        let interim = try service.publish(editing,title:"Revise")
        precondition(interim.head != first.head && pushes == 2 && delayedHeads.isEmpty)
        precondition(interim.previousPRHead == nil)
        let retry = try JSONDecoder().decode(TaskWorkspace.self, from: JSONEncoder().encode(editing))
        delayedHeads = [first.head!, String(repeating: "f", count: 40), interim.head!]
        do {
            _ = try service.publish(retry, title:"Retry")
            preconditionFailure("An unknown commit must stop polling")
        } catch { precondition(error.localizedDescription.contains("PR changed") && delayedHeads == [interim.head!]) }
        let before = views
        delayedHeads = [first.head!, interim.head!]
        do {
            _ = try service.publish(retry, title:"Cancelled") { views == before }
            preconditionFailure("Cancelled confirmation was accepted")
        } catch { precondition(error.localizedDescription.contains("Task changed") && views == before + 1) }
        // Even a matching PR response cannot override a branch that moved
        // during confirmation. No local or remote history is rewritten.
        var moved = service
        moved.run = { name, args, folder in
            if name == "git", args.first == "ls-remote", delayedHeads.isEmpty {
                return String(repeating: "f", count: 40) + "\trefs/heads/" + retry.branch
            }
            return try service.run(name, args, folder)
        }
        delayedHeads = [first.head!, interim.head!]
        do {
            _ = try moved.publish(retry, title:"Branch moved")
            preconditionFailure("An outdated branch was accepted")
        } catch { precondition(error.localizedDescription.contains("PR changed") && delayedHeads.isEmpty) }
        delayedHeads = [first.head!, first.head!]
        let confirmed = try service.publish(retry, title:"Resume")
        precondition(confirmed == interim && pushes == 2 && created == 1 && draft)
        // A new edit can arrive after push but before the task records interim.
        try "revision\n".write(to:path,atomically:true,encoding:.utf8)
        delayedHeads = [interim.head!]
        let final = try service.publish(editing,title:"Interrupt")
        precondition(final.head != interim.head && pushes == 3 && delayedHeads.isEmpty)
        print("Follow-up publication passed: long delay, third SHA, cancellation and read-only retry")
        let scoped = GitDiff.load(a.folder,base:a.base)
        precondition(scoped.files.map(\.path) == ["file"] && GitDiff.load(b.folder,base:b.base).files.isEmpty)
        wrong = true
        precondition((try? service.merge(final)) == nil && draft)
        wrong = false
        precondition((try? service.merge(final)) == nil && !merged && fm.fileExists(atPath:a.folder.path))
        var writes = 0
        let disconnected = TaskGit(project: dir) { name, args, folder in
            if name == "gh", args[1] == "merge" {
                writes += 1
                throw TaskGit.Failure(.network)
            }
            if name == "gh", args[1] == "view", writes > 0 { throw TaskGit.Failure(.timeout) }
            return try service.run(name, args, folder)
        }
        do { try disconnected.merge(final); preconditionFailure() }
        catch { precondition(error.localizedDescription.hasPrefix("Merge unknown") && writes == 1) }
        reject = false
        let lostReply = TaskGit(project: dir) { name, args, folder in
            let result = try service.run(name, args, folder)
            if name == "gh", args[1] == "merge" {
                writes += 1
                throw TaskGit.Failure(.timeout)
            }
            return result
        }
        try lostReply.merge(final)
        precondition(writes == 2 && merged)
        try service.merge(final)
        let original = try String(contentsOf:file,encoding:.utf8)
        let other = try String(contentsOf:b.folder.appendingPathComponent("file"),encoding:.utf8)
        precondition(merged && !fm.fileExists(atPath:a.folder.path) && other == "original\n" && original == "owner WIP\n")
        let ignored = try AppBuild.afterMerge(final, commit:nil, project:dir)
        precondition(ignored == nil)
        try service.removeEmptyResearch(empty)
        precondition(!fm.fileExists(atPath: b.folder.path))
        let own = TaskWorkspace(key:UUID(),repository:AppBuild.repository,target:"main",base:a.base,number:23)
        var external = own
        external.head = final.head
        let reconciled = try TaskGit(project: dir) { name, args, _ in
            if name == "git" && args.first == "remote" { return "https://github.com/" + own.repository + ".git" }
            precondition(name == "gh" && args[1] == "view")
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "headRefOid":final.head!, "headRefName":own.branch, "baseRefName":"main",
                "mergeCommit":["oid":final.head!], "state":"MERGED", "isDraft":false,
                "number":23, "isCrossRepository":false
            ]), as: UTF8.self)
        }.merge(external, continuation: { false },
                claim: { preconditionFailure("An expired approval cannot claim Build") })
        precondition(reconciled == nil)
        precondition((try? AppBuild.afterMerge(own,commit:"HEAD",project:dir)) == nil)
        let update = try AppBuild.afterMerge(own,commit:final.head,project:dir)!
        let source = dir.appendingPathComponent("snapshot")
        precondition((try? update.export(to:source)) == nil) // wrong remote
        let stub: TaskGit.Command = { name, args, folder in
            if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
            return try TaskGit.execute(name,args,folder)
        }
        let unrelated = AppBuild(project:dir,merge:String(repeating:"0",count:40))
        precondition((try? unrelated.export(to:source,git:stub)) == nil)
        precondition((try? update.export(to:source,after:unrelated.merge,git:stub)) == nil)
        precondition(update.number == 23)
        // A late notification for the first merge still exports the newer main.
        let late = AppBuild(project:dir, merge:a.base, taskTitle:"Late", number:22)
        let tip = try late.export(to:source,after:update.merge,git:stub)
        let snapshot = try String(contentsOf:source.appendingPathComponent("file"),encoding:.utf8)
        let untouched = try String(contentsOf:file,encoding:.utf8)
        precondition(tip == final.head && snapshot == "revision\n" && untouched == original)
        try checkBuilds(dir, update: update, late: late, tip: tip)
        // A real board turn through startWorker -> Handoff -> owner acceptance -> Done.
        let suite = "whycode.Git." + UUID().uuidString
        let store = UserDefaults(suiteName:suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [HarnessModel(id:"test",name:"Test")])
        store.set(try JSONEncoder().encode([info]), forKey:"harnesses.v3")
        let harnesses = Harnesses(store:store)
        let board = TaskDesk()
        board.runs.folder = dir
        board.gitCommand = service.run
        board.openWorkflow(dir.appendingPathComponent("board.json"))
        let id = board.draft(agent: "worker")
        precondition(board.binding(id)!.wrappedValue.ask("Change this file"))
        var emit: ((Data) -> Void)?, finish: ((Int32, String) -> Void)?
        var active: URL?
        var launched = [String]()
        var workerPrompt = ""
        board.workers[id] = OrchestratorRun { args, root, prompt, line, end in
            active = root
            workerPrompt = prompt
            launched = args
            emit = line
            finish = end
            return Process()
        }
        func waitForGit() {
            let deadline = Date().addingTimeInterval(15)
            while board.gitJobs[id] != nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            }
            precondition(board.gitJobs[id] == nil && board.task(id)?.gitFailure == nil, board.task(id)?.gitFailure ?? "timeout")
        }
        created = 0; merged = false; draft = true
        board.startWorker(id,harnesses:harnesses)
        waitForGit()
        let current = board.task(id)!.workspace!
        trees.append(current)
        let output = board.task(id)!.chat.last!.handoffOutput!
        precondition(workerPrompt.contains(output.instructions) && !workerPrompt.contains(HandoffOutput.existingOnly))
        let draftImage = current.folder.appendingPathComponent(output.name + "/draft.png")
        try Data("draft".utf8).write(to: draftImage)
        precondition(active?.path == current.folder.path && current.folder != dir && board.writer == nil)
        precondition(launched.contains("danger-full-access") && !launched.contains("--dangerously-bypass-approvals-and-sandbox"))
        let startup = board.workers[id]!.startup!
        func resume(_ folder: URL?, writable: Bool = true) -> [String] {
            CodexTurn.arguments(HarnessChoice(harness: .codex), thread: "old", folder: folder,
                                writable: writable, worker: startup)
        }
        precondition(Array(resume(current.folder).prefix(7)) == ["exec", "-s", "danger-full-access", "-C", current.folder.path, "resume", "old"])
        precondition(resume(current.folder, writable: false).contains("read-only"))
        precondition(resume(nil).contains("read-only"))
        precondition(resume(dir).contains("workspace-write") && resume(b.folder).contains("workspace-write"))
        precondition(CodexTurn.arguments(HarnessChoice(harness: .codex), thread: nil, folder: current.folder,
                                          writable: true).contains("workspace-write"))
        board.binding(id)!.wrappedValue.allowEdits = false
        precondition(startup.verifiedWorktree?(current.folder) == false)
        board.binding(id)!.wrappedValue.allowEdits = true
        _ = try TaskGit.execute("git", ["switch", "--detach"], current.folder)
        precondition(!resume(current.folder).contains("danger-full-access"))
        _ = try TaskGit.execute("git", ["switch", current.branch], current.folder)
        precondition(resume(current.folder).contains("danger-full-access"))
        print("Worker launch passed: verified worktree, resume, revoked edits, wrong folder, detached HEAD and non-worker")

        try "board revision\n".write(to: current.folder.appendingPathComponent("file"), atomically:true, encoding:.utf8)
        let report = #"{"goal":"Edit file","done":["Changed file"],"checks":[{"criterion":"Updated","result":"Passed"}],"scenario":["Read file"],"artifacts":[],"actions":["merge","review"],"reason":"One line changed."}"#
        // A follow-up can publish while the prior turn is still under review.
        // Cancelling that check must not consume the next turn's trigger.
        let prior = UUID()
        let skill = BoardSkill(name: "Design Review", instructions: "Review visual changes.")
        board.support.skills = SkillLibrary(file: dir.appendingPathComponent("skills.json"))
        try board.support.skills.save(skill)
        let design = WorkflowNode(id: "design", mark: 11, name: "Design Review",
                                  member: SupportMember(.codex, info.models[0]), tools: [skill.tool])
        board.saveNode(design)
        let group = TaskDesk.tasksPortID
        precondition(board.setWire(from: group, to: design.id, both: false))
        let wire = board.wires.first { $0.to == design.id }!
        let rule = WireTrigger(id: UUID(), name: "Design", event: .handoff, assignment: "Check visuals", timing: .before)
        board.triggers.library = [rule]
        precondition(board.attachTrigger(rule.id, wire: wire, from: group))
        var reviews = [SupportBook.Completion]()
        board.support.runMember = { _, _, reply in reviews.append(reply); return {} }
        board.nodes[0].results[id] = .init(id: prior, revision: 0, status: .running)
        board.nodeJobs[prior] = {}
        emit?(try JSONSerialization.data(withJSONObject:["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":report]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        waitForGit()
        let deadline = Date().addingTimeInterval(2)
        while reviews.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(reviews.count == 1 && board.task(id)?.handoff == nil, "New review must hold the published turn")
        precondition(board.task(id)?.assessmentHandoff?.artifacts == [output.name + "/draft.png"])
        precondition(board.nodes[0].results[id]?.id == board.triggers.events.first?.result)
        let initialHead = board.task(id)!.workspace!.head
        reviews[0](.success(#"{"verdict":"CHANGES","evidence":"Clipping","fixes":"Add padding"}"#))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        waitForGit()
        precondition(board.task(id)?.handoff == nil && board.task(id)?.answering == true)
        precondition(board.task(id)?.workerExchange?.designFeedback?.contains("Add padding") == true)
        precondition(active == current.folder && initialHead != nil && board.task(id)?.workspace?.head == nil)
        let correctedOutput = board.task(id)!.chat.last!.handoffOutput!
        precondition(correctedOutput != output && workerPrompt.contains(correctedOutput.instructions))
        let export = correctedOutput.name + "/result.csv"
        try Data("id,count\n1,12".utf8).write(to: current.folder.appendingPathComponent(export))
        try "board revision with padding\n".write(to: current.folder.appendingPathComponent("file"), atomically:true, encoding:.utf8)
        emit?(try JSONSerialization.data(withJSONObject:["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":report]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        waitForGit()
        let corrected = board.task(id)!
        precondition(corrected.handoff?.artifacts == [export] && corrected.workspace?.files == 1)
        let published = try TaskGit.execute("git", ["ls-tree", "-r", "--name-only", "HEAD"], current.folder)
        precondition(published == "file", "Generated evidence must stay out of the PR")
        precondition(reviews.count == 1 && created == 1 && corrected.handoff != nil && board.canFinish(corrected))
        precondition(corrected.workspace?.head != initialHead && corrected.workspace?.number == 23 && !merged)
        print("Design feedback returned to the same worktree and updated the PR before owner acceptance")
        board.removeWire(wire)
        board.deleteNode(design.id)
        precondition(board.task(id)?.change?.pullRequest == 23 && draft && !merged && board.canFinish(board.task(id)!))
        let simple = HandoffPlan(board.task(id)!, desk: board, harnesses: harnesses)
        precondition(simple.actions == [.merge])
        let reviewer = WorkflowNode(id: "qa", mark: 0, name: "QA", member: SupportMember(.codex, info.models[0]))
        board.saveNode(reviewer)
        precondition(board.connect(reviewer.token, to: id))
        let verified = board.task(id)!
        let ordered = HandoffPlan(verified, desk: board, harnesses: harnesses)
        precondition(verified.handoff?.actions == [.merge, .review])
        precondition(ordered.actions == [.review, .merge] && !board.canFinish(verified))
        var risky = verified
        let reversed = report.replacingOccurrences(of: #""merge","review""#, with: #""review","merge""#)
        risky.receiveWorker(risky.chat.count - 1, final: reversed, fallback: "")
        precondition(HandoffPlan(risky, desk: board, harnesses: harnesses).actions == ordered.actions)
        try checkQueue(dir, task: verified, harnesses: harnesses)
        try checkRework(dir, task: verified, planner: reviewer.member!, harnesses: harnesses, trees: &trees)
        try checkConflict(dir, task: verified, reviewer: reviewer, harnesses: harnesses, trees: &trees)
        board.nodes.removeAll { $0.id == reviewer.id }
        board.closeWorkers()
        let reopened = TaskDesk()
        reopened.runs.folder = dir
        reopened.gitCommand = service.run
        reopened.openWorkflow(dir.appendingPathComponent("board.json"))
        precondition(reopened.task(id)?.handoff?.artifacts == [export])
        precondition(reopened.task(id)?.change?.pullRequest == 23 && reopened.workFolder(id) == current.folder)
        reopened.acceptHandoff(id,reduced:true)
        let until = Date().addingTimeInterval(15)
        while reopened.gitJobs[id] != nil && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        }
        precondition(merged && reopened.task(id) == nil && reopened.support.done.first?.pullRequestURL?.lastPathComponent == "23")
        precondition(!fm.fileExists(atPath:current.folder.path))
        // A writable investigation with ignored evidence survives acceptance without a PR.
        let researchID = reopened.draft(agent: "worker")
        let research = try service.prepare(nil)
        trees.append(research)
        let proof = research.folder.appendingPathComponent("notes")
        try "evidence".write(to: proof, atomically: true, encoding: .utf8)
        let binding = reopened.binding(researchID)!
        binding.wrappedValue.workspace = research
        precondition(binding.wrappedValue.ask("Investigate"))
        let response = report.replacingOccurrences(of: "merge", with: "finish").replacingOccurrences(of: "[]", with: #"["notes"]"#)
        binding.wrappedValue.receiveWorker(0, final: response, fallback: "")
        precondition(!reopened.canFinish(binding.wrappedValue))
        reopened.publishTask(researchID)
        func waitResearch() {
            let deadline = Date().addingTimeInterval(15)
            while reopened.gitJobs[researchID] != nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            }
            precondition(reopened.gitJobs[researchID] == nil)
        }
        waitResearch()
        precondition(binding.wrappedValue.change == nil && binding.wrappedValue.completionAction == .finish)
        precondition(reopened.canFinish(binding.wrappedValue) && created == 1)
        let dirty = research.folder.appendingPathComponent("unsaved")
        try "new".write(to: dirty, atomically: true, encoding: .utf8)
        reopened.acceptHandoff(researchID, reduced: true)
        waitResearch()
        precondition(reopened.task(researchID)?.gitFailure != nil && fm.fileExists(atPath: dirty.path))
        try fm.removeItem(at: dirty)
        reopened.acceptHandoff(researchID,reduced:true)
        waitResearch()
        let record = reopened.support.record(researchID)
        precondition(reopened.task(researchID) == nil && record?.researchWorkspace?.folder == research.folder)
        precondition(record?.pullRequestURL == nil && fm.fileExists(atPath: proof.path) && created == 1)
        try checkPendingMerge(dir, task: verified, reviewer: reviewer, harnesses: harnesses, trees: &trees)
        print("Task Git passed: isolated worktrees, scoped diff, draft reuse, dirty and stale heads, rejected merge, cleanup")
    }

    // Hold the original GitHub read open while two corrections arrive. A
    // second gate covers an interrupt after the irreversible command was sent.
    private static func checkRework(_ dir: URL, task: BoardTask, planner: SupportMember,
                                    harnesses: Harnesses, trees: inout [TaskWorkspace]) throws {
        let desk = TaskDesk()
        desk.mergeQueue = AppMergeQueue()
        desk.runs.folder = dir
        desk.openWorkflow(dir.appendingPathComponent("rework.json"))
        var savedArtifacts = [String]()
        var archived = false
        desk.saveConflictHandoff = { task in
            guard let root = task.workspace?.folder, let files = task.handoff?.artifacts else { return nil }
            savedArtifacts = files.compactMap { try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
            return ConflictBoard(present: { savedArtifacts == ["latest"] }, archiveIfMissing: { archived = true })
        }
        var space = try TaskGit(project: dir) { name, args, folder in
            if args[0] == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
            return try TaskGit.execute(name, args, folder)
        }.prepare(nil)
        trees.append(space)
        let id = task.id
        let file = space.folder.appendingPathComponent("file")
        try "before\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try TaskGit.execute("git", ["commit","-am","before"], space.folder)
        let stale = try TaskGit.execute("git", ["rev-parse","HEAD"], space.folder)
        space.head = stale
        space.number = 71
        var original = task
        original.workspace = space
        desk.tasks = [original]
        var owner = NodeTemplate.orchestrator.make(desk, member: planner)
        owner.tools = []
        desk.saveNode(owner)
        precondition(desk.setWire(from: owner.id, to: TaskDesk.tasksPortID, both: false))
        var reply: SupportBook.Completion?
        desk.support.runMember = { _, _, done in reply = done; return {} }
        let read = DispatchSemaphore(value: 0), write = DispatchSemaphore(value: 0)
        var first = true, merged = false, published = stale, builds = 0, merges = [String]()
        desk.enqueueBuild = { _ in builds += 1 }
        desk.gitCommand = { name, args, folder in
            if name == "git" {
                if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
                if args.contains("--symref") {
                    // The next task may prepare a fresh checkout. Stop before launching any real agent.
                    precondition(merged)
                    throw TaskGit.Failure("End of simulation")
                }
                let result = try TaskGit.execute(name, args, folder)
                if args.first == "push" { published = try TaskGit.execute("git", ["rev-parse","HEAD"], folder) }
                return result
            }
            if args[1] == "merge" {
                precondition(args.last == published && published != stale)
                merges.append(published)
                precondition(write.wait(timeout: .now()+10) == .success)
                merged = true
                return ""
            }
            precondition(args[1] == "view")
            if first {
                first = false
                precondition(read.wait(timeout: .now()+10) == .success)
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":71,"headRefOid":published,"headRefName":space.branch,"baseRefName":"main",
                "state":merged ? "MERGED" : "OPEN","isDraft":false,"isCrossRepository":false,
                "mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","statusCheckRollup":[] as [String],
                "mergeCommit":["oid":published]
            ]), as: UTF8.self)
        }
        func wait(_ done: () -> Bool) {
            let until = Date().addingTimeInterval(15)
            while !done() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            precondition(done(), desk.task(id)?.activity ?? "Rework stalled")
        }
        func interrupt(_ text: String) {
            desk.chatBinding(owner.id)!.wrappedValue.draft = text
            desk.askAgent(owner.id, harnesses: harnesses)
            wait { reply != nil }
            let command = desk.conversations[owner.id]!.followupPrefix + id
            reply?(.success(command + " {\"task\":\"\(text)\",\"sources\":[\"current\"],\"mode\":\"interrupt\"}"))
            reply = nil
            wait { desk.conversations[owner.id] == nil }
        }
        var emit: ((Data) -> Void)?, finish: ((Int32, String) -> Void)?
        desk.workers[id] = OrchestratorRun { _, folder, _, line, end in
            precondition(folder == space.folder)
            emit = line
            finish = end
            return Process()
        }
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        interrupt("First correction")
        interrupt("Last correction")
        precondition(desk.reworkMerges[id] != nil && desk.followups.count == 2)
        read.signal()
        for text in ["First correction", "Last correction"] {
            wait { finish != nil }
            precondition(desk.task(id)?.workerExchange?.request == text && !merged)
            try (text + "\n").write(to: file, atomically: true, encoding: .utf8)
            if text == "Last correction" {
                let output = desk.task(id)!.workerExchange!.handoffOutput!
                try "latest".write(to: space.folder.appendingPathComponent(output.name + "/result.csv"),
                                   atomically: true, encoding: .utf8)
            }
            let report = #"{"goal":"Fix","done":["Corrected"],"checks":[],"scenario":["Open"],"artifacts":[]}"#
            emit?(try JSONSerialization.data(withJSONObject: ["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":report]]))
            emit?(Data(#"{"type":"turn.completed"}"#.utf8))
            finish?(0,"")
            finish = nil
        }
        wait { desk.mergeSent.contains(id) }
        interrupt("Arrived after sending")
        precondition(desk.followups.first?.afterMerge == .pull(space.key, 71) && desk.reworkMerges.isEmpty)
        write.signal()
        wait { desk.task(id) == nil && desk.gitJobs.isEmpty && desk.followups.isEmpty }
        precondition(builds == 1 && merges == [published] && desk.support.record(id)?.completed != nil)
        precondition(desk.tasks.count == 1 && desk.tasks[0].title == "Arrived after sending")
        let latest = try TaskGit.execute("git", ["show", published + ":file"], dir)
        precondition(latest == "Last correction")
        precondition(archived && savedArtifacts == ["latest"] && !FileManager.default.fileExists(atPath: space.folder.path))
        print("Rework passed: one click, two interrupts, latest head only, late request after merge")
    }

    // Real Git conflict, saved resolution, newer main and another conflict.
    // Only the worker, reviewer and GitHub responses are simulated.
    private static func checkPendingMerge(_ dir: URL, task: BoardTask, reviewer: WorkflowNode,
                                          harnesses: Harnesses, trees: inout [TaskWorkspace]) throws {
        let queue = AppMergeQueue()
        let desk = TaskDesk()
        desk.mergeQueue = queue
        desk.openWorkflow(dir.appendingPathComponent("pending-merge-workflow.json"))
        desk.runs.folder = dir
        let id = task.id
        var merged = false, pushes = 0, builds = 0, reviews = 0
        var published = "", branch = ""
        let command: TaskGit.Command = { name, args, folder in
            if name == "git" {
                if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
                let result = try TaskGit.execute(name, args, folder)
                if args.first == "push" {
                    pushes += 1
                    published = try TaskGit.execute("git", ["rev-parse","HEAD"], folder)
                }
                return result
            }
            precondition(name == "gh" && queue.owns(desk, id))
            if args[1] == "merge" {
                precondition(!merged && pushes == 1 && reviews == 1 && args.last == published)
                merged = true
                return ""
            }
            precondition(args[1] == "view")
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":201, "headRefOid":published, "headRefName":branch, "baseRefName":"main",
                "state":merged ? "MERGED" : "OPEN", "isDraft":false, "isCrossRepository":false,
                "mergeable":pushes == 0 ? "CONFLICTING" : "MERGEABLE", "mergeStateStatus":"CLEAN",
                "statusCheckRollup":[] as [String], "mergeCommit":["oid":published]
            ]), as: UTF8.self)
        }
        let service = TaskGit(project: dir, run: command)
        var pr = try service.prepare(nil)
        trees.append(pr)
        let main = try service.prepare(nil)
        trees.append(main)
        func commit(_ tree: TaskWorkspace, _ text: String, _ target: String) throws -> String {
            try text.write(to: tree.folder.appendingPathComponent("file"), atomically: true, encoding: .utf8)
            _ = try TaskGit.execute("git", ["commit","-am",text], tree.folder)
            _ = try TaskGit.execute("git", ["push","origin","HEAD:refs/heads/" + target], tree.folder)
            return try TaskGit.execute("git", ["rev-parse","HEAD"], tree.folder)
        }
        branch = pr.branch
        published = try commit(pr, "worker\n", branch)
        // A second copy of this PR models a reviewed merge followed by two
        // ordinary edits. Never touch the real task or send a GitHub mutation.
        var interrupted = try service.prepare(nil)
        trees.append(interrupted)
        let outside = interrupted.folder.appendingPathComponent("outside")
        try "before\n".write(to: outside, atomically: true, encoding: .utf8)
        _ = try TaskGit.execute("git", ["add","outside"], interrupted.folder)
        let previous = try commit(interrupted, "worker\n", interrupted.branch)
        var retry = try service.prepare(nil)
        trees.append(retry)
        let retryHead = try commit(retry, "worker\n", retry.branch)
        try "before\n".write(to: main.folder.appendingPathComponent("followup"), atomically: true, encoding: .utf8)
        _ = try TaskGit.execute("git", ["add","followup"], main.folder)
        let base = try commit(main, "main\n", "main")
        pr.number = 201
        pr.head = published
        _ = try? TaskGit.execute("git", ["-c","rerere.enabled=false","merge","--no-commit",base], pr.folder)
        let pendingBase = try TaskGit.execute("git", ["rev-parse","MERGE_HEAD"], pr.folder)
        precondition(pendingBase == base)
        let file = pr.folder.appendingPathComponent("file")
        func receipt(_ text: String) throws -> String {
            try text.write(to: file, atomically: true, encoding: .utf8)
            let hash = try TaskGit.execute("git", ["hash-object","--","file"], pr.folder)
            return #"{"goal":"Fix","uiChanged":true,"done":["Both edits"],"checks":[{"criterion":"Conflict verification","result":"PASS"},{"criterion":"Preserved both intents","result":"PASS"}],"scenario":["Compare branches"],"artifacts":[],"conflictFiles":{"file":"\#(hash)"}}"#
        }
        var item = task
        let choice = item.workerExchange!.worker!
        item.chat.append(.init(request: "Resolve", worker: choice, resolvingConflict: true, conflictBase: base))
        item.receiveWorker(item.chat.count - 1, final: try receipt("worker\n"), fallback: "")
        _ = try TaskGit.execute("git", ["add","file"], pr.folder)
        let diff = GitDiff.load(pr.folder, base: pr.base, resolving: true)
        precondition(diff.base == String(base.prefix(8)) && diff.files.map(\.path) == ["file"])
        pr.head = nil
        pr.conflict = .init(head: published, reviewBase: base)
        item.workspace = pr
        item.gitFailure = "Not merged · Conflict edits changed or dropped other lines. Check the task diff."
        retry.number = 203
        retry.conflict = .init(head: retryHead, reviewBase: base)
        try checkInterruptedFollowup(dir, workspace: retry, report: item.handoff!)
        interrupted.number = 202
        interrupted.conflict = .init(head: previous, reviewBase: base)
        let local = interrupted.folder
        _ = try? TaskGit.execute("git", ["-c","rerere.enabled=false","merge","--no-commit",base], local)
        try "worker\n".write(to: local.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        _ = try TaskGit.execute("git", ["add","file"], local)
        try "next request\n".write(to: local.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        try "also later\n".write(to: outside, atomically: true, encoding: .utf8)
        let rework = TaskGit(project: dir) { name, args, folder in
            if name == "git" {
                precondition(args.first != "push")
                if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
                return try TaskGit.execute(name, args, folder)
            }
            precondition(args[1] == "view")
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":202, "headRefOid":previous, "headRefName":interrupted.branch, "baseRefName":"main",
                "state":"OPEN", "isDraft":false, "isCrossRepository":false
            ]), as: UTF8.self)
        }
        do {
            _ = try rework.recover(interrupted, title: "Existing merge", reports: item.resolutionReports) { true }
            preconditionFailure("The follow-up must have its own review")
        } catch let needed as TaskGit.ReviewNeeded {
            guard let scope = needed.later else { preconditionFailure("Missing follow-up scope") }
            precondition(scope.files == ["file","outside"])
            var stale = item.resolutionReports
            var mismatch = item.handoff!
            mismatch.conflictFiles = ["file":String(repeating:"0",count:40), "outside":String(repeating:"0",count:40)]
            stale[scope.key] = [mismatch]
            do {
                _ = try rework.recover(interrupted, title: "Stale review", reports: stale, later: scope) { true }
                preconditionFailure("Unverified edits must never be committed")
            } catch { precondition(error.localizedDescription.contains("changed after review")) }
            let unchanged = try TaskGit.execute("git", ["rev-parse","HEAD"], local)
            let index = try TaskGit.execute("git", ["write-tree"], local)
            precondition(unchanged == previous && index == scope.tree)
        }
        do {
            _ = try rework.recover(interrupted, title: "Not approved", reports: [:], forRework: true) { true }
            preconditionFailure("An unverified index must not be committed")
        } catch { }
        let revision = try rework.recover(interrupted, title: "Seal resolution", reports: item.resolutionReports,
                                          forRework: true) { true }
        precondition(revision.head == nil && revision.conflict == nil && revision.base == base && revision.previousPRHead == previous)
        let committed = try TaskGit.execute("git", ["show","HEAD:file"], local)
        let uncommitted = try String(contentsOf: local.appendingPathComponent("file"), encoding: .utf8)
        precondition(committed == "worker" && uncommitted == "next request\n")
        let remaining = try TaskGit.execute("git", ["diff","--name-only"], local)
        precondition(remaining == "file\noutside")
        // Return just the two synthetic edits to their initial contents so
        // normal worktree removal can clean up this disposable fixture.
        try "worker\n".write(to: local.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        try "before\n".write(to: outside, atomically: true, encoding: .utf8)
        print("Interrupt passed: only reviewed resolution committed locally, later work preserved, no push")
        try "worker plus new task\n".write(to: file, atomically: true, encoding: .utf8)
        try "more edits\n".write(to: pr.folder.appendingPathComponent("followup"), atomically: true, encoding: .utf8)
        let newer = try commit(main, "new main\n", "main")
        desk.tasks = [SavedTask(item).restore(0)]
        var check = reviewer
        check.links = [id]
        let skill = BoardSkill(name: "Design Review", instructions: "Review visual changes.")
        desk.support.skills = SkillLibrary(file: dir.appendingPathComponent("pending-merge-skills.json"))
        try desk.support.skills.save(skill)
        let design = WorkflowNode(id: "design", mark: 11, name: "Design Review", member: check.member,
                                  tools: [skill.tool], links: [TaskDesk.tasksPortID])
        desk.nodes = [check, design]
        desk.gitCommand = command
        desk.saveConflictHandoff = { _ in ConflictBoard(present: { true }, archiveIfMissing: {}) }
        desk.enqueueBuild = { build in
            precondition(merged && build.number == 201 && build.merge == published)
            builds += 1
        }
        desk.support.runMember = { _, prompt, done in
            if prompt.contains("Review the visual changes before Handoff.") {
                done(.success(#"{"verdict":"CHANGES","evidence":"spacing","fixes":"check spacing"}"#))
                return {}
            }
            reviews += 1
            done(.success(#"{"verdict":"APPROVED","evidence":"both","fixes":""}"#))
            return {}
        }
        var emit: ((Data) -> Void)?, finish: ((Int32, String) -> Void)?
        desk.workers[id] = OrchestratorRun { _, folder, _, line, end in
            precondition(folder == pr.folder && finish == nil)
            emit = line
            finish = end
            return Process()
        }
        func wait(_ complete: () -> Bool) {
            let timeout = Date().addingTimeInterval(30)
            while !complete() {
                precondition(queue.owns(desk, id) && Date() < timeout, desk.task(id)?.gitFailure ?? "Lost merge")
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        let saved = desk.tasks[0]
        var publishedTask = task
        publishedTask.workspace = pr
        publishedTask.workspace?.head = published
        precondition(HandoffPlan(publishedTask, desk: desk, harnesses: harnesses).actions == [.merge])
        precondition(!desk.canFinish(publishedTask) && desk.canAcceptHandoff(publishedTask))
        precondition(saved.pendingResolution && saved.pendingMergeNotice == nil, saved.gitFailure ?? "Missing pending PR")
        precondition(saved.handoff?.verifiedConflict == true, saved.activity)
        precondition(desk.canAcceptHandoff(saved), desk.recoveryBlocker(saved) ?? "Unavailable Merge & Build")
        precondition(!desk.canFinish(saved) && HandoffPlan(saved, desk: desk, harnesses: harnesses).actions == [.merge])
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        wait { finish != nil }
        precondition(desk.task(id)?.workerExchange?.conflictBase?.hasPrefix("edits:") == true && pushes == 0 && queue.waiting.isEmpty)
        let fileHash = try TaskGit.execute("git", ["hash-object","--","file"], pr.folder)
        let followupHash = try TaskGit.execute("git", ["hash-object","--","followup"], pr.folder)
        let confirmed = #"{"goal":"Fix","uiChanged":true,"done":["Checked edits"],"checks":[{"criterion":"Conflict verification","result":"PASS"},{"criterion":"Preserved later requests","result":"PASS"}],"scenario":["Compare branches"],"artifacts":[],"conflictFiles":{"file":"\#(fileHash)","followup":"\#(followupHash)"}}"#
        emit?(try JSONSerialization.data(withJSONObject:["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":confirmed]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        finish = nil
        wait { finish != nil }
        precondition(desk.task(id)?.workerExchange?.conflictBase == newer && pushes == 0 && queue.waiting.isEmpty)
        let final = try receipt("worker plus new task + new main\n")
        emit?(try JSONSerialization.data(withJSONObject:["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":final]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        wait { desk.task(id) == nil }
        precondition(merged && pushes == 1 && reviews == 1 && builds == 1 && queue.current == nil)
        let followup = try TaskGit.execute("git", ["show",published + ":followup"], dir)
        precondition(followup == "more edits")
        print("One-click merge passed: staged conflict, separately verified edits, newer main, automatic check, exact PR, build")
    }

    // Interrupt the same two-commit operation on either side of git add.
    // Every retry starts without MERGE_HEAD or any in-memory review scope.
    private static func checkInterruptedFollowup(_ dir: URL, workspace w: TaskWorkspace, report: Handoff) throws {
        let base = w.conflict!.reviewBase!
        let folder = w.folder
        func git(_ args: String...) throws -> String { try TaskGit.execute("git", args, folder) }
        var published = w.conflict!.head!
        var commits = 0, adds = 0, pushes = 0, failAt: Int? = 0
        var stale = 0
        var service = TaskGit(project: dir) { name, args, cwd in
            if name == "git" {
                if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
                let result = try TaskGit.execute(name, args, cwd)
                if args.first == "commit" { commits += 1 }
                if args.contains("add") { adds += 1 }
                if args.first == "push" { pushes += 1; published = try git("rev-parse","HEAD") }
                return result
            }
            precondition(name == "gh" && args[1] == "view")
            if commits == 1, failAt == adds { failAt = nil; throw TaskGit.Failure(.network) }
            let delayed = pushes > 0 && stale > 0
            if delayed { stale -= 1 }
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":203, "headRefOid":delayed ? w.conflict!.head! : published, "headRefName":w.branch, "baseRefName":"main",
                "state":"OPEN", "isDraft":false, "isCrossRepository":false
            ]), as: UTF8.self)
        }
        _ = try? git("-c","rerere.enabled=false","merge","--no-commit",base)
        let file = folder.appendingPathComponent("file")
        try "worker\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try git("add","file")
        let tree = try git("write-tree")
        try "new request\n".write(to: file, atomically: true, encoding: .utf8)
        try "more\n".write(to: folder.appendingPathComponent("followup"), atomically: true, encoding: .utf8)
        let edits = TaskGit.LaterEdits(tree: tree, files: ["file","followup"])
        var checked = report
        checked.conflictFiles = ["file":try git("hash-object","--","file"),
                                 "followup":try git("hash-object","--","followup")]
        let reports = [base:[report], edits.key:[checked]]
        for stage in 0...1 {
            failAt = stage
            do {
                _ = try service.recover(w, title: "Retry", reports: reports, later: stage == 0 ? edits : nil) { true }
                preconditionFailure("Expected a transient network failure")
            } catch let failure as TaskGit.Failure where failure.issue == .network {}
            let parent = try git("rev-parse","HEAD")
            let parentTree = try git("rev-parse","HEAD^{tree}")
            let pending = try git("rev-parse","--revs-only","MERGE_HEAD")
            precondition(parentTree == tree && pending.isEmpty && commits == 1 && adds == stage && pushes == 0)
            // A partial index or a changed working file must never be replaced.
            if stage == 0 { _ = try git("add","file") }
            else { try "unexpected\n".write(to: file, atomically: true, encoding: .utf8) }
            let index = try git("write-tree")
            let hash = try git("hash-object","--","file")
            do {
                _ = try service.recover(w, title: "Changed", reports: reports) { true }
                preconditionFailure("An unreviewed index or file was accepted")
            } catch is TaskGit.Failure {}
            let unchanged = try git("rev-parse","HEAD") == parent && git("write-tree") == index && git("hash-object","--","file") == hash
            precondition(unchanged && commits == 1 && adds == stage && pushes == 0)
            if stage == 0 { _ = try git("restore","--staged","--","file") }
            else { try "new request\n".write(to: file, atomically: true, encoding: .utf8) }
        }
        // PR #237: the branch advanced, but every PR read still showed the
        // pre-conflict commit. Recovery must keep both verification receipts.
        service.confirmationDelays = [0,0,0,0,0]
        stale = 10
        do {
            _ = try service.recover(w, title: "Delay", reports: reports) { true }
            preconditionFailure("A stale PR was accepted")
        } catch {
            precondition(error.localizedDescription.contains("GitHub still shows") && stale == 4 && pushes == 1)
        }
        let recovered = try service.recover(w, title: "Resume", reports: reports) { true }
        precondition(stale == 0)
        let result = try git("rev-parse","HEAD^1^{tree}") == tree && git("show","HEAD:file") == "new request" &&
            git("show","HEAD:followup") == "more"
        precondition(result && recovered.head == published && commits == 2 && adds == 1 && pushes == 1)
        print("Interrupted merge retry passed before and after git add, exact follow-up published once")
    }

    // The callbacks for three owner clicks must never overlap, including when
    // different project tabs point at whycode. No live GitHub requests.
    private static func checkQueue(_ dir: URL, task: BoardTask, harnesses: Harnesses) throws {
        let queue = AppMergeQueue()
        let tasks = (1...6).map { number -> BoardTask in
            var item = BoardTask(id: "queue-\(number)", title: "PR \(number)", activity: "", agent: "", phase: .needsYou, chat: task.chat)
            item.workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                base: String(repeating: "a", count: 40), number: number, head: String(repeating: String(number), count: 40))
            return item
        }
        let desk = TaskDesk(tasks: tasks)
        desk.mergeQueue = queue
        desk.runs.folder = dir
        let gate = DispatchSemaphore(value: 0)
        var calls = [Int](), merged = [Int]()
        let builds = AppUpdates(file: dir.appendingPathComponent("queued-build.json"), marker: nil) { build, _, install in
            try install()
            precondition(build.number == 6)
            return (dir.appendingPathComponent("queued/whycode.app"), build.merge)
        }
        builds.mergeQueue = queue
        var installed = false
        builds.activate = { _ in
            precondition(queue.current == nil && queue.waiting.isEmpty)
            installed = true
        }
        desk.enqueueBuild = { builds.enqueue($0) }
        desk.gitCommand = { command, args, folder in
            if command == "git" {
                if args.first == "remote" { return "https://github.com/" + AppBuild.repository + ".git" }
                if args.first == "ls-remote" { return String(repeating: "a", count: 40) + "\trefs/heads/main" }
                if args.last == "--git-common-dir" { return dir.path }
                let space = tasks.first { $0.workspace?.folder == folder }!.workspace!
                if args.last == "--show-toplevel" { return folder.path }
                if args.first == "branch" { return space.branch }
                if args.first == "rev-parse" { return space.head! }
                return ""
            }
            let number = Int(args[2])!, space = tasks[number-1].workspace!
            if args[1] == "merge" {
                precondition(args.last == space.head)
                merged.append(number)
                return ""
            }
            precondition(args[1] == "view")
            if !merged.contains(number) {
                calls.append(number)
                if number == 1 { precondition(gate.wait(timeout: .now()+5) == .success) }
                if number == 4 { throw TaskGit.Failure(.access) }
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "headRefOid":space.head!, "headRefName":space.branch, "baseRefName":"main",
                "state":merged.contains(number) ? "MERGED" : "OPEN", "isDraft":false, "number":number,
                "mergeable":"MERGEABLE", "mergeStateStatus":"CLEAN", "statusCheckRollup":[] as [String],
                "isCrossRepository":false, "mergeCommit":["oid":space.head!]
            ]), as: UTF8.self)
        }
        func click(_ number: Int) { desk.acceptHandoff(tasks[number-1].id, reduced: true, harnesses: harnesses) }
        for i in [1, 2, 2, 3, 4, 5, 6] { click(i) }
        precondition(queue.owns(desk, tasks[0].id) && queue.waiting.count == 5 && desk.gitJobs.count == 1)
        precondition(!desk.canFinish(tasks[1]) && desk.waitingForMerge(tasks[1].id) == "Merge queue · #1")
        let closed = TaskDesk(tasks: [tasks[1]])
        closed.runs.folder = dir
        closed.mergeQueue = queue
        closed.gitCommand = { _,_,_ in fatalError("Closed tab retained merge permission") }
        closed.acceptHandoff(tasks[1].id, reduced: true, harnesses: harnesses)
        precondition(queue.waiting.count == 6)
        closed.closeWorkers()
        precondition(queue.waiting.count == 5)
        desk.tasks[2].workspace?.head = String(repeating: "b", count: 40)
        desk.nodes = [WorkflowNode(id:"late-review", mark:2, links:[tasks[4].id])]
        gate.signal()
        let end = Date().addingTimeInterval(6)
        while !installed && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(installed && calls == [1,2,4,6] && merged == [1,2,6])
        precondition(desk.tasks.map(\.id) == ["queue-3","queue-4","queue-5"] && desk.tasks.allSatisfy { $0.gitFailure != nil })
        let cancelled = TaskDesk(tasks: Array(tasks.prefix(2)))
        cancelled.mergeQueue = queue
        cancelled.runs.folder = dir
        let blocker = DispatchSemaphore(value: 0)
        cancelled.gitCommand = { command, args, folder in
            if command == "git" { return try desk.gitCommand(command, args, folder) }
            precondition(args[1] == "view" && args[2] == "1", "Interrupted PR reached GitHub merge")
            _ = blocker.wait(timeout: .now()+0.1)
            let space = tasks[0].workspace!
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "headRefOid":space.head!, "headRefName":space.branch, "baseRefName":"main",
                "mergeable":"MERGEABLE", "mergeStateStatus":"CLEAN", "statusCheckRollup":[] as [String],
                "state":"OPEN","isDraft":false,"number":1,"isCrossRepository":false
            ]), as: UTF8.self)
        }
        for task in cancelled.tasks { cancelled.acceptHandoff(task.id, reduced: true, harnesses: harnesses) }
        precondition(queue.waiting.count == 1)
        cancelled.interruptMerge(tasks[1].id)
        cancelled.interruptMerge(tasks[0].id)
        precondition(queue.waiting.isEmpty)
        blocker.signal()
        let until = Date().addingTimeInterval(3)
        while queue.current != nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(queue.current == nil && cancelled.tasks.count == 2 && cancelled.support.done.isEmpty)
        print("Merge queue passed: FIFO, duplicate click, changed SHA, new reviewer, rejection, tab close and one installation")
        checkOrdinaryApproval(tasks[0], in: dir, git: desk.gitCommand, harnesses: harnesses)
        checkDeferredMerge(in: dir, harnesses: harnesses)
    }

    // The active entry can change even after admission. Neither a ready draft
    // nor an earlier successful check authorizes a different set of reviewers.
    private static func checkOrdinaryApproval(_ task: BoardTask, in dir: URL, git: @escaping TaskGit.Command, harnesses: Harnesses) {
        enum Change: CaseIterable { case failed, missing, review, failedAfterReady, reviewerDuringPoll, reviewerBeforeMerge }
        let w = task.workspace!
        for change in Change.allCases {
            let desk = TaskDesk(tasks: [task])
            desk.runs.folder = dir
            desk.mergeQueue = AppMergeQueue()
            desk.enqueueBuild = { _ in preconditionFailure("An unapproved PR reached Build") }
            var ready = false
            func addReviewer() {
                DispatchQueue.main.sync {
                    desk.saveNode(WorkflowNode(id: "late", mark: 9))
                    precondition(desk.setWire(from: TaskDesk.tasksPortID, to: "late", both: false))
                }
            }
            desk.gitCommand = { tool, args, folder in
                if tool == "git" {
                    if change == .reviewerBeforeMerge && args.first == "status" { addReviewer() }
                    return try git(tool, args, folder)
                }
                if args[1] == "ready" {
                    precondition(change == .failedAfterReady && !ready)
                    ready = true
                    return ""
                }
                precondition(args[1] == "view", "Unapproved merge for \(change)")
                let draft = change == .failedAfterReady && !ready
                let failed = change == .failed || ready
                var response: [String:Any] = [
                    "headRefOid":w.head!, "headRefName":w.branch, "baseRefName":w.target, "state":"OPEN",
                    "number":w.number!, "isCrossRepository":false, "isDraft":draft,
                    "mergeable":"MERGEABLE", "mergeStateStatus":draft ? "DRAFT" : "CLEAN"
                ]
                if args.last?.contains("statusCheckRollup") == true {
                    precondition(args.last!.contains("reviewDecision"))
                    if change != .missing { response["statusCheckRollup"] = [["state":failed ? "FAILURE" : "SUCCESS"]] }
                    if change == .review { response["reviewDecision"] = "CHANGES_REQUESTED" }
                    if change == .reviewerDuringPoll {
                        response["statusCheckRollup"] = [["state":"PENDING"]]
                        addReviewer()
                    }
                }
                return String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
            }
            desk.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
            let end = Date().addingTimeInterval(3)
            while desk.mergeQueue.current != nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            precondition(desk.mergeQueue.current == nil && desk.support.done.isEmpty && ready == (change == .failedAfterReady))
            let reason = desk.task(task.id)?.gitFailure ?? ""
            let expected = change == .review ? "Branch rules" :
                change == .reviewerDuringPoll || change == .reviewerBeforeMerge ? "Task changed" : "Checks"
            precondition(reason.contains(expected), "\(change): \(reason)")
        }
        print("Merge approval passed: failed or missing CI, review changes, draft recheck and late Review")
    }

    // The branch exists solely to exercise the normal verified worker launch.
    // Every command after setup, including local conflict preparation, is simulated.
    private enum ConflictCheck: CaseIterable { case plain, before, skipped, paused, stop, timeout, edited, removed }

    private static func checkConflict(_ dir: URL, task: BoardTask, reviewer: WorkflowNode,
                                      harnesses: Harnesses, trees: inout [TaskWorkspace]) throws {
        let remote = "https://github.com/" + AppBuild.repository + ".git"
        let service = TaskGit(project: dir) { name, args, folder in
            if args[0] == "remote" { return remote }
            return try TaskGit.execute(name, args, folder)
        }
        let prepared = try service.prepare(nil)
        trees.append(prepared)
        for phase in ConflictCheck.allCases {
            try checkConflict(dir, task: task, reviewer: reviewer, harnesses: harnesses, prepared: prepared, phase: phase)
        }
    }

    private static func checkConflict(_ dir: URL, task: BoardTask, reviewer: WorkflowNode,
                                      harnesses: Harnesses, prepared: TaskWorkspace, phase: ConflictCheck) throws {
        let remote = "https://github.com/" + AppBuild.repository + ".git"
        var workspace = prepared
        let old = String(repeating: "a", count: 40), base = String(repeating: "b", count: 40)
        let updated = String(repeating: "c", count: 40), merge = String(repeating: "d", count: 40)
        workspace.number = 71
        workspace.head = old
        let id = task.id
        var item = task
        item.workspace = workspace
        let desk = TaskDesk()
        desk.openWorkflow(dir.appendingPathComponent("check-\(phase).json"))
        desk.tasks = [item]
        desk.runs.folder = dir
        var review = reviewer
        review.links = [id]
        review.results[id] = .init(id: UUID(), revision: task.chat.count, status: .approved)
        desk.nodes = [review]
        if phase != .plain {
            var rule = WireTrigger.parse(#"{"event":"handoff","name":"Design","assignment":"Inspect visuals","timing":"before","scope":"ui"}"#)!
            if phase == .edited || phase == .stop { rule.timing = .after }
            desk.triggers.library = [rule]
            precondition(desk.attachTrigger(rule.id, wire: desk.wires.first!, from: id))
            if phase == .paused { desk.toggleTrigger(desk.triggers.bindings[0].id) }
        }
        var launches = 0, merges = 0, pushes = 0, reviewed = 0, saved = 0
        desk.saveConflictHandoff = { latest in
            precondition(latest.handoff?.verifiedConflict == true && reviewed == 1 && merges == 0)
            saved += 1
            return ConflictBoard(present: { phase != .removed }, archiveIfMissing: {})
        }
        var head = old, published = old, check = "SUCCESS", extra = false, conflictAgain = false
        let conflict = "  header\n<<<<<<< HEAD\nworker\n=======\nmain\n>>>>>>> upstream\nunchanged\nmain-only feature\n"
        let combined = "  header\nworker + main\nunchanged\nmain-only feature\n"
        var staged = combined, mode = "100755", changedBase = false, dirtyAfterReady = false, ready = false
        var parents = old + " " + base, committedTree = "tree"
        var fetches = 0, staleFetches = 0, malformedTip = false, mainMoved = false
        var postPushHead: String?, staleReads = 0
        let sample = dir.appendingPathComponent("conflicted sample")
        try conflict.write(to: sample, atomically: true, encoding: .utf8)
        let hash = try TaskGit.execute("git", ["hash-object", "-w", "--", sample.path], dir)
        let exact = try TaskGit.execute("git", ["cat-file", "blob", hash], dir)
        try FileManager.default.removeItem(at: sample)
        precondition(exact == conflict)
        let verified = ["file": updated]
        let example = TaskGit.ConflictFile(conflict, mode: "100755")!
        precondition(example.accepts(combined) && !example.accepts(conflict))
        precondition(!example.accepts(combined.trimmingCharacters(in: .newlines)))
        for accepted in ["main", "worker"] {
            precondition(example.accepts(combined.replacingOccurrences(of: "worker + main", with: accepted)))
        }
        precondition(!example.accepts(combined.replacingOccurrences(of: "worker + main\n", with: "")))
        precondition(TaskGit.ConflictFile(conflict, mode: "120000") == nil)
        let pair = TaskGit.ConflictFile(conflict + conflict, mode: "100644")!
        precondition(pair.accepts(combined + combined))
        precondition(!pair.accepts(combined + "other change\n" + combined))
        precondition(!pair.accepts(combined + combined + combined))
        var builds = [AppBuild]()
        desk.enqueueBuild = { builds.append($0) }
        let git: TaskGit.Command = { name, args, folder in
            if name == "gh" {
                precondition(args.contains("71") && args.contains(AppBuild.repository))
                if args[1] == "ready" { ready = true; return "" }
                if args[1] == "merge" {
                    precondition(published == updated && args.last == updated && reviewed == 1)
                    merges += 1
                    return ""
                }
                precondition(args[1] == "view")
                var reported = published
                if pushes > 0, let stale = postPushHead {
                    staleReads += 1
                    reported = stale
                    postPushHead = nil
                }
                let data = try JSONSerialization.data(withJSONObject: [
                    "headRefOid": reported, "headRefName":workspace.branch, "baseRefName":"main",
                    "state":merges == 0 ? "OPEN" : "MERGED", "isDraft":dirtyAfterReady && !ready, "number":71,
                    "isCrossRepository":false, "mergeCommit":["oid":merge], "baseRefOid":workspace.base, // stale even after publishing
                    "mergeable":published == old || conflictAgain ? "CONFLICTING" : "MERGEABLE",
                    "mergeStateStatus":"CLEAN", "statusCheckRollup":[["status":"COMPLETED","conclusion":check]]
                ])
                return String(decoding: data, as: UTF8.self)
            }
            switch args.first {
            case "remote": return remote
            case "branch": return workspace.branch
            case "rev-parse":
                switch args.last {
                case "HEAD": return head
                case updated + "^{tree}": return committedTree
                case "MERGE_HEAD": return base
                case "FETCH_HEAD": return fetches <= staleFetches ? old : base
                case "--show-toplevel": return workspace.folder.path
                default: return dir.path
                }
            case "-c":
                precondition(args.contains("merge") && args.contains("--no-commit") && args.last == base)
                throw TaskGit.Failure(.conflict)
            case "diff": return args.contains("--numstat") ? "1\t1\tfile" : "file\0"
            case "ls-files": return args.contains("--stage") && extra ? "100644 x 0\tforeign\0" : ""
            case "write-tree": return "tree"
            case "cat-file": return args.last == old ? conflict : staged
            case "--literal-pathspecs":
                if args[1] != "ls-tree" { return "" }
                let blob = args.contains("AUTO_MERGE") ? old : updated
                return mode + " blob " + blob + "\tfile\0"
            case "status": return dirtyAfterReady && ready ? " M file" : ""
            case "commit": head = updated
            case "show": return parents
            case "push":
                precondition(args == ["push","origin",updated + ":refs/heads/" + workspace.branch])
                pushes += 1
                published = head
            case "fetch": fetches += 1
            case "ls-remote":
                if args.last == "refs/heads/" + workspace.branch {
                    return published + "\trefs/heads/" + workspace.branch
                }
                precondition(args == ["ls-remote", "--exit-code", "origin", "refs/heads/main"])
                if malformedTip { return base + "\trefs/heads/other" }
                let tip = mainMoved || (changedBase && head == updated) ? merge : base
                return tip + "\trefs/heads/main"
            case "merge-base", "add", "worktree": break
            default: preconditionFailure("Unexpected simulated command")
            }
            return ""
        }
        desk.gitCommand = git
        let test = TaskGit(project: dir, run: git)
        malformedTip = true
        precondition((try? test.prepareResolution(workspace)) == nil)
        malformedTip = false
        staleFetches = fetches + 1
        let scope = try test.prepareResolution(workspace)
        precondition(scope.base == base && scope.base != workspace.base && fetches == staleFetches + 1)
        var pending = workspace
        pending.head = nil
        func reject(_ message: String, hashes: [String:String]? = verified) {
            do {
                _ = try test.publish(pending, title: "Test", resolution: scope, verifiedFiles: hashes)
                preconditionFailure("Unverified publication")
            } catch {
                precondition(error.localizedDescription.contains(message), error.localizedDescription)
                precondition(pushes == 0 && merges == 0)
            }
        }
        mainMoved = true
        reject("PR changed")
        mainMoved = false
        extra = true
        reject("Unexpected edits")
        extra = false
        staged = "  header\nworker\nunchanged\nold feature\n"
        reject("Conflict edits")
        staged = combined.replacingOccurrences(of: "main-only feature", with: "old feature")
        reject("Conflict edits")
        staged = combined
        mode = "100644"
        reject("Files changed")
        mode = "100755"
        reject("Files changed", hashes: ["file": old])
        reject("Missing file", hashes: nil)
        parents = base + " " + old
        reject("merge parents")
        head = old
        parents = old + " " + base + " " + merge
        reject("merge parents")
        head = old
        parents = old + " " + base
        committedTree = "different"
        reject("merge parents")
        head = old
        committedTree = "tree"
        changedBase = true
        reject("main changed")
        changedBase = false
        head = old
        if phase == .plain {
            // A third SHA must stop immediately, even if a subsequent read would match.
            postPushHead = merge
            do {
                _ = try test.publish(pending, title: "Test", resolution: scope, verifiedFiles: verified)
                preconditionFailure("Accepted an unrelated head")
            } catch {
                precondition(error.localizedDescription.contains("PR changed") && pushes == 1 && merges == 0)
            }
            head = old
            pushes = 0
            staleReads = 0
        }
        published = updated
        check = "FAILURE"
        let renewed = TaskWorkspace(key: workspace.key, repository: workspace.repository, target: "main",
                                base: base, number: 71, head: updated)
        mainMoved = true
        do { try test.merge(renewed, continuation: { true }); preconditionFailure() }
        catch { precondition(error.localizedDescription.contains("main changed") && merges == 0) }
        mainMoved = false
        do { try test.merge(renewed, continuation: { true }); preconditionFailure() }
        catch { precondition(error.localizedDescription.contains("Checks") && merges == 0) }
        check = "SUCCESS"
        conflictAgain = true
        do { try test.merge(renewed, continuation: { true }); preconditionFailure() }
        catch { precondition(error is TaskGit.Conflict && merges == 0) }
        conflictAgain = false
        dirtyAfterReady = true
        head = updated
        do { try test.merge(renewed, continuation: { true }); preconditionFailure() }
        catch { precondition(error.localizedDescription.contains("worktree changed") && ready && merges == 0) }
        dirtyAfterReady = false
        head = old
        published = old
        do { try test.merge(renewed, continuation: { true }); preconditionFailure() }
        catch { precondition(error.localizedDescription.contains("PR changed") && merges == 0) }

        var emit: ((Data) -> Void)?, finish: ((Int32, String) -> Void)?
        desk.workers[id] = OrchestratorRun { args, root, _, line, end in
            precondition(root == workspace.folder && args.contains("danger-full-access"))
            launches += 1
            emit = line
            finish = end
            return Process()
        }
        var approve: SupportBook.Completion?
        desk.support.runMember = { _, prompt, done in
            precondition(prompt.contains("Both edits"))
            if phase != .plain { precondition(prompt.contains("Inspect visuals")) }
            reviewed += 1
            approve = done
            return {}
        }
        func wait(_ done: () -> Bool) {
            let until = Date().addingTimeInterval(6)
            while !done() {
                precondition(Date() < until, desk.task(id)?.gitFailure ?? desk.task(id)?.activity ?? "Timeout")
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        let consent = ConflictRequest(item, choice: HarnessChoice(harness: .claude, model: "anthropic/claude-test"),
                                      checks: [review], harnesses: harnesses, reduced: true)
        desk.conflictConsents[id] = consent
        desk.declineConflict(consent)
        desk.startResolution(consent)
        precondition(desk.gitJobs.isEmpty && desk.conflictConsents.isEmpty && launches == 0)
        desk.tasks[0].allowEdits = false
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        wait { desk.gitJobs.isEmpty }
        precondition(launches == 0 && desk.task(id)?.gitFailure?.contains("permissions") == true)
        desk.tasks[0].allowEdits = true
        staleFetches = fetches + 2
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        wait { desk.gitJobs.isEmpty }
        precondition(fetches == staleFetches && launches == 0 && desk.task(id)?.chat == task.chat)
        precondition(desk.task(id)?.gitFailure?.contains("Retry Merge & Build") == true)
        desk.acceptHandoff(id, reduced: true, harnesses: harnesses)
        wait { finish != nil }
        let next = TaskDesk(tasks: [item])
        next.runs.folder = dir
        next.gitCommand = { _, _, _ in throw TaskGit.Failure(.access) }
        next.acceptHandoff(id, reduced: true, harnesses: harnesses)
        precondition(next.waitingForMerge(id) != nil && next.gitJobs.isEmpty)
        defer {
            wait { next.task(id)?.gitFailure != nil && next.mergeQueue.current == nil }
            precondition(next.waitingForMerge(id) == nil)
        }
        precondition(desk.task(id)?.chat.last?.request.contains("merge of main at " + base) == true)
        precondition(desk.buildHandoffs.first?.id == id && !desk.merging(id))
        precondition(launches == 1 && merges == 0 && pushes == 0 && desk.task(id)?.chat.count == task.chat.count + 1)
        let report = #"{"goal":"Fix","uiChanged":\#(phase != .skipped),"done":["Both edits"],"checks":[{"criterion":"Conflict verification","result":"PASS"},{"criterion":"Unit tests, 8 passed","result":"PASS"}],"scenario":["Read file"],"artifacts":[],"conflictFiles":{"file":"\#(updated)"}}"#
        let startup = desk.workers[id]!.startup!
        let paused = desk.tasks[0]
        let last = paused.chat.count - 1
        for outcome in ["FAIL", "SKIPPED", "PASS with failures"] {
            let failed = report.replacingOccurrences(of: #""result":"PASS"}]"#, with: #""result":"\#(outcome)"}]"#)
            desk.tasks[0].receiveWorker(last, final: failed, fallback: "")
            precondition(desk.tasks[0].handoff?.verifiedConflict == false)
            desk.publishTask(id, startup: startup)
            precondition(desk.tasks[0].gitFailure?.contains("Checks incomplete") == true)
            desk.publishTask(id)
            precondition(desk.gitJobs.isEmpty && pushes == 0 && merges == 0)
            desk.tasks[0] = paused
        }
        // An approval obtained while publishing was blocked is stale even when
        // the worker's chat count is unchanged.
        desk.nodes[0].results[id] = .init(id: UUID(), revision: paused.chat.count, status: .approved)
        if phase == .plain { postPushHead = old }
        emit?(try JSONSerialization.data(withJSONObject:["type":"item.completed","item":["type":"agent_message","phase":"final_answer","text":report]]))
        emit?(Data(#"{"type":"turn.completed"}"#.utf8))
        finish?(0,"")
        if phase == .skipped || phase == .paused {
            wait { desk.task(id)?.handoff != nil && desk.gitJobs.isEmpty && desk.mergeQueue.current == nil }
            precondition(desk.conflictReviews[id] == nil)
            precondition(desk.task(id)?.handoff != nil && reviewed == 0 && desk.nodeJobs.isEmpty && merges == 0)
            print("Conflict review \(phase): no fallback check")
            return
        }
        wait { approve != nil }
        precondition(next.waitingForMerge(id) != nil && next.gitJobs.isEmpty && desk.mergeQueue.owns(desk, id))
        if phase == .plain { precondition(staleReads == 1 && pushes == 1 && merges == 0) }
        if phase == .before || phase == .timeout || phase == .removed {
            precondition(desk.task(id)?.handoff == nil && desk.task(id)?.assessmentHandoff?.uiChanged == true)
        } else { precondition(desk.task(id)?.handoff != nil) }
        if phase == .stop || phase == .timeout {
            desk.stopNode(desk.nodeJobs.keys.first!, timedOut: phase == .timeout)
            precondition(desk.conflictReviews[id] == nil && desk.task(id)?.handoff != nil && merges == 0)
            print("Conflict review \(phase): continuation revoked")
            return
        }
        if phase == .edited {
            desk.handoffSnapshot = { task in
                var edited = task
                var report = task.handoff!
                report.checks[0] = .init(criterion: "Conflict verification", result: "FAIL")
                edited.chat[edited.chat.count - 1].flow = .handoff(report)
                return edited
            }
            approve?(.success(#"{"verdict":"APPROVED","evidence":"both edits","fixes":""}"#))
            wait { desk.conflictReviews[id] == nil }
            precondition(!desk.nodes[0].approved(desk.task(id)!) && merges == 0 && builds.isEmpty)
            print("Conflict review: changed board blocked approval")
            return
        }
        precondition(pushes == 1 && merges == 0 && builds.isEmpty && !desk.canFinish(desk.task(id)!))
        approve?(.success(#"{"verdict":"APPROVED","evidence":"both edits","fixes":""}"#))
        if phase == .removed {
            wait { desk.task(id)?.gitFailure != nil }
            precondition(saved == 1 && merges == 0 && builds.isEmpty)
            print("Conflict review: missing board prevented continuation")
            return
        }
        wait { desk.task(id) == nil }
        precondition(launches == 1 && merges == 1 && pushes == 1 && builds.count == 1 && saved == 1)
        precondition(builds[0].caller?.id == id && builds[0].merge == merge && builds[0].number == 71)
        let stopped = TaskDesk(tasks: [item])
        let cookie = UUID()
        stopped.nodes = [review]
        stopped.nodes[0].results[id] = .init(id: cookie, revision: item.chat.count, status: .running)
        stopped.nodeJobs[cookie] = {}
        stopped.conflictReviews[id] = ConflictReview(task: item, report: item.handoff!, request: consent)
        stopped.stopNode(cookie)
        precondition(stopped.conflictReviews[id] == nil)
        let event = TriggerBinding(wire: "check", from: id, to: review.id, trigger: UUID())
        for binding in [event, TriggerBinding(wire: "all", from: TaskDesk.tasksPortID,
                                             to: review.id, trigger: event.trigger, taskEvents: [event])] {
            stopped.conflictReviews[id] = ConflictReview(task: item, report: item.handoff!, request: consent)
            stopped.triggers.bindings = [binding]
            stopped.triggers.approvals[event.id] = review
            stopped.toggleTrigger(binding.id)
            precondition(stopped.triggers.approvals.isEmpty && stopped.conflictReviews[id] == nil)
        }
        print("Conflict recovery passed (\(phase)): same-file edits, mode, hashes, mixed results, stale approvals, Stop, SHA, fresh review, exact commit and Build")
    }

    private static func checkFailures() throws {
        let samples: [TaskGit.Issue: String] = [.access: "HTTP 403", .network: "no such host",
            .rules: "base branch policy prohibits the merge", .checks: "Required status check",
            .timeout: "request timed out", .conflict: "merge conflict", .unknown: "unspecified"]
        for (issue, sample) in samples {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "echo ignored; echo 'private-token " + sample + "' >&2; exit 1"]
            do { _ = try TaskGit.capture(process, tool: "gh"); preconditionFailure() }
            catch { precondition(error.localizedDescription == issue.rawValue) }
        }
        let wait = Process()
        wait.executableURL = URL(fileURLWithPath: "/bin/sleep")
        wait.arguments = ["10"]
        do { _ = try TaskGit.capture(wait, tool: "git", timeout: 0.05); preconditionFailure() }
        catch { precondition(error.localizedDescription == TaskGit.Issue.timeout.rawValue) }
        precondition(TaskGit.Failure(.missingCLI).detail.contains("Install gh"))
        precondition(Set(TaskGit.Issue.allCases.map(\.rawValue)).count == TaskGit.Issue.allCases.count)
    }

    private static func checkBuilds(_ dir: URL, update: AppBuild, late: AppBuild, tip: String) throws {
        func wait(_ done: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !done() {
                precondition(Date() < deadline, "Timed out waiting for the build")
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        let receipt = dir.appendingPathComponent("build.json")
        let marker = tip + "-" + UUID().uuidString
        let updates = AppUpdates(file: receipt, marker: nil) { build, _, installing in
            try installing()
            let stage = dir.appendingPathComponent(build.merge)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            return (stage.appendingPathComponent("whycode.app"), marker)
        }
        var launches = [String]()
        updates.activate = { launches.append($0.deletingLastPathComponent().lastPathComponent) }
        updates.enqueue(update)
        updates.enqueue(late)
        precondition(updates.status(for: dir).phase == .building)
        precondition(updates.status(for: dir.appendingPathComponent("other")).phase == .idle)
        wait { updates.status(for: dir).phase == .restarting }
        precondition(launches == [late.merge] && !FileManager.default.fileExists(atPath: dir.appendingPathComponent(update.merge).path))
        let wrong = AppUpdates(file: receipt, marker: tip + "-different")
        precondition(wrong.status(for: dir).phase == .failed && wrong.status(for: dir).revision == nil)

        let installed = AppUpdates(file: receipt, marker: marker) { build, previous, _ in
            precondition(previous == tip && build == update)
            throw TaskGit.Failure("Build failed")
        }
        let short = String(tip.prefix(7))
        precondition(installed.status(for: dir) == BuildStatus(phase:.installed, title:"Late", number:22, revision:short))
        installed.enqueue(update)
        wait { installed.failure != nil }
        let retry = AppUpdates(file: receipt, marker: marker) { build, previous, _ in
            precondition(previous == tip && build == update)
            throw TaskGit.Failure("Retry failed")
        }
        precondition(retry.status(for: dir) == BuildStatus(phase:.failed, number:23, revision:short, error:"PR merged. Build failed. Check the main build, then retry.", failedStep: .building))
        retry.retry()
        precondition(retry.status(for: dir).phase == .building && retry.failure == nil)
        wait { retry.failure != nil }
        precondition(retry.failure?.contains("Retry failed") == false)

        var active = update
        active.caller = ExplorerCaller(id: "removed", name: "Editor", mark: 11)
        active.taskTitle = "Editor"
        let staged = DispatchSemaphore(value: 0)
        let interrupted = AppUpdates(file: receipt, marker: marker) { _, _, _ in
            staged.wait()
            throw TaskGit.Failure("sensitive")
        }
        interrupted.enqueue(active)
        let snapshot = dir.appendingPathComponent("interrupted.json")
        try FileManager.default.copyItem(at: receipt, to: snapshot)
        staged.signal()
        wait { interrupted.failure != nil }
        let barrier = DispatchSemaphore(value: 0)
        let restored = AppUpdates(file: snapshot, marker: marker) { _, _, installing in
            try installing()
            barrier.wait()
            throw TaskGit.Failure("sensitive")
        }
        let progress = restored.status(for: dir)
        precondition(progress.phase == .building && progress.title == "Editor" && progress.number == 23)
        precondition(progress.activeCaller == active.caller)
        wait { restored.status(for: dir).phase == .installing }
        precondition(restored.status(for: dir).activeCaller == active.caller)
        barrier.signal()
        wait { restored.failure != nil }
        precondition(restored.status(for: dir).activeCaller == nil && restored.status(for: dir).failedStep == .installing)
        precondition(!restored.failure!.contains("sensitive"))
        print("Build journal passed: two PRs, recovery, caller identity, phases and redaction")
    }
}

extension TaskGitTests {
    static func checkDeferredMerge(in dir: URL, harnesses: Harnesses) {
        let w = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
            base: String(repeating: "a", count: 40), number: 31, head: String(repeating: "b", count: 40))
        let merge = String(repeating: "c", count: 40)
        let held = Handoff(goal: "Done", done: ["Checked"], checks: [], scenario: ["Open"], artifacts: [])
        var task = BoardTask(id: "deferred", title: "PR", activity: "", agent: "", phase: .needsYou,
            chat: [.init(request: "Test", answer: "Ready", flow: .handoff(held))])
        task.workspace = w
        let desk = TaskDesk(tasks: [task])
        desk.runs.folder = dir
        desk.mergeQueue = AppMergeQueue()
        let gate = DispatchSemaphore(value: 0)
        var confirmed = false, writes = 0, builds = 0
        desk.enqueueBuild = { build in precondition(build.merge == merge); builds += 1 }
        desk.gitCommand = { tool, args, folder in
            if tool == "git" {
                if args.first == "remote" { return "https://github.com/" + w.repository + ".git" }
                if args.first == "ls-remote" { return w.base + "\trefs/heads/main" }
                if args.last == "--git-common-dir" { return dir.path }
                if args.last == "--show-toplevel" { return folder.path }
                if args.first == "branch" { return w.branch }
                if args.first == "rev-parse" { return w.head! }
                return ""
            }
            if args[1] == "merge" {
                writes += 1
                precondition(writes == 1 && gate.wait(timeout: .now()+5) == .success)
                return ""
            }
            precondition(args[1] == "view" && args[2] == "31")
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":31, "headRefOid":w.head!, "headRefName":w.branch, "baseRefName":w.target,
                "state":confirmed ? "MERGED" : "OPEN", "isDraft":false, "isCrossRepository":false,
                "mergeable":"MERGEABLE", "mergeStateStatus":"CLEAN", "statusCheckRollup":[] as [String],
                "mergeCommit":["oid":merge]
            ]), as: UTF8.self)
        }
        func wait(_ done: () -> Bool) {
            let until = Date().addingTimeInterval(6)
            while !done() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(done())
        }
        desk.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
        wait { desk.mergeSent.contains(task.id) }
        let item = WorkerFollowup(id: UUID(), source: "planner", exchange: 0, target: task.id, wire: "",
            request: "Late", choice: HarnessChoice(), mode: .interrupt, afterMerge: .pull(w.key, 31))
        desk.followups = [item]
        gate.signal()
        wait { desk.gitJobs.isEmpty }
        precondition(desk.followups == [item] && desk.unconfirmedMerges[task.id] == w && builds == 0)
        desk.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
        wait { desk.gitJobs.isEmpty }
        precondition(desk.followups == [item] && writes == 1 && builds == 0)
        confirmed = true
        desk.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
        wait { desk.gitJobs.isEmpty }
        precondition(desk.task(task.id) == nil && writes == 1 && builds == 1 && desk.unconfirmedMerges.isEmpty)

        // A successor must fetch the original target even if origin/HEAD has
        // moved. Reject a branch that does not contain the confirmed merge.
        var checked = false
        let git = TaskGit(project: dir) { name, args, folder in
            if name == "gh" || args.first == "remote" { return try desk.gitCommand(name, args, folder) }
            if args.first == "check-ref-format" { precondition(args.last == "main"); return "" }
            if args.first == "fetch" { precondition(args.last == "refs/heads/main:refs/remotes/origin/main"); return "" }
            if args.first == "rev-parse" { return w.base }
            precondition(args == ["merge-base","--is-ancestor",merge,w.base])
            checked = true
            throw TaskGit.Failure("Unrelated tip")
        }
        let workspace = try? git.prepare(nil, after: w)
        precondition(checked && workspace == nil)

        confirmed = false
        let refusal = TaskGit(project: dir) { name, args, folder in
            if name == "gh", args[1] == "merge" {
                confirmed = true // Someone else completed the PR during this rejected write.
                throw TaskGit.Failure(.rules)
            }
            return try desk.gitCommand(name, args, folder)
        }
        do {
            let result = try refusal.merge(w)
            precondition(confirmed && result == nil)
        } catch { preconditionFailure("An externally completed PR must reconcile") }

        let retry = TaskDesk(tasks: [task])
        retry.runs.folder = dir
        retry.managesWorktrees = false
        retry.writer = "hold"
        retry.mergeQueue = AppMergeQueue()
        retry.enqueueBuild = { _ in preconditionFailure("No merge was sent") }
        var reads = 0
        confirmed = false
        retry.gitCommand = { name, args, folder in
            if name == "gh" {
                precondition(args[1] == "view")
                reads += 1
                if reads <= 2 { throw TaskGit.Failure(.network) }
            }
            return try desk.gitCommand(name, args, folder)
        }
        retry.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
        wait { retry.gitJobs.isEmpty }
        precondition(reads == 2 && retry.task(task.id)?.gitFailure?.hasPrefix(TaskGit.unverifiedPR) == true)
        let planner = NodeTemplate.orchestrator.make(retry, member: nil)
        retry.nodes = [planner]
        retry.nodes[0].conversation = [.init(request: "Fix", answer: "Queued")]
        precondition(retry.setWire(from: planner.id, to: task.id, both: false))
        let wire = retry.wireForContact(planner.id, task.id)!.id
        retry.followups = [WorkerFollowup(id: UUID(), source: planner.id, exchange: 0, target: task.id,
            wire: wire, request: "Fix", choice: TaskDesk.workerChoice(task.id, harnesses, harnesses.store)!,
            mode: .interrupt, afterMerge: .pull(w.key, 31))]
        retry.acceptHandoff(task.id, reduced: true, harnesses: harnesses)
        wait { retry.gitJobs.isEmpty }
        precondition(reads == 3 && retry.hasPendingEdits(task.id) && retry.followupDelivery.count == 1)
        retry.closeWorkers()
        print("Late Interrupt passed: preflight retry, pending OPEN, read-only recheck, one Build, external merge after refusal, merged ancestry required")
    }
}
