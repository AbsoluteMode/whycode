import SwiftUI

/// The task's chat, in the middle of its window: the latest answer, a field to reply, and a rail
/// with one short line per request. The whole conversation scrolls under the latest answer; the
/// rail tracks the conversation: the line of the exchange in view is long, and while one exchange
/// leaves and the next arrives, one line shortens as the other grows.
struct TaskChat: View {
    @Binding var task: BoardTask
    var harnesses: Harnesses = .shared
    let ink: CardInk
    let close: () -> Void
    /// Where each exchange sits in the scrolling area, and how tall that area is.
    @State private var frames: [Int: CGRect] = [:]
    @State private var viewport: CGFloat = 0
    @State private var typing = true
    @State private var targeted = false
    @State private var draftHeight = MessageEditor.replyLineHeight
    @Environment(\.isEnabled) private var enabled
    @Environment(TaskDesk.self) private var desk: TaskDesk?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        GeometryReader { area in
            chat(in: area.size)
        }
        .background(ink.surface.ground.opacity(0.93), in: shape)
        .overlay { shape.strokeBorder(ink.plateEdge) }
        .contentShape(shape)
        .onExitCommand {
            if let edit = desk?.messageEdit, edit.agent == task.id {
                desk?.finishMessageEdit(edit, save: false)
                typing = true
            } else { close() }
        }
        // Files dropped anywhere on the chat go onto the unsent message.
        .dropDestination(for: URL.self) { files, _ in task.attach(files) > 0 }
    }

    private struct ReplyLayout {
        let size: CGSize
        let hasFiles: Bool
        let draftHeight: CGFloat
        var short: Bool { size.height < 216 }
        var tight: Bool { short && size.width < 360 }
        var inlineFiles: Bool { short && !tight }
        var tile: CGFloat { short ? 30 : 56 }
        var inset: CGFloat { tight ? 6 : 12 }
        var padding: CGFloat { tight ? 5 : 7 }
        var editorInset: CGFloat { tight ? 2 : 5 }
        var spacing: CGFloat { short ? 4 : 8 }
        var previewTop: CGFloat { short ? 0 : 4 }

        // A narrow window puts the strip above the text. Leave enough room
        // for the two 30 pt controls and a useful slice of the transcript.
        static let minimumHistory: CGFloat = 52
        private var room: CGFloat {
            let strip = hasFiles && !inlineFiles ? tile + previewTop + spacing : 0
            return size.height - 2 * (inset + padding) - strip
        }
        var fitsHistory: Bool {
            let text = min(draftHeight, 2 * MessageEditor.replyLineHeight)
            return room >= max(30, text + 2 * editorInset) + spacing + Self.minimumHistory
        }
        var editorLimit: CGFloat {
            let row = fitsHistory ? min((room - spacing) / 2, room - spacing - Self.minimumHistory) : room
            let lines = floor((row - 2 * editorInset) / MessageEditor.replyLineHeight)
            return min(7, max(1, lines)) * MessageEditor.replyLineHeight
        }
        var editorHeight: CGFloat {
            min(max(MessageEditor.replyLineHeight, draftHeight), editorLimit)
        }
    }

    private func chat(in size: CGSize) -> some View {
        let layout = ReplyLayout(size: size, hasFiles: !task.attached.isEmpty, draftHeight: draftHeight)
        let showHistory = layout.fitsHistory && viewport >= ReplyLayout.minimumHistory
        return VStack(alignment: .leading, spacing: layout.fitsHistory ? layout.spacing : 0) {
            ScrollViewReader { reader in
                HStack(alignment: .top, spacing: 8) {
                    if task.chat.isEmpty {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        conversation
                        // The 24 navigation marks must not set a minimum height
                        // for the transcript when the draft or queue grows.
                        ScrollView {
                            rail(reader)
                        }
                        .frame(width: 22)
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                        .defaultScrollAnchor(.bottom)
                        .defaultScrollAnchor(.top, for: .alignment)
                    }
                }
                .onAppear {
                    if let last = task.chat.indices.last { reader.scrollTo(last, anchor: .top) }
                }
                .onChange(of: task.chat.count) {
                    frames = frames.filter { task.chat.indices.contains($0.key) }
                    if let last = task.chat.indices.last {
                        // A pending scroll animation can yank the transcript back after a wheel gesture.
                        var jump = Transaction(animation: nil)
                        jump.disablesAnimations = true
                        withTransaction(jump) { reader.scrollTo(last, anchor: .top) }
                    }
                }
                .onChange(of: viewport) { before, after in
                    // A growing stack should keep the end in view only if it was already visible.
                    guard after < before, after >= ReplyLayout.minimumHistory, task.solo,
                          let last = task.chat.indices.last, let bottom = frames[last]?.maxY,
                          bottom <= before + 1, bottom > after else { return }
                    reader.scrollTo(last, anchor: .bottom)
                }
            }
            // Keep the scroll view mounted across resizes. Progress and queued
            // messages can also leave too little height for a readable exchange.
            .opacity(showHistory ? 1 : 0)
            .disabled(!showHistory)
            .allowsHitTesting(showHistory)
            .accessibilityHidden(!showHistory)
            if let desk, let agent = desk.agent(task.id), let messages = agent.queuedMessages, !messages.isEmpty {
                QueuedMessages(desk: desk, agent: agent, messages: messages, harnesses: harnesses,
                               ink: ink, typing: $typing)
            }
            if task.answering, let desk, desk.agent(task.id) != nil {
                AgentProgress(label: desk.researchStatus(task.id) ?? "Waiting for response",
                              started: desk.conversations[task.id]?.startedAt, ink: ink,
                              orchestrator: desk.agent(task.id)?.rights.orchestration == true ? desk.conversations[task.id] : nil)
            }
            field(layout)
                .layoutPriority(1)
        }
        .padding(layout.inset)
        .frame(height: size.height, alignment: .bottom)
        .clipped()
        .overlay {
            if enabled && targeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.focusTint.opacity(0.18)).allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .dropDestination(for: URL.self) { files, _ in
            enabled && task.attach(files) > 0
        } isTargeted: { targeted = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { task.attach(panel.urls) }
        typing = true
    }

    /// Keep a natural transcript. A reply can grow without moving someone reading older messages.
    private var conversation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(task.chat.indices, id: \.self) { index in
                    let exchange = task.chat[index]
                    VStack(alignment: .leading, spacing: 10) {
                        if exchange.resolvingConflict == true {
                            Text(exchange.conversationRequest).foregroundStyle(ink.quiet)
                        } else if let assignment = exchange.assignment, !task.solo {
                            AssignmentView(assignment: assignment, ink: ink)
                            ownerMessage(exchange.extraRequest, files: exchange.files.filter { !assignment.files.contains($0) })
                        } else {
                            ownerMessage(exchange.request, files: exchange.files, to: exchange.to)
                        }
                        if case .handoff = exchange.flow, let desk, task.handoff != nil,
                           index == task.chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }) {
                            HStack {
                                Text("Handoff").foregroundStyle(ink.quiet)
                                CopyMessage(text: desk.handoffSnapshot(task).chat[index].answer ?? "",
                                            label: "Copy Handoff", ink: ink)
                            }
                        } else if let answer = exchange.answer, !answer.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                MarkdownText(text: answer, ink: ink, runKey: "\(task.id) \(index)")
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                CopyMessage(text: answer, label: "Copy answer as Markdown", ink: ink)
                            }
                            if let assignment = exchange.assignment, task.solo {
                                AssignmentView(assignment: assignment, ink: ink)
                            }
                            if let desk, let draft = desk.skillDrafts[task.id]?[index] {
                                SkillReviewButton(desk: desk, node: task.id, index: index, draft: draft, ink: ink)
                            }
                        } else if exchange.answer == nil && !(task.answering && index == task.chat.count - 1 && desk?.agent(task.id) != nil) {
                            Text(task.answering && index == task.chat.count - 1 ? (desk?.researchStatus(task.id) ?? "Working…") : (desk?.queued(task.id) == true ? "Waiting to edit…" : "No answer yet")).font(.system(size: 14)).foregroundStyle(ink.quiet)
                        }
                    }
                    .padding(.bottom, 18)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("chat")) } action: { frames[index] = $0 }
                    .id(index)
                }
            }
            // Leave the expanded overlay scroller its own lane, including on hover.
            .padding(.trailing, 18)
        }
        .coordinateSpace(.named("chat"))
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .scrollIndicators(.automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
    }

    @ViewBuilder private func ownerMessage(_ text: String, files: [URL], to: [String] = []) -> some View {
        if !files.isEmpty {
            HStack(spacing: 0) {
                Spacer(minLength: 64)
                FileStrip(files: files, ink: ink).fixedSize(horizontal: true, vertical: false).frame(maxWidth: 420, alignment: .trailing)
            }
        }
        if !to.isEmpty {
            Text("To " + to.joined(separator: ", ")).font(.system(size: 11, weight: .medium)).foregroundStyle(ink.quiet)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        if !text.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                CopyMessage(text: text, label: "Copy request", ink: ink)
                OwnerMessage(text: text, ink: ink)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 30)
        }
    }

    private func submit() {
        if let desk, desk.agent(task.id) != nil {
            desk.askAgent(task.id,harnesses:harnesses)
            return
        }
        guard !task.answering, desk?.agentOccupied(task.id) != true, desk?.queued(task.id) != true else { return }
        let id = task.id
        guard task.hasDraft else { return }
        if task.readyToStart {
            task.appendToPendingRequest()
        } else if !task.ask(task.draft) { return }
        if id != TaskDesk.orchestratorID { desk?.startWorker(id, harnesses: harnesses) }
    }

    /// The reply field: one rounded plate with a round plus on the left that adds files, the
    /// words in the middle, and a round send button on the right that lights up once there is
    /// something to send. Only a short, wide plate puts files beside the text.
    private func field(_ layout: ReplyLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let key = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let agent = desk?.agent(task.id)
        let unavailable = agent != nil && agent?.available(harnesses) != true
        let queued = desk?.queued(task.id) == true
        let waiting = desk?.waitsForWriter(task) == true && !queued
        let contacted = desk?.agentOccupied(task.id) == true && !task.answering
        let orchestrating = agent?.rights.orchestration == true
        let busy = task.answering || contacted || (agent != nil && waiting) || agent?.queuedMessages?.isEmpty == false
        let enqueue = orchestrating && busy
        let ready = task.hasDraft && !unavailable && !queued && (!busy || orchestrating)
        let stops = !orchestrating && (task.answering || queued)
        let actionLabel = queued ? "Cancel queued task" : stops ? "Stop the answer" : enqueue ? "Add to queue" : "Send"
        let placeholder = agent?.service != nil ? "Describe a node, trigger or skill" :
            enqueue ? "Add to queue" : task.chat.isEmpty ? "Message" : task.flow?.isQuestion == true ? "Your answer" : "Reply"
        let files = FileStrip(files: task.attached, ink: ink, height: layout.tile) { file in
            task.attached.removeAll { $0 == file }
            typing = true
        }.frame(height: layout.tile)
        return VStack(alignment: .leading, spacing: layout.spacing) {
            if unavailable { Text("Model unavailable. Choose a model on the card.").font(.caption).foregroundStyle(ink.body).padding(5) }
            if contacted { Text("Replying to another agent…").font(.caption).foregroundStyle(ink.body).padding(5) }
            if waiting {
                Text(agent != nil && !orchestrating ? "Another worker is editing." : "Will start after the current edit.").font(.caption).foregroundStyle(ink.body).padding(5)
            }
            if !layout.inlineFiles && layout.hasFiles {
                files.padding(.horizontal, 6).padding(.top, layout.previewTop)
            }
            HStack(alignment: .bottom, spacing: layout.tight ? 6 : 8) {
                Button(action: choose) {
                    Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .controlStyle(CardButtonStyle(ink: ink))
                .help("Add files. You can also drop or paste them")
                .accessibilityLabel("Add files")
                if let desk, agent?.service != nil, let drafts = agent?.recoveredDrafts, !drafts.isEmpty {
                    Menu {
                        ForEach(drafts) { draft in
                            Button(draft.text.isEmpty ? draft.files.first?.lastPathComponent ?? "Files" : String(draft.text.prefix(48))) {
                                desk.restoreServiceDraft(draft.id)
                                typing = true
                            }
                        }
                    } label: {
                        Image(systemName: "tray.full").frame(width: 30, height: 30)
                    }
                    .menuStyle(.button).menuIndicator(.hidden).controlStyle(CardButtonStyle(ink: ink))
                    .disabled(desk.live.publishing)
                    .accessibilityLabel("Recovered drafts").help("Switch drafts without sending")
                }
                if layout.inlineFiles && layout.hasFiles { files.frame(width: layout.tile * 2.2) }
                MessageEditor(text: $task.draft, focused: $typing, height: $draftHeight,
                              label: "Reply", color: NSColor(ink.title), replyLimit: layout.editorLimit, send: submit,
                              attach: { task.attach($0) > 0 }, close: close)
                    .frame(height: layout.editorHeight)
                    .overlay(alignment: .topLeading) {
                        if task.draft.isEmpty {
                            Text(placeholder)
                                .lineLimit(1)
                                .font(.system(size: 14)).foregroundStyle(ink.quiet)
                                .frame(height: MessageEditor.replyLineHeight).allowsHitTesting(false)
                        }
                    }
                    .padding(.vertical, layout.editorInset)
                    .frame(minHeight: 30)
                    .help(enqueue ? "Return to queue · Shift-Return for a new line" : "Return to send · Shift-Return for a new line")
                if orchestrating && task.answering {
                    Button { desk?.stopChat(task.id) } label: {
                        Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                            .frame(width: 30, height: 30)
                    }
                    .controlStyle(ChoiceStyle(ink: ink.title))
                    .accessibilityLabel("Stop the answer and pause the queue")
                    .help("Stop the answer and pause the queue")
                }
                if !stops && (agent?.usesPaidModel == true || (!task.solo && TaskDesk.workerChoice(task.id, harnesses, harnesses.store)?.usesAPI == true)) {
                    Text(agent?.isConsilium == true ? "API ×\(agent?.paidCount ?? 0)" : "API").font(.caption.bold()).foregroundStyle(ink.body).frame(height:28)
                }
                Button {
                    if stops { desk?.stopChat(task.id) } else { submit() }
                } label: {
                    Image(systemName: stops ? "stop.fill" : "arrow.up").font(.system(size: stops ? 10 : 13, weight: .bold))
                        .foregroundStyle(ready || stops ? ink.surface.ground : ink.quiet)
                        .frame(width: 30, height: 30)
                        .background(ready || stops ? ink.title : ink.text(0.08), in: key)
                        .contentShape(key)
                }
                .controlStyle(ChatActionStyle(ink: ink), radius: 9)
                .disabled(!ready && !stops)
                .help(stops ? actionLabel : actionLabel + " (Return)")
                .accessibilityLabel(actionLabel)
            }
        }
        .padding(layout.padding)
        .fieldBorder(focused: typing, radius: 10, ink: ink.title, edge: ink.text(0.16))
        .background(ink.plate(), in: shape)
        .animation(reduced ? nil : .easeOut(duration: 0.14), value: ready)
        .animation(reduced ? nil : .easeOut(duration: 0.14), value: stops)
        // The caret and selection follow the card's ground, not the app's.
        .environment(\.colorScheme, ink.surface == .dark ? .dark : .light)
    }

    /// One line per request, oldest on top. The long, bright line follows the most visible
    /// exchange until the last one takes over at the bottom of the chat.
    private func rail(_ reader: ScrollViewProxy) -> some View {
        let shares = Self.shares(frames: task.chat.indices.map { frames[$0] }, viewport: viewport, resting: task.chat.indices.last)
        return VStack(alignment: .trailing, spacing: 0) {
            ForEach(task.marks, id: \.self) { index in
                let share = shares[index]
                Button {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.22)) { reader.scrollTo(index, anchor: .top) }
                } label: {
                    Capsule()
                    .fill(ink.text(0.34 + (ink.surface == .dark ? 0.63 : 0.56) * share))
                    .frame(width: 10 + 8 * share, height: 2)
                    .frame(width: 22, height: 9, alignment: .trailing)
                    .contentShape(Rectangle())
                }
                    .controlStyle(ChatActionStyle(ink: ink))
                    .help(task.chat[index].request.isEmpty ? "Files" : task.chat[index].request)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Request \(index + 1): \(task.chat[index].request)")
            }
        }
    }

    /// Each exchange's weight on the rail, 0 to 1. Before anything is measured, the exchange
    /// the view rests on has the full weight.
    static func shares(frames: [CGRect?], viewport: CGFloat, resting: Int?) -> [Double] {
        var shares = [Double](repeating: 0, count: frames.count)
        if viewport > 0, viewport.isFinite {
            for (index, frame) in frames.enumerated() {
                guard let frame, !frame.isNull, !frame.isInfinite, frame.minY.isFinite, frame.maxY.isFinite else { continue }
                shares[index] = Double(max(min(frame.maxY, viewport) - max(frame.minY, 0), 0))
            }
        }
        // Even a short request awaiting a reply should own the rail at the bottom.
        // Blend toward a full viewport for it over at most the last quarter of a screen.
        if let last = frames.indices.last, let frame = frames[last], shares[last] > 0 {
            let remaining = frame.maxY - viewport
            let transition = min(frame.height, viewport / 4)
            if remaining < transition {
                // Allow one point of rounding at the scroll limit.
                let visibleWeight = Double(max(0, remaining - 1) / max(1, transition - 1))
                for index in shares.indices { shares[index] *= visibleWeight }
                shares[last] += Double(viewport) * (1 - visibleWeight)
            }
        }
        if let most = shares.max(), most > 0 {
            // Squared, so a neighbor that only peeks in stays clearly short.
            shares = shares.map { ($0 / most) * ($0 / most) }
        }
        if shares.allSatisfy({ $0 == 0 }), let resting = resting ?? frames.indices.last, frames.indices.contains(resting) {
            shares[resting] = 1
        }
        return shares
    }
}

