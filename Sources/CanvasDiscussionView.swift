import SwiftUI

struct DiscussionDrag {
    let board: UUID
    let start: CGPoint
    let cursor: CGPoint

    var translation: CGSize {
        CGSize(width: cursor.x - start.x, height: cursor.y - start.y)
    }
}

/// The discussion shares the canvas camera, but its selection tools, drag
/// preview and recipient composer stay at a readable size at every zoom.
struct CanvasDiscussionLayer: View {
    let store: CanvasStore
    let desk: TaskDesk
    let harnesses: Harnesses
    let spaces: [CanvasSpace]
    let camera: CanvasCamera
    let size: CGSize
    let layout: NodeLayout
    let tasks: CGRect
    let discussions: [UUID: DiscussionLayout]

    private struct Drop {
        let board: UUID
        let target: String
    }
    private struct Card: Identifiable {
        let id: String
        let frame: CGRect
    }
    @State private var drag: DiscussionDrag?
    private var held: UUID? { enabled ? drag?.board : nil }
    @State private var drop: Drop?
    @Namespace private var travel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    private var state: CanvasCollaboration { store.collaboration }

    private var cards: [Card] {
        let nodes = desk.nodes.compactMap { node in
            layout.rects[node.id].map { Card(id: node.id, frame: camera.screen($0)) }
        }
        let ids = desk.displayTasks.map(\.id) + [TaskDesk.slotID]
        return nodes + ids.enumerated().map {
            Card(id: $0.element, frame: camera.screen(ProjectBoard.card($0.offset, in: tasks)))
        }
    }

    private func target(at point: CGPoint, in cards: [Card]) -> Card? {
        // A task animating into Done still occupies a slot but cannot receive a board.
        cards.last { card in
            card.frame.contains(point) && !desk.departing.contains { $0.task.id == card.id }
        }
    }

    private func delta(_ translation: CGSize) -> CGSize {
        CGSize(width: translation.width / camera.zoom, height: translation.height / camera.zoom)
    }

    // Move one presentation copy. All the hosts keep their editor and scroll state.
    private func presented(offset: CGSize) -> [CanvasSpace] {
        guard let held, let index = spaces.firstIndex(where: { $0.id == held }) else { return spaces }
        var result = spaces
        var board = result.remove(at: index)
        let shift = delta(offset)
        board.origin.x += shift.width
        board.origin.y += shift.height
        result.append(board)
        return result
    }

    var body: some View {
        // A shared board stays attached to its recipient while hidden from the canvas.
        let boards = store.spaces.filter { $0.discussion != nil }
        let cards = boards.isEmpty ? [] : self.cards
        let recipient = drag.flatMap { target(at: $0.cursor, in: cards) }
        let compact = recipient == nil ? nil : held
        // The preview already moves visibleSpaces, including the side panel.
        let shown = presented(offset: .zero)
        ZStack(alignment: .topLeading) {
            CanvasScene(store: store, desk: desk, harnesses: harnesses, camera: camera, size: size,
                        spaces: shown,
                        moving: held, compact: compact, onDrag: track,
                        obstacles: [layout.bounds], enabled: enabled)
            ForEach(shown.filter { $0.discussion != nil && $0.id != compact }) { board in
                if let placement = discussions[board.id], let thread = board.discussion {
                    DiscussionResize(store: store, board: board, frame: camera.outline(board), zoom: camera.zoom)
                    DiscussionComposer(store: store, board: board, thread: thread, desk: desk, harnesses: harnesses,
                                       placement: placement)
                        .frame(width: placement.contentSize.width, height: placement.contentSize.height)
                        .scaleEffect(camera.zoom)
                        .position(x: placement.chat.midX, y: placement.chat.midY)
                }
            }
            if let id = state.selectionBoard, id != compact, state.menu, store.drawing == nil,
               state.marquee == nil, enabled, let index = shown.firstIndex(where: { $0.id == id }),
               !shown[index].collapsed {
                menu(shown[index], behind: shown.suffix(from: index + 1))
            }
            if let rect = state.marquee {
                Rectangle().fill(Color.accentColor.opacity(0.06))
                    .overlay { Rectangle().strokeBorder(Color.accentColor.opacity(0.8)) }
                    .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            }
            if !boards.isEmpty {
                ForEach(cards) { card in
                    let linked = boards.filter { board in
                        board.discussion?.versions.contains { $0.recipient == card.id } == true
                    }
                    if !linked.isEmpty {
                        BoardReceipts(store: store, recipient: card.id, boards: linked)
                            .position(x: card.frame.maxX - 12, y: card.frame.maxY - 12)
                    }
                }
            }
            transfer(over: recipient, cards: cards)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .onChange(of: held) { state.moving = held }
        .onDisappear {
            drag = nil
            state.moving = nil
            store.discussionPreview = nil
        }
        .onChange(of: enabled) {
            if !enabled {
                drag = nil
                drop = nil
                state.marquee = nil
                store.discussionPreview = nil
            }
        }
    }

    private func track(_ motion: DiscussionDrag?, final: Bool) {
        guard enabled, let motion, let current = store.space(motion.board) else {
            drag = nil
            store.discussionPreview = nil
            return
        }
        let recipient = target(at: motion.cursor, in: cards)
        let frame = camera.outline(current)
        let shift = delta(CGSize(
            width: max(72 - frame.maxX, min(motion.translation.width, size.width - 72 - frame.minX)),
            height: max(-frame.minY, min(motion.translation.height, size.height - 52 - frame.minY))))
        guard final else {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if drag == nil {
                    store.editing = nil
                    state.select([], on: nil)
                }
                drag = motion
                let origin = CGPoint(x: current.origin.x + shift.width, y: current.origin.y + shift.height)
                store.discussionPreview = recipient == nil ? (current.id, origin, current.discussionFrame) : nil
            }
            return
        }
        store.discussionPreview = nil
        if let recipient {
            withAnimation(reduced ? nil : .spring(duration: 0.34, bounce: 0.12)) {
                drag = nil
                drop = Drop(board: motion.board, target: recipient.id)
            }
        } else {
            drag = nil
            if shift != .zero {
                store.raise(current.id, block: nil)
                store.adjustBoard(current.id) {
                    $0.origin.x += shift.width
                    $0.origin.y += shift.height
                }
            }
        }
    }

