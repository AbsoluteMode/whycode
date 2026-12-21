import SwiftUI

/// One task as the board shows it. `id` never appears on the card; it keeps two tasks
/// with the same title apart.
struct BoardTask: Identifiable, Equatable {
    /// The task's current diff, and its pull request once there is one.
    struct Change: Equatable {
        var pullRequest: Int?
        var added: Int
        var removed: Int
        var files: Int

        var source: String { pullRequest.map { "PR \($0)" } ?? "Diff" }
        var fileCount: String { files == 1 ? "1 file" : "\(max(files, 0)) files" }
        var spoken: String { "\(source), \(max(added, 0)) added, \(max(removed, 0)) removed, \(fileCount)" }
    }

    let id: String
    var title: String
    var activity: String
    var agent: String
    var phase: TaskPhase
    var palette = TaskPalette.indigo
    /// Nil: the card takes the board's node ground, the opposite of the board's own.
    var surface: CardSurface?
    /// The worker's mark. Zero selects the default for its id.
    var mark = 0
    var shownMark: Int { mark > 0 ? mark : AgentMark.number(for: id) }
    var change: Change?
    var chat: [Exchange] = []
    /// What the owner has typed in the chat and not sent. Survives closing the chat.
    var draft = ""
    /// Files the owner has put on the unsent message.
    var attached: [URL] = []
    /// True for the orchestrator: its window is the chat alone, with no diff, Note or Board.
    var solo = false
    /// An answer is on its way. Orchestrators can also accept more messages.
    var answering = false
    var workerPrompt = ""
    func workerGuidance(role: String) -> String {
        let guidance = """
        Project Worker prompt (within the current task, permissions and Worker role):
        \(role)
        End of project Worker prompt.

        """
        let prompt = workerPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return guidance }
        return guidance + """
        Owner's instructions for this worker, subject to project permissions, the current request and the required output format:
        \(prompt)
        End of worker instructions.

        """
    }
    var allowEdits = true
    var handoffOrigin: CGPoint?
    var handoffLayout: HandoffLayout?
    var workspace: TaskWorkspace?
    var gitFailure: String?
    /// 0 to 1, the same for this task every time: its grain's own pattern and motion.
    var seed: Double { Self.seed(for: id) }

    static func seed(for id: String) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return Double(hash % 10_000) / 10_000
    }

    /// What the card is headed with: its title; until it has one, the first thing asked of it;
    /// before anything is asked, "New task".
    var shownTitle: String {
        if !title.isEmpty { return title }
        let asked = chat.first?.request.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return asked.isEmpty ? "New task" : asked
    }

    var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attached.isEmpty }

    /// One request of the owner's and the agent's answer to it, once there is one.
    struct Exchange: Equatable, Codable {
        var request: String
        var answer: String?
        /// Files sent with the request.
        var files: [URL] = []
        /// Legacy recipients remain in older transcripts.
        var to: [String] = []
        var flow: TaskFlow?
        // The worker has finished but the owner-facing Handoff is still awaiting checks.
        var preparedHandoff: Handoff?
        // Survives reconnection. Only the app assigns a new output directory.
        var handoffOutput: HandoffOutput?
        // The exact editable text supplied to the worker, including a not-yet-released review.
        var reportBase: Handoff.Draft?
        // Earlier app versions saved unrelated partial reports without this link.
        var reportParent: Int?
        // An internal correction is separate from the owner's messages, files and draft.
        var designFeedback: String?
        var supportReply: Bool?
        var context: CodexContext?
        /// Exact route used for this worker turn, even if the defaults later change.
        var worker: HarnessChoice?
        // Display only. The permission to continue a merge lives in memory.
        var resolvingConflict: Bool?
        var conflictBase: String?
        var plan: WorkerPlan?
        var agentFailed: Bool?
        var boardOnly: Bool?
        var assignment: WorkerAssignment?

        var extraRequest: String {
            guard let assignment, request.hasPrefix(assignment.task) else { return request }
            return request.dropFirst(assignment.task.count).trimmingCharacters(in: .newlines)
        }

        // Keep the original internal request for merge verification, including
        // legacy saved turns. Only its origin belongs in chat and later prompts.
        var conversationRequest: String {
            resolvingConflict == true ? "whycode · Merge verification" : request
        }

        var workerRequest: String {
            if resolvingConflict == true { return conversationRequest + ":\n" + request }
            guard let assignment else { return "Owner request:\n" + request }
            return assignment.prompt + (extraRequest.isEmpty ? "" : "\nAdditional owner request:\n" + extraRequest)
        }
    }

    /// Adds the owner's request with the files put on it. Blank text with no files is not a request.
    @discardableResult
    mutating func ask(_ text: String) -> Bool {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty || !attached.isEmpty else { return false }
        chat.append(Exchange(request: request, files: attached))
        draft = ""
        attached = []
        return true
    }

    /// A clarification for a saved, unstarted task belongs to the same worker request.
    mutating func appendToPendingRequest() {
        guard readyToStart, let last = chat.indices.last, hasDraft else { return }
        let extra = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { chat[last].request += "\n\n" + extra }
        chat[last].files += attached.filter { !chat[last].files.contains($0) }
        draft = ""
        attached = []
    }

    /// Puts files on the unsent message: real files only, each once, up to the limit. Returns how many were added.
    @discardableResult
    mutating func attach(_ files: [URL]) -> Int {
        var added = 0
        for file in files.map(\.standardizedFileURL) where file.isFileURL && attached.count < ChatFiles.limit {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue, !attached.contains(file) else { continue }
            attached.append(file)
            added += 1
        }
        return added
    }

    /// Requests that get a mark on the chat's rail: the latest 24.
    var marks: Range<Int> { max(chat.count - 24, 0)..<chat.count }
}