/// Keep the next three messages above the composer. The transcript and
/// a longer queue scroll independently, even while a row grows to fit an edit.
private struct QueuedMessages: View {
    let desk: TaskDesk
    let agent: WorkflowNode
    let messages: [WorkflowNode.QueuedMessage]
    let harnesses: Harnesses
    let ink: CardInk
    @Binding var typing: Bool
    @State private var editFocused = false
    @State private var editHeight: CGFloat = 24

    private var edit: QueuedMessageEdit? {
        desk.messageEdit?.agent == agent.id ? desk.messageEdit : nil
    }
    private var paused: Bool { desk.messageDelivery[agent.id]?.automatic != true }
    private var fieldHeight: CGFloat { min(max(24, editHeight), 100) }

    private var editFiles: [URL] {
        guard let edit else { return [] }
        return messages.first { $0.id == edit.message }?.files ?? []
    }
    private var attachmentHeight: CGFloat { editFiles.isEmpty ? 0 : 20 }

    var body: some View {
        let height = CGFloat(min(3, messages.count) * 32 - 4) + (edit == nil ? 0 : fieldHeight - 20 + attachmentHeight)
        VStack(spacing: 4) {
            if paused {
                HStack {
                    Text("Paused · \(messages.count)").foregroundStyle(ink.body)
                    Spacer()
                    Button { desk.resumeMessages(agent.id, harnesses: harnesses) } label: {
                        Label("Resume", systemImage: "play.fill").padding(.horizontal, 6).frame(height: 24)
                    }
                    .controlStyle(ChoiceStyle(ink: ink.title))
                    .disabled(!agent.rights.orchestration || agent.member?.available(harnesses) != true)
                    .accessibilityLabel("Resume queue")
                }
                .font(.system(size: 12, weight: .medium))
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            if let edit, edit.message == message.id {
                                editor(edit)
                            } else {
                                row(message, position: index + 1)
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: 28, maxHeight: min(height, 144))
                .onChange(of: edit?.message, initial: true) {
                    if let edit {
                        typing = false
                        editFocused = true
                        // Reveal only a clipped edge. A fully visible row stays under the pointer.
                        reader.scrollTo(edit.message)
                    }
                }
                .onChange(of: fieldHeight) {
                    if let edit { reader.scrollTo(edit.message) }
                }
                .onChange(of: messages.last?.id) { old, new in
                    if edit == nil, messages.count > 3, let new, messages.dropLast().last?.id == old {
                        reader.scrollTo(new, anchor: .bottom)
                    }
                }
            }
        }
        .foregroundStyle(ink.title)
        .environment(\.colorScheme, ink.surface == .dark ? .dark : .light)
        .onChange(of: typing) {
            // Moving back to the composer commits the edit. Switching windows does not.
            if typing, let edit { desk.finishMessageEdit(edit, save: true) }
        }
    }