    @ViewBuilder private func transfer(over recipient: Card?, cards: [Card]) -> some View {
        if let recipient, let held, let cursor = drag?.cursor, let board = store.space(held) {
            let frame = recipient.frame
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .background(Color.accentColor.opacity(0.09), in: .rect(cornerRadius: 14))
                .frame(width: frame.width + 6, height: frame.height + 6)
                .position(x: frame.midX, y: frame.midY).allowsHitTesting(false)
            BoardThumbnail(board: board).frame(width: 224)
                .matchedGeometryEffect(id: held, in: travel)
                .shadow(color: .black.opacity(0.20), radius: 12, y: 6)
                .rotationEffect(.degrees(reduced ? 0 : -3))
                .position(cursor).allowsHitTesting(false)
        } else if let drop, let board = store.space(drop.board),
                  let card = cards.first(where: { $0.id == drop.target }),
                  let target = store.recipient(card.id, desk: desk, harnesses: harnesses) {
            Color.clear.contentShape(Rectangle()).onTapGesture { self.drop = nil }
            RecipientComposer(board: board, target: target, travel: travel, send: { request in
                if store.share(board.id, to: target, request: request, desk: desk, harnesses: harnesses) {
                    withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { self.drop = nil }
                }
            }, close: { self.drop = nil })
            .frame(width: min(312, max(180, size.width - 16)))
            .position(x: max(164, min(size.width - 164, card.frame.midX)),
                      y: max(120, min(size.height - 120, card.frame.midY)))
            .transition(reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.86)))
        }
    }

    @ViewBuilder private func menu(_ board: CanvasSpace, behind front: ArraySlice<CanvasSpace>) -> some View {
        let rect = board.blocks.filter { state.selection.contains($0.id) }
            .reduce(CGRect.null) { $0.union(camera.screen(board.world($1.visibleFrame))) }
        let outline = camera.outline(board)
        let position = CGPoint(x: min(size.width - 88, max(88, rect.midX)),
                               y: rect.minY - outline.minY < 86 && outline.minY > 50
                                  ? outline.minY - 26 : max(20, rect.minY - 28))
        if !rect.isNull && rect.intersects(CGRect(origin: .zero, size: size)) &&
            !front.contains(where: { camera.contains(position, in: $0) }) {
            HStack(spacing: 0) {
                Button { state.menu = false; state.focusChat = board.id } label: {
                    Text("Ask")
                }.controlStyle(SupportStyle(bare: true))
                Button {
                    state.menu = false
                    store.draw(on: board.id)
                    store.tool = .arrow
                } label: { Label("Arrow", systemImage: "arrow.up.right") }
                .controlStyle(SupportStyle(bare: true))
            }
            .padding(4).discussionPanel(radius: 11)
            .position(position)
        }
    }
}

