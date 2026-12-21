import SwiftUI

struct MockTasks: View {
    @Bindable var desk: TaskDesk
    var zoom: CGFloat = 1
    var checklistsEnabled = true
    /// What a new task's agent line says: the default task model.
    var newAgent: () -> String = { "" }
    /// Opens a task's pull request in the browser.
    var openPullRequest: (Int) -> Void = { _ in }
    var harnesses: Harnesses = .shared
    var limits: WeeklyLimits = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var slotPointed = false
    @State private var slotDrawn = 1.0
    @State private var activeChecklist: Selection?

    private struct Selection {
        let task: String
        let row: Int
        var crossedRow = false
    }

    private func enteredCard(_ id: String, row: Int) {
        guard let current = activeChecklist, current.task != id else { return }
        // The path to an upward-opening popover can cross the edge of the row above.
        if current.row == row + 1 { activeChecklist?.crossedRow = true }
        else { activeChecklist = nil }
    }

    private func checklist(for id: String, row: Int) -> TaskCard.BoardChecklist {
        let presented = Binding(get: { checklistsEnabled && activeChecklist?.task == id }, set: { show in
            // A closing popover can write back after the next card has opened.
            if show && checklistsEnabled { activeChecklist = Selection(task: id, row: row) }
            else if activeChecklist?.task == id { activeChecklist = nil }
        })
        return .init(zoom: zoom, enabled: checklistsEnabled, presented: presented,
                     crossedRow: activeChecklist?.task == id && activeChecklist?.crossedRow == true)
    }

    var body: some View {
        // Cards keep one size. Three stand in a row; the next ones go to the next row. The slot
        // for a new task is the place the next card will take, at the same size.
        let visible = desk.displayTasks
        let cells = visible.count + 1
        VStack(alignment: .leading, spacing: TaskDesk.gap) {
            ForEach(0..<TaskDesk.rows(cells: cells), id: \.self) { row in
                HStack(alignment: .top, spacing: TaskDesk.gap) {
                    ForEach(visible.dropFirst(row * TaskDesk.columns).prefix(TaskDesk.columns)) { task in
                        if desk.departing.contains(where: { $0.task.id == task.id }) {
                            TaskCard(task: .constant(task), accepted: true, harnesses: harnesses, limits: limits)
                                .frame(width: TaskDesk.card.width, height: TaskDesk.card.height)
                                .routeAnchor(.node(task.id))
                                .allowsHitTesting(false).accessibilityHidden(true)
                                .transition(.asymmetric(insertion: .identity, removal: reduceMotion ? .opacity : .scale(scale: 0.93).combined(with: .opacity)))
                        } else if let binding = desk.binding(task.id) {
                            let card = TaskCard(task: binding, boardChecklist: checklist(for: task.id, row: row),
                                                harnesses: harnesses, limits: limits,
                                                openPullRequest: openPullRequest, openChanges: { desk.showChanges(task.id) }) {
                                desk.toggleChat(task.id, reduceMotion: reduceMotion)
                            }
                            Group {
                                // A task from the orchestrator burns its way into the slot that stood here.
                                if let delay = desk.arrivals[task.id], !reduceMotion {
                                    BurnIn(new: card, old: slotFace(pointed: false, unsent: false), delay: delay)
                                } else if desk.arriving == task.id && !reduceMotion {
                                    BurnIn(new: card, old: slotFace(pointed: false, unsent: false))
                                } else { card }
                            }
                            .environment(desk)
                            .modifier(WorkerToolDrop(key: task.id, desk: desk))
                            .contextMenu {
                                ForEach(desk.nodes.filter { $0.role != .agent }) { node in
                                    Button((node.checks(task.id) ? "Open " : "Connect ") + node.name) {
                                        _ = desk.connect(node.token, to: task.id)
                                    }
                                }
                                Button("Open chat") { desk.toggleChat(task.id, reduceMotion: reduceMotion) }
                                Button(task.handoff == nil ? "Move to Done" : "Handoff") { desk.showAcceptance(task) }
                                    .disabled(task.handoff == nil && !desk.canFinish(task))
                            }
                            .frame(width: TaskDesk.card.width, height: TaskDesk.card.height)
                            .onHover { over in if over { enteredCard(task.id, row: row) } }
                            .routeAnchor(.node(task.id))
                            // The chat window grows out of wherever its card is on the board at that moment.
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TaskDesk.space)) } action: { desk.frames[task.id] = $0 }
                            .overlay { if desk.glowing == task.id { EdgeRun().id(desk.pulses) } }
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        }
                    }
                    if visible.count / TaskDesk.columns == row { slot.zIndex(-1) }
                }
            }
        }
        .onChange(of: checklistsEnabled) { if !checklistsEnabled { activeChecklist = nil } }
    }
}