    private func row(_ message: WorkflowNode.QueuedMessage, position: Int) -> some View {
        let label = ([message.text] + message.files.map(\.lastPathComponent))
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let sending = desk.messageDelivery[agent.id]?.immediate == message.id
        let style = ChoiceStyle(ink: ink.title, radius: 6)
        return HStack(spacing: 2) {
            Image(systemName: "clock").foregroundStyle(ink.quiet)
                .padding(.trailing, 5).accessibilityHidden(true)
            Text(label)
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .help(label)
            Group {
                if sending {
                    Text("Sending…")
                } else if messages.count > 3 {
                    Text("\(position) / \(messages.count)").monospacedDigit()
                } else if !paused {
                    Text("Queued")
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(ink.quiet)
            .fixedSize().padding(.horizontal, 6)
            Button {
                desk.sendMessageNow(message.id, from: agent.id, harnesses: harnesses)
            } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                        Text("Send now")
                    }
                    .padding(.horizontal, 7).fixedSize()
                    Image(systemName: "arrow.up").frame(width: 24)
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(height: 24)
                .background(ink.text(0.08), in: .rect(cornerRadius: 6))
            }
            .controlStyle(style, radius: 6)
            .disabled(!desk.canSendMessageNow(agent.id, harnesses: harnesses))
            .accessibilityLabel("Send now · " + label)
            .help("Send now · Interrupt the current answer and send this message")
            Button {
                editHeight = 24
                desk.beginMessageEdit(message.id, from: agent.id)
            } label: {
                Image(systemName: "pencil").frame(width: 24, height: 24)
            }
            .controlStyle(style, radius: 6)
            .disabled(sending)
            .accessibilityLabel("Edit queued message · " + label).help("Edit · " + label)
            Button { desk.removeMessage(message.id, from: agent.id) } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).frame(width: 24, height: 24)
            }
            .controlStyle(style, radius: 6)
            .accessibilityLabel("Remove from queue · " + label).help("Remove from queue")
        }
        .font(.system(size: 13))
        .padding(.leading, 9).padding(.trailing, 3).frame(height: 28)
    }

    private func editor(_ edit: QueuedMessageEdit) -> some View {
        @Bindable var draft = edit
        let files = editFiles.map(\.lastPathComponent)
        let empty = edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let removes = empty && files.isEmpty
        let action = removes ? "Remove from queue" : "Save edit"
        func finish(_ save: Bool) {
            guard desk.messageEdit === edit else { return }
            desk.finishMessageEdit(edit, save: save)
            typing = true
        }
        return HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                MessageEditor(text: $draft.text, focused: $editFocused, height: $editHeight,
                              label: "Edit queued message", color: NSColor(ink.title),
                              send: { finish(true) }, close: { finish(false) })
                    .frame(height: fieldHeight)
                    .overlay(alignment: .topLeading) {
                        if empty {
                            Text(removes ? "Return to remove from queue" : "Message (optional)")
                                .font(.system(size: 14)).foregroundStyle(removes ? ink.removed : ink.quiet)
                                .lineLimit(1).frame(height: 24).allowsHitTesting(false)
                        }
                    }
                    .help("Return to \(removes ? "remove" : "save") · Shift-Return for a new line · Esc to cancel")
                if let first = files.first {
                    Label(files.count == 1 ? first : "\(files.count) files · \(first)", systemImage: "paperclip")
                        .font(.system(size: 12)).foregroundStyle(ink.body)
                        .lineLimit(1).truncationMode(.middle).frame(height: attachmentHeight)
                        .help(files.joined(separator: "\n"))
                }
            }
            Button { finish(true) } label: {
                Image(systemName: removes ? "trash" : "checkmark")
                    .foregroundStyle(removes ? ink.removed : ink.title).frame(width: 24, height: 24)
            }
            .controlStyle(ChoiceStyle(ink: ink.title, radius: 6), radius: 6)
            .accessibilityLabel(action).help("\(action) (Return)")
            Button { finish(false) } label: {
                Image(systemName: "xmark").frame(width: 24, height: 24)
            }
            .controlStyle(ChoiceStyle(ink: ink.title, radius: 6), radius: 6)
            .accessibilityLabel("Cancel edit").help("Cancel edit (Esc)")
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.leading, 9).padding(.trailing, 4).padding(.vertical, 4)
        .fieldBorder(focused: editFocused, radius: 9, ink: ink.title)
        .background(ink.plate(), in: .rect(cornerRadius: 9))
    }
}