struct DiscussionHeader: View {
    let store: CanvasStore
    let board: CanvasSpace
    let width: CGFloat
    let move: (DragGesture.Value?, Bool) -> Void
    @GestureState private var pressed = false
    @State private var hovered = false
    @State private var rename = false
    @State private var attachments = false
    @State private var title = ""
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    private var busy: Bool { store.collaboration.busy[board.id] != nil }

    var body: some View {
        HStack(spacing: 3) {
            handle
            tools
            CanvasPageClose(label: "Close discussion") { store.closeDiscussion(board.id) }
        }
        .padding(.trailing, width >= 320 ? 10 : 2)
    }

    private var drawing: Bool { store.drawing == board.id }

    private func draw() {
        if drawing { store.drawing = nil }
        else { store.draw(on: board.id) }
    }

    private func tool(_ label: String, _ symbol: String, selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        let size: CGFloat = width < 320 ? 26 : 30
        return Button(action: action) {
            Group {
                if symbol == "textformat" { Text("T").font(.system(size: 17, weight: .semibold, design: .serif)) }
                else { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
            }
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .frame(width: size, height: 28)
            .background(Color.accentColor.opacity(selected ? 0.14 : 0), in: .rect(cornerRadius: 7))
        }
        .controlStyle(ChoiceStyle(radius: 7), radius: 7)
        .help(label).accessibilityLabel(label)
    }

    private var tools: some View {
        // Even a fully zoomed-out board has room for all four tools. Collapse
        // the group only when the header is clipped by the window's edge.
        let clipped = width < 210
        return HStack(spacing: 1) {
            if !clipped {
                tool("Write text", "textformat", selected: store.pendingText?.board == board.id) {
                    store.beginBoardText(on: board.id)
                }
                tool(drawing ? "Finish drawing" : "Draw", "pencil", selected: drawing, action: draw)
            }
            tool(clipped ? "Board tools" : "Attach", clipped ? "plus" : "paperclip", selected: attachments) {
                attachments = true
            }
            .popover(isPresented: $attachments, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    if clipped {
                        command("Write text", "textformat") { store.beginBoardText(on: board.id) }
                        command(drawing ? "Finish drawing" : "Draw", "pencil", action: draw)
                    }
                    command("File…", "doc") { store.chooseDiscussionFiles(on: board.id, images: false) }
                    command("Image…", "photo") { store.chooseDiscussionFiles(on: board.id, images: true) }
                    command("Paste link", "link") {
                        let paste = NSPasteboard.general
                        store.pinDiscussionLink(paste.string(forType: .URL) ?? paste.string(forType: .string) ?? "", on: board.id)
                    }
                    if clipped {
                        command("Add animation", "play.rectangle") { store.addBoardAnimation(on: board.id) }
                    }
                }
                .padding(6).frame(width: 177)
            }
            if !clipped {
                tool("Add animation", "play.rectangle") { store.addBoardAnimation(on: board.id) }
            }
        }
        .padding(2)
        .background(.primary.opacity(0.055), in: .rect(cornerRadius: 9))
        .fixedSize()
    }