extension MockTasks {
    /// Always there, after the last task: the place a task is made by hand. A click opens the
    /// chat of a task that does not exist yet; it becomes a card once its first request is sent.
    private var slot: some View {
        let unsent = desk.pending?.hasDraft == true
        return Button {
            desk.toggleChat(desk.draft(agent: newAgent()), reduceMotion: reduceMotion)
        } label: {
            slotFace(pointed: enabled && slotPointed, unsent: unsent, drawn: slotDrawn)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .animation(.spring(duration: 0.2, bounce: 0.2), value: slotPointed)
        }
        .controlStyle(ChoiceStyle(radius: 12), radius: 12)
        .pointerStyle(enabled ? .link : .default)
        .onHover { over in
            slotPointed = over
            if over { activeChecklist = nil }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TaskDesk.space)) } action: { desk.frames[TaskDesk.slotID] = $0 }
        .routeAnchor(.slot)
        .accessibilityLabel(unsent ? "New task, unsent request" : "New task")
        // A new free place forms each time a task takes the last one: its dashed edge draws
        // itself around, then the plus comes in. After a task burnt in, it waits for the fire.
        .onChange(of: desk.tasks.count) {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { slotDrawn = 0 }
            let delay = desk.tasks.last.flatMap { desk.arrivals[$0.id] }
            let wait = reduceMotion || (delay == nil && desk.arriving == nil) ? 0.05 : (delay ?? 0) + BurnIn<EmptyView, EmptyView>.time * 0.7
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: 0.85)) { slotDrawn = 1 }
            }
        }
    }

    /// What the free place looks like. `drawn` runs 0…1 as it forms.
    func slotFace(pointed: Bool, unsent: Bool, drawn: Double = 1) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let inside = max(0, (drawn - 0.55) / 0.45)
        return VStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 20, weight: .medium)).scaleEffect(pointed ? 1.12 : 1)
            Text(unsent ? "Unsent request" : "New task").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(Color.paper(pointed ? 0.2 : 0.5))
        .opacity(inside)
        .scaleEffect(0.86 + 0.14 * inside)
        .frame(width: TaskDesk.card.width, height: TaskDesk.card.height)
        .background(Color.paper(pointed ? 0.94 : 0.975).opacity(inside), in: shape)
        .overlay {
            shape.inset(by: 0.5).trim(from: 0, to: drawn)
                .stroke(Color.paper(0.76), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
    }
}