/// The same receipt in the two chats. Never render quotes as active Markdown.
struct AssignmentView: View {
    let assignment: WorkerAssignment
    let ink: CardInk
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("To worker").font(.system(size: 12, weight: .medium)).foregroundStyle(ink.quiet)
                Spacer()
                CopyMessage(text: assignment.task, label: "Copy assignment", ink: ink)
            }
            message(assignment.task)
            if let comment = assignment.comment {
                caption("Orchestrator comment")
                message(comment)
            }
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 11)
                    Text("Original messages · \(assignment.sources.count)")
                    if !assignment.files.isEmpty {
                        Image(systemName: "paperclip")
                        Text("\(assignment.files.count)")
                    }
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(ink.body)
                .padding(.horizontal, 6).frame(height: 28)
            }
            .controlStyle(ChoiceStyle(ink: ink.title))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                ForEach(assignment.sources.indices, id: \.self) { i in
                    let source = assignment.sources[i]
                    caption(source.owner ? "You" : "Orchestrator")
                    if !source.text.isEmpty { message(source.text) }
                    if !source.files.isEmpty { FileStrip(files: source.files, ink: ink, height: 56) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(ink.plate(), in: .rect(cornerRadius: 12))
    }

    private func caption(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(ink.quiet).padding(.top, 4)
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 14)).foregroundStyle(ink.title)
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