    private func command(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            attachments = false
            action()
        } label: {
            Label(label, systemImage: symbol)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .padding(.horizontal, 8)
        }
        .controlStyle(ChoiceStyle())
    }

    private var handle: some View {
        HStack(spacing: 8) {
            Text(verbatim: board.title)
                .font(.system(size: 15, weight: .semibold)).lineLimit(2)
                .foregroundStyle(enabled && (hovered || pressed) ? Color.accentColor : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if busy {
                HStack(spacing: 6) {
                    DiscussionProgressRing().frame(width: 14, height: 14)
                    if width >= 470 {
                        Text("Working…").font(.system(size: 12, weight: .medium))
                    }
                }
                .fixedSize()
                .foregroundStyle(ReplyRoll.ink(scheme))
                .padding(6)
                .background(.indigo.opacity(0.1), in: Capsule())
            }
        }
            .opacity(!enabled ? 0.5 : pressed ? 0.6 : 1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.primary.opacity(!enabled ? 0 : pressed ? 0.16 : hovered ? 0.075 : 0),
                        in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle()).onHover { hovered = $0 }
            .pointerStyle(enabled ? (pressed ? .grabActive : .grabIdle) : nil)
            .focusable().neutralFocus()
            .accessibilityLabel("Move " + board.title)
            .accessibilityValue(busy ? "Working" : "")
            .gesture(DragGesture(minimumDistance: 4)
                .updating($pressed) { _, down, _ in down = true }
                .onChanged { move($0, false) }
                .onEnded { move($0, true) })
            .onChange(of: pressed) { if !pressed { move(nil, false) } }
            .onMoveCommand { direction in
                store.adjustBoard(board.id) {
                    switch direction {
                    case .left: $0.origin.x -= 8
                    case .right: $0.origin.x += 8
                    case .up: $0.origin.y -= 8
                    case .down: $0.origin.y += 8
                    @unknown default: break
                    }
                }
            }
            .contextMenu {
                Button("Write text") { store.beginBoardText(on: board.id) }
                Button("Add Image") { store.chooseDiscussionFiles(on: board.id, images: true) }
                Button(drawing ? "Finish drawing" : "Draw", action: draw)
                Divider()
                Button("Rename…") { title = board.title; rename = true }
                if board.discussion?.versions.isEmpty == true {
                    Button("Remove Board", role: .destructive) { store.remove(board.id) }
                }
            }
            .alert("Rename", isPresented: $rename) {
                TextField("Title", text: $title)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { store.change(board.id) { $0.title = name } }
                }
            }
    }
}

private extension View {
    func discussionPanel(radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color.paper(1), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.18)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
    }
}


private struct DiscussionFiles: View {
    let files: [URL]
    var remove: ((URL) -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !files.isEmpty {
            FileStrip(files: files, ink: CardInk(surface: scheme == .light ? .light : .dark),
                      height: 44, remove: remove)
                .frame(height: 46)
        }
    }
}

/// A condensed answer gets the first vertical gesture, even if it fits on one line.
/// Only claim scroll events. Text selection, note actions and ⌘-zoom stay native.
enum DiscussionHistoryInput: NSViewRepresentable {
    case history((Int) -> Void)
    case expand(() -> Void)

    final class Surface: NSView {
        var input: DiscussionHistoryInput?
        private var swipe = GallerySwipe()

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .scrollWheel,
                  !event.modifierFlags.contains(.command) else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            guard case .history(let move) = input else {
                if case .expand(let expand) = input, event.momentumPhase.isEmpty,
                   abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) { expand() }
                return
            }
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 32
            let up: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
            let step = swipe.step(x: -up * event.scrollingDeltaY * unit, y: event.scrollingDeltaX * unit,
                                  time: event.timestamp, began: event.phase.contains(.began),
                                  momentum: !event.momentumPhase.isEmpty)
            if step != 0 { move(step) }
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.input = self }
}

/// The Antigravity app icon identifies the connection. In the compact picker
/// the four-point mark identifies the Gemini model family instead.
private struct GeminiMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width, rect.height) / 2
        for corner in [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)] {
            let angle = atan2(rect.midY - corner.y, rect.midX - corner.x)
            path.addArc(center: corner, radius: radius, startAngle: .radians(angle + .pi/4),
                        endAngle: .radians(angle - .pi/4), clockwise: true)
        }
        path.closeSubpath()
        return path
    }
}

struct DiscussionModel: View {
    let harnesses: Harnesses
    let selected: SupportMember?
    let member: SupportMember?
    let pick: (SupportMember) -> Void
    @State private var open = false

    // The catalog groups reasoning levels. Older choices may still contain
    // the complete provider ID, including its level. Never shorten the ID we send.
    static func geminiFamily(_ member: SupportMember) -> String? {
        guard member.kind == .antigravity, member.model.hasPrefix("gemini-") else { return nil }
        var parts = member.model.dropFirst("gemini-".count).split(separator: "-")[...]
        if parts.first == "4" { parts = parts.dropFirst() }
        if let level = parts.last, ["low", "medium", "high", "xhigh"].contains(level) { parts = parts.dropLast() }
        guard parts.count == 1, let family = parts.first,
              ["carbon", "hydrogen", "neon", "argon", "helium"].contains(family) else { return nil }
        return family.capitalized
    }