/// Text and plate colors for a card's ground. Plates are nearly opaque so the grain never shows through a control.
struct CardInk {
    let surface: CardSurface

    private var dark: Bool { surface == .dark }
    func text(_ strength: Double) -> Color { (dark ? Color.white : .black).opacity(strength) }
    var title: Color { text(dark ? 0.97 : 0.9) }
    var body: Color { text(dark ? 0.84 : 0.74) }
    var quiet: Color { text(dark ? 0.66 : 0.6) }
    var added: Color { dark ? Color(red: 0.56, green: 0.9, blue: 0.66) : Color(red: 0.07, green: 0.46, blue: 0.22) }
    var removed: Color { dark ? Color(red: 1, green: 0.62, blue: 0.62) : Color(red: 0.72, green: 0.14, blue: 0.14) }
    func plate(hovered: Bool = false, pressed: Bool = false, active: Bool = false) -> Color {
        if dark { return Color(white: pressed ? 0.36 : hovered ? 0.29 : active ? 0.24 : 0.19).opacity(0.94) }
        return Color(white: pressed ? 0.79 : hovered ? 0.88 : active ? 0.93 : 0.985).opacity(0.94)
    }
    var plateEdge: Color { text(dark ? 0.16 : 0.12) }
    /// Laid between the grain and the content, strongest at the card's edge.
    var scrim: Color { surface.ground.opacity(0.72) }
}

/// One task on a field of dots: the moving light tells the phase and the two colors tell the
/// task. As a card it shows the task's face. As the chat window it is larger, with the chat in
/// the middle and the same tools arranged around it.
struct TaskCard: View {
    struct BoardChecklist {
        let zoom: CGFloat
        let enabled: Bool
        let presented: Binding<Bool>
        let crossedRow: Bool
    }

    @Binding var task: BoardTask
    /// True for the chat window's layout.
    var chatOpen = false
    var accepted = false
    var boardChecklist: BoardChecklist?
    @State private var chatChecklist = false
    @State private var workerSheet = false
    @State private var hoveringSignal = false
    @State private var pressingSignal = false
    @FocusState private var signalFocused: Bool
    @Environment(\.isEnabled) private var enabled
    /// The grain holds its last frame: the card is behind the chat window.
    var still = false
    var harnesses: Harnesses = .shared
    var limits: WeeklyLimits = .shared
    var openPullRequest: (Int) -> Void = { _ in }
    var openChanges: () -> Void = {}
    var openChat: () -> Void = {}
    @Environment(TaskDesk.self) private var desk: TaskDesk?
    @Environment(\.nodeSurface) private var node
    private var surface: CardSurface { task.surface ?? node }
    @State private var pointer: CGPoint?

