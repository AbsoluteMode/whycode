import SwiftUI
import PDFKit

// Events sent straight to a test window bypass the application event loop.
@MainActor private final class BoardTestApplication: NSApplication {
    var simulatedEvent: NSEvent?
    override var currentEvent: NSEvent? { simulatedEvent ?? super.currentEvent }

    func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, to window: NSWindow) {
        let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        simulatedEvent = event
        window.sendEvent(event)
        simulatedEvent = nil
    }
}

@Observable private final class DraftStore {
    var drafts: [URL: BoardDraft] = [:]
}

@main
struct BoardTests {
    // Older test scripts export these settings in uppercase.
    static func setting(_ name: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        return environment[name] ?? environment[name.uppercased()]
    }

    @MainActor static func testAdaptiveDiscussion(in folder: URL) throws {
        let suite = "whycode.Adaptive." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "test", name: "Test")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [model], checked: Date())
        prefs.set(try JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: prefs) { $0 == .codex ? info : HarnessInfo(kind: $0, checked: Date()) }
        let canvas = CanvasStore(), desk = TaskDesk()
        canvas.open(folder)
        desk.runs.folder = folder
        let board = CanvasSpace(title: "Question", discussion: CanvasDiscussion(member: SupportMember(.codex, model)))
        canvas.add(board)
        let id = board.id
        var prompt = ""
        var reply: SupportBook.Completion?
        desk.support.runMember = { _, input, callback in prompt = input; reply = callback; return {} }
        func ask(_ request: String, files: [URL] = []) {
            canvas.updateDiscussion(id) { $0.draft = request; $0.attach(files) }
            canvas.ask(id, desk: desk, harnesses: harnesses)
            precondition(reply != nil && prompt.contains(request))
        }
        func receive(_ answer: String, failure: Bool = false) {
            reply!(.success(answer))
            reply = nil
            let deadline = Date().addingTimeInterval(2)
            while canvas.collaboration.busy[id] != nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(canvas.collaboration.busy[id] == nil)
            precondition((canvas.space(id)?.discussion?.messages.last?.agentFailed == true) == failure)
        }
        func live() -> CanvasSpace { canvas.space(id)! }
        ask("Какой промпт у оркестратора?")
        precondition(prompt.contains("answer in chat") && !prompt.contains("draw a map of up to"))
        receive(#"{"title":"Промпт","answer":"Сохранённый текст недоступен. Открой Edit agent и найди Prompt."}"#)
        precondition(live().blocks.isEmpty && live().title == "Промпт")
        let prose = String(repeating: "Одно объяснение. Сохрани этот абзац целиком. ", count: 16)
        ask("Объясни словами")
        receive(prose)
        precondition(live().blocks.isEmpty && live().discussion?.originals?[1] == prose.trimmingCharacters(in: .whitespaces))
        ask("Запиши это на доске")
        receive(#"{"answer":"Вот пример.","changes":[{"id":"note","title":"Объяснение","text":"\#(prose)"}]}"#)
        precondition(live().blocks.count == 1 && live().blocks[0].text == prose && live().marks == nil)
        let note = live().blocks[0]
        canvas.collaboration.select([note.id], on: id)
        ask("Добавь рядом инструкцию")
        receive(#"{"answer":"Три шага.","changes":[{"id":"how","title":"Запуск","layout":"steps","text":"1. Открой проект\n2. Введи задачу\n3. Проверь результат"}]}"#)
        precondition(live().blocks.count == 2 && live().marks == nil)
        let steps = live().blocks[1]
        canvas.collaboration.select([steps.id], on: id)
        canvas.collaboration.selectedRow = 2
        canvas.collaboration.point(at: steps.id, on: id)
        ask("Уточни только этот шаг")
        precondition(prompt.contains("(1-based): 2"))
        receive(#"{"answer":"Добавил действие.","changes":[{"id":"\#(steps.id)","title":"Запуск","replacing":"Введи задачу","text":"Нажми New task"}]}"#)
        precondition(live().blocks[1].text == "1. Открой проект\n2. Нажми New task\n3. Проверь результат")
        precondition(live().blocks[0].frame == note.frame && live().blocks[0].text == note.text)
        precondition(canvas.collaboration.selectedRow == nil)
        let doc = DiscussionDocument(title: "План", text: String(repeating: "Очередь ", count: 1600) + "\nКонец")!
        precondition(doc.preview.pageCount > 1 && doc.preview.string?.contains("Конец") == true)
        let pdf = folder.appendingPathComponent("Личный план.pdf")
        try doc.data.write(to: pdf)
        ask("Дай вторую страницу", files: [pdf])
        let ref = "@asset/\(live().discussion!.fileIDs![pdf]!)/Личный_план.pdf#page=2"
        precondition(prompt.contains(String(ref.prefix(45))))
        receive(#"{"answer":"Страница 2.","changes":[{"id":"\#(steps.id)","title":"План","text":"Прочти этот раздел.","layout":"text","file":"\#(ref)"}]}"#)
        let shared = canvas.context(for: [live()]).context
        precondition(!shared.contains("@asset/") && !shared.contains(pdf.path))
        precondition(live().blocks[1].discussionLayout == nil && live().blocks[1].discussionFile == ref)
        let reopened = CanvasStore()
        canvas.flush()
        reopened.open(folder)
        let assets = reopened.space(id)!.discussion!.assetURLs
        precondition(DiscussionSource.resolve(ref, in: nil, assets: assets) == pdf)
        precondition(DiscussionSource.resolve(ref, in: folder) == nil)
        precondition(DiscussionMedia("a.png#rect=0.1,0.2,0.4,0.3")?.rect?.width == 0.4)
        precondition(DiscussionMedia("a.mov#t=1.5")?.seconds == 1.5)
        for invalid in ["a.mp4#t=-1", "b.pdf#page=0", "b.pdf#t=2", "a.png#rect=0,0.6,1,1", "../b.pdf"] {
            precondition(DiscussionMedia(invalid) == nil)
        }
        ask("Убери файл и покажи два варианта")
        receive(###"{"answer":"Варианты.","changes":[{"id":"\###(steps.id)","layout":"demo","file":"","title":"Состояния","text":"## До\nБыло\n## После\nСтало"}]}"###)
        let demo = live().blocks[1]
        precondition(demo.discussionFile == nil && DiscussionDemo(demo.text, layout: demo.discussionLayout)?.variants.count == 2)
        ask("Свяжи эти блоки")
        receive(#"{"answer":"Ссылка.","arrows":[{"from":"\#(note.id)","to":"\#(steps.id)"}]}"#)
        let edge = live().marks!.first!
        ask("Убери стрелку")
        receive(#"{"answer":"Без стрелки.","unlink":["\#(edge.id)"]}"#)
        precondition(live().marks!.isEmpty)
        canvas.undo()
        precondition(live().marks == [edge])
        ask("Убери первый блок")
        precondition(prompt.contains("Какой промпт у оркестратора?"))
        receive(#"{"answer":"Оставил пример.","remove":["\#(note.id)"]}"#)
        precondition(live().blocks.map(\.id) == [steps.id] && live().marks!.isEmpty)
        canvas.undo()
        precondition(live().blocks.count == 2 && live().marks == [edge])
        ask("Покажи пример из проекта")
        receive(#"{"answer":"Вот пример.","changes":[{"id":"sample","title":"Пример","text":"Описание","file":"missing.png"}]}"#)
        precondition(live().blocks.last?.discussionFile == nil && live().blocks.last?.text == "Описание")
        precondition(live().discussion?.messages.last?.answer == "Файл недоступен. Вот пример.")
        canvas.undo()
        ask("Замени объяснение")
        canvas.updateText("Моя правка", space: id, block: note.id)
        receive(#"{"remove":["\#(note.id)"],"changes":[{"id":"new","title":"Новый","text":"Чужой текст"}]}"#, failure: true)
        precondition(live().blocks[0].text == "Моя правка" && live().blocks.count == 2)
        ask("Убери пояснение")
        receive(#"{"remove":["\#(note.id)"]}"#, failure: true)
        precondition(live().blocks.count == 2 && live().marks == [edge])
        print("Adaptive discussion passed: text, rows, local edits, private media, PDF, demo, links, removal, history and conflicts")
    }

    @MainActor static func testBuildNode(_ harnesses: Harnesses) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                                      base: String(repeating: "a", count: 40), number: 42, head: String(repeating: "b", count: 40))
        let sha = String(repeating: "c", count: 40)
        var task = BoardTask(id: "build-test", title: "Перенос строки в редакторе", activity: "", agent: "", phase: .needsYou)
        task.workspace = workspace
        task.ask("Fix Return")
        task.receiveWorker(0, final: #"{"goal":"Fix Return","done":["Fixed"],"checks":[{"criterion":"Editor","result":"Passed"}],"scenario":["Press Return"],"artifacts":[],"actions":["merge"],"reason":"Small fix"}"#, fallback: "")
        let desk = TaskDesk(tasks: [task])
        desk.runs.folder = root
        var builds = [AppBuild]()
        desk.enqueueBuild = { builds.append($0) }
        precondition(desk.buildHandoffs.map(\.id) == [task.id] && desk.nodes.isEmpty)
        precondition(HandoffPlan(task, desk: desk, harnesses: harnesses).actions == [.merge])
        let tasks = CGRect(x: 18, y: 30, width: 400, height: 360)
        var layout = NodeLayout(workers: tasks, nodes: [], held: [:], zoom: 1)
        let board = tasks.offsetBy(dx: 0, dy: 400)
        layout.placeBuild(near: tasks, origin: nil, held: .zero, zoom: 1, avoiding: [board])
        let frame = layout.rects[TaskDesk.buildID]!
        precondition(layout.bounds.contains(frame) && !frame.intersects(tasks) && !frame.intersects(board))
        precondition(!desk.canWire(from: task.id, to: TaskDesk.buildID))
        precondition(!desk.canWire(from: TaskDesk.buildID, to: TaskDesk.tasksPortID))
        var other = task
        other.workspace = TaskWorkspace(key: UUID(), repository: "test/repo", target: "main",
                                        base: workspace.base, number: 17, head: workspace.head)
        precondition(other.completionAction == .merge)
        precondition(TaskDesk(tasks: [other]).buildHandoffs.isEmpty)
        other.workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                                        base: workspace.base, head: workspace.base)
        precondition(other.completionAction == .finish && TaskDesk(tasks: [other]).buildHandoffs.isEmpty)
        // Only the owner can start the action. An existing required Review still gates it.
        desk.gitCommand = { _, _, _ in throw TaskGit.Failure("Rejected") }
        desk.nodes = [WorkflowNode(id: "review", mark: 2, links: [task.id])]
        desk.showAcceptance(task)
        desk.acceptHandoff(task.id, reduced: true)
        precondition(desk.handoffPages == [task.id])
        precondition(desk.gitJobs.isEmpty && desk.buildFocus == nil && builds.isEmpty)
        desk.nodes = []
        func waitForMerge() {
            let end = Date().addingTimeInterval(4)
            while !desk.gitJobs.isEmpty && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(desk.gitJobs.isEmpty)
        }
        desk.acceptHandoff(task.id, reduced: true)
        precondition(desk.merging(task.id) && desk.buildFocus == task.id && desk.handoffPages.isEmpty)
        desk.showAcceptance(task)
        desk.acceptHandoff(task.id, reduced: true)
        precondition(desk.handoffPages == [task.id])
        let waiting = TaskDesk(tasks: [task])
        waiting.runs.folder = root
        waiting.mergeQueue = desk.mergeQueue
        waiting.handoffPages = ["neighbor", task.id]
        waiting.gitCommand = { _,_,_ in fatalError("A waiting PR must not start Git") }
        waiting.acceptHandoff(task.id, reduced: true)
        precondition(waiting.waitingForMerge(task.id) != nil && waiting.handoffPages == ["neighbor"])
        precondition(waiting.buildFocus == task.id && waiting.task(task.id)?.handoff == task.handoff)
        waiting.showAcceptance(task)
        waiting.acceptHandoff(task.id, reduced: true)
        precondition(waiting.handoffPages == ["neighbor", task.id])
        desk.mergeQueue.withdraw(waiting)
        precondition(desk.activeWork().first?.sender.id == task.id && desk.activeWork().first?.target == TaskDesk.buildID)
        waitForMerge()
        precondition(desk.activeWork().isEmpty && desk.traffic.trips.isEmpty)
        precondition(desk.task(task.id)?.gitFailure != nil && builds.isEmpty)
        let conflict = "Not merged · " + TaskGit.Issue.conflict.rawValue
        desk.tasks[0].gitFailure = conflict
        desk.nodes = [WorkflowNode(id: "review", mark: 2, links: [task.id],
                       results: [task.id: .init(id: UUID(), revision: task.chat.count, status: .changes)])]
        precondition(desk.mergeBlocker(task)?.contains("Needs work") == true && !desk.canFinish(task))
        precondition(SavedTask(desk.tasks[0]).restore(0).gitFailure == conflict)
        if BoardTests.setting("whycode_build_png") == "1" {
            let failed = desk.tasks[0]
            let done = TaskDesk()
            done.support.records = [SupportRecord(id: task.id, title: task.title, mark: task.shownMark, completed: Date())]
            let caller = ExplorerCaller(id: task.id, name: task.title, mark: task.shownMark)
            let preview = VStack(spacing: 16) {
                HStack(spacing: 16) {
                    BuildNode(desk: desk, status: .init(phase: .idle), review: { _ in }, retry: {})
                    BuildNode(desk: done, status: .init(phase: .installing, title: task.title, number: 42, caller: caller),
                              review: { _ in }, retry: {})
                    BuildNode(desk: done, status: .init(phase: .failed, title: task.title, number: 42, failedStep: .building, caller: caller),
                              review: { _ in }, retry: {})
                }
                TaskHandoffView(desk: desk, task: failed, harnesses: harnesses,
                                attachments: [], saveBoard: { true })
            }.padding(20).frame(width: 880).background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: preview)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/merge-build.png"))
        }
        desk.nodes = []
        desk.gitCommand = { command, args, _ in
            if command == "git" && args.first == "remote" { return "https://github.com/" + workspace.repository + ".git" }
            precondition(command == "gh" && args.prefix(2) == ["pr", "view"])
            let data = try JSONSerialization.data(withJSONObject: [
                "headRefOid":workspace.head!, "headRefName":workspace.branch, "baseRefName":"main",
                "state":"MERGED", "isDraft":false, "number":42, "isCrossRepository":false, "mergeCommit":["oid":sha]
            ])
            return String(decoding: data, as: UTF8.self)
        }
        desk.acceptHandoff(task.id, reduced: true)
        desk.acceptHandoff(task.id, reduced: true)
        waitForMerge()
        precondition(builds == [AppBuild(project: root, merge: sha, taskTitle: task.title, number: 42, caller: ExplorerCaller(id: task.id, name: task.shownTitle, mark: task.shownMark))])
        precondition(desk.tasks.isEmpty && desk.support.done.count == 1 && desk.nodes.isEmpty)
        try testDisplacement(harnesses, task: task)
        print("Build node passed: scope, review gate, rejected merge, single delivery and Done")
    }

    @MainActor static func testDisplacement(_ h: Harnesses, task: BoardTask) throws {
        let suite = "whycode.Separation." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let root = URL(fileURLWithPath: "/tmp/" + suite)
        let build = "build." + root.path, workers = "tasks." + root.path
        let viewport = CGRect(x: 0, y: 0, width: 1500, height: 1100)
        let grown = CGRect(origin: CGPoint(x: 547, y: 239), size: TaskDesk.block(tasks: 4))
        let hidden = CGRect(origin: CGPoint(x: 745, y: 779), size: BuildNode.size)
        let frames = [TaskDesk.tasksPortID: grown, TaskDesk.buildID: hidden]
        let moves = NodeLayout.displacements(frames, keeping: TaskDesk.tasksPortID, avoiding: [], viewport: viewport)
        precondition(moves.count == 1 && moves[TaskDesk.buildID] == CGPoint(x: 745, y: grown.maxY + 24))
        let board = CGRect(origin: moves[TaskDesk.buildID]!, size: hidden.size)
        let multiple = frames.merging(["check": hidden.offsetBy(dx: 260, dy: 0)]) { $1 }
        let relocated = NodeLayout.displacements(multiple, keeping: TaskDesk.tasksPortID, avoiding: [board], viewport: viewport)
        precondition(relocated.count == 2)
        var settled = multiple
        for (id, point) in relocated {
            settled[id]?.origin = point
            precondition(!settled[id]!.intersects(board))
        }
        precondition(NodeLayout.displacements(settled, keeping: "check", avoiding: [board], viewport: viewport).isEmpty)
        let reverse = NodeLayout.displacements(frames, keeping: TaskDesk.buildID, avoiding: [], viewport: viewport)
        precondition(reverse.count == 1 && reverse[TaskDesk.tasksPortID] != nil)

        // Exercise real saves, task growth and a drop in a private SwiftUI window.
        prefs.set(420.0, forKey: workers + ".x")
        prefs.set(40.0, forKey: workers + ".y")
        prefs.set(470.0, forKey: build + ".x")
        prefs.set(450.0, forKey: build + ".y")
        prefs.set(0.7, forKey: ProjectBoard.zoomKey(root))
        let desk = TaskDesk(tasks: [task])
        desk.nodes = [NodeTemplate.orchestrator.make(desk, member: nil), NodeTemplate.explorer.make(desk, member: nil)]
        desk.nodes[0].origin = CGPoint(x: 40, y: 40)
        desk.nodes[1].origin = CGPoint(x: 40, y: 260)
        var view = ProjectBoard(project: root, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                harnesses: h, limits: WeeklyLimits { _, _ in [] })
        view.keeps = false
        let host = NSHostingView(rootView: view.defaultAppStorage(prefs))
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1140, height: 750),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ interval: Double) { RunLoop.main.run(until: Date().addingTimeInterval(interval)) }
        func image(_ name: String) throws {
            guard BoardTests.setting("whycode_build_png") == "1" else { return }
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/placement-" + name + ".png"))
        }
        flush(0.3)
        precondition(prefs.double(forKey: build + ".y") == 450)
        try image("before")
        desk.tasks.append(contentsOf: TaskSamples.samples.prefix(2))
        flush(0.12)
        try image("moving")
        flush(0.45)
        precondition(prefs.double(forKey: build + ".y") == 734 && prefs.double(forKey: workers + ".y") == 40)
        try image("after")
        let app = NSApp as! BoardTestApplication
        let initial = desk.nodes[1].origin
        app.send(.leftMouseDown, 110, 150, to: window)
        app.send(.leftMouseDragged, 110, 297, to: window)
        flush(0.1)
        precondition(desk.nodes[1].origin == initial)
        app.send(.leftMouseUp, 110, 297, to: window)
        flush(0.48)
        precondition(desk.nodes[0].origin == CGPoint(x: 40, y: 250) && desk.nodes[1].origin != initial)
        let final = NodeLayout(workers: .null, nodes: desk.nodes, held: [:], zoom: 1)
        precondition(!final.rects[desk.nodes[0].id]!.intersects(final.rects[desk.nodes[1].id]!))
        try image("drop")
        let blocked = DispatchSemaphore(value: 0)
        desk.gitCommand = { _,_,_ in
            _ = blocked.wait(timeout: .now()+5)
            throw TaskGit.Failure(.access)
        }
        for index in 1...2 {
            desk.tasks[index].workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                base: task.workspace!.base, number: 42 + index, head: task.workspace!.head)
            desk.tasks[index].chat = task.chat
        }
        for current in desk.tasks { desk.acceptHandoff(current.id, reduced: true, harnesses: h) }
        flush(0.3)
        precondition(desk.mergeQueue.waiting.count == 2 && desk.gitJobs.count == 1)
        try image("queue")
        for _ in 0...2 { blocked.signal() }
        let end = Date().addingTimeInterval(4)
        while desk.mergeQueue.current != nil && Date() < end { flush(0.02) }
        precondition(desk.mergeQueue.current == nil)
        print("Node displacement passed: saved Build, task growth, multiple overlaps, boards, zoomed drag and release")
    }

    @MainActor static func testWires() {
        let lead = CGRect(x: 20, y: 12, width: 240, height: 176)
        let task = CGRect(x: 300, y: 57, width: 338, height: 298)
        let neighbor = task.offsetBy(dx: 350, dy: 0)
        let group = CGRect(x: 284, y: 12, width: 720, height: 360)
        let walls = [lead, task, neighbor]
        func ports(_ id: String, _ rect: CGRect) -> [WirePort] {
            WireSide.allCases.map { WirePort(node: id, name: id, mark: 11, frame: rect, side: $0, ink: .teal) }
        }
        let a = ports("A", lead), b = ports("B", task), c = ports("C", neighbor)
        let tasks = ports(TaskDesk.tasksPortID, group)
        let right = a.first { $0.side == .right }!, left = b.first { $0.side == .left }!
        for zoom: CGFloat in [0.25, 0.5, 1, 1.5] {
            let camera = CanvasCamera(pan: CGSize(width: 84, height: -30), zoom: zoom)
            let map = WireGeometry(camera: camera, walls: walls, ports: tasks + a + b + c)
            let page = CGRect(x: 1030, y: 768, width: 720, height: 62)
            let trace = HandoffTrace.Geometry(worker: task, page: page, obstacles: [lead, neighbor])!
            let socket = b.first { $0.side == .bottom }!
            precondition(map.screen(trace.source) == map.screen(socket.center))
            precondition(map.target(at: map.screen(trace.source), excluding: right.node)?.id == socket.id)
            precondition(map.target(at: map.screen(right.center), excluding: right.node) == nil)
            for dot in tasks + b + c {
                let p = map.screen(dot.center)
                precondition(map.target(at: p, excluding: right.node)?.id == dot.id)
                // Each point keeps its own centre even in the 12 pt worker channel.
                let radius = max(8, min(13, 14 * zoom))
                let area = map.hitArea(dot).offsetBy(dx: p.x - radius, dy: p.y - radius)
                precondition(area.contains(p))
                precondition(!map.ports.contains { $0.id != dot.id && area.contains(map.screen($0.center)) })
            }
            let target = map.target(at: map.screen(CGPoint(x: task.midX, y: task.minY + 36)), excluding: "A")
            precondition(target?.node == "B" && target?.side == .top)
            let title = map.target(at: map.screen(CGPoint(x: group.minX + 30, y: group.minY + 20)), excluding: "A")
            precondition(title?.group == true)
            let direct = map.route(right, left)!
            precondition(direct.start == right.center && direct.end == left.center)
            let hit = map.hitPath(direct)
            precondition(hit.contains(map.screen(direct.point(0.5))))
            precondition(!hit.contains(map.screen(CGPoint(x: lead.maxX - 1, y: lead.midY))))
            precondition(!hit.contains(map.screen(CGPoint(x: lead.maxX + 20, y: task.maxY))))
            for start in a {
                for finish in tasks + c {
                    let wire = NodeWire(from: start.node, to: finish.node, both: false,
                                        fromSide: start.side, toSide: finish.side)
                    let ends = map.endpoints(wire)!
                    precondition(ends.0.id == start.id && ends.1.id == finish.id)
                    let route = map.route(start, finish)!
                    precondition(route.start == start.center && route.end == finish.center)
                    for i in 1..<300 {
                        let point = route.point(CGFloat(i) / 300)
                        precondition(!walls.contains { $0.contains(point) })
                        if finish.group { precondition(!group.contains(point)) }
                    }
                }
            }
        }
        // A 54 pt vertical channel supports a short S even for a large lateral offset.
        let upper = CGRect(x: 82, y: 92, width: 240, height: 176)
        let lower = CGRect(x: 292, y: 322, width: 370, height: 360)
        let bottom = ports("A", upper).first { $0.side == .bottom }!
        let top = ports(TaskDesk.tasksPortID, lower).first { $0.side == .top }!
        let flat = WireGeometry(camera: CanvasCamera(pan: .zero, zoom: 1), walls: [upper], ports: [bottom, top])
        let shallow = flat.route(bottom, top)!
        precondition(shallow.direct && shallow.path.boundingRect == CGRect(x: 202, y: 268, width: 275, height: 54))
        // Explorer's left dot already receives a horizontal link. Dragging it
        // down and right must turn clear of the lower left corner, not hug it.
        let explorer = CGRect(x: 612, y: 92, width: 240, height: 148)
        let start = ports("Explorer", explorer).first { $0.side == .left }!
        let map = WireGeometry(camera: CanvasCamera(pan: .zero, zoom: 1), walls: [explorer], ports: [start])
        for x: CGFloat in [891, 1050] {
            let cursor = CGPoint(x: x, y: 272)
            let route = map.preview(start, to: cursor, lane: 1)!
            precondition(route.start == start.center && route.end == cursor)
            precondition(route.point(0.01).x < explorer.minX - 2 && abs(route.point(0.01).y - explorer.midY) < 1)
            precondition(route.path.boundingRect.minX <= explorer.minX - 30)
            let corner = CGPoint(x: explorer.minX, y: explorer.maxY)
            for i in 1..<500 {
                let p = route.point(CGFloat(i) / 500)
                precondition(hypot(p.x - corner.x, p.y - corner.y) > 24)
            }
        }
        let badge = CGPoint(x: 467, y: 152)
        let panel = WireGeometry.editor(at: badge, in: CGSize(width: 1290, height: 904),
                                        names: ["Orchestrator", "Explorer"], avoiding: [CGPoint(x: 322, y: 180)])
        precondition(panel.maxY < badge.y && (410...481).contains(panel.width))
        for size in [CGSize(width: 320, height: 166), CGSize(width: 1440, height: 900)] {
            let viewport = CGRect(origin: .zero, size: size)
            for point in [CGPoint.zero, CGPoint(x: -200, y: size.height), CGPoint(x: 1440, y: 900)] {
                precondition(viewport.contains(WireGeometry.editor(at: point, in: size)))
            }
        }
    }

    @MainActor static func testWireRemoval(in folder: URL, prefs: UserDefaults, quiet: Harnesses) {
        let file = folder.appendingPathComponent("workflow.json")
        let graph = TaskDesk()
        graph.openWorkflow(file)
        graph.tasks = [TaskSamples.samples[0]]
        var lead = NodeTemplate.orchestrator.make(graph, member: nil)
        lead.mark = 15
        lead.origin = CGPoint(x: 12, y: 30)
        graph.nodes.append(lead)
        var peer = NodeTemplate.explorer.make(graph, member: nil)
        peer.mark = 5
        peer.origin = CGPoint(x: 614, y: 30 + (lead.cardSize.height - peer.cardSize.height) / 2)
        graph.nodes.append(peer)
        precondition(graph.setWire(from: lead.id, to: graph.tasks[0].id, both: true, fromSide: .bottom, toSide: .top))
        let remaining = graph.wires
        precondition(graph.setWire(from: lead.id, to: peer.id, both: false, fromSide: .right, toSide: .left))
        prefs.set(245.0, forKey: "tasks." + folder.path + ".y")
        var board = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: graph,
                                 harnesses: quiet, limits: WeeklyLimits { _, _ in [] })
        board.keeps = false
        let frame = CGRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: board.defaultAppStorage(prefs))
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        func click(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                (NSApp as! BoardTestApplication).send(type, x, y, to: window)
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            }
        }

        // Both links start on the same card. Click the second line, then its unlink button.
        let a = graph.frames[lead.id]!, b = graph.frames[peer.id]!
        let center = CGPoint(x: (a.maxX + b.minX) / 2, y: a.midY)
        let point = CGPoint(x: center.x + 24, y: center.y + 12)
        let app = NSApp as! BoardTestApplication
        app.send(.leftMouseDown, center.x, center.y, to: window)
        app.send(.leftMouseDragged, point.x, point.y, to: window)
        app.send(.leftMouseUp, point.x, point.y, to: window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(graph.frames[lead.id] == a.offsetBy(dx: 24, dy: 12) &&
                     graph.frames[peer.id] == b.offsetBy(dx: 24, dy: 12), "Dragging the wire must pan the board")
        let panel = WireGeometry.editor(at: point, in: frame.size, names: [lead.name, peer.name])
        click(point.x, point.y)
        precondition(graph.wires.count == 2)
        if BoardTests.setting("whycode_link_png") == "1", let host = window.contentView {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let rect = panel.insetBy(dx: -150, dy: -75).intersection(host.bounds)
            let image = host.bitmapImageRepForCachingDisplay(in: rect)!
            host.cacheDisplay(in: rect, to: image)
            try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/unlink.png"))
        }
        click(panel.maxX - 27, panel.midY)
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        for state in [graph, reopened] {
            precondition(state.saveError == nil && state.wires == remaining)
            precondition(state.nodes == [lead, peer] && state.tasks.map(\.id) == [TaskSamples.samples[0].id])
        }
        print("Wire removal passed: only the selected link disappeared, all cards and the other link survived reload")
    }

    @MainActor static func testCanvasEditing(in folder: URL) {
        func expect(_ command: NoteLists.Command, _ before: String, _ after: String?) {
            let caret = (before as NSString).range(of: "|").location
            let raw = before.replacingOccurrences(of: "|", with: "")
            let value = NoteLists.edit(raw, selection: NSRange(location: caret, length: 0), command: command).map { edit in
                let result = (raw as NSString).replacingCharacters(in: edit.range, with: edit.text)
                return (result as NSString).replacingCharacters(in: edit.selection, with: "|")
            }
            precondition(value == after, "List edit: \(before) → \(String(describing: value))")
        }
        expect(.enter, "1. Один|", "1. Один\n2. |")
        expect(.enter, "1. Первый\n2. |", "1. Первый\n|")
        expect(.enter, "  9) 🪐|", "  9) 🪐\n  10) |")
        expect(.enter, "1. 👩‍💻|X\n2. Y\n3. Z\n7. custom", "1. 👩‍💻\n2. |X\n3. Y\n4. Z\n7. custom")
        expect(.enter, "- Task|", "- Task\n- |")
        expect(.enter, "* [X] Done|", "* [X] Done\n* [ ] |")
        expect(.enter, "+ [ ] |", "|")
        expect(.enter, "> Quote|", "> Quote\n> |")
        expect(.enter, "# Header|", nil)
        expect(.enter, "```swift\n1. Code|\n```", nil)
        expect(.enter, "   ~~~\n- Code|", nil)
        expect(.enter, "3.14|", nil)
        expect(.backspace, "- [ ] |Todo", "|Todo")
        expect(.indent, "- Заметка|", "  - Заметка|")
        expect(.outdent, "  - Заметка|", "- Заметка|")

        let store = CanvasStore()
        store.open(folder)
        let workflow = CGRect(x: 0, y: 0, width: 1100, height: 520)
        store.obstacles = [workflow]
        store.create(nil, workflow: workflow, pages: [])
        let group = store.spaces[0].id
        for _ in 0..<2 {
            store.insert(CanvasBlock(title: "Note", frame: CGRect(x: 0, y: 0, width: 400, height: 280)), into: group)
        }
        precondition(!store.spaces[0].bounds.intersects(workflow))
        store.editing = nil

        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        paste.setString("normal text", forType: .string)
        precondition(!store.pasteImage(from: paste, into: group))
        paste.clearContents()
        let example = CanvasExamples.space(index: 1).blocks[0]
        paste.setData(example.imageData!, forType: .png)
        precondition(store.pasteImage(from: paste, into: group))
        let image = store.spaces[0].blocks.last!
        precondition(image.isImage && image.imageData == nil)
        let frame = image.pictureFrame(size: CGSize(width: 4, height: 1))
        precondition(frame.minY > image.frame.minY + 38)
        let mark = CanvasMark(tool: .arrow, ink: .red, width: 0.006,
                              points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)])
        let arrow = mark.mapped(to: frame)
        precondition(arrow.hit(CGPoint(x: frame.midX, y: frame.midY), padding: 3))
        precondition(!arrow.hit(CGPoint(x: frame.maxX, y: frame.minY), padding: 3))
        let point = arrow.relative(to: frame).points[0]
        precondition(abs(point.x - 0.25) < 0.0001 && abs(point.y - 0.25) < 0.0001)
        store.draw(on: group)
        store.setMark(mark, on: group, image: image.id)
        store.selected = mark.id
        store.changeSelected()
        precondition(store.spaces[0].blocks.last?.marks?.isEmpty == true)
        store.undo()
        precondition(store.spaces[0].blocks.last?.marks == [mark])
        store.undo(redo: true)
        precondition(store.spaces[0].blocks.last?.marks?.isEmpty == true)
        store.undo()
        store.remove(group, block: image.id)
        store.undo()
        store.change(group, image.id) { $0.frame.size.width *= 2 }
        let line = CanvasMark(tool: .pen, ink: .blue, width: 4, points: [CGPoint(x: -99, y: 6)])
        store.setMark(line, on: group, image: nil)
        precondition(store.spaces[0].content.minX <= -99)
        store.flush()
        let reopened = CanvasStore()
        reopened.open(folder)
        precondition(!reopened.readOnly && reopened.spaces[0].marks == [line])
        let photo = reopened.spaces[0].blocks.last!
        precondition(photo.id == image.id && photo.marks == [mark])
        reopened.copyImage(photo, to: paste)
        precondition(paste.data(forType: .png).flatMap { NSImage(data: $0) } != nil)
    }

    @MainActor static func testSingleReport(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let canvas = CanvasStore()
        canvas.open(folder)
        let desk = TaskDesk()
        desk.handoffSnapshot = { canvas.handoffSpace($0)?.snapshot($0) ?? $0 }
        var task = BoardTask(id: "worker", title: "Links", activity: "", agent: "", phase: .needsYou)
        let template = #"{"goal":"Links","done":["Icon"],"scenario":["Try it"],"artifacts":[],"board":{"rows":[[{"key":"result","title":"Result","source":"done"}]]}}"#
        func send(_ text: String, _ extra: String = "") {
            task.ask(text)
            let i = task.chat.count - 1
            task.chat[i].reportBase = desk.reportForWorker(task, at: i)
            let reply = template.replacingOccurrences(of: "Icon", with: text)
            task.receiveWorker(i, final: String(reply.dropLast()) + extra + "}", fallback: "")
        }
        send("Icon")
        let first = canvas.openHandoff(task, root: nil, workflow: .zero, pages: [])!
        canvas.updateText("Icon and tooltips", space: first.id, block: first.blocks[0].id)
        canvas.insert(CanvasBlock(title: "Mine", frame: CGRect(x: 0, y: 200, width: 300, height: 156)), into: first.id)
        let memo = canvas.spaces.first!.blocks.last!
        canvas.updateText("Private scratch", space: first.id, block: memo.id)
        send("Trigger cards")
        send("Trigger names", #","replaces":[2]"#)
        send("Focus fill")
        let held = task.handoff!
        let last = task.chat.count - 1
        task.chat[last].flow = .checking
        task.chat[last].preparedHandoff = held
        task.chat[last].answer = "Checking before Handoff…"
        task = try JSONDecoder().decode(SavedTask.self, from: JSONEncoder().encode(SavedTask(task))).restore(0)
        task.ask("Hover")
        let context = desk.priorBoardContext(task)
        precondition(context.contains("[1] Icon and tooltips") && context.contains("[3] Focus fill"))
        precondition(!context.contains("Private scratch") && !context.contains("Trigger cards"))
        let answer = template.replacingOccurrences(of: "Icon", with: "Hover")
            .replacingOccurrences(of: #""source":"done""#, with: #""markdown":"Current evidence""#)
            .replacingOccurrences(of: #""key":"result""#, with: #""key":"evidence""#)
        task.receiveWorker(last + 1, final: answer, fallback: "")
        let expected = ["Icon and tooltips", "Trigger names", "Focus fill", "Hover"]
        precondition(task.handoff?.done == expected)
        let current = canvas.openHandoff(task, root: nil, workflow: .zero, pages: [])!
        let summary = ReportSummary(current, transcript: task.chat)
        precondition(canvas.visibleSpaces.map(\.id) == [current.id])
        precondition(summary.result == expected.joined(separator: " "))
        precondition(current.text.contains("Private scratch") && !summary.result.contains("Private scratch"))
        var annotated = current
        annotated.blocks[0].marks = [.init(tool: .text, ink: .black, width: 0.005, points: [.zero], text: "Private caption")]
        let snapshot = annotated.snapshot(task)
        precondition(snapshot.handoff?.done == expected && annotated.text.contains("Private caption"))
        precondition(snapshot.workerExchange?.answer == snapshot.handoff?.summary)
        let restored = try JSONDecoder().decode(SavedTask.self, from: JSONEncoder().encode(SavedTask(snapshot))).restore(0)
        var legacyTask = restored
        legacyTask.chat[legacyTask.chat.count - 1].answer = annotated.text
        for copy in [restored, legacyTask] {
            let context = copy.context(before: copy.chat.count)
            precondition(context.contains("Icon and tooltips") && context.contains("Hover"))
            precondition(!context.contains("Private scratch") && !context.contains("Private caption"))
        }
        precondition(first.blocks[0].text == "- Icon")
        var empty = first
        empty.blocks[0].text = ""
        var initial = task
        initial.chat = [task.chat[0]]
        let cleared = empty.snapshot(initial)
        let savedClear = try JSONDecoder().decode(SavedTask.self, from: JSONEncoder().encode(SavedTask(cleared))).restore(0)
        precondition(savedClear.handoff?.done == [] && savedClear.handoff?.valid == true)
        var next = initial
        next.ask("Continue")
        let edited = TaskDesk()
        edited.handoffSnapshot = { empty.snapshot($0) }
        let clearedDraft = edited.reportForWorker(next, at: 1)
        precondition(clearedDraft?.done == [] && !next.context(before: 1, currentReport: clearedDraft).contains("• Icon"))
        let blank = template.replacingOccurrences(of: #"["Icon"]"#, with: "[]")
        precondition(TaskFlow.parse(blank) == .incomplete)
        precondition(TaskFlow.parse(String(blank.dropLast()) + #","clearedSections":["done"]}"#) == .incomplete)
        guard case .handoff(let carried) = TaskFlow.parse(blank, editing: clearedDraft) else { fatalError() }
        precondition(carried.done.isEmpty)
        var accepted = SupportRecord(id: cleared.id, title: "Links", mark: 1, transcript: savedClear.chat)
        precondition(!accepted.followUpPrompt("Continue").contains("• Icon"))
        let internalTurn = BoardTask.Exchange(request: "Internal git hash-object command", resolvingConflict: true)
        next.chat.append(internalTurn)
        accepted.transcript = next.chat
        precondition(internalTurn.workerRequest.contains("git hash-object") && !internalTurn.workerRequest.contains("Owner request"))
        precondition(!next.context(before: next.chat.count).contains("git hash-object"))
        precondition(!accepted.followUpPrompt("Continue").contains("git hash-object"))
        task.ask("Rename result key")
        task.receiveWorker(last + 2, final: template.replacingOccurrences(of: "result", with: "delivery")
            .replacingOccurrences(of: #"["Icon"]"#, with: "[]"), fallback: "")
        let renamed = canvas.openHandoff(task, root: nil, workflow: .zero, pages: [])!
        precondition(renamed.blocks.filter { $0.source == .done }.count == 1)
        precondition(ReportSummary(renamed, transcript: task.chat).result == expected.joined(separator: " "))
        var old = task
        old.chat = Array(old.chat.prefix(2))
        var prior = old.handoff!
        old.chat[1].reportParent = nil
        prior.goal = "Second request"
        old.chat[1].flow = .handoff(prior)
        old.ask("Continue")
        precondition(desk.priorBoardContext(old).contains("historical goals:\nLinks"))
        let draft = Handoff.Draft(task.handoff!)
        let noChange = template.replacingOccurrences(of: #"["Icon"]"#, with: "[]")
        guard case .handoff(let unchanged) = TaskFlow.parse(noChange, editing: draft) else { fatalError() }
        precondition(unchanged.done == expected)
        for invalid in ["0","-1","5","true","1.5"] {
            precondition(TaskFlow.parse(String(noChange.dropLast()) + ",\"replaces\":[\(invalid)]}", editing: draft) == .incomplete)
        }
        print("One editable Handoff passed: four outcomes, replacement, owner edit, unopened turns, review and restore")
    }

    @MainActor static func testHandoffMotion(in folder: URL) {
        // Drive display frames synchronously without ever ordering the window on screen.
        final class ClockWindow: NSWindow {
            override var isVisible: Bool { true }
            override var occlusionState: NSWindow.OcclusionState { .visible }
        }
        let size = CGSize(width: 960, height: 640)
        let clock = ClockWindow(contentRect: CGRect(origin: .zero, size: size),
                                styleMask: .borderless, backing: .buffered, defer: false)
        let motion = HandoffMotion()
        motion.surface = clock.contentView
        let store = CanvasStore()
        store.open(folder)
        store.create(nil, workflow: .zero, pages: [])
        let first = store.spaces[0]
        store.create(nil, workflow: .zero, pages: [])
        let neighbor = store.spaces[1]
        store.insert(CanvasBlock(title: "Mine", frame: CGRect(x: 0, y: 0, width: 400, height: 280)), into: first.id)
        let note = store.space(first.id)!.blocks.last!.id
        store.updateText("Keep this edit", space: first.id, block: note)
        precondition(store.endPageEditing(store.space(first.id)!) && store.setHidden(true, on: first.id))
        let camera = CanvasCamera(pan: .zero, zoom: 1)
        motion.close(first, in: store, from: camera, to: camera, reduced: false) { _ in fatalError("Interrupted") }
        motion.advance?(0.09)
        precondition(store.visibleSpaces.map(\.id) == [neighbor.id] && store.renderedSpaces.count == 2)
        precondition(motion.camera?.opacity(for: first.id) == 0.5 && motion.camera?.opacity(for: neighbor.id) == 1)
        let reopened = CanvasStore()
        reopened.open(folder)
        precondition(reopened.hiddenSpaces.map(\.id) == [first.id])
        reopened.reopen(first.id)
        precondition(reopened.visibleSpaces.count == 2 && reopened.space(first.id)?.blocks.last?.text == "Keep this edit")
        store.reopen(first.id)
        motion.stop()
        motion.finish()
        precondition(store.closingBoard == nil && store.visibleSpaces.count == 2)
        var task = BoardTask(id: "animated", title: "Test", activity: "", agent: "", phase: .needsYou)
        task.ask("Fix Return")
        task.receiveWorker(0, final: #"{"goal":"Fix Return","done":["Fixed"],"checks":[{"criterion":"Editor","result":"Passed"}],"scenario":["Press Return"],"artifacts":[],"actions":["merge"],"reason":"Small fix"}"#, fallback: "")
        let board = store.openHandoff(task, root: nil, workflow: .zero, pages: [])!
        precondition(!store.setHidden(true, on: board.id))
        let key = board.handoff!
        store.activeTasks = [task.id]
        store.pendingHandoffs = [key]
        let card = CGRect(x: 3500, y: 1200, width: 200, height: 300)
        for zoom: CGFloat in [0.25, 1, 1.5] {
            let from = CanvasCamera(pan: CGSize(width: -4000, height: -3000), zoom: zoom)
            var landed: [CanvasCamera] = []
            motion.start(board, in: store, size: size, from: from, entering: true, reduced: false) { _ in fatalError("Interrupted") }
            motion.advance?(0.12)
            let entering = motion.camera!
            precondition(entering.pan == from.pan && entering.zoom == zoom && entering.opacity(for: board.id) > 0)
            motion.advance?(0.45)
            let inFlight = motion.camera!
            precondition(inFlight.pan != from.pan && inFlight.opacity(for: board.id) == 1)
            store.pendingHandoffs = []
            motion.flyBack(board, from: inFlight, in: size, reduced: false, taskCard: { card }) { landed.append($0) }
            let start = motion.camera!
            precondition(start.includingFlight([board, neighbor]).count == 2 && store.visibleSpaces.count == 2)
            precondition(start.flight?.board.origin == inFlight.displayed(board).origin)
            motion.advance?(0.2)
            let flight = motion.camera!.flight!
            precondition(flight.zoom < inFlight.zoom && flight.wireOpacity > 0 && flight.wireOpacity < 1)
            motion.finish()
            motion.finish()
            precondition(landed == [inFlight.revealing(card, in: size)])
            precondition(motion.camera == nil && store.space(board.id)?.origin == board.origin)
            store.pendingHandoffs = [key]
        }
        var finished = false
        motion.start(board, in: store, size: size, from: camera, entering: true, reduced: true) { _ in finished = true }
        precondition(finished && motion.camera == nil && store.visibleSpaces.count == 3)
        print("Handoff motion passed: entry, camera, queue flight, interruption, hidden board, reopen and reduced motion")
    }

    @MainActor static func testHandoffBoard(in folder: URL) throws {
        let root = folder.appendingPathComponent("project")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let workflow = CGRect(x: 0, y: 0, width: 900, height: 500)
        let store = CanvasStore()
        store.open(folder)
        let other = CanvasSpace(title: "Mine", origin: CGPoint(x: 1000, y: 100))
        store.add(other)
        let image = CanvasExamples.space(index: 1).blocks[0].imageData!
        try image.write(to: root.appendingPathComponent("before.png"))
        try image.write(to: root.appendingPathComponent("after.png"))
        let output = HandoffOutput(in: root)!
        let media = root.appendingPathComponent(output.name)
        try image.write(to: media.appendingPathComponent("10-after.png"))
        try image.write(to: media.appendingPathComponent("2-before.png"))
        try Data("report".utf8).write(to: media.appendingPathComponent("report.md"))
        try Data("not for review".utf8).write(to: media.appendingPathComponent("credentials.txt"))
        try fm.createSymbolicLink(at: media.appendingPathComponent("alias.png"),
                                  withDestinationURL: root.appendingPathComponent("before.png"))
        let restoredOutput = try JSONDecoder().decode(HandoffOutput.self, from: JSONEncoder().encode(output))
        let names = ["2-before.png", "10-after.png", "report.md"].map { output.name + "/" + $0 }
        precondition(restoredOutput.files(in: root) == names)
        let empty = HandoffOutput(in: root)!
        precondition(empty.files(in: root).isEmpty && !fm.fileExists(atPath: root.appendingPathComponent(empty.name).path))
        let linked = HandoffOutput(in: root)!
        try fm.removeItem(at: root.appendingPathComponent(linked.name))
        try fm.createSymbolicLink(at: root.appendingPathComponent(linked.name), withDestinationURL: media)
        precondition(linked.files(in: root).isEmpty)
        let response = #"""
        {"goal":"Inspect","done":["Found cause"],"checks":[{"criterion":"Visible","result":"Passed"}],
        "scenario":["Try it"],"artifacts":["before.png","after.png"],"actions":["finish"],"reason":"No edits",
        "board":{"rows":[[{"title":"Before","image":0},{"title":"After","image":1}],
        [{"title":"Decision","markdown":"## Keep both"}],
        [{"title":"Evidence","source":"checks"},{"title":"Test","source":"scenario"}]]}}
        """#
        func task(_ raw: String) -> BoardTask {
            var task = BoardTask(id:"result", title:"Compare", activity:"", agent:"", phase:.needsYou)
            task.ask("Compare")
            task.receiveWorker(0, final: raw, fallback: "")
            precondition(task.handoff?.actions == [.finish])
            return task
        }
        let example = TaskFlow.instructions.split(separator: "\n").first { $0.hasPrefix("{\"goal\"") }!
        guard case .handoff(let sample) = TaskFlow.parse(String(example)), sample.board?.keyed == true else {
            fatalError("The Worker prompt must produce a valid keyed layout")
        }
        let short = task(String(example).replacingOccurrences(of: #""artifacts":[]"#, with:
            #""checks":[{"criterion":"Scroll","result":"Passed"}],"artifacts":[],"actions":["finish"],"reason":"Reviewed""#))
        let compact = CanvasStore().openHandoff(short, root: root, workflow: workflow, pages: [])!
        let summary = ReportSummary(compact, transcript: short.chat)
        precondition(summary.pictures.isEmpty && summary.checks.contains("Passed"))
        precondition(!compact.blocks.contains { $0.source == .scenario } && !summary.result.contains("verification"))
        precondition(summary.problem == sample.goal && summary.result == sample.done[0])
        let automatic = #"""
        {"goal":"Inspect","done":["Found cause"],"checks":[{"criterion":"Visible","result":"Passed"}],
        "scenario":["Try it"],"artifacts":["before.png","after.png"],"actions":["finish"],"reason":"No edits",
        "board":{"rows":[[{"key":"result","title":"Result","source":"done","span":2},
                           {"key":"next","title":"Try","source":"scenario"}],
                          [{"key":"left","title":"Before","image":0,"group":"screens"},
                           {"key":"right","title":"After","image":1,"group":"screens","captions":[{"text":"Here","at":[0.4,0.3]}]}],
                          [{"key":"tests","title":"Checks","source":"checks"}]],
                 "arrows":[{"from":"result","to":"left","start":[0.5,1],"end":[0.5,0]}]}}
        """#
        let native = task(automatic)
        let arranged = CanvasStore()
        let shown = arranged.openHandoff(native, root: root, workflow: workflow, pages: [])!
        precondition(native.handoff?.board?.keyed == true && native.handoff?.board?.free == false)
        precondition(shown.blocks.count == 5 && shown.marks?.count == 1 && shown.blocks[3].marks?.count == 1)
        let rects = shown.blocks.map(\.frame)
        let shortFrame = arranged.presented(shown).summaryFrame!
        precondition(shortFrame.height < shown.content.height)
        var reordered = shown
        reordered.blocks.reverse()
        let summaryOrder = ReportSummary(reordered, transcript: native.chat)
        precondition(summaryOrder.pictures.map(\.title) == ["Before", "After"] && summaryOrder.result == "Found cause")
        precondition(summaryOrder.pictures.last?.marks?.first?.text == "Here")
        arranged.showBoard(shown.id, expanded: true)
        precondition(arranged.presented(shown).summaryFrame == nil)
        arranged.showBoard(shown.id, expanded: false)
        precondition(arranged.presented(shown).summaryFrame == shortFrame && arranged.spaces[0].blocks.map(\.frame) == rects)
        let adjacent = CanvasStore()
        adjacent.add(shown)
        var below = shown
        below.id = UUID()
        below.origin.y += shortFrame.height + shown.headerHeight + 64
        adjacent.add(below)
        adjacent.reportWidth = 554
        let stacked = adjacent.visibleSpaces
        precondition(stacked[0].bounds.maxY < stacked[1].bounds.minY)
        precondition(adjacent.presented(below).bounds == stacked[1].bounds && adjacent.spaces[1].origin == below.origin)
        adjacent.reportWidth = 1000
        precondition(adjacent.presented(below).origin == below.origin)
        adjacent.reportWidth = 554
        adjacent.moveBoard(stacked[1], by: CGSize(width: 0, height: 6), final: true)
        precondition(adjacent.presented(below).origin.y == stacked[1].origin.y + 6)
        var swipe = GallerySwipe()
        func step(_ x: CGFloat, _ y: CGFloat = 0, began: Bool = false, momentum: Bool = false) -> Int {
            swipe.step(x: x, y: y, time: 1, began: began, momentum: momentum)
        }
        precondition(step(4, 90, began: true) == 0 && step(-18) == 0 && step(-17) == 1)
        precondition(step(-86) == 0 && step(-48, momentum: true) == 0 && step(52, began: true) == -1)
        precondition(rects[0].width == 2 * rects[1].width + 16 && rects[1].maxX == rects[4].maxX)
        precondition(rects[0].maxY + 16 == rects[2].minY && rects[2].maxY + 16 == rects[4].minY)
        precondition(rects[2].maxX + 16 == rects[3].minX && shown.blocks[2].isImage && shown.blocks[3].isImage)
        for (old, bad) in [(#""span":2"#, #""span":5"#), (#""span":2"#, #""id":"merge""#),
                           (#""key":"left""#, #""key":"next""#), (#""span":2"#, #""frame":[0,0,320,156]"#)] {
            precondition(task(automatic.replacingOccurrences(of: old, with: bad)).handoff?.board == nil)
        }
        arranged.arrangeHandoff(shown.id)
        precondition(arranged.spaces[0].blocks[0].frame.width == arranged.spaces[0].blocks[1].frame.width)
        precondition(arranged.spaces[0].blocks.map(\.id) == shown.blocks.map(\.id))
        arranged.undo()
        precondition(arranged.spaces[0].blocks.map(\.frame) == rects)
        arranged.moveBlock(shown.blocks[2].id, on: shown.id, by: CGSize(width: 14, height: 7), final: true)
        precondition(arranged.spaces[0].blocks.first { $0.id == shown.blocks[3].id }?.frame.minX == rects[3].minX + 14)
        arranged.remove(shown.id, block: shown.blocks[1].id)
        var update = native
        update.ask("Update")
        let patch = #"""
        {"goal":"Inspect","done":["Updated"],"checks":[{"criterion":"Visible","result":"Passed"}],
        "scenario":["Try it"],"artifacts":[],"board":{"base":0,"rows":[[{"key":"result","title":"Result","source":"done"},
        {"key":"next","title":"Try","source":"scenario"}],[{"key":"extra","title":"Extra","markdown":"Note"}]]}}
        """#
        update.receiveWorker(1, final: patch, fallback: "")
        let revised = arranged.openHandoff(update, root: root, workflow: workflow, pages: [])!
        let oldPhotos = ReportSummary(revised, transcript: update.chat).pictures
        precondition(!oldPhotos.isEmpty && oldPhotos.allSatisfy { $0.title.hasPrefix("Previous version") })
        let blocked = patch.replacingOccurrences(of: #""artifacts":[]"#, with:
            #""artifacts":["unreadable.txt"],"uiChanged":true,"previewIssue":"Preview needs an account.""#)
        update.receiveWorker(1, final: blocked, fallback: "")
        let missing = CanvasStore().openHandoff(update, root: root, workflow: .zero, pages: [])!
        let explanation = ReportSummary(missing, transcript: update.chat)
        precondition(explanation.previewIssue == "Preview needs an account." && explanation.unavailable == ["unreadable.txt"])
        precondition(arranged.spaces.count == 2 && arranged.visibleSpaces.map(\.id) == [revised.id])
        precondition(revised.blocks.count == 5 && revised.blocks[0].text.contains("Updated"))
        precondition(!revised.blocks.contains { $0.worker?.key == "next" })
        precondition(revised.blocks.last!.frame.minY > rects[4].maxY)
        precondition(revised.blocks.first { $0.worker?.key == "right" }?.marks?.first?.text == "Here")
        let value = task(response)
        let original = value.handoff!
        for invalid in [response.replacingOccurrences(of: #""image":1"#, with: #""image":2"#),
                        response.replacingOccurrences(of: #""rows":"#, with: #""id":"target","rows":"#),
                        response.replacingOccurrences(of: #""image":0"#, with: #""command":"merge""#),
                        response.replacingOccurrences(of: #""source":"checks""#, with: #""url":"https://example.com""#)] {
            precondition(task(invalid).handoff?.board == nil)
        }
        let encoded = try JSONEncoder().encode(SavedTask(value))
        let restored = try JSONDecoder().decode(SavedTask.self, from: encoded).restore(0)
        precondition(restored.handoff == original && original.board != nil)
        let hostile = root.appendingPathComponent("link.png")
        try fm.createSymbolicLink(at: hostile, withDestinationURL: root.appendingPathComponent("before.png"))
        try Data("<svg/>".utf8).write(to: root.appendingPathComponent("fake.png"))
        for path in ["link.png", "fake.png", "missing.png"] {
            let item = task(response.replacingOccurrences(of: "before.png", with: path))
            let unavailable = CanvasStore().openHandoff(item, root: root, workflow: workflow, pages: [])!
            precondition(!unavailable.blocks[0].isImage && unavailable.blocks[0].text.contains("Image unavailable"))
            precondition(unavailable.blocks[1].isImage && unavailable.text.contains("Found cause"))
        }
        precondition(store.spaces.count == 1)
        let space = store.openHandoff(restored, root: root, workflow: workflow, pages: [])!
        precondition(!space.bounds.intersects(other.bounds) && !space.bounds.intersects(workflow))
        precondition(space.blocks.count == 6 && space.blocks[0].frame.maxX < space.blocks[1].frame.minX)
        precondition(space.blocks[0].frame.minY == space.blocks[1].frame.minY && space.blocks[2].frame.width > space.blocks[0].frame.width)
        precondition(space.blocks[0].imageID != nil && space.blocks[3].text.contains("Passed"))
        precondition(space.blocks[4].text == "- [ ] Try it")
        let note = space.blocks[2].id
        store.updateText("My correction", space: space.id, block: note)
        store.change(space.id, note) { $0.frame.origin.x = 1500 }
        store.remove(space.id)
        precondition(store.openHandoff(value, root: root, workflow: workflow, pages: [])?.id == space.id)
        store.flush()
        try fm.removeItem(at: root)
        let reopened = CanvasStore()
        reopened.open(folder)
        // A legacy consultation in the transcript must not change the Handoff revision.
        var archived = value
        archived.chat.append(.init(request:"Support", answer:"OK", supportReply:true))
        let again = reopened.openHandoff(archived, root: root, workflow: workflow, pages: [])!
        precondition(again.id == space.id && again.blocks[2].text == "My correction" && again.blocks[2].frame.minX == 1500)
        precondition(reopened.image(again.blocks[0]) != nil && reopened.spaces.count == 2)
        precondition(reopened.spaces.first?.id == other.id && archived.handoff == original)
        let desk = TaskDesk(tasks: [archived])
        desk.acceptHandoff(archived.id, reduced: true)
        let done = desk.support.done.first!
        precondition(HandoffBoardID(done.id, done.transcript!) == space.handoff)
        var next = value
        next.ask("New work")
        next.receiveWorker(1, final: response.replacingOccurrences(of: #""image":0"#, with: #""source":"goal""#)
            .replacingOccurrences(of: #""image":1"#, with: #""source":"done""#), fallback: "")
        let revision = reopened.openHandoff(next, root: nil, workflow: workflow, pages: [])!
        precondition(revision.id != space.id && reopened.handoffSpace(value)?.blocks[2].text == "My correction")
        reopened.archiveCompleted([done.id])
        precondition(reopened.spaces.map(\.id) == [other.id] && reopened.archived.count == 2)
        reopened.change(other.id) { $0.title = "Renamed" }
        let reload = CanvasStore()
        reload.open(folder)
        reload.archiveCompleted([done.id])
        precondition(reload.archived.count == 2 && reload.visibleSpaces.map(\.id) == [other.id])
        let first = reload.archived.first { $0.id == space.id }!
        precondition(first.blocks[2].text == "My correction" && reload.image(first.blocks[0]) != nil)
        print("Handoff board passed: layout, safe artifacts, fallback, persisted edits, Done and revisions")
    }

    // Let an ordinary approved merge wait for its response while the owner
    // undoes opening the envelope. No real Git, GitHub, build or worker.
    @MainActor static func testHandoffHistory(in folder: URL, png: Data) throws {
        let project = folder.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let sheet = project.appendingPathComponent("result.csv")
        try png.write(to: project.appendingPathComponent("view.png"))
        try Data("old".utf8).write(to: sheet)
        let desk = TaskDesk()
        desk.openWorkflow(folder.appendingPathComponent("workflow.json"))
        desk.restoreSupport(folder.appendingPathComponent("support.json"))
        desk.runs.folder = project
        desk.mergeQueue = AppMergeQueue()
        let store = CanvasStore()
        store.open(folder)
        desk.saveHandoff = { store.preserveHandoff($0, root: project, workflow: .zero) }
        desk.handoffSnapshot = { store.handoffSpace($0)?.snapshot($0) ?? $0 }
        let base = String(repeating: "a", count: 40), head = String(repeating: "b", count: 40)
        let w = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main", base: base, number: 881, head: head)
        var task = BoardTask(id: "history", title: "Proof", activity: "", agent: "", phase: .needsYou)
        task.workspace = w
        store.activeTasks = [task.id]
        let raw = #"{"goal":"Proof","done":["Result"],"scenario":["Try it"],"artifacts":["view.png","result.csv"],"board":{"rows":[[{"key":"result","title":"Result","source":"done"}]]}}"#
        task.ask("First")
        task.receiveWorker(0, final: raw, fallback: "")
        task.ask("Revise")
        task.chat[1].reportBase = desk.reportForWorker(task, at: 1)
        precondition(store.visibleSpaces.isEmpty && store.active == nil && store.spaces.count == 1)
        try Data("new".utf8).write(to: sheet)
        task.receiveWorker(1, final: raw, fallback: "")
        store.pendingHandoffs = [HandoffBoardID(task.id, task.chat)!]
        let current = store.openHandoff(task, root: project, workflow: .zero, pages: [])!
        precondition(store.visibleSpaces.map(\.id) == [current.id])
        desk.tasks = [task]
        let gate = DispatchSemaphore(value: 0)
        var merged = false, builds = 0
        desk.enqueueBuild = { _ in builds += 1 }
        desk.gitCommand = { command, args, _ in
            if command == "git" {
                if args.first == "remote" { return "https://github.com/" + w.repository + ".git" }
                if args.first == "ls-remote" { return base + "\trefs/heads/main" }
                if args.last == "--git-common-dir" { return project.path }
                if args.last == "--show-toplevel" { return w.folder.path }
                if args.first == "branch" { return w.branch }
                if args.first == "rev-parse" { return head }
                return ""
            }
            precondition(command == "gh")
            if args[1] == "merge" {
                precondition(!merged && args.last == head && gate.wait(timeout: .now()+10) == .success)
                merged = true
                return ""
            }
            precondition(args[1] == "view")
            return String(decoding: try JSONSerialization.data(withJSONObject: [
                "number":881, "headRefOid":head, "headRefName":w.branch, "baseRefName":"main",
                "state":merged ? "MERGED" : "OPEN", "isDraft":false, "isCrossRepository":false,
                "mergeable":"MERGEABLE", "mergeStateStatus":"CLEAN", "statusCheckRollup":[] as [String],
                "mergeCommit":["oid":head]
            ]), as: UTF8.self)
        }
        func wait(_ done: () -> Bool) {
            let deadline = Date().addingTimeInterval(8)
            while !done() {
                precondition(Date() < deadline, desk.task(task.id)?.gitFailure ?? "Merge timeout")
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        desk.acceptHandoff(task.id, reduced: true)
        wait { desk.mergeSent.contains(task.id) }
        store.undo()
        precondition(store.handoffSpace(task) == nil)
        gate.signal()
        wait { desk.task(task.id) == nil }
        precondition(merged && builds == 1)
        store.archiveCompleted([task.id])
        store.activeTasks = []
        store.undo(redo: true)
        precondition(store.visibleSpaces.isEmpty)
        try FileManager.default.removeItem(at: project)
        let reopened = CanvasStore()
        reopened.open(folder)
        reopened.archiveCompleted([task.id])
        let boards = reopened.completedBoards(desk.support.done.first!)
        precondition(boards.count == 2 && boards.first?.id == current.id)
        let contents = try boards.map { try Data(contentsOf: reopened.attachments($0)[0]) }
        precondition(contents == [Data("new".utf8), Data("old".utf8)])
        precondition(boards.allSatisfy { board in board.blocks.contains { $0.isImage && reopened.image($0) != nil } })
    }

    @MainActor static func testBoardFiles(in folder: URL) throws {
        let project = folder.appendingPathComponent("checkout")
        let manager = FileManager.default
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        let png = CanvasExamples.space(index: 1).blocks[0].imageData!
        try testHandoffHistory(in: folder.appendingPathComponent("history"), png: png)
        let names = (1...10).map { "screen-\($0).png" }
        for name in names { try png.write(to: project.appendingPathComponent(name)) }
        let note = Data("Local test evidence".utf8)
        try note.write(to: project.appendingPathComponent("evidence.txt"))
        try note.write(to: project.appendingPathComponent("credentials.txt"))
        try Data("password=not-a-real-password".utf8).write(to: project.appendingPathComponent("private.txt"))
        try note.write(to: project.appendingPathComponent("fake.pdf"))
        try manager.createSymbolicLink(at: project.appendingPathComponent("alias.txt"),
                                       withDestinationURL: project.appendingPathComponent("evidence.txt"))
        try manager.linkItem(at: project.appendingPathComponent("fake.pdf"), to: project.appendingPathComponent("hard.txt"))
        try Data(repeating: 65, count: 16 * 1024 * 1024 + 1).write(to: project.appendingPathComponent("large.txt"))
        let rejected = ["credentials.txt", "private.txt", "alias.txt", "hard.txt", "large.txt", "fake.pdf"]
        let files = names + ["evidence.txt", names[9], "evidence.txt"] + rejected
        var layout: [[String: Any]] = []
        for i in 0..<9 {
            let frame: [Int] = [i % 3 * 312, i / 3 * 200, 300, 190]
            layout.append(["key": "shot\(i)", "title": names[i], "frame": frame, "image": i])
        }
        let board = Handoff.Board.parse(["blocks":layout], artifacts: files)
        precondition(board?.rows.count == 9)
        let report = Handoff(goal: "Proof", done: ["Changed"], checks: [.init(criterion: "UI", result: "Checked")],
                             scenario: ["Open"], artifacts: files, board: board)
        var task = BoardTask(id: "media", title: "Proof", activity: "", agent: "", phase: .needsYou)
        task.chat = [.init(request: "Show me", answer: report.summary, flow: .handoff(report))]
        let store = CanvasStore()
        store.open(folder)
        let owner = CanvasStore()
        owner.open(folder.appendingPathComponent("owner"))
        let manual = owner.openHandoff(task, root: project, workflow: .zero, pages: [])!
        owner.undo()
        precondition(owner.preserveHandoff(task, root: project, workflow: .zero) == nil)
        owner.undo(redo: true)
        precondition(owner.spaces.map(\.id) == [manual.id])

        // A conflict revision may be accepted before anyone opens its board.
        let notes = CanvasSpace(title: "One")
        store.add(notes)
        store.change(notes.id) { $0.title = "Two" }
        store.change(notes.id) { $0.title = "Three" }
        store.undo()
        let prior = store.active
        let evidence = store.preserveHandoff(task, root: project, workflow: .zero)!
        precondition(store.active == prior && store.canUndo && store.canRedo)
        let first = store.handoffSpace(task)!
        store.undo(redo: true)
        precondition(store.spaces.first?.title == "Three" && evidence.present())
        store.undo()
        store.undo()
        precondition(store.spaces.first?.title == "One" && evidence.present())
        store.undo(redo: true)
        precondition(store.spaces.first?.title == "Two" && store.handoffSpace(task)?.id == first.id)
        store.change(first.id) { $0.title = "My title" }
        store.undo()
        precondition(store.handoffSpace(task)?.title == first.title)
        store.undo(redo: true)
        precondition(store.handoffSpace(task)?.title == "My title" && evidence.present())
        store.remove(first.id)
        precondition(!evidence.present() && store.preserveHandoff(task, root: project, workflow: .zero) == nil)
        store.undo()
        precondition(evidence.present() && store.handoffSpace(task)?.title == "My title")
        precondition(first.blocks.filter(\.isImage).count == 10 && first.unavailable == rejected)
        precondition(store.attachments(first).map(\.lastPathComponent) == ["evidence.txt"])
        let desk = TaskDesk(tasks: [task])
        desk.acceptHandoff(task.id, reduced: true)
        let record = desk.support.done.first!
        // Simulate Remove after GitHub has already received the merge request.
        store.remove(first.id)
        evidence.archiveIfMissing()
        store.archiveCompleted([task.id])
        store.undo()
        precondition(store.handoffSpace(task) == nil && store.archived.count == 1)
        try manager.removeItem(at: project)
        let reopened = CanvasStore()
        reopened.open(folder)
        reopened.archiveCompleted([task.id])
        let done = reopened.completedBoards(record).first!
        precondition(done.id == first.id && done.blocks.filter { reopened.image($0) != nil }.count == 10)
        for path in names {
            let tiles = done.blocks.filter { $0.artifact == path }
            precondition(tiles.count == 1 && reopened.image(tiles[0]) != nil, path)
        }
        let bytes = try Data(contentsOf: reopened.attachments(done)[0])
        precondition(bytes == note && done.unavailable == rejected)
        if BoardTests.setting("whycode_review_png") == "1" {
            let view = DoneBoards(store: reopened, boards: [done], history: AnyView(EmptyView()))
            let host = NSHostingView(rootView: view)
            let frame = CGRect(x: 0, y: 0, width: 1000, height: 1900)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.alphaValue = 0
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.55))
            host.layoutSubtreeIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/done-media.png"))
        }
        print("Done media passed: 9 placed + 1 unplaced, text, removed checkout, reload, links, secrets and size")
    }

    @MainActor static func testDone(in folder: URL, prefs: UserDefaults) throws {
        let model = HarnessModel(id: "worker", name: "Original")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [HarnessModel(id: "new", name: "New"), model])
        prefs.set(try JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: prefs) { $0 == .codex ? info : HarnessInfo(kind: $0, checked: Date()) }
        var task = BoardTask(id: "accepted", title: "Почему изменился вид доски?", activity: "", agent: "", phase: .needsYou)
        task.ask("Original request")
        task.chat[0].worker = HarnessChoice(harness: .codex, model: "worker")
        task.receiveWorker(0, final: #"""
        {"goal":"Inspect","done":["Found cause"],"checks":[{"criterion":"Visible","result":"Passed"}],
        "scenario":["Try it"],"artifacts":[],"actions":["finish"],"reason":"No edits",
        "board":{"rows":[[{"title":"Result","source":"done"}],[{"title":"Decision","markdown":"## Keep both"}]]}}
        """#, fallback: "")
        let desk = TaskDesk(tasks: [task])
        let archive = folder.appendingPathComponent("support.json")
        desk.restoreSupport(archive)
        let canvas = CanvasStore()
        canvas.open(folder)
        var project = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                   harnesses: harnesses, limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        project.keeps = false
        let host = NSHostingView(rootView: project.defaultAppStorage(prefs))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ delay: TimeInterval = 0.1) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func capture(_ name: String) throws {
            guard BoardTests.setting("whycode_review_png") == "1" else { return }
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        func click(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                (NSApp as! BoardTestApplication).send(type, x, y, to: window)
                flush()
            }
        }
        var prompts = [String]()
        var reply: SupportBook.Completion?
        desk.support.runMember = { member, prompt, finish in
            precondition(member.model == "worker")
            prompts.append(prompt)
            reply = finish
            return {}
        }
        flush()
        desk.showAcceptance(task)
        flush(0.45)
        let board = canvas.spaces.first!
        canvas.change(board.id) {
            $0.collapsed = false
            $0.blocks[0].text = "Правки и заметки сохранились после приёмки."
            $0.blocks[0].title = "Результат"
            $0.blocks[1].title = "Как проверить"
            $0.blocks[1].text = "Откройте выполненную задачу через Done."
        }
        desk.acceptHandoff(task.id, reduced: true)
        flush(0.65)
        precondition(canvas.spaces.isEmpty && canvas.visibleSpaces.isEmpty && canvas.archived.first?.id == board.id)
        canvas.undo()
        precondition(canvas.spaces.isEmpty && canvas.archived.first?.blocks[0].text == "Правки и заметки сохранились после приёмки.")
        let record = desk.support.done.first!
        let old = CanvasStore()
        precondition(old.completedBoards(record).count == 1 && old.spaces.isEmpty)
        desk.support.panel = .done
        flush(0.35)
        click(670, 84)
        flush(0.35)
        precondition(desk.support.panel == .record(record.id))
        try capture("done")
        window.appearance = NSAppearance(named: .darkAqua)
        flush()
        try capture("done-dark")
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(CGSize(width: 320, height: 166))
        flush(0.35)
        try capture("done-small")
        click(224, 26)
        flush()
        try capture("done-ask")
        guard let field = window.firstResponder as? MessageEditor.Editor else { fatalError("Ask agent should focus reply") }
        precondition(prompts.isEmpty && desk.tasks.isEmpty)
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        field.keyDown(with: enter)
        precondition(prompts.isEmpty)
        field.insertText("Why?\nIs the record still there?\nCan I see the decision?", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush()
        try capture("done-multiline")
        field.keyDown(with: enter)
        flush()
        let worker = record.recipient(harnesses)!
        precondition(prompts.count == 1 && prompts[0].contains("Original request"))
        precondition(prompts[0].contains("Правки и заметки") && !prompts[0].contains("Found cause"))
        precondition(!prompts[0].contains("Откройте выполненную задачу через Done."))
        precondition(canvas.archived.first?.blocks[1].text == "Откройте выполненную задачу через Done.")
        precondition(!prompts[0].contains("Keep both") && prompts[0].contains("Why?") && desk.followingUp(task.id))
        guard case .handoff(let accepted) = record.transcript?.first?.flow else { fatalError("Missing Recall payload") }
        precondition(accepted.done == ["Правки и заметки сохранились после приёмки."])
        precondition(!desk.askDone(task.id, question: "Again", worker: worker, harnesses: harnesses))
        reply?(.success("Previous answer"))
        flush()
        precondition(!desk.followingUp(task.id))
        click(284, 26)
        flush(0.4)
        precondition(desk.support.panel == nil && canvas.spaces.isEmpty && prompts.count == 1)
        let reopened = TaskDesk()
        reopened.restoreSupport(archive)
        let saved = reopened.support.done.first!
        precondition(saved.transcript == record.transcript && saved.completed == record.completed && saved.outcome == record.outcome)
        precondition(saved.followUpPrompt("Next?").contains("Previous answer") && reopened.tasks.isEmpty)
        precondition(saved.recipient(harnesses)?.model == "worker")
        let blocked = BoardTask.Exchange(request: "Restore me", answer: "Blocked", worker: worker.choice, agentFailed: true)
        let restored = try JSONDecoder().decode(BoardTask.Exchange.self, from: JSONEncoder().encode(blocked))
        precondition(restored == blocked && restored.worker == worker.choice)
        var legacy = saved
        // Simulate an older Done archive whose display text included canvas-only notes.
        legacy.outcome = "Private scratch"
        legacy.transcript?[0].answer = "Private caption"
        legacy.transcript?.append(.init(request: "Support", answer: "Support reply", supportReply: true))
        let prompt = legacy.followUpPrompt("Continue?")
        precondition(legacy.outcomeForAgent == accepted.summary && prompt.contains("Правки и заметки"))
        precondition(!prompt.contains("Private scratch") && !prompt.contains("Private caption"))
        precondition(prompt.contains("Support reply") && prompt.contains("Previous answer"))
        legacy = saved
        legacy.followUps = nil
        legacy.transcript?[0].worker = nil
        legacy.transcript?[0].context = CodexContext(used: 5, model: "worker", window: 10)
        precondition(legacy.recipient(harnesses)?.model == "worker")
        legacy.transcript?[0].worker = HarnessChoice(harness: .codex, model: "missing")
        precondition(legacy.recipient(harnesses) == nil)
        let api = HarnessModel(id: "anthropic/claude-test", name: "Test")
        let router = RouterConnection(store: prefs, read: { "test" }, write: { _ in }, inspect: { _, _ in
            (RouterAccount(remaining: 1, expires: nil), [api])
        })
        let claude = HarnessInfo(kind: .claude, path: "/fake", models: [HarnessModel(id: "opus", name: "Subscription")])
        prefs.set(try JSONEncoder().encode([claude]), forKey: "harnesses.v3")
        let paid = Harnesses(store: prefs, router: router) { _ in fatalError("No external calls") }
        Task { try! await router.connect("mock", makeDefault: false) }
        let deadline = Date().addingTimeInterval(3)
        while router.account == nil && Date() < deadline { flush(0.01) }
        let charged = TaskDesk()
        charged.runs.folder = folder
        var paidRecord = record
        paidRecord.transcript?[0].worker = HarnessChoice(harness: .claude, model: api.id)
        paidRecord.pullRequestURL = URL(string: "https://github.com/test/repo/pull/42")
        charged.support.records = [paidRecord]
        var cancelled = false
        charged.support.runMember = { member, _, finish in
            precondition(member.paid)
            reply = finish
            return { cancelled = true }
        }
        let target = paidRecord.recipient(paid)!
        precondition(!charged.askDone(record.id, question: "Why?", worker: target, harnesses: paid))
        precondition(charged.support.done == [paidRecord])
        precondition(charged.askDone(record.id, question: "Why?", worker: target, harnesses: paid, confirmedAPI: true))
        charged.stopChat(record.id)
        reply?(.success("Late reply"))
        flush()
        let stopped = charged.support.done.first!
        precondition(cancelled && stopped.followUps?.last?.answer == "Stopped." && stopped.pullRequestURL == paidRecord.pullRequestURL)
        precondition(charged.tasks.isEmpty && charged.gitJobs.isEmpty && !charged.followingUp(record.id))
        print("Done passed: paid API confirmation, stop, accepted canvas, frozen undo, 320pt question, Return, same worker, archive and transcript")
    }

    @MainActor static func testFreeBoard(in folder: URL, prefs: UserDefaults, harnesses: Harnesses) throws {
        let payload = #"""
        {"goal":"Удалить связь","done":["Пропала только линия между агентами. Связь с задачей сохранилась."],
         "checks":[{"criterion":"Линия","result":"Удалена"}],"scenario":["Чтобы разорвать связь, нажмите крайнюю кнопку справа на панели."],
         "artifacts":["before.png","after.png","Связи.csv","Изменения.md"],"actions":["finish","changes"],"reason":"Проверено",
         "board":{"blocks":[
           {"key":"before","title":"До","frame":[0,0,660,204],"image":0,"captions":[{"text":"Разорвать связь","at":[0.59,0.76]}]},
           {"key":"how","title":"Связь выбрана","frame":[30,13,280,178],"rightOf":"before","source":"scenario"},
           {"key":"result","title":"Агенты остались","frame":[0,275,280,178],"source":"done"},
           {"key":"after","title":"После","frame":[310,228,660,272],"image":1,"captions":[{"text":"Связь удалена","at":[0.52,0.33]}]}],
           "arrows":[{"from":"before","to":"before","start":[0.708,0.76],"end":[0.794,0.575]}]}}
        """#
        for (old, invalid) in [("660,272","660,0"), ("310,228","9000,228"), ("0.59","1.1"),
                               (#""key":"how""#, #""key":"before""#), (#""rightOf":"before""#, #""rightOf":"how""#),
                               (#""to":"before""#, #""to":"unknown""#), (#""image":1"#, #""image":4"#),
                               (#""key":"after""#, #""key":"after","command":"merge""#),
                               (#""to":"before""#, #""to":"before","action":"finish""#)] {
            guard case .handoff(let result) = TaskFlow.parse(payload.replacingOccurrences(of: old, with: invalid))
            else { fatalError("A bad layout must not discard the report") }
            precondition(result.board == nil, invalid)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Откуда,Куда\nВоркер,Задача".utf8).write(to: folder.appendingPathComponent("Связи.csv"))
        try Data("Связь с задачей сохранилась.".utf8).write(to: folder.appendingPathComponent("Изменения.md"))
        for file in ["before.png", "after.png"] {
            let bytes: Data
            if let root = BoardTests.setting("whycode_board_fixtures") {
                bytes = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent(file))
            } else { bytes = CanvasExamples.space(index: 1).blocks[0].imageData! }
            try bytes.write(to: folder.appendingPathComponent(file))
        }
        var task = BoardTask(id: "free", title: "Удаление связи · #158", activity: "", agent: "Codex", phase: .needsYou)
        task.ask("Удалить связь")
        task.receiveWorker(0, final: payload, fallback: "")
        precondition(task.handoff?.board?.free == true)
        precondition(task.handoff?.unplaced.map(\.id) == [.checks])
        precondition(task.handoff?.placedFiles == ["before.png", "after.png"])
        let desk = TaskDesk(tasks: [task])
        desk.managesWorktrees = false
        let canvas = CanvasStore()
        canvas.open(folder)
        var project = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                   harnesses: harnesses, limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        project.keeps = false
        let host = NSHostingView(rootView: project.defaultAppStorage(prefs).environment(\.colorScheme, .light))
        let frame = CGRect(x: 0, y: 0, width: 1180, height: 900)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            host.layoutSubtreeIfNeeded()
        }
        func capture(_ name: String) throws {
            guard BoardTests.setting("whycode_review_png") == "1" else { return }
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        func send(_ type: NSEvent.EventType, _ at: CGPoint) {
            (NSApp as! BoardTestApplication).send(type, at.x, at.y, to: window)
            flush()
        }
        flush()
        desk.showAcceptance(task)
        flush()
        flush()
        let first = canvas.visibleSpaces.first!
        precondition(first.reviewHeight != nil && canvas.drawing == nil)
        precondition(canvas.attachments(first).map(\.lastPathComponent) == ["Связи.csv", "Изменения.md"])
        func gallery(_ view: NSView) -> GalleryInput.Surface? {
            if let surface = view as? GalleryInput.Surface { return surface }
            return view.subviews.lazy.compactMap(gallery).first
        }
        guard let surface = gallery(host), let summaryFrame = first.summaryFrame else { fatalError("Missing gallery") }
        precondition(canvas.notes(.init(pan: .zero, zoom: 1)).contains(first.world(summaryFrame)))
        let area = surface.convert(surface.bounds, to: host)
        try capture("gallery-first")
        let next = CGPoint(x: area.maxX - 15, y: area.maxY - 16)
        send(.leftMouseDown, next)
        send(.leftMouseUp, next)
        precondition(canvas.gallerySelection[first.id] == first.blocks[3].id, "Next must change the screenshot")
        try capture("gallery-next")
        send(.leftMouseDown, next)
        send(.leftMouseUp, next)
        precondition(canvas.gallerySelection[first.id] == first.blocks[3].id, "End of gallery")
        let start = CGPoint(x: area.midX, y: area.midY)
        let end = CGPoint(x: start.x + 82, y: start.y)
        send(.leftMouseDown, start)
        send(.leftMouseDragged, end)
        send(.leftMouseUp, end)
        precondition(canvas.gallerySelection[first.id] == first.blocks[0].id, "Dragging right goes back")
        precondition(canvas.visibleSpaces[0].bounds == first.bounds && canvas.spaces[0].summaryFrame == nil)
        // Deliver only to this off-screen test window, through the same hit
        // testing that arbitrates between the canvas and the gallery.
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: 0, wheel2: -61, wheel3: 0)!
        // This is a plain trackpad gesture. Command-wheel belongs to canvas zoom.
        wheel.flags = []
        let location = host.convert(start, to: nil)
        wheel.location = CGPoint(x: location.x, y: NSScreen.screens.first!.frame.height - location.y)
        let app = NSApp as! BoardTestApplication
        let scroll = NSEvent(cgEvent: wheel)!
        app.simulatedEvent = scroll
        let hit = host.hitTest(location)
        window.sendEvent(scroll)
        app.simulatedEvent = nil
        flush()
        precondition(canvas.gallerySelection[first.id] == first.blocks[3].id, "Trackpad must page instead of panning: \(String(describing: hit)) \(scroll.locationInWindow) \(area)")
        precondition(surface.convert(surface.bounds, to: host) == area)
        print("Gallery passed: next, disabled boundary, drag back, horizontal scroll without panning")
        precondition(first.blocks.count == 5 && first.blocks[1].frame.minX == 690 && !first.collapsed)
        precondition(first.blocks[0].marks?.count == 2 && first.blocks[0].marks?.first?.text == "Разорвать связь")
        precondition(canvas.visibleSpaces.count == 1)
        canvas.undo()
        precondition(canvas.spaces.isEmpty)
        canvas.undo(redo: true)
        canvas.draw(on: first.id)
        canvas.tool = .select
        flush()
        try capture("free-board")
        let key = "board." + folder.path
        let camera = CanvasCamera(pan: CGSize(width: prefs.double(forKey: key + ".x"), height: prefs.double(forKey: key + ".y")),
                                  zoom: prefs.double(forKey: key + ".zoom"))
        let worker = desk.frames[task.id]!
        let showBoth = CanvasCamera.fitting(first.bounds.union(CGRect(x: first.bounds.minX - 900, y: first.bounds.minY, width: 900, height: 350)), in: CGSize(width: frame.width, height: frame.height - 150))
        func apply(_ value: CanvasCamera) {
            prefs.set(value.zoom, forKey: key + ".zoom")
            prefs.set(value.pan.width, forKey: key + ".x")
            prefs.set(value.pan.height, forKey: key + ".y")
            flush()
        }
        apply(showBoth)
        precondition(!worker.isEmpty && desk.frames[task.id]?.intersects(frame) == true)
        desk.collapseHandoff(task.id)
        flush()
        desk.showAcceptance(task)
        flush()
        apply(showBoth)
        try capture("worker-opening")
        for _ in 0..<6 { flush() }
        try capture("worker-connected")
        apply(camera)
        canvas.draw(on: first.id)
        canvas.tool = .select
        flush()
        let corner = camera.screen(first.world(first.blocks[1].frame))
        let resize = CGPoint(x: corner.maxX - 10, y: corner.maxY - 10)
        let larger = CGPoint(x: resize.x + 22, y: resize.y + 12)
        send(.leftMouseDown, resize)
        send(.leftMouseDragged, larger)
        send(.leftMouseUp, larger)
        let resized = canvas.spaces[0].blocks.first { $0.id == first.blocks[1].id }!
        precondition(resized.frame.width > first.blocks[1].frame.width && resized.frame.height > first.blocks[1].frame.height)
        canvas.undo()
        flush()
        let photo = camera.screen(first.world(first.anchorRect(first.blocks[0], store: canvas)))
        let note = camera.screen(first.world(first.blocks[1].frame))
        let a = CGPoint(x: note.minX + 8, y: note.midY)
        let b = CGPoint(x: photo.minX + photo.width * 0.815, y: photo.midY)
        canvas.tool = .arrow
        flush()
        send(.leftMouseDown, a)
        send(.leftMouseDragged, b)
        send(.leftMouseUp, b)
        guard let link = canvas.spaces[0].marks?.first else { fatalError("Missing arrow \(a) → \(b)") }
        precondition(link.start?.block == first.blocks[1].id && link.end?.block == first.blocks[0].id)
        canvas.tool = .text
        let point = CGPoint(x: photo.midX, y: photo.minY + photo.height * 0.25)
        flush()
        send(.leftMouseDown, point)
        send(.leftMouseUp, point)
        guard let field = window.firstResponder as? NSTextView, field.isFieldEditor else { fatalError("Expected caption field") }
        field.insertText("Моя пометка", replacementRange: field.selectedRange())
        window.makeFirstResponder(nil)
        flush()
        precondition(canvas.spaces[0].blocks[0].marks?.last?.text == "Моя пометка")
        let origin = first.resolved(link, store: canvas)!.points
        let grip = CGPoint(x: photo.midX - 45, y: photo.midY)
        let destination = CGPoint(x: grip.x - 32, y: grip.y + 10)
        send(.leftMouseDown, grip)
        send(.leftMouseDragged, destination)
        send(.leftMouseUp, destination)
        let moved = canvas.spaces[0].resolved(link, store: canvas)!.points
        precondition(origin[0] == moved[0] && abs(moved[1].x - origin[1].x + 32/camera.zoom) < 0.01, "Drag: \(origin) → \(moved)")
        canvas.undo()
        precondition(canvas.spaces[0].resolved(link, store: canvas)!.points == origin)
        canvas.selected = nil
        flush()
        try capture("free-annotated")
        canvas.tool = .text
        let empty = CGPoint(x: note.maxX + 70, y: note.midY)
        send(.leftMouseDown, empty)
        send(.leftMouseUp, empty)
        precondition(canvas.spaces[0].blocks.count == 6 && canvas.editing == canvas.spaces[0].blocks.last?.id)
        canvas.editing = nil
        canvas.updateText("Мой вывод", space: first.id, block: first.blocks[2].id)
        canvas.remove(first.id, block: first.blocks[1].id)
        canvas.draw(on: first.id)
        canvas.selected = first.blocks[3].marks?.first?.id
        canvas.changeSelected()
        desk.collapseHandoff(task.id)
        flush()
        precondition(canvas.drawing == nil, "Closing acceptance must release the drawing tools and wires")
        canvas.flush()
        let fresh = CanvasStore()
        fresh.open(folder)
        precondition(!fresh.readOnly && fresh.spaces[0].blocks[0].marks?.last?.text == "Моя пометка")
        var copy = task
        copy.ask("Уточни")
        precondition(desk.priorBoardContext(copy).contains("Prior board turn 0"))
        let patch = payload.replacingOccurrences(of: #""blocks":"#, with: #""base":0,"blocks":"#)
            .replacingOccurrences(of: "Разорвать связь", with: "Убрать связь")
            .replacingOccurrences(of: "Пропала только линия", with: "Исчезла только линия")
        copy.receiveWorker(1, final: patch.replacingOccurrences(of: #""base":0"#, with: #""base":9"#), fallback: "")
        let detached = CanvasStore().openHandoff(copy, root: folder, workflow: frame, pages: [])!
        precondition(!detached.blocks.contains { $0.text == "Мой вывод" })
        copy.receiveWorker(1, final: patch, fallback: "")
        let revised = fresh.openHandoff(copy, root: folder, workflow: frame, pages: [])!
        precondition(revised.blocks.count == 6 && revised.blocks.last!.title == "Агенты остались" && revised.blocks.last!.text.contains("Исчезла"))
        let marks = revised.blocks.first!.marks!
        precondition(marks.count == 3 && marks.first?.text == "Убрать связь" && marks[1].tool == .arrow && marks.last?.text == "Моя пометка")
        precondition(revised.blocks.first { $0.worker?.key == "after" }?.marks?.isEmpty == true)
        precondition(!revised.blocks.contains { $0.worker?.key == "how" })
        precondition(revised.blocks.contains { $0.text == "Мой вывод" })
        // A simultaneous title conflict on a marked image must not make
        // the next launch read-only by reusing the original annotation IDs.
        fresh.change(revised.id, revised.blocks[0].id) { $0.title = "Мой снимок" }
        copy.ask("Переименовать")
        copy.receiveWorker(2, final: patch.replacingOccurrences(of: #""base":0"#, with: #""base":1"#)
            .replacingOccurrences(of: #""title":"До""#, with: #""title":"Исходное состояние""#), fallback: "")
        let third = fresh.openHandoff(copy, root: folder, workflow: frame, pages: [])!
        precondition(third.blocks.contains { $0.title == "Мой снимок" })
        precondition(third.blocks.contains { $0.title == "Исходное состояние" })
        let done = CanvasStore()
        done.open(folder)
        done.archiveCompleted([task.id])
        precondition(!done.readOnly && done.spaces.isEmpty && done.archived.count == 3 && done.image(done.archived.last!.blocks.first!) != nil)
        print("Free board passed: native text, anchored arrow, undo, reload, stale base, edits, deletions, Done")
    }

    @MainActor static func testHandoffSocket(in folder: URL, prefs: UserDefaults, harnesses: Harnesses) throws {
        var task = BoardTask(id: "socket", title: "Связь задачи с Handoff", activity: "", agent: "Codex", phase: .needsYou)
        task.workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                                       base: String(repeating: "a", count: 40), number: 175, head: String(repeating: "b", count: 40))
        task.ask("Проверить связь")
        task.receiveWorker(0, final: #"{"goal":"Связь задачи с Handoff","done":["Линия закреплена на точке задачи."],"checks":[{"criterion":"Масштаб","result":"Проверено"}],"scenario":["Переместите задачу."],"artifacts":[],"actions":["merge"],"reason":"Готово"}"#, fallback: "")
        let desk = TaskDesk(tasks: [task])
        desk.managesWorktrees = false
        let canvas = CanvasStore()
        prefs.set(483.0, forKey: "build." + folder.path + ".x")
        prefs.set(554.0, forKey: "build." + folder.path + ".y")
        var project = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                   harnesses: harnesses, limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        project.keeps = false
        let host = NSHostingView(rootView: project.defaultAppStorage(prefs).environment(\.colorScheme, .dark))
        let frame = CGRect(x: 0, y: 0, width: 1240, height: 980)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ seconds: TimeInterval = 0.18) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            host.layoutSubtreeIfNeeded()
        }
        flush()
        desk.showAcceptance(task)
        flush()
        let board = canvas.handoffSpace(task)!
        canvas.change(board.id) {
            $0.origin.x += 1030 - board.bounds.minX
            $0.origin.y += 768 - board.bounds.minY
            $0.collapsed = true
        }
        canvas.drawing = nil
        let key = "board." + folder.path
        prefs.set(-192.0, forKey: key + ".x")
        prefs.set(76.0, forKey: key + ".y")
        prefs.set(0.9, forKey: key + ".zoom")
        flush(1)
        let card = desk.frames[task.id]!
        let crop = CGRect(x: card.midX - 115, y: card.maxY - 112, width: 440, height: 460).integral
        for (name, area) in [("handoff-task-build", host.bounds), ("handoff-task-port", crop)] {
            let image = host.bitmapImageRepForCachingDisplay(in: area)!
            host.cacheDisplay(in: area, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
    }

    @MainActor static func testReview(in folder: URL, prefs: UserDefaults) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent("review.png")
        try CanvasExamples.space(index: 1).blocks[0].imageData!.write(to: picture)
        let title = "whycode — очистка списка Tools & skills и проверка подключения Design Review к отдельным задачам в существующем проекте"
        var task = BoardTask(id: "review", title: title, activity: "", agent: "Codex", phase: .needsYou, mark: 7)
        task.ask("Проверить инструменты")
        let checks = (1...80).map { Handoff.Check(criterion: "Проект №\($0) · восстановление после перезапуска",
            result: "Сохранились задачи, связи и пользовательские инструкции. Удалённые навыки не добавились в запрос.") }
        let report = Handoff(goal: "Убрать лишние навыки и проверить привязку ревью.",
            done: ["В списке остались Session Recall и Git changes. Старые настройки больше не добавляют удалённые навыки в запросы."],
            checks: checks,
            scenario: ["Открой Tools & skills и проверь список инструментов.", "В Design Review выбери одну задачу и проверь связь на доске."],
            artifacts: ["review.png", "late.png"], actions: [.finish, .changes], reason: "Проверки прошли.",
            questions: ["Нужно ли разрешить выбор сразу нескольких задач для Design Review?"],
            board: .init(rows: [[.init(title: "Результат", source: .done)],
                                [.init(title: "Что проверить", source: .scenario)],
                                [.init(title: "Открытый вопрос", source: .questions)],
                                [.init(title: "Все проверки", source: .checks)],
                                [.init(title: "Снимок", image: 1)]]))
        let raw = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        task.receiveWorker(0, final: raw, fallback: "")
        precondition(task.handoff == report && title.count > 90)
        var older = report
        older.questions = nil
        older.board = nil
        precondition(older.highlights.map(\.id) == [.done, .scenario, .checks])
        older.board = .init(rows: [[.init(title: "Открытые вопросы", markdown: "Сколько задач?")]])
        precondition(older.highlights.first { $0.id == .questions }?.items == ["Сколько задач?"] && !older.unplaced.contains { $0.id == .questions })
        precondition(report.highlights.map(\.id) == [.done, .scenario, .questions, .checks])
        precondition(report.highlights.last?.items.count == 80 && report.highlights.last?.title == "Все проверки")
        let repeated = Handoff(goal: "Goal", done: ["Done", "Done"], checks: checks,
                               scenario: ["Try", "Try "], artifacts: [])
        precondition(repeated.highlights.prefix(2).map(\.items) == [["Done"], ["Try"]])
        var legacyTask = task
        legacyTask.chat[0].flow = .handoff(repeated)
        let legacyBoard = CanvasStore().openHandoff(legacyTask, root: nil, workflow: .zero, pages: [])!
        precondition(legacyBoard.blocks[0].text == "- Done" && legacyBoard.blocks[1].text == "- [ ] Try")
        let large = Handoff(goal: "Goal", done: ["1", "2", "3", "4"], checks: checks,
                            scenario: ["4"], artifacts: [])
        precondition(large.highlights.first?.items == large.done && !large.highlights.contains { $0.id == .scenario })
        var twin = BoardTask(id: "twin", title: title, activity: "", agent: "Codex", phase: .needsYou)
        twin.draft = "Separate draft"
        let workflow = folder.appendingPathComponent("workflow.json")
        let desk = TaskDesk()
        desk.openWorkflow(workflow)
        desk.tasks = [task, twin]
        desk.managesWorktrees = false
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [HarnessModel(id: "test", name: "Test")], checked: Date())
        let api = HarnessModel(id: "anthropic/claude-test", name: "Test API")
        let cli = HarnessInfo(kind: .claude, path: "/fake", models: [], checked: Date())
        prefs.set(try JSONEncoder().encode([info, cli]), forKey: "harnesses.v3")
        let router = RouterConnection(store: prefs, read: { throw RouterError.missing }, write: { _ in },
                                      inspect: { _, _ in (RouterAccount(remaining: 1, expires: nil), [api]) })
        Task { try await router.connect("test", makeDefault: false) }
        let harnesses = Harnesses(store: prefs, router: router) {
            $0 == .codex ? info : ($0 == .claude ? cli : HarnessInfo(kind: $0, checked: Date()))
        }
        let canvas = CanvasStore()
        canvas.open(folder)
        var project = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                   harnesses: harnesses, limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        project.keeps = false
        let host = NSHostingView(rootView: project.defaultAppStorage(prefs).environment(\.colorScheme, .dark))
        let frame = CGRect(x: 0, y: 0, width: 924, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ delay: TimeInterval = 0.08) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            (NSApp as! BoardTestApplication).send(type, x, y, to: window)
            flush()
        }
        func click(_ x: CGFloat, _ y: CGFloat) {
            send(.leftMouseDown, x, y)
            send(.leftMouseUp, x, y)
        }
        func editor(_ root: NSView) -> MessageEditor.Editor? {
            if let text = root as? MessageEditor.Editor, text.input?.label == "Message to this worker" { return text }
            return root.subviews.lazy.compactMap(editor).first
        }
        func screenshot(_ name: String) throws {
            guard BoardTests.setting("whycode_review_png") == "1" else { return }
            let rect = host.bounds
            let image = host.bitmapImageRepForCachingDisplay(in: rect)!
            host.cacheDisplay(in: rect, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        flush()
        desk.showAcceptance(task)
        flush(1.0)
        precondition(canvas.visibleSpaces.count == 1 && editor(host) != nil)
        let board = canvas.spaces[0]
        precondition(board.title == title && board.blocks.count == 6 && report.unplaced.isEmpty)
        precondition(board.blocks[3].text.contains("Проект №80") && board.blocks[4].text.contains("late.png"))
        precondition(board.blocks.last?.isImage == true && board.blocks.last?.artifact == "review.png")
        precondition(canvas.attachments(board).isEmpty && board.unavailable == [])
        try screenshot("review")
        let initialField = editor(host)!
        let initialPosition = initialField.convert(initialField.bounds, to: host)
        canvas.change(board.id) { $0.origin.x += 32; $0.origin.y += 50 }
        flush()
        let moved = initialField.convert(initialField.bounds, to: host)
        precondition(moved.minX == initialPosition.minX + 32 && moved.minY == initialPosition.minY + 50)
        desk.showAcceptance(task)
        flush()
        precondition(canvas.spaces.count == 1 && editor(host) === initialField)
        var received: [String] = []
        desk.workers[task.id] = OrchestratorRun { _, _, prompt, _, _ in
            received.append(prompt)
            return Process()
        }
        desk.workers[twin.id] = OrchestratorRun { _, _, _, _, _ in fatalError("Wrong worker") }
        let draft = "Проверь  ещё и вторую задачу."
        func fieldFrame() -> CGRect {
            let field = editor(host)!
            return field.convert(field.bounds, to: host)
        }
        // A paid choice is still explicit. Both the picker and consent belong
        // to the same header and cancellation cannot launch the mock reviewer.
        let paid = WorkflowNode(id: "paid", mark: 3, name: "Design", member: SupportMember(.claude, api), links: [task.id])
        let local = WorkflowNode(id: "local", mark: 4, name: "Review", member: SupportMember(.codex, info.models[0]), links: [task.id])
        let idleHeight = canvas.visibleSpaces[0].headerHeight
        desk.nodes = [paid, local]
        flush()
        desk.showAcceptance(task)
        flush()
        let boxBeforeReview = fieldFrame()
        let height = canvas.visibleSpaces[0].headerHeight
        precondition(desk.handoffReviews(task, harnesses).count == 2 && !desk.canFinish(task))
        click(boxBeforeReview.minX + 26, boxBeforeReview.minY - 22)
        try screenshot("review-picker")
        precondition(canvas.visibleSpaces[0].headerHeight > height && window.attachedSheet == nil)
        click(boxBeforeReview.minX + 26, boxBeforeReview.minY - 22)
        precondition(canvas.visibleSpaces[0].headerHeight == height)
        desk.nodes = [paid]
        flush()
        click(boxBeforeReview.minX + 26, boxBeforeReview.minY - 22)
        try screenshot("review-consent")
        precondition(canvas.visibleSpaces[0].headerHeight > height && window.attachedSheet == nil && !desk.nodes[0].busy)
        let controls = canvas.visibleSpaces[0].headerHeight - height
        let replyBox = editor(host)!.enclosingScrollView!
        let replyBounds = replyBox.convert(replyBox.bounds, to: host)
        click(replyBounds.maxX + 16, replyBounds.maxY + height - idleHeight + controls / 2)
        precondition(canvas.visibleSpaces[0].headerHeight == height && desk.nodes[0].results.isEmpty)
        click(boxBeforeReview.minX + 26, boxBeforeReview.minY - 22)
        desk.nodes = []
        flush()
        precondition(canvas.visibleSpaces[0].headerHeight == idleHeight && desk.canFinish(task))
        let field = editor(host)!
        let scrollField = field.enclosingScrollView!
        func press(_ key: UInt16, _ characters: String) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: key)!
                let app = NSApp as! BoardTestApplication
                app.simulatedEvent = event
                window.sendEvent(event)
                app.simulatedEvent = nil
            }
            flush()
        }
        let box = scrollField.convert(scrollField.bounds, to: host)
        precondition(!scrollField.hasVerticalScroller && box.height == 38)
        // NSTextView tracks the mouse until mouseUp. Click just inside the border, above the glyphs.
        let location = NSPoint(x: box.midX, y: frame.height - box.minY - 3)
        NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!, atStart: true)
        click(box.midX, box.minY + 3)
        precondition(window.firstResponder === field, "The whole Feedback field must accept typing")
        press(49, " ")
        precondition(field.string == " " && received.isEmpty)
        click(box.maxX + 48, box.midY)
        precondition(received.isEmpty && desk.task(task.id)?.draft == " ")
        click(box.midX, box.minY - 66)
        precondition(window.firstResponder !== field, "Clicking the title must not keep the feedback ring")
        try screenshot("title-click")
        precondition(box.maxY < frame.midY, "The reply belongs under the board title")
        NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!, atStart: true)
        click(box.midX, box.minY + 3)
        precondition(window.firstResponder === field, "Feedback directly accepts focus")
        field.selectAll(nil)
        field.insertText("Проверь", replacementRange: field.selectedRange())
        flush()
        press(49, " ")
        press(49, " ")
        field.insertText("ещё", replacementRange: field.selectedRange())
        press(49, " ")
        field.insertText("и вторую задачу.", replacementRange: field.selectedRange())
        flush()
        precondition(desk.task(task.id)?.draft == draft && desk.task(twin.id)?.draft == twin.draft)
        let line = field.layoutManager!.usedRect(for: field.textContainer!)
        precondition(abs(field.textContainerOrigin.y + line.midY - box.height / 2) <= 1)
        precondition(!scrollField.hasVerticalScroller && scrollField.contentView.bounds.minY == 0)
        try screenshot("review-typed")
        press(36, "\r")
        precondition(!scrollField.hasVerticalScroller && scrollField.contentView.bounds.minY == 0)
        precondition(scrollField.bounds.height > box.height && received.isEmpty)
        field.insertText(String(repeating: "Строка\n", count: 10), replacementRange: field.selectedRange())
        flush()
        precondition(scrollField.hasVerticalScroller && scrollField.bounds.height == 108)
        field.setSelectedRange(NSRange(location: draft.utf16.count, length: field.string.utf16.count - draft.utf16.count))
        field.deleteBackward(nil)
        flush()
        precondition(field.string == draft && !scrollField.hasVerticalScroller && scrollField.contentView.bounds.minY == 0)
        window.makeFirstResponder(nil)
        canvas.change(board.id) { $0.collapsed = true }
        flush()
        try screenshot("collapsed")
        precondition(editor(host) == nil)
        precondition(canvas.spaces[0].bounds.height < board.bounds.height)
        desk.flushWorkflow()
        let reopened = TaskDesk()
        reopened.openWorkflow(workflow)
        precondition(reopened.task(task.id)?.draft == draft && reopened.task(task.id)?.handoff == report)
        desk.collapseHandoff(task.id)
        flush(0.3)
        desk.showAcceptance(desk.task(task.id)!)
        flush(1.0)
        precondition(canvas.spaces.first?.id == board.id)
        precondition(!canvas.spaces[0].collapsed)
        try screenshot("reopened")
        precondition(canvas.visibleSpaces.count == 1 && canvas.spaces.count == 1 && editor(host)?.string == draft)
        click(fieldFrame().maxX + 48, fieldFrame().midY)
        precondition(received.count == 1 && received[0].contains(draft), "Expected one submission to the original worker")
        precondition(desk.task(twin.id) == twin && desk.task(task.id)?.draft.isEmpty == true)
        precondition(desk.task(task.id)?.chat.last?.worker?.model == "test")
        precondition(desk.task(task.id)?.chat.last?.request == draft && desk.handoffPages.isEmpty)
        try testFreeBoard(in: folder.appendingPathComponent("free"), prefs: prefs, harnesses: harnesses)
        if BoardTests.setting("whycode_review_png") == "1" {
            try testHandoffSocket(in: folder.appendingPathComponent("socket"), prefs: prefs, harnesses: harnesses)
        }
        print("Review passed: long title, 80 checks, fold, reopen, expand, draft and targeted feedback")
    }

    /// The canvas menu keeps every former toolbar action, in one place and in a fixed order.
    @MainActor static func testBoardMenu() {
        var state = BoardMenuState(hasProject: true, zoom: 0.78, done: 3, pending: 2)
        precondition(state.sections == [[.node, .tools], [.done, .triggers, .boards], [.actualSize, .center], [.settings]])
        precondition(Set(state.sections.joined()) == Set(BoardMenuItem.allCases), "No action is lost")
        precondition(state.count(.done) == 3 && state.count(.triggers) == 2 && state.count(.node) == nil)
        precondition(state.value(.actualSize) == "78%" && state.enabled(.actualSize))
        precondition(BoardMenuItem.allCases.allSatisfy(state.enabled), "Everything works on an open board")
        precondition(!BoardMenuItem.triggers.symbol.contains("bolt"), "Triggers are not drawn as a bolt")
        precondition(Set(BoardMenuItem.allCases.map(\.symbol)).count == BoardMenuItem.allCases.count, "Every row has its own icon")
        precondition(BoardMenuItem.center.shortcut == "⌘0" && BoardMenuItem.actualSize.shortcut == "⇧⌘0" && BoardMenuItem.settings.shortcut == "⌘,")

        state.covered = true
        precondition(BoardMenuItem.allCases.filter(state.enabled) == [.center, .settings], "A chat over the board leaves only the view and Settings")
        state.covered = false
        state.done = 0; state.pending = 0
        precondition(state.count(.done) == nil && state.count(.triggers) == nil, "Zero is not shown")
        state.zoom = 1
        precondition(!state.enabled(.actualSize) && state.value(.actualSize) == "100%")
        state.zoom = .nan
        precondition(state.percent == 100, "A broken saved zoom reads as life size")

        let welcome = BoardMenuState(hasProject: false, done: 4, pending: 1)
        precondition(welcome.sections == [[.actualSize, .center], [.settings]], "Without a project only the view and Settings")
        precondition(!welcome.enabled(.node) && !welcome.enabled(.boards) && welcome.enabled(.settings))

        // The rows that open a shelf panel read as selected while it is open, Done also on a record.
        precondition(BoardMenuItem.node.title == "Node" && BoardMenuItem.node.isOpen(.worker))
        precondition(BoardMenuItem.node.isOpen(.builder(nil)) && !BoardMenuItem.node.isOpen(.builder("agent")))
        precondition(BoardMenuItem.tools.isOpen(.library))
        precondition(BoardMenuItem.done.isOpen(.done) && BoardMenuItem.done.isOpen(.record("task")))
        precondition(!BoardMenuItem.triggers.isOpen(.done) && !BoardMenuItem.done.isOpen(nil))
    }

    // Exercise keyboard feedback without making the offscreen window key.
    @MainActor private final class CardWindow: NSWindow {
        var testFocus = false
        override var canBecomeKey: Bool { testFocus || super.canBecomeKey }
        override var isKeyWindow: Bool { testFocus || super.isKeyWindow }
    }

    @MainActor static func testNodeCards(in folder: URL, appearanceOnly: Bool = false, inspectorOnly: Bool = false) throws {
        let suite = "whycode.Cards." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "astra", name: "GPT-6.3-Astra", efforts: ["low", "medium", "high"],
                                 defaultEffort: "high", speeds: [.init(id: "fast", name: "Fast")],
                                 window: 272000, maxWindow: 512000)
        var alternative = model
        alternative.id = "gpt"
        alternative.name = "GPT-6"
        let third = HarnessModel(id: "sol", name: "GPT-6.2-Sol")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [model, third, alternative], checked: Date())
        let neon = HarnessModel(id: "gemini-4-neon", name: "Gemini 4 Neon", efforts: ["low", "medium", "high", "xhigh"], defaultEffort: "high")
        let agy = HarnessInfo(kind: .antigravity, path: "/fake", models: [neon], checked: Date())
        let catalog = inspectorOnly ? [info, agy] : [info]
        prefs.set(try JSONEncoder().encode(catalog), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: prefs) { kind in
            catalog.first { $0.kind == kind } ?? HarnessInfo(kind: kind, checked: Date())
        }
        let desk = TaskDesk()
        let file = folder.appendingPathComponent("workflow.json")
        desk.openWorkflow(file)
        desk.support.skills = SkillLibrary(file: folder.appendingPathComponent("skills.json"))
        let skill = BoardSkill(name: "Design Review", instructions: "Review the interface.")
        try desk.support.skills.save(skill)
        let member = SupportMember(.codex, model)
        var review = NodeTemplate.review.make(desk, member: member)
        review.name = "Design Review"
        review.mark = 7
        review.tools = [skill.tool]
        review.instruction = "Открой снимки из Handoff. Проверь сценарий, выбор компонентов, лишний текст, вёрстку, отклик и плавность. Раздели «сломано» и «не проверено», укажи, как перепроверить."
        var report = NodeTemplate.report.make(desk, member: member)
        report.name = "Summary"
        report.mark = 4
        desk.nodes = [review, report]
        let workers = CGRect(x: 20, y: 12, width: 370, height: 360)
        NodeLayout.placeLegacyChecks(desk, workers: workers)
        let saved = desk.nodes
        NodeLayout.placeLegacyChecks(desk, workers: workers.offsetBy(dx: 30, dy: 90))
        precondition(saved == desk.nodes && saved.allSatisfy { $0.origin != nil })
        let held = NodeLayout(workers: workers, nodes: saved, held: [review.id: CGSize(width: -15, height: 20)], zoom: 0.5)
        precondition(held.rects[review.id]?.origin == CGPoint(x: -10, y: 436))
        precondition(held.rects[report.id]?.origin == CGPoint(x: 284, y: 396))
        precondition(held.bounds.contains(held.rects[review.id]!))
        desk.nodes[0].origin = CGPoint(x: 276, y: 12)
        desk.nodes[1].origin = CGPoint(x: 276, y: 212)
        for (kind, mark, x, y, name) in [(NodeTemplate.orchestrator, 15, 12, 12, ""), (.explorer, 5, 12, 212, ""),
                                        (.custom, 1, 12, 412, "Consilium"), (.custom, 8, 276, 412, "Research"),
                                        (.triggerCreator, 3, 540, 412, "")] {
            var node = kind.make(desk, member: member)
            if kind == .custom { node.name = name }
            if name == "Consilium" { node.colleagues = [SupportMember(.codex, alternative), SupportMember(.codex, third)] }
            node.mark = mark
            node.origin = CGPoint(x: x, y: y)
            desk.nodes.append(node.constrained)
        }
        var joint = NodeTemplate.review.make(desk, member: member)
        joint.name = "Code Review"
        joint.colleague = SupportMember(.codex, alternative)
        joint.mark = 17
        joint.origin = CGPoint(x: 804, y: 412)
        desk.nodes.append(joint)
        var task = TaskSamples.samples[0]
        task.workspace = TaskWorkspace(key: UUID(), repository: AppBuild.repository, target: "main",
                                       base: String(repeating: "a", count: 40), number: 142, head: String(repeating: "b", count: 40))
        task.chat[task.chat.count - 1].flow = .handoff(Handoff(goal: "Fix login", done: ["Fixed redirect"],
            checks: [], scenario: ["Open login"], artifacts: []))
        desk.tasks = [task]
        precondition(desk.setWire(from: task.id, to: review.id, both: false, fromSide: .left, toSide: .right))
        let wire = desk.wires
        prefs.set(540.0, forKey: "tasks." + folder.path + ".x")
        prefs.set(1076.0, forKey: "build." + folder.path + ".x")
        prefs.set(460.0, forKey: "build." + folder.path + ".y")
        var board = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()), desk: desk,
                                 harnesses: harnesses, limits: WeeklyLimits { _, _ in [] })
        board.keeps = false
        let host = NSHostingView(rootView: board.defaultAppStorage(prefs).environment(\.colorScheme, .light))
        let frame = CGRect(x: 0, y: 0, width: 1408, height: 680)
        let window = CardWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ delay: TimeInterval = 0.08) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in target: NSWindow? = nil) {
            (NSApp as! BoardTestApplication).send(type, x, y, to: target ?? window)
            flush()
        }
        func click(_ x: CGFloat, _ y: CGFloat, in target: NSWindow? = nil) {
            send(.leftMouseDown, x, y, in: target)
            send(.leftMouseUp, x, y, in: target)
            flush(0.28)
        }
        let snapshots = inspectorOnly || appearanceOnly || BoardTests.setting("whycode_cards_png") == "1"
        func capture(_ name: String, _ rect: CGRect? = nil, in source: NSView? = nil) throws {
            guard snapshots else { return }
            let host = source ?? host
            let area = rect ?? host.bounds
            let bitmap = host.bitmapImageRepForCachingDisplay(in: area)!
            host.cacheDisplay(in: area, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        flush(0.45)
        if inspectorOnly {
            let second = TaskSamples.samples[1]
            desk.tasks.append(second)
            precondition(desk.setWire(from: second.id, to: review.id, both: false))
            let links = desk.wires
            desk.nodes[0].member = SupportMember(.antigravity, neon)
            desk.nodes[0].instruction = "Прочитай ~/.codex/skills/design-review/SKILL.md и проведи Design Review. Открой снимки из Handoff. Проверь сценарий, выбор компонентов, лишний текст, вёрстку, отклик и плавность. Если есть дефект или не хватает доказательств, верни CHANGES. Раздели «сломано» и «не проверено», укажи, как перепроверить."
            for id in [task.id, second.id] {
                desk.nodes[0].results[id] = .init(id: UUID(), revision: 0, status: .changes)
            }
            let initial = desk.nodes[0]
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .dark)
            desk.support.panel = .builder(review.id)
            flush(0.55)
            let right = frame.width
            let panel = CGRect(x: right - 406, y: 0, width: 406, height: 385)
            try capture("inspector-neon", panel)
            precondition(desk.nodes[0] == initial)
            // Linked and unlinked tasks must add neither rows nor a connection menu.
            func size(_ owner: TaskDesk) -> NSSize {
                let content = VStack(alignment: .leading, spacing: 12) {
                    NodeInspector(desk: owner, harnesses: harnesses, limits: board.limits, id: review.id)
                }.frame(width: 354).defaultAppStorage(prefs)
                return NSHostingView(rootView: content).fittingSize
            }
            let empty = TaskDesk()
            empty.support.skills = desk.support.skills
            empty.nodes = [initial]
            precondition(size(empty) == size(desk), "Task rows changed the inspector height")
            send(.leftMouseDown, right - 205, 119)
            try capture("inspector-pressed", panel)
            send(.leftMouseUp, right - 205, 119)
            flush(0.28)
            guard let list = window.childWindows?.first(where: { $0.isVisible }) else {
                fatalError("Missing inspector model picker")
            }
            try capture("inspector-models", in: list.contentView)
            click(list.frame.width / 2, 102, in: list)
            precondition(desk.nodes[0].member == member && desk.nodes[0].results.isEmpty)
            try capture("inspector-codex", CGRect(x: right - 406, y: 0, width: 406, height: 455))
            click(right - 277, 156)
            click(right - 108, 192)
            click(right - 239, 228)
            let choice = desk.nodes[0].member!.choice
            precondition(choice.effort == "low" && choice.window > 272000 && choice.speed == "fast", "Got \(choice)")
            precondition(desk.wires == links && desk.nodes[0].tools == review.tools && desk.support.panel == .builder(review.id))
            desk.flushWorkflow()
            let restored = TaskDesk()
            restored.openWorkflow(file)
            precondition(restored.nodes[0].member?.choice == choice && restored.wires == links)
            desk.nodes[0].results[task.id] = .init(id: UUID(), revision: task.chat.count, status: .running)
            let running = desk.nodes[0]
            flush()
            click(right - 205, 119)
            click(right - 108, 156)
            click(right - 239, 228)
            precondition(desk.nodes[0] == running && window.childWindows?.contains(where: { $0.isVisible }) != true)
            try capture("inspector-busy", CGRect(x: right - 406, y: 0, width: 406, height: 455))
            desk.nodes[0].results = [:]
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .light)
            flush(0.4)
            try capture("inspector-light", CGRect(x: right - 406, y: 0, width: 406, height: 455))
            desk.support.panel = .builder(joint.id)
            flush(0.4)
            try capture("inspector-team", CGRect(x: right - 406, y: 0, width: 406, height: 544))
            click(right - 276, 311)
            let team = desk.nodes.first { $0.id == joint.id }!
            precondition(team.member == member && team.colleague?.effort == "low", "Independent participant settings")
            click(right - 365, 28)
            precondition(desk.support.panel == .builder(nil))
            print("Inspector passed: model, reasoning, context, speed, reload, two links, busy state, team and back")
            return
        }
        try capture("workflow-cards")
        if snapshots {
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .dark)
            flush(0.4)
            try capture("workflow-dark")
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .light)
            flush(0.4)
        }
        func captureTools() throws {
            desk.support.toolDestination = task.id
            desk.support.panel = .library
            flush(0.45)
            try capture("workflow-tools")
        }
        // Render without pointer events so visual review does not depend on
        // the offscreen window participating in a native drag session.
        if appearanceOnly {
            let library = desk.support.skills
            precondition(BoardTool.available == [.recall] && library.contains(skill.tool))
            for retired in [BoardTool.git, .review, .research, .tests] {
                precondition(!library.contains(retired) && library.dropped(retired.token) == nil)
            }
            precondition(AgentMark.count == 100 && (1...100).allSatisfy { AgentMark.image($0) != nil })
            try captureTools()
            desk.support.panel = .builder(nil)
            flush(0.35)
            let panel = CGRect(x: frame.width - 402, y: 0, width: 402, height: frame.height)
            try capture("add-node", panel)
            desk.support.panel = .compose(.custom)
            flush(0.55)
            try capture("new-node", panel)
            desk.support.panel = .configure(desk.nodes[4].id)
            flush(0.55)
            try capture("team-editor", panel)
            print("Card appearance: light, dark and worker tools captured, catalog and 100 icons checked")
            return
        }
        func iconClick(_ id: String, _ mark: Int, _ occupied: Int, _ name: String) throws {
            let frame = desk.frames[id]!
            func current() -> Int? { desk.nodes.first { $0.id == id }?.mark ?? desk.task(id)?.shownMark }
            let previous = current()
            click(frame.minX + 25, frame.minY + 25)
            guard let popover = window.childWindows?.first(where: { $0.isVisible }) else {
                fatalError("Missing icon picker at \(frame)")
            }
            try capture(name, in: popover.contentView)
            func choose(_ number: Int) {
                let column = (number - 1) % 10, row = (number - 1) / 10
                click(popover.frame.width / 2 - 162 + CGFloat(column * 36), 68 + CGFloat(row * 36), in: popover)
            }
            choose(occupied)
            precondition(popover.isVisible && current() == previous)
            choose(mark)
            precondition(!popover.isVisible && current() == mark,
                         "Choice \(mark) failed, frame \(popover.frame)")
            precondition(desk.frames[id] == frame && desk.chat == nil && desk.support.panel == nil)
        }
        let workerCard = desk.frames[task.id]!
        send(.leftMouseDown, workerCard.minX + 25, workerCard.minY + 25)
        // The native drag session enters a nested event loop. Queue its release in this test app only.
        let release = NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: workerCard.minX + 60,
            y: window.frame.height - workerCard.minY - 35), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
        NSApp.postEvent(release, atStart: true)
        send(.leftMouseDragged, workerCard.minX + 60, workerCard.minY + 35)
        // A private offscreen window may skip the nested drag loop. In that case
        // finish this gesture with its own queued release before the next click.
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            precondition(up.windowNumber == window.windowNumber && up.locationInWindow == release.locationInWindow)
            let app = NSApp as! BoardTestApplication
            app.simulatedEvent = up
            window.sendEvent(up)
            app.simulatedEvent = nil
        }
        flush(0.3)
        precondition(desk.frames[task.id] == workerCard, "A nearby wire stole the icon drag and panned the board")
        precondition(window.childWindows?.contains(where: { $0.isVisible }) != true && desk.tasks[0].mark == task.mark)
        let delivery = UUID()
        desk.traffic.send(.message(task.id, review.id), id: delivery, duration: 0.1, senderMark: task.mark)
        try iconClick(task.id, 100, 4, "picker-dark")
        precondition(desk.tasks[0].shownTitle == task.shownTitle)
        try capture("workflow-picked")
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .dark)
        flush(0.4)
        try iconClick(review.id, 10, 100, "picker-light")
        try capture("workflow-picked-dark")
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = board.defaultAppStorage(prefs).environment(\.colorScheme, .light)
        flush(0.4)
        desk.traffic.cancel(delivery)
        let changed = TaskDesk()
        changed.openWorkflow(file)
        precondition(changed.tasks.first?.shownMark == 100 && changed.nodes.first?.mark == 10)
        precondition(changed.tasks.first?.shownTitle == task.shownTitle && changed.nodes.first?.name == review.name)
        print("Icon picker passed: drag, worker, occupied IDs, last row, same color, check and reload")
        if snapshots {
            try captureTools()
            desk.support.panel = .configure(review.id)
            flush(0.45)
            try capture("workflow-builder")
            click(frame.width - 350, 140)
            guard let popover = window.childWindows?.first(where: { $0.isVisible }) else {
                fatalError("Builder picker did not open")
            }
            click(popover.frame.width / 2 - 162, 68 + 36 * 3, in: popover)
            try capture("builder-preview")
            click(frame.width - 65, frame.height - 40)
            precondition(desk.nodes[0].mark == 31)
            desk.support.panel = nil
            flush(0.35)
        }
        for i in [0, 1] {
            let start = desk.nodes[i].origin!
            let rect = desk.frames[desk.nodes[i].id]!
            send(.leftMouseDown, rect.midX, rect.midY)
            send(.leftMouseDragged, rect.midX - 14, rect.midY + 10)
            send(.leftMouseUp, rect.midX - 14, rect.midY + 10)
            precondition(desk.nodes[i].origin == CGPoint(x: start.x - 14, y: start.y + 10),
                         "Drag \(i): \(rect), \(start) -> \(String(describing: desk.nodes[i].origin))")
            precondition(desk.support.panel == nil && desk.wires == wire)
        }
        let card = desk.frames[review.id]!
        if BoardTests.setting("whycode_cards_png") == "1" {
            let box = card.insetBy(dx: -10, dy: -10)
            window.testFocus = true
            window.makeFirstResponder(host)
            for index in 0..<5 {
                window.selectNextKeyView(nil)
                flush()
                try capture("focus-\(index)", box)
            }
            window.testFocus = false
        }
        send(.leftMouseDown, card.maxX - 45, card.maxY - 26)
        try capture("review-pressed", card.insetBy(dx: -10, dy: -10))
        send(.leftMouseUp, card.maxX - 45, card.maxY - 26)
        flush(0.3)
        precondition(desk.support.panel == .builder(review.id), "Review opens its inspector")
        try capture("linked-review", CGRect(x: frame.width - 410, y: 0, width: 410, height: 360))
        click(frame.width - 368, 29)
        precondition(desk.support.panel == .builder(nil), "Back opens the palette")
        desk.support.panel = nil
        flush(0.3)
        click(card.minX + 52, card.minY + 57)
        guard let list = window.childWindows?.first(where: { $0.isVisible }) else { fatalError("Missing card model picker") }
        click(list.frame.width / 2, list.frame.height - 22, in: list)
        precondition(desk.nodes[0].member?.model == alternative.id && desk.support.panel == nil)
        click(card.minX + 99, card.maxY - 27)
        precondition(desk.nodes[0].member?.speed == "fast" && desk.wires == wire)
        click(card.minX + 27, card.maxY - 27)
        try capture("review-parameter", card.insetBy(dx: -10, dy: -10))
        click(card.minX + 31, card.maxY - 64)
        precondition(desk.nodes[0].member?.effort == "low" && desk.frames[review.id] == card)
        click(card.minX + 63, card.maxY - 27)
        click(card.minX + 110, card.maxY - 64)
        precondition((desk.nodes[0].member?.window ?? 0) > 272000 && desk.frames[review.id] == card)
        desk.nodes[0].results[task.id] = .init(id: UUID(), revision: task.chat.count, status: .running)
        flush()
        let running = desk.nodes[0]
        click(card.minX + 99, card.maxY - 27)
        desk.chooseNodeModel(review.id, choice: member.choice, harnesses: harnesses)
        precondition(desk.nodes[0] == running && desk.support.panel == nil)
        try capture("review-busy", card.insetBy(dx: -10, dy: -10))
        click(card.maxX - 45, card.maxY - 26)
        precondition(desk.support.panel == .builder(review.id), "A busy check still opens its settings")
        desk.support.panel = nil
        flush(0.3)
        desk.nodes[0].results[task.id]?.status = .approved
        let settings = HarnessChoice(harness: .codex, model: alternative.id, effort: "medium", speed: "fast", window: 400000)
        desk.chooseNodeModel(review.id, choice: settings, harnesses: harnesses)
        precondition(desk.nodes[0].results.isEmpty && desk.nodes[0].member?.choice == settings)
        desk.chooseNodeModel(report.id, choice: settings, harnesses: harnesses)
        let trio = desk.nodes[4]
        desk.chooseNodeModel(trio.id, choice: member.choice, harnesses: harnesses, index: 1)
        precondition(desk.nodes[4] == trio)
        desk.chooseNodeModel(trio.id, choice: settings, harnesses: harnesses, index: 1)
        precondition(desk.nodes[4].member == member && desk.nodes[4].colleague?.choice == settings)
        desk.flushWorkflow()
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(reopened.nodes == desk.nodes && reopened.wires == wire && reopened.saveError == nil)
        // The palette opens the generic editor without starting a worker.
        let count = desk.tasks.count
        desk.support.panel = .builder(nil)
        flush(0.45)
        click(frame.width - 218, 88)
        precondition(desk.support.panel == .compose(.custom) && desk.tasks.count == count && desk.pending == nil)
        desk.support.panel = .configure(trio.id)
        flush(0.55)
        click(frame.width - 51, 449) // remove the third participant
        click(frame.width - 218, 448) // add another model
        guard let picker = window.childWindows?.first(where: { $0.isVisible }) else {
            fatalError("Missing Add model picker")
        }
        click(picker.frame.width / 2, 102, in: picker)
        precondition(picker.isVisible, "The leader cannot be picked twice")
        click(picker.frame.width / 2, 132, in: picker)
        precondition(!picker.isVisible)
        click(frame.width - 128, 449) // promote the new participant
        click(frame.width - 58, 642)
        precondition(desk.support.panel == nil && desk.nodes[4].participants.map(\.model) == [third.id, alternative.id, model.id])
        print("New Node passed: no worker, remove, add, duplicate blocked, promote and save")
        desk.removeWire(wire[0])
        desk.tasks = []
        desk.chooseNodeModel(review.id, choice: member.choice, harnesses: harnesses)
        flush(0.35)
        click(card.midX, card.midY)
        precondition(desk.support.panel == .builder(review.id))
        try capture("project-node", CGRect(x: frame.width - 410, y: 0, width: 410, height: 398))
        desk.nodes[0].instruction = String(repeating: review.instruction + "\n", count: 15)
        flush()
        try capture("long-inspector", CGRect(x: frame.width - 410, y: 0, width: 410, height: frame.height))
        desk.nodes[0].instruction = review.instruction
        flush()
        click(frame.width - 57, 82)
        precondition(desk.support.panel == .configure(review.id))
        if BoardTests.setting("whycode_cards_png") == "1" {
            // The offscreen window has no system cursor. Render the same picker
            // style with the existing preview flag, including the disabled case.
            func sample(pointed: Bool, locked: Bool) -> some View {
                var view = OrchestratorCard(key: "test", harnesses: harnesses, limits: WeeklyLimits { _, _ in [] })
                view.title = review.name
                view.boardAgent = review
                view.showingPointed = pointed ? .model : nil
                view.busyAgent = locked
                return view.environment(desk).frame(width: review.cardSize.width, height: review.cardSize.height)
            }
            let samples = HStack(spacing: 16) {
                sample(pointed: false, locked: false)
                sample(pointed: true, locked: false)
                sample(pointed: false, locked: true)
                sample(pointed: true, locked: true)
            }.padding(16).background(Color.white).defaultAppStorage(prefs)
            let preview = NSHostingView(rootView: samples)
            window.contentView = preview
            window.setContentSize(preview.fittingSize)
            flush(0.3)
            let image = preview.bitmapImageRepForCachingDisplay(in: preview.bounds)!
            preview.cacheDisplay(in: preview.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/model-states.png"))
        }
        print("Node cards passed: migration, drag, links, navigation, model, speed, busy, approval reset, two seats and reload")
    }

    @MainActor private static func discussionField(_ view: NSView) -> MessageEditor.Editor? {
        if let editor = view as? MessageEditor.Editor, editor.input?.label == "Ask about this board…" { return editor }
        return view.subviews.lazy.compactMap(discussionField).first
    }

    @MainActor static func testPersistentChats(in folder: URL) throws {
        // An older project may have its first conversation pinned to the left.
        var thread = CanvasDiscussion()
        thread.draft = "Keep this draft"
        let data = try JSONEncoder().encode(thread)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object["chatOnLeft"] = true
        let legacy = try JSONDecoder().decode(CanvasDiscussion.self, from: JSONSerialization.data(withJSONObject: object))
        let first = CanvasSpace(title: "Earlier", origin: CGPoint(x: 80, y: 120), discussion: legacy)
        let second = CanvasSpace(title: "Later", origin: CGPoint(x: 1270, y: 120), discussion: CanvasDiscussion())
        let size = CGSize(width: 2320, height: 820)
        let store = CanvasStore()
        store.open(folder)
        store.add(first)
        store.add(second)
        let camera = CanvasCamera(pan: .zero, zoom: 1, viewport: size)
        func check(_ view: CanvasCamera, _ store: CanvasStore) {
            let spaces = store.visibleSpaces
            let panels = view.discussionLayouts(spaces, viewport: size, workflow: .null)
            precondition(Set(panels.keys) == [first.id, second.id])
            let a = panels[first.id]!.chat, b = panels[second.id]!.chat
            let expectedWidth = DiscussionLayout(board: camera.outline(first), viewport: size, obstacles: []).chat.width
            precondition(a.width == expectedWidth && b.width == expectedWidth)
            precondition(a.minX > view.outline(first).maxX && b.minX > view.outline(second).maxX)
            precondition(!a.intersects(b) && !a.intersects(view.outline(second)))
            let areas = view.discussionAreas(spaces, viewport: size, workflow: .null)
            precondition(areas.contains(where: { $0.contains(a) }) && areas.contains(where: { $0.contains(b) }))
        }
        check(camera, store)
        // Zooming out narrows the space between drawings while the editors keep their width.
        for zoom in [0.5, 0.25] {
            check(CanvasCamera(pan: .zero, zoom: zoom, viewport: size), store)
        }
        let panned = CanvasCamera(pan: CGSize(width: -camera.outline(first).maxX - 20, height: 16), zoom: 1, viewport: size)
        precondition(panned.outline(first).maxX < 0)
        check(panned, store) // The first chat still peeks into view when its drawing is offscreen.
        let walls = camera.discussionObstacles(store.visibleSpaces, excluding: second.id, workflow: .null)
        let chat = camera.discussionLayouts(store.visibleSpaces, viewport: size, workflow: .null)[first.id]!.chat
        var newcomer = CanvasSpace(title: "New", origin: CGPoint(x: chat.minX + 20, y: first.origin.y),
                                   discussion: CanvasDiscussion())
        precondition(camera.outline(newcomer).intersects(chat))
        DiscussionLayout.reserve(&newcomer, camera: camera, viewport: size, obstacles: walls)
        precondition(!camera.outline(newcomer).intersects(chat))
        store.closeDiscussion(first.id)
        let remaining = camera.discussionLayouts(store.visibleSpaces, viewport: size, workflow: .null)
        precondition(Set(remaining.keys) == [second.id])
        let reopened = CanvasStore()
        reopened.open(folder)
        precondition(reopened.visibleSpaces.map(\.id) == [second.id])
        reopened.openDiscussion(first.id)
        check(camera, reopened)
        precondition(reopened.space(first.id)?.discussion?.draft == thread.draft)

        // A wide note can push only the chat offscreen. Wait until pointer-up
        // before refitting the whole pair for movement or resize.
        reopened.closeDiscussion(second.id)
        reopened.collaboration.camera = CanvasCamera(pan: .zero, zoom: 1, viewport: CGSize(width: 940, height: 660))
        let wide = CanvasBlock(title: "Wide", frame: CGRect(x: 0, y: 0, width: 820, height: 156))
        reopened.insert(wide, into: first.id)
        precondition(reopened.reveal == reopened.space(first.id)!.bounds)
        reopened.reveal = nil
        reopened.moveBlock(wide.id, on: first.id, by: CGSize(width: 44, height: 0), final: false)
        precondition(reopened.reveal == nil)
        reopened.moveBlock(wide.id, on: first.id, by: .zero, final: true)
        precondition(reopened.reveal == reopened.space(first.id)!.bounds)
        reopened.reveal = nil
        reopened.resizeBlock(wide.id, on: first.id, by: CGSize(width: 82, height: 0), final: false)
        precondition(reopened.reveal == nil)
        reopened.resizeBlock(wide.id, on: first.id, by: .zero, final: true)
        precondition(reopened.reveal == reopened.space(first.id)!.bounds)
    }

    @MainActor static func testDiscussionEdges(_ folder: URL, harnesses: Harnesses, prefs: UserDefaults) throws {
        try testPersistentChats(in: folder.appendingPathComponent("persistent-chats"))
        // Fit a drawing and its right-hand chat in the strip between Workflow and an older discussion.
        let scene = CGSize(width: 1012, height: 626)
        let camera = CanvasCamera(pan: .zero, zoom: 0.5, viewport: scene)
        let workflow = CGRect(x: -500, y: -50, width: 844, height: 1240)
        let workflowBox = camera.workflowOutline(workflow)
        var previous = CanvasSpace(title: "Earlier", origin: CGPoint(x: 2030, y: 0), discussion: CanvasDiscussion())
        previous.discussionFrame = CGRect(x: 0, y: 0, width: 800, height: 1760)
        var question = CanvasSpace(title: "Question", discussion: CanvasDiscussion())
        DiscussionLayout.place(&question, at: camera.world(CGPoint(x: 462, y: 279)), camera: camera, viewport: scene)
        let obstacles = camera.discussionObstacles([previous], excluding: question.id, workflow: workflow)
        let draft = DiscussionLayout.draftArea(at: CGPoint(x: 675, y: 545), viewport: scene, obstacles: obstacles)
        precondition(draft.width >= 264 && draft.width < 580 && CGRect(origin: .zero, size: scene).contains(draft))
        precondition(!obstacles.contains(where: { $0.intersects(draft) }))
        // A file-only draft must also survive a pan.
        var writing = question
        writing.discussion?.draftFiles = [folder.appendingPathComponent("note.txt")]
        var adjusted = camera
        adjusted.pan = camera.panForDraft(writing, among: [writing], workflow: workflow)!
        let reserved = adjusted.discussionLayouts([writing], viewport: scene, workflow: workflow)[writing.id]!
        precondition(!reserved.chat.intersects(adjusted.workflowOutline(workflow)))
        precondition(reserved.chat.minX > adjusted.outline(writing).maxX)
        // Revealing a draft near the bottom edge must not make it jump
        // from one side of the same obstacle to the other.
        let short = CGSize(width: 1024, height: 660)
        var old = CanvasSpace(title: "Legacy", origin: CGPoint(x: 40, y: 632), discussion: writing.discussion)
        old.discussionFrame = CGRect(x: 0, y: 0, width: 320, height: 108)
        let obstacle = CGRect(x: 440, y: 232, width: 240, height: 440)
        var legacyView = CanvasCamera(pan: .zero, zoom: 1, viewport: short)
        legacyView.pan = legacyView.panForDraft(old, among: [old], workflow: obstacle)!
        let restored = legacyView.discussionLayouts([old], viewport: short, workflow: obstacle)[old.id]!
        precondition(CGRect(origin: .zero, size: short).contains(restored.chat))
        precondition(!restored.chat.intersects(legacyView.workflowOutline(obstacle)))
        let bounds = CGRect(x: 350, y: 120, width: 320, height: 130)
        let walls = [CGRect(x: 70, y: 120, width: 260, height: 120), CGRect(x: 690, y: 120, width: 260, height: 120)]
        let crowded = DiscussionLayout(board: bounds, viewport: scene, obstacles: walls, chatHeight: 170)
        precondition(crowded.chat.minX > bounds.maxX && !walls.contains { crowded.chat.intersects($0) })
        DiscussionLayout.reserve(&question, camera: camera, viewport: scene, obstacles: obstacles)
        for height: CGFloat in [148, 260, 440] {
            question.composerHeight = height
            let layouts = camera.discussionLayouts([previous, question], viewport: scene, workflow: workflow)
            let current = layouts[question.id]!
            let outline = camera.outline(question)
            precondition(current.chat.minX > outline.maxX && current.chat.height == height)
            precondition(!current.chat.intersects(workflowBox) && !outline.intersects(workflowBox))
            precondition(!current.chat.intersects(camera.outline(previous)) && !outline.intersects(camera.outline(previous)))
            precondition(!current.chat.intersects(outline) && CGRect(origin: .zero, size: scene).contains(current.chat))
        }
        let size = CGSize(width: 1280, height: 760)
        let viewport = CGRect(origin: .zero, size: size)
        let corners = [CGPoint(x: 6, y: 6), CGPoint(x: 1274, y: 754),
                       CGPoint(x: 6, y: 754), CGPoint(x: 1274, y: 6)]
        for (index, zoom) in [CGFloat(0.25), 0.5, 1, 1.5].enumerated() {
            let camera = CanvasCamera(pan: CGSize(width: -900, height: -820), zoom: zoom)
            for click in corners {
                var space = CanvasSpace(title: "Board", discussion: CanvasDiscussion())
                DiscussionLayout.place(&space, at: camera.world(click), camera: camera, viewport: size)
                let rect = camera.outline(space)
                let side = DiscussionLayout(board: rect, viewport: size, obstacles: [])
                precondition(viewport.contains(rect) && viewport.contains(side.chat))
                precondition(side.chat.minX > rect.maxX)
                precondition(rect.union(side.chat).insetBy(dx: -8, dy: -8).contains(click))
                for edge in FrameResizePosition.allCases {
                    let axis = DiscussionResize.direction(edge)
                    let delta = CGSize(width: 9 * axis.x, height: 9 * axis.y)
                    var bigger = space
                    bigger.discussionFrame = DiscussionResize.resized(space, edge: edge, by: delta, zoom: zoom)
                    let box = camera.outline(bigger)
                    precondition(abs(box.minX - rect.minX - min(0, delta.width)) < 0.01)
                    precondition(abs(box.maxX - rect.maxX - max(0, delta.width)) < 0.01)
                    precondition(abs(box.minY - rect.minY - min(0, delta.height)) < 0.01)
                    precondition(abs(box.maxY - rect.maxY - max(0, delta.height)) < 0.01)
                }
            }

            let small = CGSize(width: 900, height: 610)
            for x in stride(from: CGFloat(20), through: 880, by: 20) {
                let click = CGPoint(x: x, y: 203)
                var space = CanvasSpace(title: "Board", discussion: CanvasDiscussion())
                DiscussionLayout.place(&space, at: camera.world(click), camera: camera, viewport: small)
                let rect = camera.outline(space)
                let side = DiscussionLayout(board: rect, viewport: small, obstacles: [])
                precondition(rect.union(side.chat).contains(click) && side.chat.minX > rect.maxX &&
                             CGRect(origin: .zero, size: small).contains(side.chat),
                             "Click \(click) missed \(rect) and \(side.chat) at zoom \(zoom)")
            }

            // Exercise the real event path with an offscreen, panned canvas at each zoom.
            let project = folder.appendingPathComponent("edge-\(index)")
            let key = "board." + project.path
            prefs.set(zoom, forKey: ProjectBoard.zoomKey(project))
            prefs.set(camera.pan.width, forKey: key + ".x")
            prefs.set(camera.pan.height, forKey: key + ".y")
            prefs.set(true, forKey: "tasks." + project.path + ".slotShown")
            let desk = TaskDesk(), canvas = CanvasStore(), drafts = DraftStore()
            canvas.open(project)
            let answer = "Скиллы дают модели знания, а инструменты — возможности."
            desk.support.runMember = { _, _, done in done(.success(answer)); return {} }
            let draft = Binding(get: { drafts.drafts[project] ?? BoardDraft() }, set: { drafts.drafts[project] = $0 })
            var root = ProjectBoard(project: project, centerRequest: 0, draft: draft, desk: desk, harnesses: harnesses,
                                    limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
            root.keeps = false
            let host = NSHostingView(rootView: root.defaultAppStorage(prefs))
            let window = NSWindow(contentRect: viewport, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.alphaValue = 0
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderBack(nil)
            defer { window.orderOut(nil); desk.closeWorkers() }
            func flush(_ delay: TimeInterval = 0.08) {
                RunLoop.main.run(until: Date().addingTimeInterval(delay))
                host.layoutSubtreeIfNeeded()
            }
            func send(_ type: NSEvent.EventType, _ at: CGPoint) {
                (NSApp as! BoardTestApplication).send(type, at.x, at.y, to: window)
                flush()
            }
            func commandWheel(_ ticks: Int32, at point: CGPoint) {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: ticks, wheel2: 0, wheel3: 0)!
                event.flags = .maskCommand
                let location = host.convert(point, to: nil)
                event.location = CGPoint(x: location.x, y: NSScreen.screens.first!.frame.height - location.y)
                let app = NSApp as! BoardTestApplication
                let wheel = NSEvent(cgEvent: event)!
                app.simulatedEvent = wheel
                window.sendEvent(wheel)
                app.simulatedEvent = nil
                flush(0.25)
            }
            flush()
            let click = corners[index]
            send(.leftMouseDown, click)
            send(.leftMouseUp, click)
            flush(0.24)
            guard let editor = window.firstResponder as? NSTextView else { fatalError("Draft missing at \(click)") }
            editor.insertText("Чем отличаются Tools и Skills", replacementRange: editor.selectedRange())
            if zoom == 1 {
                let selection = NSRange(location: 4, length: 10)
                editor.setSelectedRange(selection)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for step: Int32 in [48, -48] {
                    commandWheel(step, at: center)
                    let scale = prefs.double(forKey: ProjectBoard.zoomKey(project))
                    precondition(step > 0 ? scale > 1 : scale == 1, "Zoom event did not reach board")
                    precondition(window.firstResponder === editor && editor.window === window,
                                 "Zoom dismissed the first discussion question")
                    precondition(editor.selectedRange() == selection && draft.wrappedValue.text == editor.string)
                    precondition(host.bounds.contains(editor.convert(editor.visibleRect, to: host)))
                    precondition(canvas.spaces.isEmpty)
                    if BoardTests.setting("whycode_review_png") == "1" {
                        let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                        host.cacheDisplay(in: host.bounds, to: image)
                        let path = ".build/draft-zoom-\(step).png"
                        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
                    }
                }
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            }
            editor.insertNewline(nil)
            flush(0.4)
            let board = canvas.spaces.first!
            let rect = camera.outline(board)
            precondition(board.blocks.isEmpty)
            precondition(board.discussion?.messages.first?.answer == answer)
            let chat = camera.discussionLayouts(canvas.visibleSpaces, viewport: size, workflow: canvas.workflowFrame)[board.id]!.chat
            precondition(chat.minX > rect.maxX && viewport.contains(chat))
            if BoardTests.setting("whycode_review_png") == "1" {
                let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: image)
                let path = ".build/discussion-\(Int(zoom * 100)).png"
                try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
            }
            guard let field = discussionField(host), let scroll = field.enclosingScrollView else {
                fatalError("Missing discussion editor at zoom \(zoom)")
            }
            let input = scroll.convert(scroll.bounds, to: host)
            precondition(chat.contains(input) && !rect.intersects(input) && abs(input.height - 34) < 1,
                         "Unexpected input \(input), chat \(chat), board \(rect), zoom \(zoom)")
            let title = CGPoint(x: rect.minX + 34, y: rect.minY + 26)
            let dx: CGFloat = click.x < size.width / 2 ? 40 : -40
            let end = CGPoint(x: title.x + dx, y: title.y)
            send(.leftMouseDown, title)
            send(.leftMouseDragged, end)
            send(.leftMouseUp, end)
            let moved = camera.outline(canvas.spaces.first!)
            precondition(abs(moved.minX - rect.minX - dx) < 0.01)
            // Even a chat-only reply leaves a writable workspace.
            precondition(camera.outline(canvas.visibleSpaces.first!) == moved && moved.height > 52)
            canvas.draw(on: board.id)
            flush()
            precondition(camera.outline(canvas.visibleSpaces.first!) == moved)
            let bottom = CGPoint(x: moved.midX, y: moved.maxY - 2)
            let lower = CGPoint(x: bottom.x, y: bottom.y + 9)
            send(.leftMouseDown, bottom)
            send(.leftMouseDragged, lower)
            send(.leftMouseUp, lower)
            let resized = camera.outline(canvas.spaces.first!)
            precondition(abs(resized.maxY - moved.maxY - 9) < 0.01,
                         "Resize at \(zoom): \(moved) to \(resized), live \(String(describing: canvas.collaboration.camera))")
            canvas.drawing = nil
            let restored = CanvasStore()
            restored.open(project)
            precondition(restored.spaces.first?.bounds == canvas.spaces.first?.bounds)
            precondition(abs(prefs.double(forKey: key + ".x") - camera.pan.width) < 0.001 &&
                         abs(prefs.double(forKey: key + ".y") - camera.pan.height) < 0.001)
            precondition(prefs.double(forKey: ProjectBoard.zoomKey(project)) == zoom)
            if zoom == 1 {
                // Narrowing the viewport keeps the same editor without an explicit reveal action.
                let beforeResize = discussionField(host)
                window.setContentSize(CGSize(width: 540, height: size.height))
                flush(0.3)
                guard let revealed = discussionField(host) else { fatalError("Narrowing the window hid the side chat") }
                precondition(revealed === beforeResize)
                let after = canvas.collaboration.camera!
                let outline = after.outline(canvas.visibleSpaces.first!)
                let panel = after.discussionLayouts(canvas.visibleSpaces, viewport: host.bounds.size,
                                                    workflow: canvas.workflowFrame)[board.id]!
                precondition(host.bounds.contains(panel.chat) && panel.chat.minX > outline.maxX)
                precondition(panel.chat.contains(revealed.convert(revealed.visibleRect, to: host)))
                precondition(prefs.double(forKey: ProjectBoard.zoomKey(project)) == zoom)
                window.makeFirstResponder(revealed)
                revealed.insertText("Уточнение", replacementRange: revealed.selectedRange())
                flush()
                commandWheel(72, at: CGPoint(x: 32, y: 120))
                precondition(prefs.double(forKey: ProjectBoard.zoomKey(project)) > zoom)
                precondition(discussionField(host) === revealed && window.firstResponder === revealed,
                             "Zoom dismissed the active follow-up")
                precondition(revealed.string == "Уточнение" && canvas.spaces.first?.discussion?.draft == revealed.string)
                let inputFrame = revealed.convert(revealed.visibleRect, to: host)
                precondition(host.bounds.contains(inputFrame) && !inputFrame.isEmpty)
                precondition(!canvas.collaboration.camera!.outline(canvas.visibleSpaces.first!).intersects(inputFrame))
                revealed.insertText(String(repeating: "\nСтрока", count: 8), replacementRange: revealed.selectedRange())
                canvas.updateDiscussion(board.id) { $0.draftFiles = [folder.appendingPathComponent("note.txt")] }
                flush()
                let selection = revealed.selectedRange()
                window.setContentSize(CGSize(width: 540, height: 240))
                flush(0.35)
                precondition(discussionField(host) === revealed && window.firstResponder === revealed)
                precondition(revealed.selectedRange() == selection && revealed.string == canvas.space(board.id)?.discussion?.draft)
                let scroll = revealed.enclosingScrollView!
                let editorBox = scroll.convert(scroll.bounds, to: host)
                precondition(scroll.hasVerticalScroller && editorBox.height >= 34 && editorBox.maxY + 38 <= host.bounds.maxY,
                             "The send row must fit below a long draft in a short window: \(editorBox), \(host.bounds)")
            }
        }
    }

    @MainActor static func testDiscussion(in folder: URL) throws {
        let suite = "whycode.Discussion." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "test", name: "Test")
        let alternate = HarnessModel(id: "second", name: "GPT-6.3-Astra")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [model, alternate], checked: Date())
        prefs.set(try JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let h = Harnesses(store: prefs) { $0 == .codex ? info : HarnessInfo(kind: $0, checked: Date()) }
        try testDiscussionEdges(folder, harnesses: h, prefs: prefs)
        let canvas = CanvasStore(), desk = TaskDesk()
        canvas.open(folder)
        desk.openWorkflow(folder.appendingPathComponent("workflow.json"))
        desk.managesWorktrees = false
        var agent = NodeTemplate.orchestrator.make(desk, member: SupportMember(.codex, model))
        agent.origin = CGPoint(x: 18, y: 22)
        agent.message = "Private recipient draft"
        desk.nodes = [agent]
        var prompts = [String](), answers = [SupportBook.Completion]()
        desk.support.runMember = { _, prompt, done in
            prompts.append(prompt)
            answers.append(done)
            return {}
        }
        let explorer = NodeTemplate.explorer.make(desk, member: SupportMember(.codex, model))
        desk.nodes.append(explorer)
        precondition(desk.setWire(from: agent.id, to: explorer.id, both: false))
        precondition(desk.setWire(from: TaskDesk.tasksPortID, to: explorer.id, both: false))
        let settings = desk.boardToolContext
        precondition(settings.contains(#""acceptsTasks":true"#) && settings.contains(#""link":"Reply only""#))
        desk.removeWire(desk.wireForContact(TaskDesk.tasksPortID, explorer.id)!)
        precondition(settings.contains(#""canAsk":["Explorer"]"#) && settings.contains(#""tools":["Session Recall"]"#))
        precondition(!settings.contains(agent.message!) && !settings.contains("Git changes"))
        desk.removeWire(desk.wireForContact(agent.id, explorer.id)!)
        desk.nodes.removeLast()
        precondition(!desk.boardToolContext.contains(#""tools":["Session Recall"]"#))
        let drafts = DraftStore()
        let binding = Binding(get: { drafts.drafts[folder] ?? BoardDraft() }, set: { drafts.drafts[folder] = $0 })
        let taskKey = "tasks." + folder.path
        prefs.set(12.0, forKey: taskKey + ".x")
        prefs.set(360.0, forKey: taskKey + ".y")
        var board = ProjectBoard(project: folder, centerRequest: 0, draft: binding, desk: desk, harnesses: h,
                                 limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        board.keeps = false
        let host = NSHostingView(rootView: board.defaultAppStorage(prefs))
        // Keep Workflow, the three-note marquee fixture and its fixed chat in view at 100%.
        let frame = CGRect(x: 0, y: 0, width: 1880, height: 830)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { desk.closeWorkers(); window.orderOut(nil) }
        func flush(_ delay: TimeInterval = 0.08) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            (NSApp as! BoardTestApplication).send(type, x, y, to: window)
            flush(0.06)
        }
        func shot(_ name: String) throws {
            guard BoardTests.setting("whycode_review_png") == "1" else { return }
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        window.appearance = NSAppearance(named: .aqua)
        flush()
        send(.leftMouseDown, 540, 210)
        send(.leftMouseUp, 540, 210)
        flush(0.3)
        guard let field = window.firstResponder as? NSTextView else { fatalError("Draft missing") }
        precondition(canvas.spaces.isEmpty && desk.tasks.isEmpty)
        field.insertText("Как задача попадает в Done?", replacementRange: field.selectedRange())
        flush()
        field.insertNewline(nil)
        flush(0.45)
        guard let initial = canvas.spaces.first, let answer = answers.first else {
            fatalError("Discussion was not sent: \(String(describing: canvas.error))")
        }
        let id = initial.id
        precondition(binding.wrappedValue.text.isEmpty && canvas.collaboration.busy[id] != nil)
        let camera = CanvasCamera(pan: CGSize(width: 24, height: 56), zoom: 1)
        let outline = camera.outline(initial)
        precondition(outline.minX + 18 == 540 && outline.minY + 26 == 210)
        let placed = camera.discussionLayouts(canvas.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)[id]!.chat
        precondition(placed.minX > outline.maxX && frame.contains(placed))
        let patchReply = #"{"board":"\#(id)","title":"Как задача попадает в Done","answer":"Воркер готовит Handoff. Ты проверяешь результат и нажимаешь Finish.","changes":[{"id":"worker","title":"Воркер","text":"Готовит результат и проверяет его."},{"id":"report","title":"Handoff","text":"Тут ты проверяешь результат и выбираешь следующее действие."},{"id":"done","title":"Done","text":"Хранит историю и отчёт."}],"arrows":[{"from":"worker","to":"report"},{"from":"report","to":"done"}]}"#
        answer(.success(#"{"answer":"Воркер готовит Handoff. Ты проверяешь результат и нажимаешь Finish."}"#))
        flush(0.25)
        let reply = canvas.space(id)!
        precondition(reply.title == initial.title && reply.blocks.isEmpty && reply.marks == nil)
        precondition(reply.discussion?.messages.last?.answer == CanvasPatch.parse(patchReply)?.answer)
        try shot("discussion-after")
        // The title and tools leave the discussion editor visible.
        guard let initialField = discussionField(host) else { fatalError("Missing discussion editor") }
        let title = camera.outline(canvas.presented(reply))
        send(.leftMouseDown, title.minX + 34, title.minY + 26)
        send(.leftMouseUp, title.minX + 34, title.minY + 26)
        flush()
        precondition(discussionField(host) === initialField)
        precondition(initialField.convert(initialField.visibleRect, to: host).minX > title.maxX)
        precondition(title.height > 52 && canvas.space(id)?.discussion?.messages.count == 1)

        // A fitting reply has no travel. Elastic overscroll pins the raster to the first or last line.
        precondition(DiscussionAnswer.position(top: 0, content: 35, viewport: 48) == 0)
        precondition(DiscussionAnswer.position(top: 3, content: 48, viewport: 48) == 0)
        precondition(DiscussionAnswer.position(top: -6, content: 300, viewport: 100) == 0)
        precondition(DiscussionAnswer.position(top: 100, content: 300, viewport: 100) == 0.5)
        precondition(DiscussionAnswer.position(top: 199.5, content: 300, viewport: 100) == 1)
        precondition(DiscussionAnswer.position(top: 215, content: 300, viewport: 100) == 1)

        // A dot visits each neighbour in turn, retaining its own size at each stop.
        let startDot = ReplyRoll.dot(column: 0, row: 2, progress: 0)
        for (index, slot) in [(0, 2), (1, 2), (1, 1), (0, 1), (0, 2)].enumerated() {
            let frame = ReplyRoll.dot(column: 0, row: 2, progress: CGFloat(index) * 0.175)
            let goal = ReplyRoll.dot(column: slot.0, row: slot.1, progress: 0)
            precondition(abs(frame.midX - goal.midX) < 0.001 && abs(frame.midY - goal.midY) < 0.001)
            precondition(abs(frame.width - startDot.width) < 0.001)
        }
        // Every group returns home by the end, even the last one to start.
        for (column, radii) in ReplyRoll.radii.enumerated() {
            for row in radii.indices where radii[row] > 0 {
                let first = ReplyRoll.dot(column: column, row: row, progress: 0)
                let last = ReplyRoll.dot(column: column, row: row, progress: 1)
                precondition(abs(first.midX - last.midX) < 0.001 && abs(first.midY - last.midY) < 0.001)
            }
        }

        // A legacy long answer stays compact. Its original scrolls in place on the right.
        let long = (1...35).map { "Строка \($0). Ответ на вопрос о задаче." }.joined(separator: "\n")
        canvas.updateDiscussion(id) { $0.messages[0].answer = long }
        flush(0.3)
        try shot("discussion-long")
        let chat = camera.discussionLayouts(canvas.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)[id]!.chat
        precondition(DiscussionReply.summary(long) == "Строка 1." && chat.height <= 230)
        func scrollEvent(_ amount: Int32, at point: CGPoint) -> NSEvent {
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0)!
            // Synthetic events default to the same zero timestamp. Distinguish
            // separate swipes from the tail of the first physical gesture.
            wheel.timestamp = DispatchTime.now().uptimeNanoseconds
            wheel.location = CGPoint(x: point.x, y: NSScreen.screens.first!.frame.height - frame.height + point.y)
            return NSEvent(cgEvent: wheel)!
        }
        func expansion(_ view: NSView) -> DiscussionHistoryInput.Surface? {
            if let surface = view as? DiscussionHistoryInput.Surface, case .expand = surface.input { return surface }
            return view.subviews.lazy.compactMap(expansion).first
        }
        guard let surface = expansion(host) else { fatalError("Missing inline expand gesture") }
        surface.scrollWheel(with: scrollEvent(-80, at: CGPoint(x: chat.midX, y: chat.minY + 82)))
        flush(0.35)
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView,
               scroll.convert(scroll.bounds, to: host).intersects(chat),
               scroll.contentView.documentRect.height > scroll.contentView.bounds.height + 100 { return scroll }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        guard let history = scrollView(host) else { fatalError("Missing full reply in the chat") }
        precondition(window.childWindows?.contains(where: { $0.isVisible }) != true)
        let clip = history.contentView
        let start = clip.bounds.minY
        precondition(clip.documentRect.height > clip.bounds.height && start < 100)
        precondition(!history.hasVerticalScroller || history.verticalScroller?.isHidden == true,
                     "Only the raster should show scroll position")
        try shot("answer-start")
        // The offscreen window has no system wheel gesture phase or key focus.
        let end = clip.documentRect.maxY - clip.bounds.height
        for (name, y) in [("middle", (start + end) / 2), ("end", end), ("back", start)] {
            clip.scroll(to: NSPoint(x: 0, y: y))
            history.reflectScrolledClipView(clip)
            flush(0.26)
            precondition(abs(clip.bounds.minY - y) < 1, "Reply did not reach \(y) in \(clip.documentRect)")
            try shot("answer-" + name)
        }
        flush(0.3)
        let brief = "Сначала проверь результат."
        canvas.updateDiscussion(id) { $0.messages[0].answer = brief }
        flush()
        try shot("discussion-end")
        send(.leftMouseDown, chat.maxX - 31, chat.minY + 26)
        send(.leftMouseUp, chat.maxX - 31, chat.minY + 26)
        flush()
        precondition(canvas.space(id)?.blocks.map(\.text) == [brief], "Add note must copy the entire answer once")
        canvas.undo()
        flush()
        precondition(canvas.space(id)?.blocks.isEmpty == true && canvas.space(id)?.discussion?.messages[0].answer == brief)
        canvas.updateDiscussion(id) { $0.messages[0].answer = long }
        flush()

        func drag(_ point: CGPoint, _ delta: CGSize) {
            send(.leftMouseDown, point.x, point.y)
            send(.leftMouseDragged, point.x + delta.width, point.y + delta.height)
            precondition(canvas.discussionPreview?.id == id, "Missing live preview at \(point)")
            send(.leftMouseUp, point.x + delta.width, point.y + delta.height)
        }
        drag(CGPoint(x: outline.midX, y: outline.minY + 26), CGSize(width: 46, height: 32))
        precondition(camera.outline(canvas.space(id)!) == outline.offsetBy(dx: 46, dy: 32))
        canvas.undo()
        flush()
        canvas.draw(on: id)
        flush()
        for edge in FrameResizePosition.allCases {
            let axis = DiscussionResize.direction(edge)
            let p = CGPoint(x: outline.midX + axis.x * (outline.width / 2 - 2),
                            y: outline.midY + axis.y * (outline.height / 2 - 2))
            drag(p, CGSize(width: axis.x * 14, height: axis.y * 16))
            let rect = camera.outline(canvas.space(id)!)
            precondition(rect.width == outline.width + 14 * abs(axis.x) && rect.height == outline.height + 16 * abs(axis.y),
                         "Resize \(edge) yielded \(rect) from \(outline)")
            canvas.undo()
            flush()
            precondition(camera.outline(canvas.space(id)!) == outline)
        }

        canvas.drawing = nil
        // A separate, explicitly shared worker still has live editing rights.
        canvas.context(for: [initial]).apply(patchReply)
        flush()
        let current = canvas.space(id)!
        precondition(current.blocks.count == 3 && current.marks?.count == 2 && desk.tasks.isEmpty)
        precondition(current.discussion?.messages.last?.answer == long)
        precondition(prompts.first?.contains("answer in chat") == true)
        let a = current.blocks[0], b = current.blocks[1]
        // Revealing the board can pan it away from its initial offset.
        let cameraKey = "board." + folder.path
        let x = current.origin.x + (prefs.object(forKey: cameraKey + ".x") as? Double ?? 24)
        let y = current.origin.y + (prefs.object(forKey: cameraKey + ".y") as? Double ?? 56)
        send(.leftMouseDown, x + 64, y + 54)
        send(.leftMouseUp, x + 64, y + 54)
        try shot("discussion-single")
        precondition(canvas.collaboration.selection == [a.id], "Select a note in its body")
        send(.leftMouseDown, x - 10, y + 170)
        send(.leftMouseDragged, x + 418, y + 108)
        send(.leftMouseUp, x + 418, y + 108)
        try shot("discussion")
        precondition(canvas.collaboration.selection == [a.id, b.id], "Marquee must select two notes")
        let menu = CGPoint(x: x + b.frame.maxX / 2 + 34, y: y - 78)
        send(.leftMouseDown, menu.x, menu.y)
        send(.leftMouseUp, menu.x, menu.y)
        precondition(canvas.drawing == id && canvas.tool == .arrow)
        send(.leftMouseDown, x + 372, y + 206)
        send(.leftMouseDragged, x + 392, y + 110)
        send(.leftMouseUp, x + 392, y + 110)
        flush()
        precondition(canvas.space(id)?.marks?.last?.end?.block == b.id)
        precondition(canvas.collaboration.selection == [b.id] && canvas.drawing == nil)
        precondition((window.firstResponder as? MessageEditor.Editor)?.string == "")
        try shot("discussion-pointer")
        canvas.undo()
        canvas.collaboration.select([a.id, b.id], on: id)
        canvas.updateDiscussion(id) { $0.draft = "Private chat message" }
        canvas.ask(id, desk: desk, harnesses: h)
        precondition(prompts.count == 2 && prompts[1].contains("Selected: [\"\(a.id)\",\"\(b.id)\"]"))
        precondition(prompts[1].contains("Mark ") && prompts[1].contains("\"end\""))
        canvas.updateText("Owner edit", space: id, block: a.id)
        answers[1](.success(#"{"answer":"Ответ","changes":[{"id":"\#(a.id)","title":"A","text":"Stale"}]}"#))
        flush()
        precondition(canvas.space(id)?.blocks[0].text == "Owner edit")
        precondition(canvas.space(id)?.discussion?.draft == "Private chat message")
        precondition(canvas.space(id)?.discussion?.messages.last?.agentFailed == true)
        precondition(canvas.space(id)?.discussion?.originals?[1]?.contains("Stale") == true)
        canvas.error = nil
        // Focusing Ask may pan to the free side, away from Workflow.
        let viewAfterAsk = canvas.collaboration.camera!
        let currentBoard = canvas.space(id)!
        let grip = viewAfterAsk.screen(CGPoint(x: currentBoard.origin.x + a.frame.maxX - 10,
                                               y: currentBoard.origin.y + a.frame.maxY - 10))
        send(.leftMouseDown, grip.x, grip.y)
        send(.leftMouseDragged, grip.x + 14, grip.y + 16)
        send(.leftMouseUp, grip.x + 14, grip.y + 16)
        let resized = canvas.space(id)!.blocks.first { $0.id == a.id }!
        precondition(resized.frame.width == a.frame.width + 14 && resized.frame.height == a.frame.height + 16,
                     "Dragging the clear lower corner must still resize the block")
        canvas.undo()
        window.appearance = NSAppearance(named: .darkAqua)
        flush()
        let dest = desk.frames[agent.id]!.intersection(frame)
        precondition(!dest.isEmpty, "A visible part of the recipient must remain for the drag")
        let titlePoint = viewAfterAsk.screen(CGPoint(x: currentBoard.origin.x + 75, y: currentBoard.origin.y - 25))
        send(.leftMouseDown, titlePoint.x, titlePoint.y)
        send(.leftMouseDragged, titlePoint.x - 30, titlePoint.y - 20)
        send(.leftMouseDragged, dest.midX, dest.midY)
        send(.leftMouseUp, dest.midX, dest.midY)
        flush(0.5)
        try shot("discussion-drop")
        precondition(canvas.space(id)?.discussion?.versions.isEmpty == true)
        guard let composer = window.firstResponder as? MessageEditor.Editor,
              composer.input?.label == "Add a request…" else { fatalError("Expected drop composer at \(dest)") }
        composer.input?.send?()
        flush()
        let version = canvas.space(id)!.discussion!.versions.first!
        precondition(version.request.isEmpty && version.recipient == agent.id)
        precondition(prompts.count == 3 && prompts[2].contains("Owner edit") && !prompts[2].contains("Private chat message"))
        precondition(desk.nodes[0].message == "Private recipient draft")
        answers[2](.success("OK"))
        flush()
        desk.writer = "other"
        let target = canvas.recipient(TaskDesk.slotID, desk: desk, harnesses: h)!
        precondition(canvas.share(id, to: target, request: "Work on this", desk: desk, harnesses: h))
        let task = desk.tasks.first!
        precondition(desk.queued(task.id) && task.chat.last?.request == "Work on this")
        let link = desk.sharedBoards!(task.id)!
        precondition(desk.sharedBoards!("unrelated") == nil && !link.context.contains("Private chat message"))
        let patch = #"{"board":"\#(id)","changes":[{"id":"\#(b.id)","title":"Handoff","text":"Worker edit"}]}"#
        WorkerPlan.claude(["type":"assistant", "message":["content":[["type":"text","text":"@board " + patch]]]]) {
            if case .board(let command) = $0 { link.apply(command) }
        }
        precondition(canvas.space(id)?.blocks[1].text == "Worker edit")
        let foreign = patch.replacingOccurrences(of: id.uuidString, with: UUID().uuidString)
            .replacingOccurrences(of: "Worker edit", with: "Wrong target")
        link.apply(foreign)
        precondition(canvas.space(id)?.blocks[1].text == "Worker edit")
        let invalid = link.takeFinal(#"{"liveBoard":\#(patch.replacingOccurrences(of: "Worker edit", with: "Bad report"))}"#)
        precondition(!invalid.contains("liveBoard") && canvas.space(id)?.blocks[1].text == "Worker edit")
        canvas.undo()
        precondition(canvas.space(id)?.discussion?.versions.count == 2)
        canvas.undo(redo: true)
        canvas.flush()
        let reopened = CanvasStore()
        reopened.open(folder)
        let restored = reopened.space(id)!
        precondition(restored.blocks[1].text == "Worker edit" && restored.discussion?.messages.count == 2)
        let snapshot = restored.discussion!.versions.first!
        precondition(snapshot.date == version.date && snapshot.blocks[1].text == b.text && snapshot.marks.count == 2)
        precondition(snapshot.id == version.id && restored.discussion!.versions.count == 2)
        let updated = patch.replacingOccurrences(of: "Worker edit", with: "Verified")
        let final = #"{"goal":"Inspect","done":["Verified"],"checks":[{"criterion":"State","result":"Passed"}],"scenario":["Inspect the note"],"artifacts":[],"liveBoard":\#(updated)}"#
        guard case .handoff = TaskFlow.parse(link.takeFinal(final)) else { fatalError("Missing worker Handoff") }
        precondition(canvas.space(id)?.blocks[1].text == "Verified")
        // A follow-up changes the selected note, with one undo step and a separate last reply.
        window.appearance = NSAppearance(named: .aqua)
        canvas.collaboration.point(at: b.id, on: id)
        canvas.updateDiscussion(id) { $0.draft = "How does the check work?" }
        // Appearance, selection and the deferred AppKit focus request can span several layout passes.
        let deadline = Date().addingTimeInterval(2)
        repeat {
            flush(0.04)
            if let editor = window.firstResponder as? MessageEditor.Editor,
               editor.input?.label == "Ask about selection…", editor.string == "How does the check work?" { break }
        } while Date() < deadline
        guard let followup = window.firstResponder as? MessageEditor.Editor,
              followup.input?.label == "Ask about selection…", followup.string == "How does the check work?"
        else { fatalError("Expected the follow-up field with the selected note and saved draft") }
        followup.input?.send?()
        flush()
        precondition(canvas.collaboration.busy[id] != nil)
        precondition(prompts.last!.contains("Selected: [\"\(b.id)\"]") && !prompts.last!.contains("short direct answer"))
        precondition(prompts.last!.contains("Tools & Skills: Session Recall") && !prompts.last!.contains("Private recipient draft"))
        let old = canvas.space(id)!.blocks[1]
        let followupText = String(repeating: "Verify the current result. ", count: 10)
        answers.last!(.success(#"{"changes":[{"id":"\#(b.id)","title":"Handoff","text":"\#(followupText)"}]}"#))
        flush()
        let edited = canvas.space(id)!.blocks[1]
        precondition(edited.text == followupText && edited.frame.height > old.frame.height)
        precondition(canvas.collaboration.highlights[id] == [b.id] && canvas.space(id)!.blocks.count == 3)
        let thread = canvas.space(id)!.discussion!
        precondition(DiscussionReply.brief(thread.messages.last!.answer!) &&
                     thread.originals?[thread.messages.count - 1]?.contains(followupText) == true)
        canvas.undo()
        precondition(canvas.space(id)!.blocks[1].text == old.text && canvas.collaboration.highlights[id] == nil)
        let before = canvas.space(id)!
        let bad = ["{}", ClaudeReview.unavailable, "{broken", #"{"board":"\#(UUID())","answer":"foreign"}"#, #"{"changes":[]}"#,
                   #"{"changes":[{"id":"n","title":"blank","text":""}]}"#, String(repeating: "x", count: 65537)]
        for raw in bad { precondition(CanvasPatch.discussion(raw, on: before) == nil) }
        let wrapped = "Here is the update.\n```json\n{\"answer\":\"Answer\"}\n```"
        let unchanged = #"{"answer":"Clarification","changes":[{"id":"\#(a.id)","title":"Воркер","text":"Owner edit"}]}"#
        precondition(CanvasPatch.discussion(unchanged, on: before)?.changes?.isEmpty == true)
        precondition(CanvasPatch.discussion(wrapped, on: before)?.answer == "Answer")
        // A selected model belongs only to this discussion. Clarifications must
        // not create a public note, arrow or extra undo step.
        let second = SupportMember(.codex, alternate)
        let defaultChoice = CanvasStore.discussionMember(h, selected: nil)
        let absent = SupportMember(.codex, HarnessModel(id: "missing", name: "Missing"))
        canvas.updateDiscussion(id) { $0.member = absent; $0.draft = "Keep this question" }
        let count = answers.count
        canvas.ask(id, desk: desk, harnesses: h)
        precondition(answers.count == count && canvas.space(id)?.discussion?.draft == "Keep this question")
        canvas.updateDiscussion(id) { $0.member = second }
        for raw in ["Plain clarification", #"{"answer":"Clarification","changes":[]}"#] {
            canvas.collaboration.select([b.id], on: id)
            canvas.updateDiscussion(id) { $0.draft = "Private follow-up" }
            canvas.ask(id, desk: desk, harnesses: h)
            answers.last!(.success(raw))
            flush()
            let next = canvas.space(id)!
            precondition(next.blocks.count == before.blocks.count && next.marks?.count == before.marks?.count)
            precondition(next.discussion?.messages.last?.answer?.lowercased().contains("clarification") == true)
            precondition(next.discussion?.messages.last?.worker == second.choice)
            precondition(CanvasStore.discussionMember(h, selected: nil) == defaultChoice)
        }
        let savedDiscussion = CanvasStore()
        savedDiscussion.open(folder)
        precondition(savedDiscussion.space(id)?.discussion?.member == second)
        try shot("discussion-answer")
        canvas.updateDiscussion(id) { $0.draft = "Recover on failure" }
        canvas.ask(id, desk: desk, harnesses: h)
        answers.last!(.success("{broken"))
        flush()
        precondition(canvas.space(id)!.discussion?.draft == "Recover on failure")
        canvas.ask(id, desk: desk, harnesses: h)
        canvas.updateDiscussion(id) { $0.draft = "Keep newer draft" }
        let stopped = answers.last!
        flush(0.35)
        let busyCamera = canvas.collaboration.camera!
        let running = busyCamera.discussionLayouts(canvas.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)[id]!
        precondition(running.chat.minX > busyCamera.outline(canvas.presented(canvas.space(id)!)).maxX)
        try shot("discussion-stopping")
        send(.leftMouseDown, running.chat.maxX - 25, running.chat.maxY - 24)
        send(.leftMouseUp, running.chat.maxX - 25, running.chat.maxY - 24)
        precondition(canvas.collaboration.busy[id] == nil, "The square in the send slot must stop this discussion")
        stopped(.success("Too late"))
        flush()
        precondition(canvas.space(id)!.discussion?.draft == "Keep newer draft" && canvas.space(id)!.blocks.count == 3)
        canvas.ask(id, desk: desk, harnesses: h)
        let retry = CanvasStore()
        retry.open(folder)
        precondition(retry.space(id)?.discussion?.draft == "Keep newer draft")
        answers.last!(.failure(.unavailable))
        flush()
        precondition(canvas.space(id)!.discussion?.draft == "Keep newer draft")
        for width in [320.0, 390, 680, 768, 1024, 1440] {
            for zoom in [0.25, 0.5, 1, 1.5] {
                var sample = before
                sample.origin = CGPoint(x: -520, y: 80)
                sample.composerHeight = 281
                let size = CGSize(width: width, height: 740)
                let camera = CanvasCamera.discussion(sample, in: size, keeping: CanvasCamera(pan: .zero, zoom: zoom))
                let outline = camera.outline(sample)
                let field = DiscussionLayout(board: outline, viewport: size, obstacles: [], chatHeight: sample.composerHeight).chat
                precondition(field.minX > outline.maxX && field.height == 281)
                precondition(CGRect(origin: .zero, size: size).contains(field))
            }
        }
        let overview = CanvasCamera(pan: CGSize(width: 50, height: 90), zoom: 1,
                                    viewport: CGSize(width: 1024, height: 640))
        var single = before
        single.origin = .zero
        single.marks = nil
        single.blocks = [a]
        var wide = single
        var extra = b
        extra.frame.origin.x = 620
        wide.blocks.append(extra)
        precondition(overview.needsRefit(from: single, to: wide))
        precondition(!overview.needsRefit(from: single, to: single))
        var detail = overview
        detail.pan.width = -160
        precondition(!detail.needsRefit(from: single, to: wide))
        let lower = CanvasBlock(title: "Below", frame: CGRect(x: b.frame.minX, y: old.frame.maxY + 24, width: 254, height: 156))
        canvas.change(id) { $0.blocks.append(lower) }
        canvas.ask(id, desk: desk, harnesses: h)
        answers.last!(.success(#"{"changes":[{"id":"\#(b.id)","title":"Handoff","text":"\#(followupText)"},{"id":"\#(lower.id)","title":"Below","text":"\#(followupText)"}]}"#))
        flush()
        let column = canvas.space(id)!.blocks
        precondition(column[1].frame.height > old.frame.height && column.last!.frame.minY > column[1].frame.maxY)
        precondition(column[0].frame == before.blocks[0].frame)
        canvas.undo()
        precondition(canvas.space(id)?.blocks.last?.frame == lower.frame)
        // The compact label never changes the chosen model or its reasoning level.
        for mode in ["low", "medium", "high", "xhigh"] {
            let code = "gemini-4-carbon-" + mode
            let carbon = SupportMember(.antigravity, HarnessModel(id: code, name: "Gemini 4 Carbon (" + mode + ")"))
            precondition(DiscussionModel.geminiFamily(carbon) == "Carbon" && carbon.choice.model == code)
        }
        let grouped = Harnesses.antigravityModels("""
        gemini-4-carbon-low\tGemini Carbon (Low)
        gemini-4-carbon-medium\tGemini Carbon (Medium)
        gemini-4-carbon-high\tGemini Carbon (High)
        """)
        precondition(grouped.count == 1)
        let carbon = SupportMember(.antigravity, grouped[0])
        precondition(DiscussionModel.geminiFamily(carbon) == "Carbon" && carbon.effort == "high")
        precondition(Harnesses.antigravityID(model: carbon.model, effort: carbon.effort) == "gemini-4-carbon-high")
        let orchestration = SupportMember(.antigravity, HarnessModel(id: "gemini-pro-orchestrator", name: "Orchestrator (Carbon)"))
        precondition(DiscussionModel.geminiFamily(orchestration) == nil && DiscussionModel.geminiFamily(second) == nil)

        // A fresh visual answer, without contacting any provider.
        precondition(DiscussionVisual("1. Read\n2. Check", layout: "steps")?.rows.count == 2)
        precondition(DiscussionVisual("1. Read\n2. Check\n\nBut keep this too", layout: "steps") == nil)
        precondition(DiscussionVisual("| A | B |\n| --- | --- |\n| 1 | 2 |", layout: "table")?.headings == ["A", "B"])
        let source = folder.appendingPathComponent("Workflow.swift")
        try "enum Role { case agent, review, report }".write(to: source, atomically: true, encoding: .utf8)
        precondition(DiscussionSource.resolve("Workflow.swift", in: folder) != nil)
        for path in ["../Workflow.swift", ".env", "/etc/hosts", "https://example.org", "missing.txt"] {
            precondition(DiscussionSource.resolve(path, in: folder) == nil)
        }
        let outside = folder.deletingLastPathComponent().appendingPathComponent("outside.txt")
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("escape"), withDestinationURL: outside)
        precondition(DiscussionSource.resolve("escape", in: folder) == nil)
        agent.name = "Orchestrator"
        agent.mark = 4
        var reading = explorer
        reading.name = "Explorer"
        reading.mark = 38
        var trigger = WorkflowNode(id: "trigger", mark: 42, name: "Trigger Creator", role: .agent)
        trigger.origin = CGPoint(x: -940, y: -640)
        var review = WorkflowNode(id: "review", mark: 22, name: "Design Review")
        review.origin = CGPoint(x: -610, y: -640)
        desk.nodes = [agent, reading, trigger, review]
        var draft = BoardDraft(text: "Какие у нас типы нод и чем они отличаются?")
        draft.member = second
        let view = CanvasCamera(pan: .zero, zoom: 1, viewport: frame.size)
        precondition(canvas.beginDiscussion(draft, at: CGPoint(x: 4800, y: 1200), camera: view, viewport: frame.size,
                                            desk: desk, harnesses: h))
        let newID = canvas.active!
        precondition(canvas.space(newID)?.discussion?.messages.last?.worker == second.choice)
        let summary = "Три ноды ведут диалог, одна проверяет дизайн. Роль Report доступна, но сейчас ни одной ноде не назначена."
        let table = "| Роль | Назначение | На доске |\n| --- | --- | --- |\n| Agent | Ведёт диалог | Orchestrator, Explorer, Trigger Creator |\n| Review | Проверяет результат | Design Review |\n| Report | Готовит заключение | Пока нет |"
        let raw: [String: Any] = ["title":"Как устроены ноды в whycode", "answer":summary,
                                   "changes":[["id":"structure","layout":"groups","file":"Workflow.swift",
                                               "title":"WorkflowNode","text":table]]]
        answers.last!(.success(String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)))
        flush(0.55)
        let visual = canvas.space(newID)!
        precondition(visual.blocks.count == 1 && visual.blocks.first?.discussionLayout == "groups")
        precondition(visual.blocks.first?.discussionFile == "Workflow.swift")
        precondition(DiscussionVisual(table, layout: "groups")?.rows.count == 3)
        precondition(visual.discussion?.messages.last?.answer == summary)
        canvas.focus = visual.bounds
        flush(0.4)
        let shown = canvas.visibleSpaces
        let captured = canvas.collaboration.camera!
        let panels = captured.discussionLayouts(shown, viewport: frame.size, workflow: canvas.workflowFrame)
        precondition(panels[newID]!.chat.minX > captured.outline(visual).maxX)
        for (key, placement) in panels where key != newID {
            precondition(!placement.chat.intersects(captured.outline(visual)))
            precondition(!placement.chat.intersects(panels[newID]!.chat))
        }
        precondition(!panels[newID]!.chat.intersects(captured.workflowOutline(canvas.workflowFrame)))
        try shot("discussion-visual")
        let smallHeight = canvas.presented(visual).composerHeight
        canvas.updateDiscussion(newID) { thread in
            thread.draft = "Чем Explorer отличается от Orchestrator?"
        }
        canvas.revealDiscussion(newID, camera: captured, viewport: frame.size)
        flush(0.45)
        canvas.ask(newID, desk: desk, harnesses: h)
        // A multi-line but brief clarification stays in chat, unlike a full explanation.
        let longAnswer = "Explorer ищет контекст и отвечает на вопросы о проекте, а Orchestrator распределяет задачи между исполнителями и собирает результаты их работы."
        precondition(DiscussionReply.brief(longAnswer))
        answers.last!(.success(longAnswer))
        flush(0.5)
        let expandedBoard = canvas.presented(canvas.space(newID)!)
        precondition(expandedBoard.composerHeight > smallHeight && expandedBoard.composerHeight < frame.height)
        precondition(expandedBoard.blocks.count == 1 && expandedBoard.discussion?.messages.last?.answer == longAnswer)
        let shifted = canvas.collaboration.camera!
        let visibleChat = shifted.discussionLayouts(canvas.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)[newID]!
        precondition(visibleChat.chat.minX > shifted.outline(expandedBoard).maxX)
        precondition(!visibleChat.chat.intersects(shifted.workflowOutline(canvas.workflowFrame)))
        try shot("discussion-expanded")
        let app = NSApp as! BoardTestApplication
        // A swipe over the question or an untruncated reply visits
        // earlier turns without opening a window, panning or mutating the board.
        func historyStep(_ amount: Int32, _ panel: CGRect) {
            let point = CGPoint(x: panel.midX, y: panel.minY + 25)
            let event = scrollEvent(amount, at: point)
            app.simulatedEvent = event
            defer { app.simulatedEvent = nil }
            let target = host.hitTest(host.convert(point, to: host.superview))
            precondition(target is DiscussionHistoryInput.Surface, "The question must accept vertical swipes")
            window.sendEvent(event)
        }
        let answerPoint = CGPoint(x: visibleChat.chat.midX, y: visibleChat.chat.minY + 82)
        app.simulatedEvent = scrollEvent(-80, at: answerPoint)
        let answerHit = host.hitTest(host.convert(answerPoint, to: host.superview))
        precondition(answerHit is DiscussionHistoryInput.Surface, "Short answer routed to \(String(describing: answerHit))")
        app.simulatedEvent = nil
        historyStep(80, visibleChat.chat)
        flush(0.42)
        let previousChat = shifted.discussionLayouts(canvas.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)[newID]!
        precondition(previousChat.chat.height < visibleChat.chat.height && window.childWindows?.contains(where: \.isVisible) != true)
        try shot("discussion-history")
        historyStep(-80, previousChat.chat)
        flush(0.4)
        precondition(canvas.presented(visual).composerHeight == expandedBoard.composerHeight)
        precondition(canvas.collaboration.camera == shifted && canvas.space(newID)?.discussion?.messages == expandedBoard.discussion?.messages)
        let restoredVisual = CanvasStore()
        restoredVisual.open(folder)
        precondition(restoredVisual.space(newID)?.blocks.first?.discussionLayout == "groups")
        let restoredPanels = shifted.discussionLayouts(restoredVisual.visibleSpaces, viewport: frame.size, workflow: canvas.workflowFrame)
        precondition(restoredPanels[newID]!.chat.minX > shifted.outline(restoredVisual.space(newID)!).maxX)
        let asset = folder.appendingPathComponent("Example.png")
        let capture = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: capture)
        try capture.representation(using: .png, properties: [:])!.write(to: asset)
        canvas.updateDiscussion(newID) { thread in
            thread.draft = "Сравни разрешения и покажи пример."
        }
        let matrix = "| Нода | Диалог | Задачи |\n| --- | --- | --- |\n| Orchestrator | Пишет первым | Создаёт |\n| Explorer | Отвечает | Нет |"
        let comparison: [String: Any] = ["answer":"Только Orchestrator может первым написать и создать задачу.",
                 "changes":[["id":visual.blocks[0].id.uuidString,"layout":"table","file":"Example.png",
                             "title":"Права агентов","text":matrix]]]
        canvas.ask(newID, desk: desk, harnesses: h)
        answers.last!(.success(String(decoding: try JSONSerialization.data(withJSONObject: comparison), as: UTF8.self)))
        flush(0.35)
        let updatedBoard = canvas.space(newID)!
        precondition(updatedBoard.blocks.count == 1 && updatedBoard.blocks.first?.discussionLayout == "table")
        precondition(updatedBoard.blocks.first?.discussionFile == "Example.png")
        window.setContentSize(CGSize(width: 940, height: 660))
        window.appearance = NSAppearance(named: .darkAqua)
        flush(0.25)
        canvas.focus = updatedBoard.bounds
        flush(0.5)
        try shot("discussion-table")
        canvas.undo()
        precondition(canvas.space(newID)?.blocks.first?.discussionLayout == "groups")
        precondition(canvas.space(newID)?.blocks.first?.discussionFile == "Workflow.swift")
        let fileDraft = BoardDraft(text: "Посмотри этот файл.", attachments: [.init(file: source, image: nil)])
        precondition(canvas.beginDiscussion(fileDraft, at: .zero, camera: view, viewport: frame.size, desk: desk, harnesses: h))
        let fileID = canvas.active!
        let fileBoard = canvas.space(fileID)!
        precondition(fileBoard.blocks.isEmpty && fileBoard.discussion?.messages.last?.files == [source])
        precondition(!canvas.context(for: [fileBoard]).context.contains(source.path))
        answers.last!(.failure(.unavailable))
        flush()
        precondition(canvas.space(fileID)?.discussion?.draftFiles == [source])
        canvas.updateDiscussion(fileID) { $0.attach([source, asset]) }
        canvas.ask(fileID, desk: desk, harnesses: h)
        precondition(canvas.space(fileID)?.discussion?.messages.last?.files == [source, asset])
        precondition(canvas.space(fileID)?.discussion?.draftFiles == nil)
        answers.last!(.success("Проверил."))
        flush()
        print("Live board passed: draft, selection, gestures, prompt privacy, receipts, worker patches, undo and reopen")
    }


    @MainActor static func testSharedCanvas(in folder: URL) throws {
        let suite = "whycode.Writing.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "test", name: "GPT-6.3-Astra")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [model], checked: Date())
        prefs.set(try JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let h = Harnesses(store: prefs) { $0 == .codex ? info : HarnessInfo(kind: $0, checked: Date()) }
        let canvas = CanvasStore(), desk = TaskDesk()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = """
        ### Что уже работает

        Несколько моделей независимо проверяют одну задачу. Ведущая сопоставляет их ответы.

        Каждой модели достаётся отдельная копия проекта. Она видит одни и те же изменения и может предложить своё объяснение. Ведущая затем проверяет, где участники согласны, а где нужны дополнительные данные.

        ### Когда запускать

        После первой версии решения, когда уже есть что проверить. Запуск оставляем за тобой.

        ### Что спросить

        Где в новой навигации можно потерять черновик при смене вкладки?

        ### Кому вернуть ответ

        Тебе для выбора варианта или исполнителю для точечной правки.
        """
        var thread = CanvasDiscussion(member: SupportMember(.codex, model))
        thread.messages.append(.init(request: "Как встроить консилиум в работу?", files: [], worker: thread.member!.choice))
        thread.finish("Я бы запускал консилиум вручную из задачи.", original: text)
        let first = CanvasBlock(title: "Как использовать консилиум", frame: CGRect(x: 0, y: 0, width: 480, height: 448),
                                text: text, discussionGenerated: true)
        let original = CanvasSpace(title: "Консилиум в whycode", origin: CGPoint(x: 2100, y: 260), blocks: [first], discussion: thread)
        let id = original.id
        let path = folder.appendingPathComponent("canvas.json")
        try JSONEncoder().encode([original]).write(to: path)
        canvas.open(folder)
        let page = canvas.space(id)!
        precondition(page.blocks.count == 4 && page.blocks[0].id == first.id && page.blocks[0].discussionFolded == true)
        canvas.save()
        let saved = try JSONDecoder().decode([CanvasSpace].self, from: Data(contentsOf: path))
        precondition(saved.first?.blocks.count == 1 && saved.first?.blocks.first?.text == text)
        desk.runs.folder = folder
        var answer: SupportBook.Completion?
        var prompt = ""
        desk.support.runMember = { _, input, callback in prompt = input; answer = callback; return {} }
        var root = ProjectBoard(project: folder, centerRequest: 0, draft: .constant(BoardDraft()),
                                desk: desk, harnesses: h, limits: WeeklyLimits { _, _ in [] }, canvas: canvas)
        root.keeps = false
        let host = NSHostingView(rootView: root.defaultAppStorage(prefs))
        let area = CGRect(x: 0, y: 0, width: 1220, height: 690)
        let window = NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil); desk.closeWorkers() }
        func flush(_ delay: TimeInterval = 0.18) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func shot(_ name: String) throws {
            guard BoardTests.setting("whycode_review_png") == "1" else { return }
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        flush()
        canvas.focus = page.bounds
        flush(0.5)
        try shot("canvas-shared")
        func click(_ point: CGPoint) {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                (NSApp as! BoardTestApplication).send(kind, point.x, point.y, to: window)
                flush(0.09)
            }
        }
        let view = canvas.collaboration.camera!
        let place = view.screen(CGPoint(x: page.origin.x + 54, y: page.origin.y + page.content.maxY - 46))
        precondition(!page.blocks.contains { $0.frame.contains(CGPoint(x: 54, y: page.content.maxY - 46)) })
        click(place)
        guard let editor = window.firstResponder as? NSTextView, canvas.pendingText != nil else {
            fatalError("Missing canvas cursor at \(place)")
        }
        let words = "Сначала хочу увидеть ответы сам."
        editor.insertText(words, replacementRange: editor.selectedRange())
        flush()
        precondition(canvas.pendingText == nil && canvas.space(id)!.blocks.last?.text == words)
        try shot("canvas-writing")
        editor.cancelOperation(nil)
        flush()
        precondition(canvas.editing == nil)
        canvas.undo()
        flush()
        precondition(canvas.space(id)?.blocks.count == 4)
        canvas.toggleWriting(first.id, on: id)
        let opened = canvas.space(id)!
        precondition(opened.blocks.first!.readingCopy == opened.blocks.first!.text)
        precondition(opened.blocks[0].frame.maxY < opened.blocks[2].frame.minY)
        canvas.undo()
        let other = CanvasSpace(title: "Как собрать мнения", origin: CGPoint(x: 4800, y: 1200),
                                discussion: CanvasDiscussion(member: thread.member))
        canvas.add(other)
        canvas.updateDiscussion(other.id) { $0.draft = "Покажи на примере, как сравнить две модели." }
        canvas.ask(other.id, desk: desk, harnesses: h)
        precondition(prompt.contains("animation") && prompt.contains("shared canvas"))
        let scene = DiscussionAnimation.example
        let raw: [String: Any] = ["answer":"Один вопрос получают обе модели. Ты выбираешь решение.",
            "changes":[["id":"motion","title":scene.title,"text":scene.text,"layout":"animation"],
                       ["id":"site","title":"Материалы к обсуждению","text":"","file":"https://example.org/review"],
                       ["id":"question","title":"Что сравниваем","text":"Где в навигации может потеряться черновик?"]]]
        answer!(.success(String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)))
        flush(0.4)
        let revised = canvas.space(other.id)!
        precondition(revised.blocks.count == 3 && revised.marks == nil && revised.blocks[1].isPin)
        precondition(revised.blocks[0].discussionLayout == "animation")
        canvas.focus = revised.bounds
        flush(0.6)
        try shot("canvas-motion")
        window.appearance = NSAppearance(named: .darkAqua)
        flush()
        try shot("canvas-night")
        print("Shared canvas passed: reading, writing, local undo, animation and pin")
    }

    @MainActor static func testOrchestratorComposer(in folder: URL) throws {
        let suite = "whycode.Composer." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let model = HarnessModel(id: "test", name: "Test")
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [model], checked: Date())
        prefs.set(try JSONEncoder().encode([info]), forKey: "harnesses.v3")
        let harnesses = Harnesses(store: prefs) { $0 == .codex ? info : HarnessInfo(kind: $0, checked: Date()) }
        let desk = TaskDesk()
        desk.runs.folder = folder
        var agent = NodeTemplate.orchestrator.make(desk, member: SupportMember(.codex, model))
        agent.mark = 7
        agent.conversation = (1...24).map { .init(request: "Запрос \($0)", answer: "Готово") }
        agent.conversation?[23].request = "Как сохранить весь текст и увидеть вложение?"
        agent.conversation?[23].answer = "Проверь, что изображение появилось над текстом."
        desk.nodes = [agent]
        var sends = 0
        desk.support.runMember = { _, _, done in
            sends += 1
            done(.success("OK"))
            return {}
        }
        desk.chat = agent.id
        let host = NSHostingView(rootView: GeometryReader { area in
            TaskChatLayer(desk: desk, area: area.size, harnesses: harnesses)
        }.defaultAppStorage(prefs))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil); desk.closeWorkers() }
        func flush(_ delay: TimeInterval = 0.25) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ x: CGFloat, _ y: CGFloat) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                (NSApp as! BoardTestApplication).send(type, x, y, to: window)
                flush(0.06)
            }
        }
        func picture() -> Data {
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            return image.representation(using: .png, properties: [:])!
        }
        func capture(_ name: String) throws {
            if BoardTests.setting("whycode_review_png") == "1" {
                try picture().write(to: URL(fileURLWithPath: ".build/orchestrator-\(name).png"))
            }
        }
        flush()
        guard let editor = window.firstResponder as? MessageEditor.Editor else { fatalError("Missing Orchestrator draft") }
        let words = String(repeating: "Я продиктовал длинное сообщение, затем вставил картинку в поле ввода. ", count: 15) + "Конец сообщения."
        editor.insertText(words, replacementRange: editor.selectedRange())
        flush()
        let input = editor.enclosingScrollView!
        let before = input.convert(input.bounds, to: host)
        try capture("text")
        // Exercise the same PNG conversion and attachment callback as Paste without touching the system clipboard.
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        precondition(paste.setData(picture(), forType: .png))
        let files = ChatFiles.pasted(from: paste, into: folder)
        precondition(files.count == 1 && editor.input?.attach?(files) == true)
        flush(0.45)
        try capture("attached")
        let after = input.convert(input.bounds, to: host)
        precondition(abs(after.maxY - before.maxY) < 1, "Image moved Orchestrator controls: \(before) -> \(after)")
        precondition(desk.nodes[0].message == words && desk.nodes[0].attachments == files)

        for height: CGFloat in [600, 400, 300, 200] {
            window.setContentSize(CGSize(width: height == 200 ? 320 : 900, height: height))
            flush()
            let frame = TaskChatLayer.frame(in: host.bounds.size)
            guard let reply = window.firstResponder as? MessageEditor.Editor, let scroll = reply.enclosingScrollView else {
                fatalError("Missing reply after resize")
            }
            if height != 600 {
                desk.nodes[0].attachments = nil
                flush()
                precondition(reply.input?.attach?(files) == true)
                flush()
            }
            let box = scroll.convert(scroll.bounds, to: host)
            try capture("height-\(Int(height))")
            precondition(frame.contains(box) && box.maxY + 10 <= frame.maxY && box.height >= 24,
                         "Draft outside chat at \(height): \(box) in \(frame)")
            precondition(reply.bounds.height > box.height && reply.string == words)
            let caret = reply.firstRect(forCharacterRange: reply.selectedRange(), actualRange: nil)
            precondition(caret.height >= 16, "Last line out of view at \(height): \(reply.visibleRect) in \(reply.bounds)")
            reply.scrollRangeToVisible(NSRange(location: 0, length: 0))
            flush(0.05)
            precondition(reply.visibleRect.minY < 1)
            reply.scrollRangeToVisible(reply.selectedRange())
            flush(0.05)
            precondition(reply.visibleRect.minY > 0)
            click(frame.maxX - 29, frame.minY + 29)
            precondition(desk.chat == nil, "Close chat moved out of the header at \(height)")
            flush(0.4)
            desk.toggleChat(agent.id, reduceMotion: true)
            flush()
            precondition(desk.nodes[0].message == words && desk.nodes[0].attachments == files)
        }
        let reply = window.firstResponder as! MessageEditor.Editor
        let scroll = reply.enclosingScrollView!
        let box = scroll.convert(scroll.bounds, to: host)
        click(box.maxX + 23, box.maxY - 12)
        flush(0.4)
        let sent = desk.nodes[0].conversation?.last
        precondition(sends == 1 && sent?.request == words && sent?.files == files, "Send lost the draft or its PNG")
        print("Orchestrator passed: long text, image paste, internal scrolling, close, reopen and send")
    }

    @MainActor static func main() {
        let focus = CommandLine.arguments.dropFirst().first
        if focus == nil || focus == "--wires" { testWires() }
        if focus == nil { testBoardMenu() }
        let suite = "whycode.Tests.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let project = URL(fileURLWithPath: "/tmp/\(suite)", isDirectory: true)
        let app = BoardTestApplication.shared as! BoardTestApplication
        // The board's tests must not start the real agent programs.
        let quiet = Harnesses(store: prefs) { HarnessInfo(kind: $0, checked: Date()) }
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent(suite + "-ui")
        defer { try? FileManager.default.removeItem(at: fixtures) }
        func exercise(_ name: String) throws {
            switch name {
            case "--build": try testBuildNode(quiet)
            case "--appearance": try testNodeCards(in: fixtures.appendingPathComponent("appearance"), appearanceOnly: true)
            case "--inspector": try testNodeCards(in: fixtures.appendingPathComponent("inspector"), inspectorOnly: true)
            case "--cards": try testNodeCards(in: fixtures.appendingPathComponent("cards"))
            case "--done":
                try testBoardFiles(in: fixtures.appendingPathComponent("media"))
                try testDone(in: fixtures.appendingPathComponent("done"), prefs: prefs)
            case "--wires":
                probeGroupChecks(prefs: prefs, quiet: quiet, send: app.send)
                testWireRemoval(in: fixtures.appendingPathComponent("wires"), prefs: prefs, quiet: quiet)
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    try probeUnlink(in: fixtures.appendingPathComponent(appearance.rawValue), appearance: appearance,
                                    prefs: prefs, quiet: quiet, send: app.send) { event, window in
                        app.simulatedEvent = event
                        window.sendEvent(event)
                        // The SwiftUI focus transaction runs on the next pass.
                        RunLoop.main.run(until: Date().addingTimeInterval(0.025))
                        app.simulatedEvent = nil
                    }
                    try probeTriggers(in: fixtures.appendingPathComponent(appearance.rawValue),
                                      appearance: appearance, prefs: prefs, quiet: quiet, send: app.send)
                }
            case "--composer": try testOrchestratorComposer(in: fixtures.appendingPathComponent("composer"))
            case "--adaptive": try testAdaptiveDiscussion(in: fixtures.appendingPathComponent("adaptive"))
            case "--writing":
                try testAuthoring(in: fixtures)
                try testSharedCanvas(in: fixtures.appendingPathComponent("writing"))
            case "--discussion":
                try testAuthoring(in: fixtures)
                try testSharedCanvas(in: fixtures.appendingPathComponent("writing"))
                try testAdaptiveDiscussion(in: fixtures.appendingPathComponent("adaptive"))
                try testDiscussion(in: fixtures.appendingPathComponent("discussion"))
            case "--handoff":
                testHandoffMotion(in: fixtures.appendingPathComponent("motion"))
                try testSingleReport(in: fixtures.appendingPathComponent("single-report"))
                try testHandoffBoard(in: fixtures.appendingPathComponent("handoff"))
                try testReview(in: fixtures.appendingPathComponent("review"), prefs: prefs)
            default: fatalError("Unknown board test")
            }
        }
        if let focus { try! exercise(focus); return }
        try! testBuildNode(quiet)
        // Zoom: the point under the pointer stays put, the range holds, odd input changes nothing.
        do {
            let start = CGSize(width: 40, height: -20), at = CGPoint(x: 300, y: 200)
            let out = ProjectBoard.zoomed(pan: start, zoom: 1, by: 0.5, around: at)
            // The board point under the pointer before and after.
            let before = CGPoint(x: (at.x - start.width) / 1, y: (at.y - start.height) / 1)
            let after = CGPoint(x: (at.x - out.pan.width) / out.zoom, y: (at.y - out.pan.height) / out.zoom)
            precondition(out.zoom == 0.5 && abs(before.x - after.x) < 0.001 && abs(before.y - after.y) < 0.001)
            let back = ProjectBoard.zoomed(pan: out.pan, zoom: out.zoom, by: 2, around: at)
            precondition(back.zoom == 1 && abs(back.pan.width - start.width) < 0.001 && abs(back.pan.height - start.height) < 0.001, "Out and back in returns to where it was")
            precondition(ProjectBoard.zoomed(pan: start, zoom: 1, by: 0.0001, around: at).zoom == 0.25 && ProjectBoard.zoomed(pan: start, zoom: 1, by: 1000, around: at).zoom == 1.5)
            for bad in [0.0, -1, .nan, .infinity] {
                let same = ProjectBoard.zoomed(pan: start, zoom: 0.5, by: bad, around: at)
                precondition(same.zoom == 0.5 && same.pan == start)
            }
            precondition(ProjectBoard.zoomed(pan: start, zoom: 0, by: 1, around: at).zoom == 1 && ProjectBoard.zoomed(pan: start, zoom: .nan, by: 1, around: at).zoom == 1, "A broken saved zoom is life size")
            precondition(ProjectBoard.zoomed(pan: start, zoom: 0.9, by: 1.1, around: at).zoom == 1, "Close to life size lands on it")
        }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite + "-canvas")
            defer { try? FileManager.default.removeItem(at: folder) }
            for name in ["--cards", "--inspector", "--done", "--wires", "--handoff", "--discussion", "--composer"] { try! exercise(name) }
            testCanvasEditing(in: folder.appendingPathComponent("ink"))
            let canvas = CanvasStore()
            canvas.open(folder)
            let note = CanvasBlock(title: "Plan", frame: CGRect(x: -160, y: 0, width: 400, height: 240))
            let image = CanvasBlock(title: "Mock", frame: CGRect(x: 280, y: 0, width: 400, height: 240),
                                    imageData: Data(repeating: 70, count: 10000))
            let group = CanvasSpace(title: "Design", origin: CGPoint(x: -125, y: -1080), blocks: [note, image])
            canvas.add(group)
            canvas.change(group.id, note.id) { $0.collapsed = true }
            canvas.updateText("## Saved", space: group.id, block: note.id)
            canvas.flush()
            let file = folder.appendingPathComponent("canvas.json")
            let json = try! Data(contentsOf: file)
            precondition(canvas.error == nil && json.count < 10000)
            let reopened = CanvasStore()
            reopened.open(folder)
            let board = reopened.spaces[0]
            precondition(board.origin == group.origin && board.blocks[0].text == "## Saved")
            precondition(board.blocks[0].visibleFrame.height == 38 && board.blocks[1].imageID == image.id)
            let camera = CanvasCamera.fitting(board.bounds, in: CGSize(width: 720, height: 480))
            let frame = camera.outline(board.bounds)
            precondition(abs(frame.midX - 360) < 0.001 && frame.minY >= 44 && frame.maxY < 480)
            for size in [CGSize(width: 320, height: 166), CGSize(width: 768, height: 504)] {
                for rect in [CanvasSpace(title: "Blank").bounds, CGRect(x: 0, y: -990, width: 1048, height: 678)] {
                    let fit = CanvasCamera.fitting(rect, in: size)
                    let screen = fit.outline(rect)
                    precondition(screen.minY >= 43.99 && screen.minY + 52 < size.height)
                    precondition(screen.minX >= 0 && screen.width >= 248 && screen.maxX <= size.width)
                }
            }
            let tabs = OpenCanvases()
            let tab = tabs.store(for: project)
            tab.add(group)
            tab.remove(group.id)
            tabs.keep([project, folder])
            precondition(!tabs.store(for: folder).canRestore && tabs.store(for: project).canRestore)
            tabs.keep([folder])
            precondition(!tabs.store(for: project).canRestore)
            reopened.remove(group.id, block: image.id)
            reopened.remove(group.id)
            precondition(reopened.spaces.isEmpty)
            reopened.restore()
            reopened.restore()
            precondition(reopened.spaces[0].blocks[1].id == image.id)
            let retry = CanvasStore()
            let obstacle = folder.appendingPathComponent("retry")
            retry.open(obstacle)
            try! Data().write(to: obstacle)
            retry.add(group)
            precondition(retry.error != nil)
            try! FileManager.default.removeItem(at: obstacle)
            retry.flush()
            precondition(retry.error == nil && FileManager.default.fileExists(atPath: obstacle.appendingPathComponent("canvas.json").path))
            let broken = Data("invalid".utf8)
            try! broken.write(to: file)
            let protected = CanvasStore()
            protected.open(folder)
            protected.save()
            precondition(protected.readOnly && (try? Data(contentsOf: file)) == broken)
        }
        let boardKey = "board." + project.path
        // Replay the original saved viewport so the same pointer coordinates still hit.
        for folder in [project, project.appendingPathComponent("Half size"), project.appendingPathComponent("Second")] {
            prefs.set(0.0, forKey: "board." + folder.path + ".x")
            prefs.set(0.0, forKey: "board." + folder.path + ".y")
        }
        let store = DraftStore()
        let empty = TaskDesk()
        precondition(empty.nodes.isEmpty && empty.tasks.isEmpty)
        let layout = NodeLayout(workers:.null,nodes:empty.nodes,held:[:],zoom:1)
        precondition(layout.bounds.isNull && layout.rects.isEmpty)
        func populated() -> TaskDesk {
            let d = TaskDesk(tasks:TaskSamples.samples)
            d.nodes = [NodeTemplate.orchestrator.make(d,member:nil),NodeTemplate.explorer.make(d,member:nil)]
            d.nodes[0].origin = CGPoint(x:12,y:12)
            d.nodes[1].origin = CGPoint(x:12,y:224)
            return d
        }
        let desk = populated(), half = populated(), other = populated()
        let canvas = CanvasStore()
        func board(_ request: Int = 0, project folder: URL, opens: Bool = true, actualSize: Int = 0) -> some View {
            let draft = Binding(get: { store.drafts[folder] ?? BoardDraft() }, set: { store.drafts[folder] = $0 })
            var made = ProjectBoard(project: folder, centerRequest: request, draft: draft, clickOpensInput: opens, desk: folder == project ? desk : folder.lastPathComponent == "Second" ? other : half, harnesses: quiet, limits: WeeklyLimits { _, _ in [] }, actualSizeRequest: actualSize)
            made.keeps = false
            if folder == project { made.canvas = canvas }
            return made
                .id(folder)
                .padding(.top, 40)
                .defaultAppStorage(prefs)
        }
        let host = NSHostingView(rootView: board(project: project))

        // Route events only to this invisible test window, leaving the system pointer alone.
        let frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        // Far off every screen: the owner's own pointer and scrolling must never reach the board under test.
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ duration: TimeInterval = 0.06) {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(duration))
        }
        flush()
        let start = window.frame

        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: window.frame.height - y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            )!
            NSApp.sendEvent(event)
            flush()
        }

        func check(_ name: String, _ x: Double, _ y: Double) {
            precondition(window.frame == start, "The window moved during \(name)")
            precondition(desk.nodes[0].origin == CGPoint(x:x,y:y), "Unexpected position during \(name): \(String(describing:desk.nodes[0].origin))")
        }

        func checkTasks(_ x: Double, _ y: Double, in folder: URL) {
            let key = "tasks." + folder.path
            precondition(prefs.object(forKey: key + ".x") as? Double == x, "Unexpected Tasks x")
            precondition(prefs.object(forKey: key + ".y") as? Double == y, "Unexpected Tasks y")
        }

        // A shared edge needs two ports to keep the routes distinct. A vertical
        // connection has identical x coordinates but still has two endpoints.
        do {
            let lead = CGRect(x: 12, y: 12, width: 240, height: 176)
            let tasks = CGRect(origin: CGPoint(x: 276, y: 12), size: TaskDesk.block(tasks: 2))
            let size = ExplorerCard.size(for: 0)
            let search = CGRect(origin: ProjectBoard.explorerHome(below: lead, avoiding: tasks, size: size), size: size)
            precondition(search.minX == lead.minX && search.minY > lead.maxY && search.maxY == tasks.maxY)
            let occupied = ProjectBoard.explorerHome(below: lead, avoiding: search, size: size)
            precondition(!CGRect(origin: occupied, size: size).intersects(search))
            let twoRows = TaskDesk.block(tasks: 5)
            let row2 = ProjectBoard.card(4, in: tasks)
            precondition(twoRows.height == tasks.height + TaskDesk.card.height + TaskDesk.gap)
            precondition(row2.minY == ProjectBoard.card(1, in: tasks).maxY + TaskDesk.gap)
            let vertical = BoardLink.ends(from: lead, to: search, neighbor: tasks)
            precondition(vertical.start.x == vertical.end.x && vertical.start.y == lead.maxY && vertical.end.y == search.minY)
            let source = BoardLink.ends(from: lead, to: tasks, neighbor: search)
            let worker = BoardLink.ends(from: tasks, to: search, neighbor: lead)
            precondition(source.end.x == tasks.minX && worker.start.x == tasks.minX && source.end.y < worker.start.y)
            let tall = CGRect(origin: tasks.origin, size: TaskDesk.block(tasks: 12))
            let long = BoardLink.ends(from: tall, to: search, neighbor: lead)
            precondition(long.start.y == search.midY && long.end.y == search.midY)
            let caller = TaskDesk.orchestratorID
            let first = desk.tasks[0], second = desk.tasks[1]
            let active = ExplorerCaller.callers(on: desk, active: [second.id, caller, first.id])
            precondition(active.map(\.id) == [caller, first.id, second.id])
            precondition(active.map(\.mark) == [nil, first.shownMark, second.shownMark])
            precondition(ExplorerCaller.callers(on: desk, active: [second.id]) == [active[2]])
            precondition(ExplorerCaller.callers(on: desk, active: []).isEmpty)
            precondition(ExplorerCard.size(for: 4) == size && ExplorerCard.size(for: 5).height > size.height)
        }

        func click(_ x: CGFloat, _ y: CGFloat) {
            send(.leftMouseDown, x, y)
            send(.leftMouseUp, x, y)
        }

        // Click inside the actual picker, not just its trigger. The card may
        // be zoomed but the popover uses window points.
        func chooseIcon(_ board: TaskDesk, at x: CGFloat, _ y: CGFloat) {
            let node = board.nodes[1]
            let taken = board.occupiedMarks(except: node.id)
            let mark = (1...10).first { $0 != node.mark && !taken.contains($0) }!
            click(x, y)
            flush(0.35)
            guard let popover = window.childWindows?.first(where: { $0.isVisible }) else {
                fatalError("Icon picker did not open at \(x), \(y)")
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let point = NSPoint(x: popover.frame.width / 2 + CGFloat(mark - 1) * 36 - 162,
                                    y: popover.frame.height - 68)
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                NSApp.sendEvent(event)
                flush()
            }
            flush(0.35)
            precondition(board.agent(node.id)?.mark == mark && board.support.panel == nil)
        }

        // A user-created agent keeps its identity and draft while busy and while dragged.
        click(233,385)
        flush(0.55)
        let explorerID = desk.nodes[1].id
        precondition(desk.chat == explorerID && desk.support.panel == nil && desk.frames[explorerID] != nil)
        desk.chatBinding(explorerID)?.wrappedValue.draft = "A thought"
        let busy = AgentTurn(explorerID, "Busy")
        desk.begin(busy)
        flush()
        chooseIcon(desk, at: 157, 89)
        precondition(desk.chat == explorerID && desk.conversations[explorerID] === busy)
        desk.closeChat()
        flush(0.55)
        precondition(desk.agent(explorerID)?.message == "A thought")
        chooseIcon(desk, at: 45, 289)
        precondition(desk.conversations[explorerID] === busy && desk.agent(explorerID)?.message == "A thought")
        desk.stopAgent(explorerID)
        flush(0.35)
        send(.leftMouseDown, 93, 340)
        send(.leftMouseDragged, 108, 373)
        send(.leftMouseUp, 108, 373)
        precondition(desk.nodes[1].origin == CGPoint(x:27,y:257))
        precondition(prefs.double(forKey: boardKey + ".x") == 0 && prefs.double(forKey: boardKey + ".y") == 0)

        send(.leftMouseDown, 62, 130)
        send(.leftMouseDragged, 87, 150)
        send(.leftMouseDragged, 202, 220)
        send(.leftMouseUp, 202, 220)
        check("drag from agent body", 152, 102)
        // The drop covers Tasks on the right and Explorer below.
        flush(0.45)
        checkTasks(416, 12, in: project)
        precondition(desk.nodes[1].origin == CGPoint(x: 27, y: 302))


        send(.leftMouseDown, 202, 166)
        send(.leftMouseDragged, 162, 136)
        send(.leftMouseUp, 162, 136)
        check("drag from title", 112, 72)

        func panIs(_ x: Double, _ y: Double) {
            precondition(prefs.double(forKey: boardKey + ".x") == x, "Unexpected board x at \(x) got \(prefs.double(forKey: boardKey + ".x"))")
            precondition(prefs.double(forKey: boardKey + ".y") == y, "Unexpected board y \(prefs.double(forKey: boardKey + ".y")), wanted \(y)")
            precondition(window.frame == start, "The board moved the window")
        }

        panIs(0, 0)
        checkTasks(416, 12, in: project)

        // Chat: the card's title opens it with the reply field ready for typing.
        func press(_ x: CGFloat, _ y: CGFloat, _ wait: TimeInterval = 0.7) {
            send(.leftMouseDown, x, y)
            send(.leftMouseUp, x, y)
            flush(wait)
        }
        press(554, 123)
        precondition(desk.chat == "task-170", "The title must open the chat and leave it open, got \(desk.chat ?? "nil")")
        guard let reply = window.firstResponder as? NSTextView else { fatalError("The reply field is not focused") }
        precondition(reply.focusRingType == .none && reply.enclosingScrollView?.focusRingType == NSFocusRingType.none,
                     "Only the chat's field border should indicate focus")
        reply.insertText("half a thought", replacementRange: NSRange(location: NSNotFound, length: 0))
        flush(0.2)
        precondition(desk.tasks[0].draft == "half a thought", "Typing must land in the task's draft")
        let enter = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:.shift,
            timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber, context:nil,
            characters:"\r", charactersIgnoringModifiers:"\r", isARepeat:false, keyCode:36)!
        reply.keyDown(with:enter)
        flush(0.15)
        precondition(reply.string == "half a thought\n" && reply.selectedRange().length == 0)
        precondition(desk.tasks[0].draft == reply.string && !desk.tasks[0].answering)
        reply.insertText(String(repeating:"another line\n",count:12), replacementRange:reply.selectedRange())
        flush(0.2)
        precondition(reply.visibleRect.height > 100 && reply.bounds.height > reply.visibleRect.height)
        reply.insertText("half a thought", replacementRange:NSRange(location:0,length:reply.string.utf16.count))
        flush(0.2)
        // Drive the native clip view like a drag on its scroll bar. A delayed jump
        // to the submitted turn must not override a reader moving back up.
        let original = desk.tasks[0]
        let longReply = String(repeating: "A previous answer with enough text to fill the viewport. ", count: 40)
        desk.tasks[0].chat = (0..<5).map { .init(request: "Question \($0)", answer: longReply) }
        flush(0.3)
        desk.tasks[0].chat.append(.init(request: "Next"))
        desk.tasks[0].answering = true
        flush(0.6)
        guard let history = host.hitTest(NSPoint(x:450, y:340))?.enclosingScrollView else {
            fatalError("Missing chat scroll view")
        }
        let clip = history.contentView
        let up = clip.bounds.minY - 220
        precondition(up > 0)
        clip.scroll(to: NSPoint(x:0, y:up))
        history.reflectScrolledClipView(clip)
        flush(0.25)
        precondition(abs(clip.bounds.minY - up) < 2, "Send reclaimed the scroll position")
        desk.tasks[0].chat[5].answer = longReply
        desk.tasks[0].answering = false
        flush(0.25)
        precondition(abs(clip.bounds.minY - up) < 2, "An answer moved a reader in the history")
        desk.tasks[0] = original
        flush(0.2)
        // The window stands in the middle of the board; a click on its answer or its free space keeps it open.
        press(450, 220)
        press(150, 330)
        precondition(desk.chat == "task-170", "A click inside the chat window must not close it")
        // A click on the dimmed board leaves the chat and keeps the draft.
        press(60, 300, 0.05)
        precondition(desk.chat == nil, "A click past the window must close it")
        precondition(desk.tasks[0].draft == "half a thought" && desk.tasks[0].hasDraft, "Leaving the chat lost the draft")
        // Opened again at once, while the window is still fading: the draft is in the field.
        press(554, 123)
        precondition(desk.chat == "task-170", "The chat did not reopen")
        precondition((window.firstResponder as? NSTextView)?.string == "half a thought", "The draft did not come back: \(String(describing: window.firstResponder))")
        press(880, 80)
        precondition(desk.chat == nil && desk.tasks[0].hasDraft, "A click past the window must close the chat and keep the draft")
        // While the window is up, the board under it does not move.
        press(554, 123)
        send(.leftMouseDown, 60, 300)
        send(.leftMouseDragged, 90, 340)
        send(.leftMouseUp, 90, 340)
        flush(0.7)
        panIs(0, 0)
        press(60, 300)
        precondition(desk.chat == nil, "The chat must close before the board is used again")
        desk.tasks[0].draft = ""
        panIs(0, 0)
        checkTasks(416, 12, in: project)
        send(.leftMouseDown, 620, 290)
        send(.leftMouseDragged, 580, 306)
        send(.leftMouseUp, 580, 306)
        checkTasks(376, 28, in: project)
        check("drag Tasks", 112, 72)
        panIs(0, 0)

        send(.leftMouseDown, 650, 460)
        send(.leftMouseDragged, 675, 470)
        send(.leftMouseDragged, 810, 560)
        send(.leftMouseUp, 810, 560)
        panIs(160, 100)
        check("board pan", 112, 72)
        checkTasks(376, 28, in: project)

        // The block now starts at (280, 212) in the window. It can cross the world origin.
        send(.leftMouseDown, 300, 240)
        send(.leftMouseDragged, 80, 90)
        send(.leftMouseUp, 80, 90)
        check("block after panning", -108, -78)
        panIs(160, 100)

        send(.leftMouseDown, 850, 550)
        send(.leftMouseDragged, 50, 50)
        send(.leftMouseUp, 50, 50)
        panIs(-640, -400)
        check("pan beyond visible area", -108, -78)

        host.rootView = board(1, project: project)
        flush()
        panIs(430, 270)
        check("center without changing the block", -108, -78)
        let small = project.appendingPathComponent("Half size")
        prefs.set(0.5, forKey: "board." + small.path + ".zoom")
        host.rootView = board(1, project: small)
        flush()
        chooseIcon(half, at: 23, 165)
        flush(0.35)
        send(.leftMouseDown, 62, 180)
        send(.leftMouseDragged, 78, 195)
        send(.leftMouseUp, 78, 195)
        precondition(half.nodes[1].origin?.x == 44)
        precondition(half.nodes[1].origin?.y == 254)
        precondition(desk.nodes[1].origin == CGPoint(x:27,y:302))

        // A toolbar reset keeps the point under the viewport center fixed.
        host.rootView = board(1, project: small, actualSize: 1)
        flush()
        precondition(prefs.double(forKey: ProjectBoard.zoomKey(small)) == 1)
        precondition(prefs.double(forKey: "board." + small.path + ".x") == -450)
        precondition(prefs.double(forKey: "board." + small.path + ".y") == -280)
        panIs(430, 270)

        let second = project.appendingPathComponent("Second")
        prefs.set(349.5, forKey: "tasks." + second.path + ".x")
        prefs.set(66.25, forKey: "tasks." + second.path + ".y")
        host.rootView = board(1, project: second)
        flush()
        checkTasks(349.5, 66.25, in: second)
        send(.leftMouseDown, 660, 500)
        send(.leftMouseDragged, 620, 540)
        send(.leftMouseUp, 620, 540)
        precondition(prefs.double(forKey: "board." + second.path + ".x") == -40)
        host.rootView = board(1, project: project)
        flush()
        panIs(430, 270)
        send(.leftMouseDown, 450, 320)
        send(.leftMouseDragged, 480, 340)
        send(.leftMouseUp, 480, 340)
        check("restored center", -78, -58)
        panIs(430, 270)
        checkTasks(376, 28, in: project)
        send(.leftMouseDown, 850, 386)
        send(.leftMouseDragged, 770, 336)
        send(.leftMouseUp, 770, 336)
        checkTasks(296, -22, in: project)
        checkTasks(349.5, 66.25, in: second)
        check("drag restored Tasks", -78, -58)
        panIs(430, 270)

        func scroll(_ dx: Int32, _ dy: Int32, at point: CGPoint, units: CGScrollEventUnit = .pixel) {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2,
                             wheel1: dy, wheel2: dx, wheel3: 0)!
            cg.flags = []
            cg.location = CGPoint(x: point.x, y: NSScreen.screens.first!.frame.height - frame.height + point.y)
            let event = NSEvent(cgEvent: cg)!
            app.simulatedEvent = event
            window.sendEvent(event)
            app.simulatedEvent = nil
            flush()
        }

        scroll(32, -12, at: CGPoint(x: 750, y: 400))
        panIs(462, 258)
        scroll(-22, 14, at: CGPoint(x: 450, y: 320))
        panIs(440, 272)
        scroll(0, 1, at: CGPoint(x: 750, y: 400), units: .line)
        panIs(440, 296)
        scroll(0, 1, at: CGPoint(x: 200, y: 15), units: .line)
        panIs(440, 296)
        check("scrolling over the board, block and header", -78, -58)
        precondition(!(window.firstResponder is NSTextView), "Dragging opened the input")
        click(450, 320)
        precondition(!(window.firstResponder is NSTextView), "Clicking a block opened the input")
        // With input disabled, a click must still leave the canvas clear.
        host.rootView = board(1, project: project, opens: false)
        flush()
        click(134, 450)
        flush(0.25)
        precondition(!(window.firstResponder is NSTextView), "A click on empty space must not open the input")
        host.rootView = board(1, project: project)
        flush()
        click(134, 450)
        guard let editor = window.firstResponder as? NSTextView else { fatalError("Input did not focus") }
        guard let viewport = editor.enclosingScrollView else { fatalError("Missing draft viewport") }
        func draftCaret() -> CGRect {
            let rect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            return host.convert(window.convertFromScreen(rect), from: nil)
        }
        flush(0.25)
        let emptyCaret = draftCaret()
        precondition(abs(emptyCaret.minX - 134) < 1 && abs(emptyCaret.midY - 450) < 1,
                     "The centered caret should open at the click, 16 pt inside the field")
        let draftText = "так подскажи"
        editor.insertText(draftText, replacementRange: editor.selectedRange())
        flush(0.25)
        precondition(store.drafts[project]?.text == draftText)
        let caret = draftCaret()
        precondition(caret.minX > emptyCaret.minX && abs(caret.midY - emptyCaret.midY) < 1,
                     "Typing should advance the caret without moving it vertically")
        // A centered line fragment alone can still draw the letters too low.
        let baseline = editor.textContainerOrigin.y + editor.layoutManager!.location(forGlyphAt: 0).y
        let middle = editor.convert(NSPoint(x: 0, y: baseline - editor.font!.xHeight / 2), to: host)
        precondition(abs(middle.y - caret.midY) < 1, "Lowercase letters should be centered on the caret")
        precondition(editor.focusRingType == .none && viewport.focusRingType == .none,
                     "Only the board's field border should indicate focus")
        let line = viewport.bounds.height
        let draftFrame = viewport.convert(viewport.bounds, to: host).insetBy(dx: -16, dy: 0)
        precondition(viewport.bounds.width >= 168 && !draftFrame.intersects(
            CanvasCamera(pan: CGSize(width: 440, height: 336), zoom: 1).workflowOutline(canvas.workflowFrame)
        ), "Opening a question must leave Workflow clear")
        // Return submits a live discussion. Shift-Return grows the existing draft.
        app.simulatedEvent = enter
        editor.keyDown(with: enter)
        app.simulatedEvent = nil
        flush(0.03)
        precondition(abs(editor.visibleRect.minY) < 1, "The first line jumped during expansion")
        flush(0.25)
        precondition(editor.string == draftText + "\n" && viewport.bounds.height > line * 1.8)
        // Fit a few wrapped lines even in the strip left of Workflow. The next
        // insertion deliberately exceeds the scroll threshold.
        let paragraph = String(repeating: "Check project settings. ", count: max(4, Int(viewport.bounds.width / 46)))
        editor.insertText(paragraph, replacementRange: editor.selectedRange())
        flush(0.3)
        precondition(viewport.bounds.height > line * 3 && abs(editor.visibleRect.minY) < 1,
                     "Wrapped text should expand the input before scrolling")
        editor.insertText(String(repeating: "\nMore text", count: 20), replacementRange: editor.selectedRange())
        flush(0.3)
        precondition(editor.frame.height > viewport.bounds.height && editor.visibleRect.minY > 0)
        precondition(viewport.convert(viewport.bounds, to: nil).minY >= 12, "Draft clipped below the board")
        editor.insertText(draftText, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        flush(0.3)
        precondition(abs(viewport.bounds.height - line) < 1, "Draft did not shrink after deleting text")

        // Use a private pasteboard so this test never reads or changes the user's clipboard.
        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        let files = ["README.md", "Assets/whycode.icns"].map { URL(fileURLWithPath: $0).absoluteURL }
        let items = files.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            return item
        }
        precondition(paste.writeObjects(items) && editor.readSelection(from: paste))
        flush()
        precondition(store.drafts[project]?.attachments.compactMap(\.file) == files)
        precondition(editor.string == draftText, "Pasting files inserted filenames")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        flush()
        precondition(!(window.firstResponder is NSTextView), "Escape left the input focused")

        host.rootView = board(1, project: second)
        flush()
        click(100, 550) // Empty space below Explorer on the second board.
        precondition((window.firstResponder as? NSTextView)?.string == "")
        host.rootView = board(1, project: project)
        flush()
        click(895, 45)
        guard let restored = window.firstResponder as? NSTextView else { fatalError("Input at window edge") }
        precondition(restored.string == draftText)
        flush(0.25)
        let bounds = restored.convert(restored.visibleRect, to: nil)
        precondition(bounds.maxX <= frame.width && bounds.maxY <= frame.height - 40)
        panIs(440, 296)

        // The entire expanded speed chip is one button. A model without reasoning or a window
        // puts speed first, so these points land on the name, gap and bolt respectively.
        let tiers = [HarnessSpeed(id: "priority", name: "Fast"), HarnessSpeed(id: "ultrafast", name: "Ultrafast")]
        let catalog = Harnesses(store: prefs) { kind in
            guard kind == .codex else { return HarnessInfo(kind: kind, checked: Date()) }
            return HarnessInfo(kind: kind, path: "/test", models: [
                HarnessModel(id: "test", name: "Model", speeds: tiers),
                HarnessModel(id: "full", name: "Full", efforts: ["low", "medium", "high"], defaultEffort: "medium",
                             speeds: tiers, window: 400_000, maxWindow: 1_000_000)
            ], checked: Date())
        }
        catalog.refresh(.codex)
        let limit = Date().addingTimeInterval(3)
        while catalog.busy.contains(.codex) && Date() < limit { flush(0.01) }
        let limits = WeeklyLimits { _, _ in [] }
        var card = OrchestratorCard(key: "speedTest.main", harnesses: catalog, limits: limits)
        card.showing = .speed
        var worker = OrchestratorCard(key: "speedTest.worker", harnesses: catalog, limits: limits)
        worker.strip = .light
        worker.showing = .speed
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            card.frame(width: 240, height: 176)
            worker.frame(width: 240, height: 176, alignment: .topLeading)
        }.frame(width: frame.width, height: frame.height, alignment: .topLeading).defaultAppStorage(prefs))
        flush(0.35)
        for (prefix, left, y) in [("speedTest.main", 12.0, 147.0), ("speedTest.worker", 240.0, 49.0)] {
            for (x, expected) in [(55.0, "priority"), (32.0, "ultrafast"), (15.0, "")] {
                click(left + x, y)
                precondition(prefs.string(forKey: prefix + ".speed") == expected, "\(prefix) missed a speed click at \(x)")
            }
        }

        // A worker slider sits below all three icons. The same row stays reachable while either is open.
        func strip(_ key: String, _ panel: OrchestratorCard.Chip) -> some View {
            prefs.set("codex", forKey: key + ".harness")
            prefs.set("full", forKey: key + ".model")
            var strip = OrchestratorCard(key: key, harnesses: catalog, limits: limits)
            strip.strip = .dark
            strip.showing = panel
            return strip.frame(width: 306, height: 150, alignment: .topLeading)
        }
        window.contentView = NSHostingView(rootView: HStack(spacing: 0) {
            strip("effortTest", .effort)
            strip("contextTest", .window)
        }.frame(width: frame.width, height: frame.height, alignment: .topLeading).defaultAppStorage(prefs))
        flush(0.35)
        click(204, 86)
        click(306 + 204, 86)
        precondition(prefs.string(forKey: "effortTest.effort") == "high")
        precondition(prefs.integer(forKey: "contextTest.window") > 400_000)
        for (prefix, x) in [("effortTest", 87.0), ("contextTest", 393.0)] {
            click(x, 49)
            precondition(prefs.string(forKey: prefix + ".speed") == "priority", "Speed moved while a slider was open")
        }

        // The empty project has a real, clickable slot but no synthetic worker.
        let fresh = project.appendingPathComponent("Empty")
        prefs.set(-265.0, forKey:"tasks." + fresh.path + ".y")
        var blank = ProjectBoard(project:fresh, centerRequest:0, draft:.constant(BoardDraft()), desk:empty,
                                 harnesses:quiet, limits:limits)
        blank.keeps = false
        window.contentView = NSHostingView(rootView:blank.defaultAppStorage(prefs))
        flush(0.35)
        precondition(empty.tasks.isEmpty && empty.nodes.isEmpty && !empty.tasksFrame.isNull)
        func openEmptySlot() {
            guard let slot = empty.frames[TaskDesk.slotID], slot.minY > 0 else { fatalError("Missing slot") }
            click(slot.midX,slot.midY)
            flush(0.4)
            precondition(empty.chat != nil && empty.chat == empty.pending?.id && empty.tasks.isEmpty)
            empty.closeChat()
            flush(0.5)
        }
        openEmptySlot()
        empty.tasks = [BoardTask(id:"final-task", title:"Final", activity:"", agent:"", phase:.discussing)]
        flush(0.25)
        empty.completeTask("final-task")
        flush(0.45)
        openEmptySlot()
        print("Board passed: empty Tasks slot before first and after last worker, busy agent icons in chat and on cards at 100% and 50%, per-project settings, speed clicks on name, gap and bolt, chat opens, keeps its draft and closes on a click past it, optional canvas input, zoom, dragging, centering, scrolling, multiline drafts, wrapping, resizing, file paste, Escape and separate project drafts")
    }
}