    var body: some View {
        let current = selected ?? member
        let family = current.flatMap(Self.geminiFamily)
        let name = current?.name ?? "Choose model"
        let effort = current?.effort ?? ""
        let detail = family == nil || effort.isEmpty ? name : "\(name) (\(effort.capitalized))"
        Button { open = true } label: {
            HStack(spacing: 5) {
                if member == nil { Image(systemName: "exclamationmark.circle") }
                else if family != nil {
                    GeminiMark()
                        .fill(AngularGradient(colors: [.blue, .blue, .green, .yellow, .red, .blue, .blue],
                                              center: .center))
                        .frame(width: 16, height: 16).accessibilityHidden(true)
                } else if let member { HarnessLogo(kind: member.kind, size: 15) }
                Text(verbatim: family ?? name).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.system(size: 12, weight: .medium)).frame(height: 26)
        }
        .controlStyle(SupportStyle(selected: open, bare: true))
        .accessibilityLabel("Board model").accessibilityValue(detail)
        .help(member == nil ? "Select an available model" : detail)
        .popover(isPresented: $open) {
            SupportPicker(harnesses: harnesses, selected: Set([current?.id].compactMap { $0 }),
                          initialAPI: current?.paid == true) { kind, model in
                pick(SupportMember(kind, model))
                open = false
            }
            .onExitCommand { open = false }
            .environment(\.colorScheme, .dark).presentationBackground(Color(white: 0.13))
        }
        .onAppear { harnesses.refreshStale() }
    }
}

struct DiscussionSend: View {
    let paid: Bool
    let ready: Bool
    let send: () -> Void
    var body: some View {
        Button(action: send) {
            if paid { Text("Send · API").frame(height: 28) }
            else { Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 14, height: 28) }
        }
        .controlStyle(SupportStyle(strong: true), outset: 2)
        .fixedSize().accessibilityLabel(paid ? "Send · API" : "Send").disabled(!ready)
    }
}

/// The first question and follow-ups share a surface and a fixed action row.
/// The initial editor also accepts pasted images for the new board.
struct DiscussionInput<Content: View, Action: View>: View {
    let harnesses: Harnesses
    let selected: SupportMember?
    let member: SupportMember?
    let focused: Bool
    let pick: (SupportMember) -> Void
    let attach: ([URL]) -> Bool
    @ViewBuilder let content: Content
    @ViewBuilder let action: Action
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            content
            HStack(spacing: 4) {
                DiscussionModel(harnesses: harnesses, selected: selected, member: member, pick: pick)
                Spacer(minLength: 1)
                action
            }
        }
        .padding(10)
        .fieldBorder(focused: focused || targeted, radius: 16)
        .background(Color.paper(1), in: .rect(cornerRadius: 16, style: .continuous))
        .dropDestination(for: URL.self) { urls, _ in attach(urls) } isTargeted: { targeted = $0 }
    }
}

private struct DiscussionProgressRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var spinning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onChange(of: reduced, initial: true) { spinning = !reduced }
            .animation(reduced ? nil : .linear(duration: 1.4).repeatForever(autoreverses: false), value: spinning)
    }
}

private struct DiscussionStop: View {
    let stop: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: stop) {
            Image(systemName: "stop.fill").font(.system(size: 10))
                .frame(width: 14, height: 28)
                .overlay {
                    if !reduced {
                        DiscussionProgressRing().frame(width: 20, height: 20)
                    }
                }
        }
        .controlStyle(SupportStyle(strong: true), outset: 2)
        .help("Stop").accessibilityLabel("Stop")
    }
}

struct DiscussionComposer: View {
    let store: CanvasStore
    let board: CanvasSpace
    let thread: CanvasDiscussion
    let desk: TaskDesk
    let harnesses: Harnesses
    let placement: DiscussionLayout
    @State private var focused = false
    @State private var earlier = 0
    @State private var overQuestion = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func attach(_ files: [URL]) -> Bool {
        guard files.contains(where: { $0.isFileURL && !$0.hasDirectoryPath }) else { return false }
        store.updateDiscussion(board.id) { $0.attach(files) }
        return true
    }
    @State private var height: CGFloat = 34
    @State private var exchangeHeight: CGFloat = 96
    @State private var inputHeight: CGFloat = 87
    private let inputGap: CGFloat = 12
    private var state: CanvasCollaboration { store.collaboration }
    private var exchangeLimit: CGFloat { max(0, placement.maximumHeight - inputHeight - inputGap) }
    private var overflow: Bool { exchangeHeight > exchangeLimit }