/// The tasks of one board and which of them has its chat open. Held by the board, so a click
/// anywhere past the chat can close it.
@Observable final class TaskDesk {
    var tasks: [BoardTask] { didSet { scheduleSave() } }
    var workerRolePrompt = TaskFlow.defaultWorkerPrompt { didSet { scheduleSave() } }
    var consiliumPresets: [ConsiliumPreset] = []
    var nodes: [WorkflowNode] = [] { didSet { scheduleSave() } }
    var peerWires: [NodeWire] = [] { didSet { scheduleSave() } }
    var triggers = WireTriggers() { didSet { scheduleSave() } }
    // Transient like the publication job. Opening a saved board never sends a review.
    // Only a verdict received in this session may initiate a correction.
    @ObservationIgnored var designFindings: [String: [UUID: Harnesses]] = [:]
    @ObservationIgnored var pendingDesignReviews: [String: (index: Int, nodes: [WorkflowNode], harnesses: Harnesses)] = [:]
    var conversations: [String:AgentTurn] = [:]
    var skillDrafts: [String: [Int: SkillDraft]] = [:]
    // Only the foreground board may deliver. Restored queues wait for an explicit resume.
    struct MessageDelivery {
        let harnesses: Harnesses
        var immediate: UUID?
        var automatic = true
    }
    var messageDelivery: [String:MessageDelivery] = [:]
    var messageEdit: QueuedMessageEdit?
    var followups: [WorkerFollowup] = []
    // Restart and Stop invalidate both automatic delivery and paid consent.
    var followupDelivery: [UUID: Harnesses] = [:]
    var approvedFollowups: Set<UUID> = []
    // The last cancellable point is the handover to GitHub. From then on,
    // edits wait for the definitive PR result, even if the CLI times out.
    @ObservationIgnored var mergeSent: Set<String> = []
    // A read-only retry may finish this exact GitHub write in the same process.
    @ObservationIgnored var unconfirmedMerges: [String: TaskWorkspace] = [:]
    @ObservationIgnored var reworkMerges: [String: ReworkMerge] = [:]
    var saveError: String?
    var live = LiveRuns()
    @ObservationIgnored var workflowURL: URL?
    @ObservationIgnored var sharedBoards: ((String) -> BoardContext?)?
    @ObservationIgnored var closeDiscussions: (() -> Void)?
    @ObservationIgnored var saveWork: DispatchWorkItem?
    @ObservationIgnored var nodeJobs: [UUID: () -> Void] = [:]
    var agentJobs: [String: (id: UUID, cancel: () -> Void)] = [:]
    @ObservationIgnored var tasksFrame = CGRect.null
    struct WaitingWorker {
        let startup: WorkerStartup
        let id: String
        let harnesses: Harnesses
        let choice: HarnessChoice?
    }
    var waitingWorkers: [WaitingWorker] = []
    var conflictConsents: [String:ConflictRequest] = [:]
    var conflictReviews: [String:ConflictReview] = [:]
    var gitJobs: [String:String] = [:]
    @ObservationIgnored var mergeQueue = AppMergeQueue.shared
    func waitingForMerge(_ id: String) -> String? {
        guard let index = mergeQueue.waiting.firstIndex(where: { $0.desk === self && $0.task.id == id }) else { return nil }
        return "Merge queue · #\(index + 1)"
    }
    static let buildID = "whycode:build"
    static let mergingStatus = "Merging PR…"
    var buildFocus: String?
    var buildHandoffs: [BoardTask] {
        tasks.filter {
            $0.workspace?.buildsApp == true && $0.workspace?.number != nil &&
            ($0.handoff != nil || $0.workerExchange?.resolvingConflict == true)
        }
    }
    func merging(_ id: String) -> Bool {
        (gitJobs[id] ?? live.gitStatus(id)) == Self.mergingStatus
    }
    @ObservationIgnored var managesWorktrees = true
    @ObservationIgnored var enqueueBuild: (AppBuild) -> Void = { AppUpdates.shared.enqueue($0) }
    @ObservationIgnored var gitCommand: TaskGit.Command = TaskGit.execute
    var writer: String? {
        didSet {
            if writer == nil, !waitingWorkers.isEmpty || !messageDelivery.isEmpty || !followupDelivery.isEmpty {
                // Let the previous run record its final turn before starting the next one.
                DispatchQueue.main.async { [weak self] in self?.resumeWorkers() }
            }
        }
    }
    func queued(_ id: String) -> Bool { live.queued(id) || waitingWorkers.contains { $0.id == id } }
    var projectWriter: String? { writer ?? live.projectWriter }
    func waitsForWriter(_ task: BoardTask) -> Bool {
        (!managesWorktrees || task.solo) && (!task.solo || agent(task.id) != nil) && task.allowEdits && projectWriter != nil && projectWriter != task.id
    }
    @ObservationIgnored var taskOrder: [String]?
    /// The orchestrator's own conversation. It opens in the same window as a task's chat.
    var orchestrator = BoardTask(id: TaskDesk.orchestratorID, title: "Orchestrator", activity: "Reads the project and answers. It changes nothing yet.",
                                 agent: "", phase: .working,
                                 palette: TaskPalette(primary: (0.72, 0.76, 0.86), secondary: (0.95, 0.82, 0.62)), solo: true)
    var explorer = ExplorerRun()
    @ObservationIgnored var searchTasks: ExplorerRun.Launch = SimilarTasks.launch
    let support = SupportBook()
    @ObservationIgnored var retainedByTab = false
    var workers: [String: OrchestratorRun] = [:]
    static let orchestratorID = "orchestrator"
    static let slotID = "new task slot"
    static let palettes: [TaskPalette] = [.indigo, .lagoon, TaskPalette(primary: (1, 0.55, 0.4), secondary: (0.95, 0.4, 0.75)), TaskPalette(primary: (0.55, 0.85, 0.4), secondary: (0.3, 0.75, 0.95))]

