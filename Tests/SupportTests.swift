import SwiftUI

enum SupportTests {
    private static func checkSkills(_ folder: URL) throws {
        let file = folder.appendingPathComponent("library/skills.json")
        let seed = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Agents/Skills/design-review/SKILL.md")
        let library = SkillLibrary(file: file, seed: seed)
        precondition(library.failure == nil && library.entries.count == 1)
        let design = library.entries[0]
        precondition(design.name == "Design Review" && design.instructions.contains("Самобытность"))
        precondition(library.designReviewTool == design.tool)
        precondition(library.guidance([.recall, .git, .review]).isEmpty)
        precondition(library.guidance([design.tool]).contains(design.instructions))
        precondition(library.dropped(design.tool.token) == design.tool)
        precondition(library.dropped("whycode-tool:skill:../../file") == nil)
        precondition(library.problem(BoardSkill(name: " design review ", instructions: "duplicate")) == .duplicate)
        precondition(library.problem(BoardSkill(name: "Untitled", instructions: "  ")) == .empty)
        let markdown = folder.appendingPathComponent("SKILL.md")
        try "---\r\nname: test-skill\r\n---\r\nKeep this instruction.".write(to: markdown, atomically: true, encoding: .utf8)
        var imported = try BoardSkill.read(markdown)
        precondition(imported.name == "test-skill" && imported.instructions == "Keep this instruction.")
        try library.save(imported)
        imported.name = "Renamed"
        imported.instructions = "Use this exact instruction."
        try library.save(imported)
        let restored = SkillLibrary(file: file, seed: seed)
        precondition(restored.entries == [design, imported])
        precondition(restored.guidance([imported.tool]).contains(imported.instructions))
        let desk = TaskDesk()
        desk.support.skills = restored
        let workflow = folder.appendingPathComponent("skills-workflow.json")
        desk.openWorkflow(workflow)
        let node = NodeTemplate.review.make(desk, member: nil)
        desk.saveNode(node)
        desk.toggleAgentTool(design.tool, node.id, addOnly: true)
        desk.toggleAgentTool(design.tool, node.id, addOnly: true)
        let reopened = TaskDesk()
        reopened.support.skills = SkillLibrary(file: file)
        reopened.openWorkflow(workflow)
        precondition(reopened.nodes.first?.tools == [design.tool] && reopened.support.skills.contains(design.tool))
        let json = try String(contentsOf: workflow, encoding: .utf8)
        precondition(!json.contains("Самобытность") && json.contains(design.tool.rawValue))
        try restored.remove(design.id)
        precondition(restored.guidance([design.tool]).isEmpty && restored.dropped(design.tool.token) == nil)
        precondition(SkillLibrary(file: file, seed: seed).entries == [imported])
        try checkLegacyDesignSkill(folder, design, imported)
        try Data("broken".utf8).write(to: file)
        let damaged = SkillLibrary(file: file, seed: seed)
        precondition(damaged.failure != nil && (try? damaged.save(design)) == nil)
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == Data("broken".utf8))
        print("Skills passed: seed, import, update, reload, attach, delete, bad tokens and damaged library")
    }

    private static func checkLegacyDesignSkill(_ folder: URL, _ design: BoardSkill, _ other: BoardSkill) throws {
        let file = folder.appendingPathComponent("legacy-skills.json")
        let bytes = try JSONEncoder().encode([other, design])
        try bytes.write(to: file)
        let library = SkillLibrary(file: file)
        precondition(library.designReviewTool == design.tool && (try? Data(contentsOf: file)) == bytes)
        var edited = design
        edited.name = "Mobile UX"
        try library.save(edited)
        precondition(SkillLibrary(file: file).designReviewTool == design.tool)
        try library.remove(design.id)
        var ordinary = other
        ordinary.name = "Design Review"
        try library.save(ordinary)
        let restored = SkillLibrary(file: file)
        precondition(restored.designReviewTool == nil && restored.skill(design.tool) == nil)
        try restored.remove(ordinary.id)
        let replacement = BoardSkill(name: "Design Review", instructions: "Inspect layouts.")
        try restored.save(replacement)
        precondition(SkillLibrary(file: file).designReviewTool == replacement.tool && replacement.tool != design.tool)
    }

    static func run() {
        let suite = "whycode.SupportTests." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        func seedLegacy(_ board: TaskDesk, _ task: BoardTask) {
            board.support.records.append(SupportRecord(id: task.id, title: task.shownTitle, mark: task.shownMark,
                                                       node: SupportNode(id: task.id)))
            board.support.save()
        }
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try! checkSkills(folder)
        // A legacy consultation copied the worker's flower and saved no mark on its node.
        let legacyFile = folder.appendingPathComponent("legacy.json")
        let old = TaskDesk(tasks: TaskSamples.samples)
        old.restoreSupport(legacyFile)
        for task in old.tasks { seedLegacy(old, task) }
        old.support.change(old.tasks[0].id) { $0.mark = nil }
        old.support.change(old.tasks[1].id) { $0.mark = old.tasks[0].shownMark }
        old.support.records.append(SupportRecord(id: "old", title: "Restored", mark: old.tasks[0].shownMark,
                                                node: SupportNode(id: "old")))
        old.support.save()
        let migrated = TaskDesk()
        migrated.restoreSupport(legacyFile)
        let workers = migrated.tasks.map(\.shownMark)
        let nodes = migrated.support.records.compactMap { $0.node?.mark }
        precondition(workers.count == 3 && nodes.count == 3 && Set(workers + nodes).count == 6)
        precondition(migrated.support.record("old")?.mark == migrated.task("old")?.shownMark)
        let again = TaskDesk()
        again.restoreSupport(legacyFile)
        precondition(again.support.records == migrated.support.records)
        precondition(again.tasks.map(\.shownMark) == workers)
        let full = TaskDesk(tasks: (1...99).map {
            BoardTask(id: "worker-\($0)", title: "", activity: "", agent: "", phase: .working, mark: $0)
        })
        let draft = full.draft(agent: "Test")
        precondition(full.task(draft)?.shownMark == 100)
        let codex = HarnessModel(id: "test", name: "Test")
        let gemini = HarnessModel(id: "gemini-4-carbon", name: "Carbon", efforts: ["medium","high"], defaultEffort: "high")
        let infos = [HarnessInfo(kind: .codex, path: "/fake", models: [codex]),
                     HarnessInfo(kind: .antigravity, path: "/fake", models: [gemini])]
        store.set(try! JSONEncoder().encode(infos), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: store)
        // A fresh tab must never render a sample, even before its journal loads.
        precondition(TaskDesk().tasks.isEmpty && OpenTaskDesks().desk(for: nil).tasks.isEmpty)
        let sampleFile = folder.appendingPathComponent("samples.json")
        let sampleBoard = folder.appendingPathComponent("sample-board.json")
        let seed = TaskDesk()
        seed.openWorkflow(sampleBoard)
        seed.restoreSupport(sampleFile)
        for t in TaskSamples.samples {
            seedLegacy(seed, t)
            seed.tasks.append(BoardTask(id:t.id,title:t.title,activity:"New consultation",agent:"",phase:.discussing))
        }
        seed.support.change("task-171") { $0.draft = "Owner draft" }
        seed.tasks.append(BoardTask(id:"task-"+UUID().uuidString,title:TaskSamples.samples[0].title,
                                    activity:"New consultation",agent:"",phase:.discussing))
        seed.closeWorkers()
        for _ in 0..<2 {
            let loaded = TaskDesk()
            loaded.openWorkflow(sampleBoard)
            loaded.restoreSupport(sampleFile)
            precondition(loaded.task("task-170") == nil && loaded.support.record("task-170") == nil)
            precondition(loaded.tasks.count == 2 && loaded.support.node("task-171")?.draft == "Owner draft")
            precondition(loaded.tasks.last?.title == TaskSamples.samples[0].title)
        }
        let supportOnly = TaskDesk()
        supportOnly.openWorkflow(folder.appendingPathComponent("blank.json"))
        supportOnly.restoreSupport(legacyFile)
        precondition(supportOnly.tasks.map(\.id) == ["old"])
        print("Demo migration passed: blank tabs, old Support, dual persistence, reopen, draft and matching real title")
        let saved = folder.appendingPathComponent("workflow.json")
        let board = TaskDesk()
        board.runs.folder = folder
        board.openWorkflow(saved)
        precondition(board.tasks.isEmpty)
        board.deliver(.create(title: "One", request: "Fix"), agent: "Test")
        board.deliver(.create(title: "Two", request: "Explain"), agent: "Test")
        let one = board.tasks[0].id, two = board.tasks[1].id
        precondition(board.tasks[0].readyToStart && !board.canFinish(board.tasks[0]))
        board.taskOrder = [one,two]
        board.tasks.swapAt(0,1)
        board.deliver(.update(number: 1,activity: "Updated"))
        precondition(board.tasks[1].activity == "Updated")
        board.tasks[1].chat[0].answer = "Changed file"
        let retired = try! JSONDecoder().decode([BoardTool].self, from: Data(#"["Git changes","Code review","Research","Test plan"]"#.utf8))
        var context: String?
        _ = SupportRunner.context(retired, query: "Check", folder: folder) { context = $0 }
        precondition(context == "")
        let skill = BoardSkill(name: "Layout", instructions: "Inspect narrow windows.")
        board.support.skills = SkillLibrary(file: folder.appendingPathComponent("skills.json"))
        try! board.support.skills.save(skill)
        let check = WorkflowNode(id: "qa", mark: 0, name: "QA", instruction: "Test it", member: SupportMember(.codex,codex), tools: retired + [skill.tool])
        board.saveNode(check)
        precondition(board.connect(check.token, to: one) && board.connect(check.token, to: two))
        precondition(board.nodes[0].links.count == 2 && !board.canFinish(board.tasks[1]))
        var completions: [SupportBook.Completion] = []
        board.support.runMember = { _, prompt, done in
            precondition(prompt.contains("Changed file") && prompt.contains("Test it"))
            precondition(prompt.contains(skill.instructions) && prompt.contains("APPROVED or CHANGES"))
            completions.append(done)
            return {}
        }
        func flush() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        func review(_ answer: String) {
            board.runNode("qa", task: one, harnesses: harnesses)
            board.runNode("qa", task: one, harnesses: harnesses)
            flush()
            precondition(board.activeCallers(for: board.nodes[0]).map(\.id) == [one])
            completions.last!(.success(answer))
            flush()
            precondition(board.activeCallers(for: board.nodes[0]).isEmpty)
        }
        review("APPROVED with reservations")
        precondition(completions.count == 1 && !board.canFinish(board.tasks[1]))
        review("CHANGES\nMissing test")
        board.completeTask(one)
        precondition(board.task(one) != nil)
        review("APPROVED\nTest passed")
        precondition(board.canFinish(board.tasks[1]))
        board.tasks[1].chat.append(.init(request:"Again",answer:"Changed file"))
        precondition(!board.canFinish(board.tasks[1]))
        board.runNode("qa",task:one,harnesses:harnesses)
        flush()
        board.stopNode(board.nodes[0].results[one]!.id)
        precondition(board.activeCallers(for: board.nodes[0]).isEmpty)
        completions.last!(.success("APPROVED"))
        flush()
        precondition(!board.canFinish(board.tasks[1]) && board.nodes[0].results[one]?.status == .stopped)
        review("APPROVED")
        let pending = board.draft(agent: "Test")
        board.binding(pending)!.wrappedValue.draft = "Continue later"
        let report = Handoff(goal:"Inspect",done:["Read"],checks:[.init(criterion:"Test",result:"OK")],
                             scenario:["See result"],artifacts:[])
        board.tasks[0].chat[0].answer = report.summary
        board.tasks[0].chat[0].flow = .handoff(report)
        board.showAcceptance(board.tasks[0])
        board.tasks[0].handoffOrigin = CGPoint(x: 1130, y: -225)
        board.closeWorkers()
        let next = TaskDesk()
        next.support.skills = SkillLibrary(file: folder.appendingPathComponent("skills.json"))
        next.openWorkflow(saved)
        next.restoreSupport(folder.appendingPathComponent("done.json"))
        precondition(next.nodes[0].tools == check.tools && next.nodes[0].instruction == check.instruction)
        precondition(next.tasks[0].handoffOrigin == CGPoint(x: 1130, y: -225) && next.handoffPages == [two])
        precondition(next.pending?.draft == "Continue later" && next.tasks.count == 2 && next.canFinish(next.tasks[1]))
        next.completeTask(one)
        precondition(next.nodes[0].links == [two] && next.support.done[0].transcript?.count == 2 && next.support.done[0].reviews?.count == 1)
        store.set("antigravity", forKey:"task." + two + ".harness")
        store.set(gemini.id, forKey:"task." + two + ".model")
        precondition(TaskDesk.workerChoice(two,harnesses,store)?.harness == .antigravity)
        let damaged = folder.appendingPathComponent("broken.json")
        try! Data("broken".utf8).write(to: damaged)
        let recovery = TaskDesk()
        recovery.openWorkflow(damaged)
        recovery.flushWorkflow()
        precondition(recovery.saveError != nil && (try! Data(contentsOf: damaged)) == Data("broken".utf8))
        print("Workflow passed: durable tasks, stable signals, reusable nodes, cancellation, approval, Done, damaged file")
        let book = next.support, key = two
        precondition(BoardTool.available == [.recall] && BoardTool.dropped("run shell") == nil)
        for tool in retired {
            precondition(BoardTool.dropped(tool.token) == nil)
            book.toggle(tool, on: key)
        }
        precondition(book.tools[key] == nil)
        book.tools[key] = retired
        for tool in BoardTool.available {
            precondition(BoardTool.dropped(tool.token) == tool)
            book.toggle(tool, on: key, addOnly: true)
            book.toggle(tool, on: key, addOnly: true)
            precondition(book.activeTools(for: key) == [tool])
            book.toggle(tool, on: key)
        }
        precondition(book.tools[key] == retired && book.activeTools(for: key).isEmpty)
        book.toggle(.recall, on: "explorer")
        precondition(book.tools["explorer"] == [])
    }
}