    private var isBuildPR: Bool {
        guard let workspace = task.workspace else { return false }
        return workspace.buildsApp && workspace.number != nil
    }

    private var showsBuildCheck: Bool {
        // The queue still owns the task while Handoff needs the owner's API consent.
        guard isBuildPR, let desk, desk.conflictConsents[task.id] == nil else { return false }
        if task.workerExchange?.resolvingConflict == true && task.answering { return false }
        return desk.waitingForMerge(task.id) != nil || desk.mergeQueue.owns(desk, task.id) || desk.merging(task.id)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: chatOpen ? 16 : 12, style: .continuous)
        let ink = CardInk(surface: surface)
        let motion = task.motion(waiting: desk?.queued(task.id) == true || desk?.researchStatus(task.id) != nil,
                                 accepted: accepted || showsBuildCheck)
        // A live queue receipt can reopen the report. A departing Done card cannot.
        let receipt = motion == .accepted && !accepted && task.handoff != nil
        let signal: WorkerMotion = receipt ? .handoff : motion

        Group {
            if chatOpen {
                GeometryReader { area in
                    // Restore the activity row only when it leaves space for
                    // the transcript, an attachment and two lines of reply.
                    window(ink, compact: task.solo && area.size.height < 252)
                }
            } else { face(ink) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if chatOpen || task.solo {
                GrainWindow(phase: task.readyToStart ? .needsYou : task.phase, palette: task.palette, surface: surface,
                            calmHeight: chatOpen ? 78 : 128, calmBottom: 52, pointer: pointer, still: still, seed: task.seed)
            } else {
                // Build already played the transition before the departing card appeared.
                WorkerField(motion: motion, palette: task.palette, surface: surface, seed: task.seed,
                            pointer: pointer, still: still, animateAcceptanceOnAppear: accepted && !isBuildPR,
                            hot: enabled && signal.action != nil ? signalHeat : 0)
                    .animation(.easeOut(duration: 0.18), value: hoveringSignal || signalFocused)
                    .animation(.easeOut(duration: 0.08), value: pressingSignal)
            }
            // Whatever the light does, the content keeps a quiet ground of its own.
            VStack(spacing: 0) {
                LinearGradient(colors: [ink.scrim, ink.scrim, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: chatOpen ? 108 : 158)
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, ink.scrim, ink.scrim], startPoint: .top, endPoint: .bottom)
                    .frame(height: 76)
            }
        }
        .overlay(alignment: .bottom) {
            if !chatOpen, !task.solo, let label = signal.action, let desk {
                Button {
                    if signal == .handoff { desk.showAcceptance(task) }
                    else { openChat() }
                } label: {
                    Circle()
                        .fill(ink.title.opacity(receipt && enabled && signalHeat != 0 ? (pressingSignal ? 0.14 : 0.07) : 0))
                        .overlay { if receipt && signalFocused { Circle().strokeBorder(ink.title, lineWidth: 2) } }
                        .frame(width: 92, height: 92)
                }
                .buttonStyle(SignalButtonStyle(pressed: $pressingSignal))
                .focused($signalFocused).focusEffectDisabled()
                .onHover { hoveringSignal = $0 }
                .accessibilityLabel(label)
                .padding(.bottom, 53)
            }
        }
        .onChange(of: motion) { hoveringSignal = false; pressingSignal = false }
        .clipShape(shape)
        .contentShape(shape)
        .onContinuousHover { hover in
            switch hover {
            case .active(let point): pointer = point
            case .ended: pointer = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(chatOpen ? task.id + ".chat" : task.id)
    }

    private var signalHeat: Double {
        pressingSignal ? -0.5 : hoveringSignal || signalFocused ? 1 : 0
    }

    /// The title opens chat. The footer is reserved for changes.
    private func face(_ ink: CardInk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(ink)
            // The worker's model, chosen the way the orchestrator's is.
            worker(ink).padding(.top, 12)
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                change(ink)
                Spacer(minLength: 8)
            }
        }
        .padding(16)
    }

    @ViewBuilder private func taskAction(_ ink: CardInk) -> some View {
        let motion: WorkerMotion = showsBuildCheck ? .accepted : .handoff
        if let desk, motion == .accepted || task.handoff != nil {
            let disabled = !enabled || task.answering
            let interactive = task.handoff != nil && !disabled
            WorkerField(motion: motion, palette: task.palette, surface: surface, seed: task.seed,
                        compact: true, hot: interactive ? signalHeat : 0)
                .frame(width: 32, height: 32)
                .opacity(disabled ? 0.4 : interactive && pressingSignal ? 0.65 : 1)
                .overlay {
                    if task.handoff != nil {
                        Button { desk.showAcceptance(task) } label: {
                            Circle().fill(ink.title.opacity(motion == .accepted && interactive && signalHeat != 0 ? 0.14 : 0))
                        }
                            .buttonStyle(SignalButtonStyle(pressed: $pressingSignal))
                            .focusEffectDisabled().focused($signalFocused)
                            .onHover { hoveringSignal = $0 }
                            .accessibilityLabel("Open Handoff").disabled(disabled)
                    }
                }
        } else if chatOpen, task.flow == .incomplete {
            Button("Prepare Handoff") {
                task.draft = "Review the existing changes and return the Handoff. If blocked, ask one question."
            }.controlStyle(SupportStyle())
                .environment(\.colorScheme, surface == .dark ? .dark : .light)
                .disabled(task.hasDraft || task.answering)
                .help("Prepare a follow-up in the reply field")
        }
    }

    /// The opened card: the chat in the middle, the task's own tools along the top and bottom edges.
    private func window(_ ink: CardInk, compact: Bool) -> some View {
        VStack(spacing: compact ? 6 : 10) {
            header(ink, compact: compact)
            TaskChat(task:$task,harnesses:harnesses,ink:ink) { openChat() }
                .frame(maxWidth: 560, maxHeight: .infinity)
            if !task.solo || showsBuildCheck || task.handoff != nil || task.flow == .incomplete {
                HStack(spacing: 14) {
                    taskAction(ink)
                    if !task.solo, desk?.runs.folder != nil {
                        if let desk, task.readyToStart, !desk.queued(task.id) {
                            Button(TaskDesk.workerChoice(task.id, harnesses)?.usesAPI == true ? "Start · API" : "Start") {
                                desk.startWorker(task.id, harnesses: harnesses)
                            }.controlStyle(SupportStyle(strong: true)).environment(\.colorScheme, surface == .dark ? .dark : .light).disabled(task.hasDraft)
                        }
                    }
                    Spacer(minLength: 8)
                    if !task.solo { change(ink) }
                }
            }
        }
        .padding(compact ? 10 : 16)
    }

    private func header(_ ink: CardInk, compact: Bool = false) -> some View {
        let context = desk?.researchStatus(task.id)
        let status = chatOpen && task.solo ? task.activity :
            (desk?.waitingForMerge(task.id) ?? context ?? desk?.reviewActivity(task) ?? task.activity)
        let gathering = task.activity == "Gathering context"
        let researching = task.answering && (gathering || task.activity == "Researching")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: chatOpen && task.solo ? .center : .top, spacing: 6) {
                AgentCardHeading(mark: task.solo && task.mark == 0 ? AgentMark.pinwheel : task.shownMark,
                                 name: task.shownTitle) { icon in
                    if let desk, !task.solo || desk.agent(task.id) != nil {
                        let button = AgentIconButton(desk: desk, id: task.id, name: task.shownTitle, icon: icon)
                            .environment(\.colorScheme, surface == .dark ? .dark : .light)
                        if task.solo { button }
                        else {
                            button.draggable("whycode:task:" + task.id)
                                .help("Choose icon or drag to a project node")
                        }
                    } else { icon }
                } label: { name in
                    let title = name.foregroundStyle(task.title.isEmpty && task.chat.isEmpty ? ink.quiet : ink.title)
                        .lineLimit(chatOpen ? 1 : 2).frame(minHeight: 22, alignment: .leading)
                    if chatOpen || accepted { title }
                    else {
                        Button(action: openChat) {
                            HStack(spacing: 5) {
                                title
                                if task.hasDraft { Image(systemName: "scribble").foregroundStyle(ink.quiet) }
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 4).padding(.vertical, 3)
                        }
                        .controlStyle(ChoiceStyle(ink: ink.title))
                        .padding(.horizontal, -4).padding(.vertical, -3)
                        .accessibilityLabel("Open chat · " + task.shownTitle)
                    }
                }
                // Match the agent card's 12 pt inset inside the worker's 16 pt content margins.
                .padding(.leading, chatOpen ? -2 : -4).padding(.top, chatOpen ? 0 : -4)
                if chatOpen || accepted { Spacer(minLength: 0) }
                if chatOpen {
                    if task.solo {
                        Text(task.agent).font(.system(size: 12)).foregroundStyle(ink.quiet).lineLimit(1)
                            .help(task.agent)
                    } else {
                        OrchestratorCard(key: workerKey, inherit: NodeDefaults.task, harnesses: harnesses, limits: limits)
                            .chatPicker(surface)
                            .disabled(desk?.workerModelLocked(task.id) ?? task.answering)
                            .frame(maxWidth: 240, alignment: .trailing)
                    }
                }
                if !task.solo, !accepted, let desk {
                    Button {
                        if chatOpen { workerSheet = true }
                        else if desk.support.panel == .library && desk.support.toolDestination == task.id {
                            desk.support.panel = nil
                        } else {
                            desk.support.toolDestination = task.id
                            desk.support.panel = .library
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .medium)).frame(width: 28, height: 28)
                    }
                    .controlStyle(CardButtonStyle(ink: ink, active: workerSheet ||
                        (!chatOpen && desk.support.panel == .library && desk.support.toolDestination == task.id)))
                    .accessibilityLabel("Worker settings").help("Worker prompt, tools & skills")
                    .sheet(isPresented: $workerSheet) {
                        WorkerSettings(desk: desk, id: task.id)
                    }
                }
                if chatOpen {
                    Button(action: openChat) {
                        Image(systemName: "xmark").foregroundStyle(ink.title).frame(width: 26, height: 26)
                    }.controlStyle(ChoiceStyle(ink: ink.title)).accessibilityLabel("Close chat")
                }
            }
            let count = task.answering ? desk?.workers[task.id]?.commands ?? 0 : 0
            // The agent composer shows live progress. Keep the header stable.
            let label = accepted ? "Accepted" : status + (count > 0 ? " · \(count) " + (count == 1 ? "command" : "commands") : "")
            Group {
                if !accepted, !task.solo, let plan = task.workerExchange?.plan, researching || !plan.awaitingPlan {
                    WorkerStatus(label: plan.editedBeforePlan ? status + " · No prior plan" : label,
                                 plan: plan, context: context ?? (gathering ? task.activity : nil),
                                 running: task.answering, ink: ink.body, zoom: boardChecklist?.zoom,
                                 presented: boardChecklist?.presented ?? $chatChecklist,
                                 crossedRow: boardChecklist?.crossedRow ?? false)
                        .disabled(boardChecklist?.enabled == false)
                        .id(task.id)
                } else if !compact {
                    Text(label)
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(ink.body)
            .lineLimit(chatOpen ? 1 : 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(task.shownTitle). \(task.phase.spoken). \(status). \(task.solo ? task.agent : workerName)")
    }

    private var workerKey: String { "task." + task.id }
    private var workerName: String { NodeDefaults.name(workerKey, inherit: NodeDefaults.task, harnesses: harnesses) }

    /// The worker strip includes its linked checks and attached tools.
    private func worker(_ ink: CardInk) -> some View {
        var card = OrchestratorCard(key: workerKey, inherit: NodeDefaults.task, harnesses: harnesses, limits: limits)
        card.strip = surface
        if let desk {
            if let worker = desk.workers[task.id], worker.hasThread, worker.writesProject == (task.allowEdits && desk.runs.folder != nil),
               let used = worker.contextUsed {
                card.contextUsed = used
                card.resumable = true
            } else if let saved = task.workerExchange?.context {
                card.lastContext = saved
            }
            card.busyAgent = desk.workerModelLocked(task.id)
            card.trailing = AnyView(WorkerPort(task: task, desk: desk, ink: ink, harnesses: harnesses))
        }
        return card
    }

    /// The task's change at the card's lower left: GitHub's mark, then the pull request, which
    /// opens in the browser, and the size of the diff, which opens the changes window. A task
    /// with no pull request is all one way into the changes.
    @ViewBuilder private func change(_ ink: CardInk) -> some View {
        if let change = task.change {
            HStack(spacing: 4) {
                if let number = change.pullRequest {
                    ChangeLink(ink: ink, help: "Open pull request \(number) in the browser", action: { openPullRequest(number) }) {
                        GitHubMark(size: 14).foregroundStyle(ink.title)
                        Text(change.pullRequest.map { "PR #\($0)" } ?? "Diff").foregroundStyle(ink.body)
                    }
                }
                ChangeLink(ink: ink, help: "Show the changed files", action: openChanges) {
                    if change.pullRequest == nil {
                        GitHubMark(size: 14).foregroundStyle(ink.title)
                        Text(change.pullRequest.map { "PR #\($0)" } ?? "Diff").foregroundStyle(ink.body)
                    }
                    Text("+\(max(change.added, 0))").foregroundStyle(ink.added)
                    Text("−\(max(change.removed, 0))").foregroundStyle(ink.removed)
                    Text(change.fileCount).foregroundStyle(ink.quiet)
                }
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .padding(.leading, -6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(change.spoken)
        } else if task.workspace != nil && !chatOpen {
            ChangeLink(ink: ink, help: "Show this task’s worktree changes", action: openChanges) {
                Label("Task diff", systemImage: "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.body)
            }
        } else if desk?.runs.folder == nil {
            HStack(spacing: 6) {
                GitHubMark(size: 14).foregroundStyle(ink.quiet)
                Text("No changes yet").font(.system(size: 12)).foregroundStyle(ink.quiet)
            }
        }
    }

}

/// A control on the card with a nearly opaque plate that follows the card's own theme.
struct CardButtonStyle: ButtonStyle {
    let ink: CardInk
    /// Held lit while what the button opened is open.
    var active = false

    func makeBody(configuration: Configuration) -> some View { Plate(ink: ink, active: active, configuration: configuration) }

    private struct Plate: View {
        let ink: CardInk
        let active: Bool
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduced
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .foregroundStyle(ink.title)
                .background(ink.plate(hovered: enabled && hovered, pressed: enabled && configuration.isPressed,
                                      active: enabled && active), in: shape)
                .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
                .contentShape(shape)
                // A button on a card is pressed, not carried: the block's grab pointer stops at it.
                .pointerStyle(enabled ? .link : .default)
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovered = $0 }
                .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovered)
        }
    }
}

/// A part of the card's change line that leads somewhere: a plate comes up under the pointer
/// and it rises a little, as the card's other small controls do.
struct ChangeLink<Label: View>: View {
    let ink: CardInk
    let help: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var pointed = false
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let lit = enabled && (pointed || focused)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) { label }
                .padding(.horizontal, 6)
                .frame(height: 26)
                .background(ink.plate(hovered: true).opacity(lit ? 1 : 0), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(ChoiceStyle(ink: ink.title, radius: 7))
        .focused($focused)
        .focusFill(enabled && focused, radius: 7)
        .pointerStyle(enabled ? .link : .default)
        .offset(y: lit && !reduced ? -1 : 0)
        .animation(reduced ? nil : .spring(duration: 0.2, bounce: 0.2), value: lit)
        .onHover { pointed = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The two halves keep separate hit targets (edit or drag the mark, open the task by name).
struct AgentCardHeading<Icon: View, Label: View>: View {
    let mark: Int
    let name: String
    @ViewBuilder let icon: (CardRosette) -> Icon
    @ViewBuilder let label: (Text) -> Label

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            icon(CardRosette(mark: mark))
            label(Text(name).font(.system(size: 16, weight: .semibold)))
                .frame(minHeight: 22, alignment: .leading)
                .padding(.vertical, 2)
        }
    }
}

extension AgentCardHeading where Icon == CardRosette, Label == Text {
    init(mark: Int, name: String) {
        self.init(mark: mark, name: name, icon: { $0 }, label: { $0 })
    }
}

struct CardRosette: View {
    let mark: Int
    var size: CGFloat = 22

    var body: some View {
        AgentMarkView(number: mark, size: size)
            .frame(width: size + 4, height: size + 4)
    }
}

/// Workers and project nodes share one pool of rosettes per board.
enum AgentMark {
    static let count = 100

    /// The pattern a task's id falls on, the same every time.
    static func number(for id: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return Int(hash % UInt64(count)) + 1
    }

    // Automatic assignments prefer different colors. Manual selection reserves only the exact ID.
    static let families: [Set<Int>] = [
        [1, 18, 36, 47, 58, 67, 79, 91], // Coral
        [2, 19, 37, 48, 59, 68, 80, 92], // Amber
        [3, 9, 20, 28, 38, 69, 81, 93], // Leaf
        [4, 10, 29, 39, 49, 70, 82, 94], // Mint
        [5, 11, 21, 50, 60, 71, 83, 95], // Teal
        [6, 12, 30, 40, 51, 72, 84, 96], // Cobalt
        [7, 13, 22, 41, 52, 61, 73, 85], // Violet
        [8, 23, 31, 42, 53, 62, 74, 86], // Rose
        [14, 24, 32, 43, 54, 63, 75, 87, 97], // Crimson
        [15, 25, 33, 44, 55, 64, 76, 88, 98], // Gold
        [16, 26, 34, 45, 56, 65, 77, 89, 99], // Lime
        [17, 27, 35, 46, 57, 66, 78, 90, 100], // Orchid
    ]
    static let pinwheel = 4

    static func free(for id: String, taken: Set<Int>) -> Int {
        let first = number(for: id)
        let usedColors = families.filter { !$0.isDisjoint(with: taken) }
        var fallback: Int?
        for step in 0..<count {
            let one = (first - 1 + step) % count + 1
            guard !taken.contains(one) else { continue }
            if !usedColors.contains(where: { $0.contains(one) }) { return one }
            if fallback == nil { fallback = one }
        }
        if let fallback { return fallback }
        // Keep identities distinct even if all the artwork is in use.
        var next = count + 1
        while taken.contains(next) { next += 1 }
        return next
    }

    /// In the app, its own resources; in tests and tools, the project's folder.
    static let folder: URL = {
        if let inside = Bundle.main.resourceURL?.appendingPathComponent("marks"), FileManager.default.fileExists(atPath: inside.appendingPathComponent("001.svg").path) { return inside }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets/marks")
    }()

    static func file(_ number: Int) -> URL { folder.appendingPathComponent(String(format: "%03d.svg", min(count, max(1, number)))) }

    private static var drawn: [Int: NSImage] = [:]

    static func image(_ number: Int) -> NSImage? {
        if let have = drawn[number] { return have }
        let made = NSImage(contentsOf: file(number))
        drawn[number] = made
        return made
    }
}

struct AgentMarkView: View {
    let number: Int
    var size: CGFloat = 30

    var body: some View {
        Group {
            if (1...AgentMark.count).contains(number), let image = AgentMark.image(number) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Text(String(number))
                    .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color(red: 0.32, green: 0.28, blue: 0.73), in: Circle())
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