    /// Signals from the orchestrator: how many were sent (each sends a light down the link),
    /// the task one is burning into the slot right now, and the task one has just touched.
    let traffic = BoardTraffic()
    private(set) var pulses = 0
    @ObservationIgnored private var incomingCards = 0
    private(set) var arrivals: [String: TimeInterval] = [:]
    private(set) var arriving: String?
    private(set) var glowing: String?
    /// Runs something after a while. Replaced in tests, where nothing waits.
    @ObservationIgnored var later: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // Worktree preparation, context gathering and the worker share one trip. Recheck
    // after each transition so a synchronous handoff between stages isn't a reply.
    private func followAssignment(_ id: String, trip: UUID) {
        guard traffic.work.contains(where: { $0.id == trip }) else { return }
        let revisit: @MainActor @Sendable () -> Void = { [weak self] in self?.followAssignment(id, trip: trip) }
        let running = withObservationTracking {
            queued(id) || gitJobs[id] != nil || task(id)?.answering == true
        } onChange: {
            DispatchQueue.main.async(execute: revisit)
        }
        if !running { traffic.reply(trip) }
    }

    /// A signal from the orchestrator. The light crosses the link first. Then a new task burns
    /// its way into the slot, its title and what is to be done written out letter by letter as
    /// the fire passes; or an updated task gets its new status and a light around its edge.
    /// A number that names no task changes nothing.
    func deliver(_ signal: TaskSignal, agent: String = "", sender: String? = nil, files: [URL] = [], assignment: WorkerAssignment? = nil,
                 startWith harnesses: Harnesses? = nil, brief: ExplorerBrief? = nil, travel: TimeInterval = BoardLink.travel,
                 attachBoard: ((String, String) -> Void)? = nil) {
        pulses += 1
        if workflowURL != nil {
            switch signal {
            case .create(let title, let request):
                let id = "task-" + UUID().uuidString
                let trip = UUID()
                let mark = harnesses != nil && !request.isEmpty ? sender.flatMap { self.agent($0)?.mark } : nil
                if let sender {
                    if mark != nil {
                        beginRequest(trip, from: sender, to: id, route: .creation(sender, id), duration: travel)
                    } else { traffic.send(.creation(sender, id), id: trip, duration: travel) }
                }
                let delay = sender == nil ? 0 : travel
                arrivals[id] = delay
                tasks.append(BoardTask(id: id, title: title, activity: request.isEmpty ? "Ready for instructions" : "Ready to start",
                                       agent: agent, phase: .discussing, palette: Self.palettes[tasks.count % Self.palettes.count],
                                       mark: freeMark(for: id), chat: request.isEmpty ? [] : [.init(request: request, files: files, assignment: assignment)]))
                attachBoard?(id, title)
                if let harnesses, !request.isEmpty { startWorker(id, harnesses: harnesses, brief: brief) }
                if mark != nil { followAssignment(id, trip: trip) }
                later(delay + BurnIn<EmptyView, EmptyView>.time + 0.1) { [weak self] in self?.arrivals[id] = nil }
            case .update(let number, let activity):
                let order = taskOrder ?? tasks.map(\.id)
                guard number > 0, number <= order.count, let i = tasks.firstIndex(where: { $0.id == order[number-1] }) else { return }
                traffic.send(.assignment(i), duration: travel)
                tasks[i].activity = activity
                glow(tasks[i].id)
            }
            flushWorkflow()
            return
        }
        switch signal {
        case .update(let number, _):
            if number > 0, number <= tasks.count { traffic.send(.assignment(number - 1), duration: travel) }
        case .create:
            traffic.send(.assignment(tasks.count + incomingCards), duration: travel)
            incomingCards += 1
        }
        later(travel) { [self] in
            switch signal {
            case .create(let title, let request):
                incomingCards -= 1
                let id = "task-" + UUID().uuidString
                let wanted = request.isEmpty ? "Created by the orchestrator" : request
                arriving = id
                withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) {
                    tasks.append(BoardTask(id: id, title: String(title.prefix(1)), activity: "", agent: agent, phase: .discussing,
                                           palette: Self.palettes[tasks.count % Self.palettes.count],
                                           mark: freeMark(for: id),
                                           chat: request.isEmpty ? [] : [.init(request: request, files: files)]))
                }
                later(0.3) { [self] in write(id, title: title, activity: wanted, letters: 1) }
                later(1.3) { [self] in if arriving == id { arriving = nil } }
            case .update(let number, let activity):
                guard tasks.indices.contains(number - 1) else { return }
                withAnimation(.easeInOut(duration: 0.3)) { tasks[number - 1].activity = activity }
                glow(tasks[number - 1].id)
            }
        }
    }

    /// Writes a new task's words out, the title first and then the line under it, a few letters
    /// at a time. Stops if the task is gone.
    private func write(_ id: String, title: String, activity: String, letters: Int) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].title = String(title.prefix(max(1, letters)))
        tasks[index].activity = String(activity.prefix(max(0, (letters - title.count) * 2)))
        if letters >= title.count { support.syncTitle(tasks[index]) }
        if letters < title.count + (activity.count + 1) / 2 {
            later(0.022) { [self] in write(id, title: title, activity: activity, letters: letters + 1) }
        }
    }

    private func glow(_ id: String) {
        glowing = id
        later(1.6) { [self] in if glowing == id { glowing = nil } }
    }

    /// A task whose chat is open from the slot and whose first request is not sent yet. It is
    /// not on the board; sending the first request puts it there.
    var pending: BoardTask? { didSet { scheduleSave() } }

    /// The size every task card has, how many stand in a row, and the space between them.
    static let card = CGSize(width: 338, height: 298)
    static let columns = 3
    static let gap: CGFloat = 12

    static func rows(cells: Int) -> Int { max(1, (max(cells, 1) + columns - 1) / columns) }

    /// The Tasks block for this many tasks, the new-task slot counted in: as wide as its fullest
    /// row, as tall as its rows, plus the block's own padding and title.
    static func block(tasks: Int) -> CGSize {
        let cells = max(tasks, 0) + 1, across = CGFloat(min(cells, columns)), down = CGFloat(rows(cells: cells))
        return CGSize(width: across * card.width + (across - 1) * gap + 32, height: down * card.height + (down - 1) * gap + 62)
    }

    func occupiedMarks(except id: String) -> Set<Int> {
        var taken = Set(tasks.filter { $0.id != id }.map(\.shownMark) + nodes.filter { $0.id != id }.map(\.mark))
        if let pending, pending.id != id { taken.insert(pending.shownMark) }
        for record in support.records where record.completed == nil {
            if let mark = record.node?.mark { taken.insert(mark) }
        }
        return taken
    }

    func freeMark(for id: String) -> Int {
        AgentMark.free(for: id, taken: occupiedMarks(except: id))
    }

    /// The id of the task being written in the slot, made if there is none. Its chat grows out
    /// of the slot.
    func draft(agent: String) -> String {
        if pending == nil {
            let id = "task-" + UUID().uuidString
            pending = BoardTask(id: id, title: "", activity: "", agent: agent, phase: .discussing,
                                palette: Self.palettes[tasks.count % Self.palettes.count],
                                mark: freeMark(for: id))
        }
        let id = pending?.id ?? ""
        frames[id] = frames[Self.slotID]
        return id
    }

    func task(_ id: String) -> BoardTask? {
        id == Self.orchestratorID ? orchestrator : tasks.first { $0.id == id } ?? (pending?.id == id ? pending : nil)
    }

    private func put(_ new: BoardTask) {
        if new.id == Self.orchestratorID { orchestrator = new }
        else if let index = tasks.firstIndex(where: { $0.id == new.id }) { tasks[index] = new }
        else if pending?.id == new.id {
            // The first request sent makes it a task on the board.
            if new.chat.isEmpty { pending = new } else { pending = nil; tasks.append(new) }
        }
    }

    /// The task, the orchestrator or the task being written with this id, to read and to change.
    /// By id, not by place: the list may change while the window is up.
    func binding(_ id: String?) -> Binding<BoardTask>? {
        guard let id, task(id) != nil else { return nil }
        return Binding(get: { self.task(id) ?? self.orchestrator }, set: { self.put($0) })
    }

    // A receipt is already in Done when its noninteractive check finishes on the canvas.
    var departing: [(index: Int, task: BoardTask)] = []
    var displayTasks: [BoardTask] {
        var visible = tasks
        for item in departing.reversed() { visible.insert(item.task, at: min(item.index, visible.count)) }
        return visible
    }

    func acceptHandoff(_ id: String, reduced: Bool, harnesses: Harnesses = .shared) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].handoff != nil else { return }
        guard canAcceptHandoff(tasks[index]) else { return }
        if tasks[index].workspace?.research == true {
            finishResearch(id, reduced: reduced, harnesses: harnesses)
        } else if tasks[index].workspace != nil {
            mergeTask(id, reduced: reduced, harnesses: harnesses)
        } else {
            finishAccepted(id, reduced: reduced, harnesses: harnesses)
        }
    }

    func finishAccepted(_ id: String, reduced: Bool, merged: TaskWorkspace? = nil, harnesses: Harnesses = .shared) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let receipt = tasks[index]
        let completed: WorkerFollowup.Dependency
        if let merged {
            guard receipt.workspace == merged, merged.hasPR, let number = merged.number else { return }
            completed = .pull(merged.key, number)
        } else {
            guard receipt.completionAction == .finish else { return }
            completed = .nextTask
        }
        var continuing = false
        completeTask(id, accepted: true) { task, tools in
            continuing = self.advanceWorker(task, after: completed, harnesses: harnesses, tools: tools)
        }
        guard !continuing, task(id) == nil else { return }
        departing.append((index, receipt))
        later(reduced ? 0.45 : 1.22) { [weak self] in
            withAnimation(.easeOut(duration: reduced ? 0.12 : 0.32)) {
                self?.departing.removeAll { $0.task.id == id }
            }
        }
    }

    @ObservationIgnored var saveConflictHandoff: ((BoardTask) -> ConflictBoard?)?
    @ObservationIgnored var saveHandoff: ((BoardTask) -> ConflictBoard?)?
    @ObservationIgnored var handoffSnapshot: (BoardTask) -> BoardTask = { $0 }
    var handoffPages: [String] = [] { didSet { scheduleSave() } }

    // The same envelope can be clicked again after panning away.
    var handoffRequest = 0

    func collapseHandoff(_ id: String) {
        handoffPages.removeAll { $0 == id }
    }

    /// The id of the task whose chat window is open.
    var chat: String? {
        didSet {
            if let edit = messageEdit, edit.agent != chat { finishMessageEdit(edit, save: true) }
        }
    }
    /// Counts openings, so a window reopened while the last one is still leaving is a new window.
    private(set) var opening = 0
    /// Where each card sits on the board. Read when a chat opens; never drives a redraw.
    @ObservationIgnored var frames: [String: CGRect] = [:]
    /// Commands run from this board's chats.
    @ObservationIgnored let runs = ShellRuns()
    /// Stops the answer on its way in the chat with this id. Set by whoever runs the answers.
    @ObservationIgnored var stop: (String) -> Void = { _ in }
    static let space = "board"

    init(tasks: [BoardTask] = [], chat: String? = nil) {
        self.tasks = tasks
        self.chat = chat
        explorer.board = self
        reconcileMarks()
    }

    func toggleChat(_ id: String, reduceMotion: Bool = false) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.46, dampingFraction: 0.84)) {
            if chat != id { opening += 1 }
            chat = chat == id ? nil : id
        }
    }

    /// The task whose changes window is open.
    private(set) var changes: String?

    func showChanges(_ id: String?) {
        withAnimation(.easeOut(duration: 0.18)) { changes = id }
    }

    /// Closes the chat and keeps whatever was typed in it.
    func closeChat(reduceMotion: Bool = false) {
        guard chat != nil else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.46, dampingFraction: 0.84)) { chat = nil }
    }
}