struct OwnerMessage: View {
    static let radius: CGFloat = 14
    let text: String
    let ink: CardInk
    var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        Text(verbatim: text)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .font(.system(size: 14))
            .foregroundStyle(ink.title)
            .lineSpacing(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ink.plate(hovered: hovered), in: shape)
            .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
            .accessibilityLabel("You asked: \(text)")
    }
}

/// Copy the source in one operation, even across separately rendered Markdown blocks.
struct CopyMessage: View {
    let text: String
    let label: String
    let ink: CardInk
    var pasteboard: NSPasteboard = .general
    @State private var copied = false

    var body: some View {
        Button {
            copied = MarkdownText.copy(text, to: pasteboard)
            if !copied { NSSound.beep() }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(copied ? ink.added : ink.quiet)
                .frame(width: 28, height: 28)
        }
        .controlStyle(ChoiceStyle(ink: ink.title))
        .disabled(text.isEmpty)
        .help(copied ? "Copied" : label)
        .accessibilityLabel(copied ? "Copied" : label)
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.4)); copied = false } catch {}
        }
    }
}

private struct SkillReviewButton: View {
    let desk: TaskDesk
    let node: String
    let index: Int
    let draft: SkillDraft
    let ink: CardInk
    @State private var reviewing = false

    var body: some View {
        let current = draft.isCurrent(in: desk.support.skills)
        Button { reviewing = true } label: {
            Label(current ? "Review skill" : "Skill changed", systemImage: "book.closed")
                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(height: 32)
        }
        .controlStyle(CardButtonStyle(ink: ink, active: reviewing), ink: ink.title)
        .disabled(!current || desk.live.publishing)
        .help(current ? "Review and save this skill" : SkillError.changed.localizedDescription)
        .sheet(isPresented: $reviewing) {
            SkillEditor(draft.item, library: desk.support.skills) { item in
                try desk.saveSkillDraft(item, from: node, at: index)
            }
        }
    }
}