    private func move(_ step: Int) {
        let offset = earlier + step
        guard thread.messages.indices.contains(offset) else { return }
        withAnimation(reduced ? nil : .easeOut(duration: 0.16)) {
            earlier = offset
        }
    }

    @ViewBuilder private func historyInput() -> some View {
        if thread.messages.count > 1 && !overflow {
            DiscussionHistoryInput.history(move)
        }
    }

    private func exchange(_ turn: BoardTask.Exchange, busy: Bool) -> some View {
        let index = thread.messages.count - 1 - earlier
        let hasHistory = thread.messages.count > 1
        let answer = turn.answer ?? "Interrupted"
        let failed = turn.agentFailed == true
        // Older transcripts store the entire reply in the exchange itself.
        let message = failed ? String(answer.prefix(while: { !$0.isNewline })) : answer
        // A board reply already has a place for its details. Present its
        // conclusion first and keep the original available in the same lane.
        let reply = DiscussionReply.summary(message, onBoard: thread.originals?[index] != nil)
        let original = thread.originals?[index] ?? (answer != reply ? answer : nil)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                OwnerMessage(text: turn.request, ink: CardInk(surface: scheme == .light ? .light : .dark),
                             hovered: enabled && hasHistory && overQuestion)
                    .lineLimit(3).help(turn.request)
                    .contentShape(.rect(cornerRadius: OwnerMessage.radius, style: .continuous))
                    .onHover { overQuestion = $0 }
                    .focusable(hasHistory).controlFocus(radius: OwnerMessage.radius)
                    .onMoveCommand { direction in
                        if direction == .up { move(1) }
                        if direction == .down { move(-1) }
                    }
                    .contextMenu {
                        if index > 0 { Button("Previous question") { move(1) } }
                        if earlier > 0 { Button("Next question") { move(-1) } }
                        if earlier > 1 { Button("Back to latest") { move(-earlier) } }
                    }
                    .accessibilityAdjustableAction { direction in move(direction == .increment ? 1 : -1) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if !busy, earlier == 0, original == nil, !failed, let answer = turn.answer, !answer.isEmpty {
                    Button {
                        store.insert(CanvasBlock(title: "Note", frame: CGRect(x: 0, y: 0, width: 360, height: 190),
                                                 text: answer), into: board.id)
                    } label: { Image(systemName: "plus").frame(width: 14, height: 28) }
                    .controlStyle(SupportStyle(bare: true))
                    .help("Add note").accessibilityLabel("Add note")
                    .padding(.top, 3)
                }
            }
            .padding(.leading, min(64, max(16, placement.contentSize.width - 280)))
            .overlay { historyInput() }
            .padding(.trailing, 10)
            DiscussionFiles(files: turn.files).padding(.horizontal, 16)
            if !busy {
                let attachments: CGFloat = (turn.files.isEmpty ? 0 : 56) + (thread.draftFiles == nil ? 0 : 51)
                let available = max(48, (state.camera?.viewport?.height ?? 640) - 370 - attachments)
                DiscussionAnswer(summary: reply, original: original, available: available,
                                 placement: placement, history: hasHistory && !overflow ? move : nil)
                    .id(index)
            }
        }
        .padding(.top, 13)
    }

    private func selectionTitle(_ blocks: [CanvasBlock]) -> String {
        func title(_ block: CanvasBlock) -> String {
            block.title.isEmpty ? String(block.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(36)) : block.title
        }
        guard blocks.count == 1, let block = blocks.first, let row = state.selectedRow else {
            return blocks.map(title).joined(separator: " · ")
        }
        let label: String
        switch block.discussionLayout {
        case "steps": label = "Step"
        case "demo": label = "Variant"
        case "animation": label = "Frame"
        default: label = "Row"
        }
        return "\(label) \(row) · \(title(block))"
    }

    var body: some View {
        let busy = state.busy[board.id] != nil
        let member = CanvasStore.discussionMember(harnesses, selected: thread.member)
        let selected = board.blocks.filter { state.selectionBoard == board.id && state.selection.contains($0.id) }
        let ready = member != nil && !busy && (thread.draftFiles?.isEmpty == false ||
            !thread.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let input = Binding(get: { store.space(board.id)?.discussion?.draft ?? "" },
                            set: { value in store.updateDiscussion(board.id, draft: true) { $0.draft = value } })
        // Keep the action row and the same editor in view when the window
        // shrinks. Only the exchange scrolls, leaving draft selection intact.
        let showSelection = !selected.isEmpty && store.drawing == nil
        let extras: CGFloat = (showSelection ? 32 : 0) + (thread.draftFiles?.isEmpty == false ? 51 : 0)
        let editorLimit = min(116, max(34, placement.maximumHeight - 144 - extras))
        VStack(alignment: .leading, spacing: inputGap) {
            if let turn = thread.messages.dropLast(earlier).last {
                ScrollView {
                    exchange(turn, busy: earlier == 0 && busy)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { exchangeHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
                .frame(height: min(exchangeHeight, exchangeLimit))
            }
            DiscussionInput(harnesses: harnesses, selected: thread.member, member: member, focused: focused,
                            pick: { chosen in store.updateDiscussion(board.id) { $0.member = chosen } },
                            attach: attach) {
                if showSelection {
                    Button { state.select([], on: nil) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "scope")
                            Text(verbatim: selectionTitle(selected)).lineLimit(1)
                            Image(systemName: "xmark").font(.caption2)
                        }
                    }.controlStyle(SupportStyle()).help("Clear selection")
                }
                DiscussionFiles(files: thread.draftFiles ?? []) { file in
                    store.updateDiscussion(board.id) { thread in
                        thread.draftFiles?.removeAll { $0 == file }
                        if thread.draftFiles?.isEmpty == true { thread.draftFiles = nil }
                    }
                }
                let placeholder = selected.isEmpty ? BoardDraft.placeholder : "Ask about selection…"
                MessageEditor(text: input, focused: $focused, height: $height, label: placeholder,
                              field: .init(placeholder: placeholder, minHeight: 34, maxHeight: editorLimit),
                              send: { if ready && member?.paid == false { store.ask(board.id, desk: desk, harnesses: harnesses) } },
                              attach: attach,
                              close: {
                                  state.select([], on: nil)
                                  focused = false
                                  NSApp.keyWindow?.makeFirstResponder(nil)
                              })
                    .frame(height: min(editorLimit, max(34, height)))
            } action: {
                if busy {
                    DiscussionStop { store.stopDiscussion(board.id) }
                } else {
                    DiscussionSend(paid: member?.paid == true, ready: ready) {
                        store.ask(board.id, desk: desk, harnesses: harnesses, confirmed: member)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { inputHeight = $0 }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
            if height >= 46, height != state.composerHeights[board.id] { state.composerHeights[board.id] = height }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: thread.messages.count) { earlier = 0 }
        .onChange(of: focused) { if focused { state.activeChat = board.id } }
        .onChange(of: state.focusChat, initial: true) {
            guard state.focusChat == board.id else { return }
            state.focusChat = nil
            focused = true
        }
    }
}

private struct DiscussionField: View {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let paid: [String]
    let ready: Bool
    let send: () -> Void
    let close: () -> Void
    var maxHeight: CGFloat = 68
    @State private var height: CGFloat = 34

    var body: some View {
        let inset: CGFloat = 6
        HStack(alignment: .bottom, spacing: 0) {
            MessageEditor(text: $text, focused: $focused, height: $height, label: placeholder,
                          field: .init(placeholder: placeholder, minHeight: 34, maxHeight: maxHeight),
                          send: { if ready && paid.isEmpty { send() } }, close: close)
                .frame(height: min(maxHeight, max(34, height)))
            Button(action: send) {
                if paid.isEmpty {
                    Image(systemName: "arrow.up").frame(width: 12, height: 28)
                } else { Text("Send · API") }
            }
            .controlStyle(SupportStyle(strong: true), outset: 3)
            .fixedSize().padding(.bottom, 3)
            .help(paid.isEmpty ? "Send" : paid.joined(separator: " + "))
            .accessibilityLabel("Send")
            .disabled(!ready)
        }
        .padding([.vertical, .trailing], inset)
        .background(Color.paper(1), in: .rect(cornerRadius: 11))
        .fieldBorder(focused: focused, radius: 11)
    }
}

private struct BoardThumbnail: View {
    let board: CanvasSpace

    var body: some View {
        HStack(spacing: 9) {
            Canvas { context, size in
                let area = board.blocks.reduce(CGRect.null) { $0.union($1.visibleFrame) }
                guard !area.isNull else { return }
                let scale = min(size.width / area.width, size.height / area.height)
                context.translateBy(x: size.width / 2 - area.midX * scale, y: size.height / 2 - area.midY * scale)
                context.scaleBy(x: scale, y: scale)
                for block in board.blocks {
                    let shape = Path(roundedRect: block.visibleFrame, cornerRadius: 2 / scale)
                    context.fill(shape, with: .color(.primary.opacity(0.85)))
                    let line = CGRect(x: block.frame.minX + 30, y: block.frame.minY + 40,
                                      width: max(0, block.frame.width - 80), height: 24)
                    context.fill(Path(line), with: .color(.accentColor))
                }
            }
            .frame(width: 60, height: 22).padding(4)
            .background(.background, in: .rect(cornerRadius: 6))
            Text(verbatim: board.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6).background(.primary.opacity(0.08), in: .rect(cornerRadius: 9))
        .background(Color.paper(1), in: .rect(cornerRadius: 9))
    }
}

private struct RecipientComposer: View {
    let board: CanvasSpace
    let target: CanvasStore.Recipient
    let travel: Namespace.ID
    let send: (String) -> Void
    let close: () -> Void
    @State private var text = ""
    @State private var focused = true

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(verbatim: target.name).font(.headline).lineLimit(1)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .controlStyle(SupportStyle(bare: true)).accessibilityLabel("Cancel")
            }
            BoardThumbnail(board: board).matchedGeometryEffect(id: board.id, in: travel)
            if let issue = target.issue { Text(verbatim: issue).font(.caption).foregroundStyle(.secondary) }
            DiscussionField(text: $text, focused: $focused, placeholder: "Add a request…", paid: target.paid,
                            ready: target.issue == nil, send: { send(text) }, close: close)
        }.padding(12).discussionPanel()
    }
}

private struct BoardReceipts: View {
    let store: CanvasStore
    let recipient: String
    let boards: [CanvasSpace]
    @State private var open = false
    @State private var selected: UUID?
    @State private var live = false

    private var versions: [CanvasDiscussion.Version] {
        let all: [CanvasDiscussion.Version] = boards.flatMap { $0.discussion?.versions ?? [] }
        return all.filter { $0.recipient == recipient }.sorted { $0.date > $1.date }
    }

    var body: some View {
        Button { open = true } label: {
            Image(systemName: "paperclip").frame(width: 12, height: 22)
        }
        .controlStyle(SupportStyle(bare: true))
        .background(Color.paper(1), in: .rect(cornerRadius: 8))
        .help("Attached boards").accessibilityLabel("Attached boards")
        .popover(isPresented: $open) {
            let versions = self.versions
            if let version = versions.first(where: { $0.id == selected }) ?? versions.first,
               let current = boards.first(where: { $0.discussion?.versions.contains { $0.id == version.id } == true }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if versions.count > 1 {
                            Menu {
                                ForEach(versions) { item in
                                    Button(item.title + " · " + item.date.formatted()) { selected = item.id }
                                }
                            } label: { Text(version.date.formatted()) }
                            .menuStyle(.button).controlStyle(SupportStyle())
                        } else { Text(version.date.formatted()).foregroundStyle(.secondary) }
                        Spacer()
                        Picker("Version", selection: $live) {
                            Text("As sent").tag(false)
                            Text("Live").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        Button("Open") { open = false; store.openDiscussion(current.id) }.controlStyle(SupportStyle())
                    }.padding(.horizontal, 12)
                    if !version.request.isEmpty {
                        Text(verbatim: version.request).lineLimit(2).padding(.horizontal, 12)
                    }
                    if let reply = version.reply {
                        ScrollView { Text(verbatim: reply).textSelection(.enabled) }
                            .frame(maxHeight: 112).padding(.horizontal, 12)
                    } else if store.collaboration.reviewing.contains(recipient) {
                        Text("Thinking…").foregroundStyle(.secondary).padding(.horizontal, 12)
                    }
                    let frozen = CanvasSpace(id: version.id, title: version.title, blocks: version.blocks, marks: version.marks)
                    DoneBoards(store: store, boards: [live ?
                        CanvasSpace(id: current.id, title: current.title, blocks: current.blocks, marks: current.marks) : frozen],
                               history: AnyView(EmptyView()))
                }
                .padding(.vertical, 12).frame(width: 640, height: 422)
            }
        }
    }
}