/// A turn sees one revision of its authorized boards. No access to other
/// projects, board conversations, or the user's unsent requests.
final class BoardContext {
    let context: String
    let images: [URL]
    let apply: (String) -> Void
    private let scratch: URL?

    init(context: String, images: [URL], scratch: URL?, apply: @escaping (String) -> Void) {
        self.context = context
        self.images = images
        self.scratch = scratch
        self.apply = apply
    }

    deinit {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    static let edits = """
    "changes":[{"id":"existing block ID or a new short key","title":"short heading","text":"Markdown"}],
    "arrows":[{"from":"block ID or new key","to":"block ID or new key"}]
    """
    var workerInstructions: String {
        """
        The owner attached live discussion boards. Update the relevant board during work when you learn
        something that changes it. Use a standalone progress message on one line:
        @board {"board":"exact board ID",\(Self.edits.replacingOccurrences(of: "\n", with: ""))}
        Reuse IDs to edit. Omit unchanged blocks. Only change the board for this task, never invent progress.
        If progress is unavailable, you may include that object as "liveBoard" in the final Handoff JSON.
        Keep the separate Handoff "board" intact.
        \(context)
        """
    }

    func takeFinal(_ raw: String, editing draft: Handoff.Draft? = nil) -> String {
        guard var object = NodeOutput.object(raw), let patch = object.removeValue(forKey: "liveBoard") as? [String:Any],
              let report = try? JSONSerialization.data(withJSONObject: object),
              let data = try? JSONSerialization.data(withJSONObject: patch), data.count <= 32768 else { return raw }
        let text = String(decoding: report, as: UTF8.self)
        if case .handoff = TaskFlow.parse(text, editing: draft) { apply(String(decoding: data, as: UTF8.self)) }
        return text
    }
}