private struct ChatActionStyle: ButtonStyle {
    let ink: CardInk
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        configuration.label
            .background(ink.text(hover && enabled ? 0.18 : 0), in: .rect(cornerRadius: 7))
            .opacity(pressed ? 0.6 : hover && enabled ? 0.82 : enabled ? 1 : 0.45)
            .pointerStyle(enabled ? .link : .default)
            .onHover { hover = $0 }
    }
}

/// The chat window over the board. It grows out of its task's card to the middle of the board;
/// the board dims behind it, and a click on the dimmed board leaves the chat with the draft kept.
struct TaskChatLayer: View {
    @Environment(\.nodeSurface) private var node
    @Bindable var desk: TaskDesk
    let area: CGSize
    var harnesses: Harnesses = .shared
    var limits: WeeklyLimits = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The window's place: centered, never larger than the board allows.
    static func frame(in area: CGSize) -> CGRect {
        guard area.width.isFinite, area.height.isFinite else { return .zero }
        let width = max(min(640, area.width - 48), 0), height = max(min(520, area.height - 48), 0)
        return CGRect(x: (area.width - width) / 2, y: (area.height - height) / 2, width: width, height: height)
    }

    var body: some View {
        let frame = Self.frame(in: area)

        ZStack(alignment: .topLeading) {
            if let id = desk.chat, let task = desk.chatBinding(id), frame.width > 0, frame.height > 0 {
                Color.black.opacity(0.14)
                    .contentShape(Rectangle())
                    .onTapGesture { desk.closeChat(reduceMotion: reduceMotion) }
                    .transition(.opacity)
                    .accessibilityHidden(true)
                // The window's ground grows out of the card first; what is on it appears once there is room.
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill((task.wrappedValue.surface ?? node).ground)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .transition(reduceMotion ? .opacity : .modifier(
                        active: Grow(from: desk.frames[id], whole: frame, progress: 0),
                        identity: Grow(from: nil, whole: frame, progress: 1)))
                    .id("ground \(id) \(desk.opening)")
                    .accessibilityHidden(true)
                TaskCard(task: task, chatOpen: true, harnesses: harnesses, limits: limits, openChat: {
                    desk.closeChat(reduceMotion: reduceMotion)
                })
                // A click on the window's own free space is not a click past it.
                .onTapGesture {}
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .transition(reduceMotion ? .opacity : .modifier(
                    active: Grow(from: desk.frames[id], whole: frame, late: true, progress: 0),
                    identity: Grow(from: nil, whole: frame, late: true, progress: 1)))
                .id("\(id) \(desk.opening)")
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .environment(desk.runs)
        .environment(desk)
        // A window on its way out no longer takes clicks: the board answers at once.
        .allowsHitTesting(desk.chat != nil)
    }

    /// Uncovers the window from its card's outline outward, in the board's coordinates. The
    /// content is laid out at full size from the first frame, so nothing reflows while it grows.
    struct Grow: ViewModifier, Animatable {
        var from: CGRect?
        var whole: CGRect
        /// Content waits for the second half of the growth; the ground shows from the start.
        var late = false
        var progress: Double

        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        /// The uncovered part of the board at this moment.
        var visible: CGRect {
            guard let from, !from.isEmpty, !from.isInfinite, !from.isNull else { return whole }
            let t = max(progress, 0)
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
            return CGRect(x: mix(from.minX, whole.minX), y: mix(from.minY, whole.minY),
                          width: max(mix(from.width, whole.width), 0), height: max(mix(from.height, whole.height), 0))
        }

        func body(content: Content) -> some View {
            let visible = visible, shown = min(max(progress, 0), 1)
            content
                .opacity(late ? min(max((shown - 0.45) / 0.4, 0), 1) : min(shown * 4, 1))
                .mask(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12 + 4 * shown, style: .continuous)
                        .frame(width: visible.width, height: visible.height)
                        .offset(x: visible.minX, y: visible.minY)
                }
                .shadow(color: .black.opacity(late ? 0 : 0.22 * shown), radius: 28, y: 12)
        }
    }
}

/// Keep the current stage visible when reading older messages.
struct AgentProgress: View {
    let label: String
    let started: Date?
    let ink: CardInk

    let orchestrator: AgentTurn?
    var compact = false

    @ViewBuilder var body: some View {
        if let orchestrator {
            TimelineView(.explicit([orchestrator.progressSince, orchestrator.progressSince.addingTimeInterval(15)])) { tick in
                row(orchestrator.status(label, at: tick.date))
            }
        } else {
            row(label)
        }
    }

    private func row(_ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 4 : 10) {
            Text(label)
                .font(.system(size: compact ? 12 : 13))
                .foregroundStyle(ink.body)
                .lineLimit(2)
                .help(label)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let started {
                Text(started, style: .timer)
                    .monospacedDigit()
                    .font(.caption)
                    .foregroundStyle(ink.quiet)
                    .fixedSize()
            }
        }
        .padding(.horizontal, compact ? 0 : 6)
        .accessibilityElement(children: .combine)
    }
}
