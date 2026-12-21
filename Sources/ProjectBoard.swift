import QuartzCore
import SwiftUI

/// One clock for the AppKit hosts, SwiftUI wires, grid and workflow.
@MainActor @Observable
final class HandoffMotion {
    @ObservationIgnored weak var surface: NSView?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var firstFrame: TimeInterval?
    @ObservationIgnored private(set) var advance: ((TimeInterval) -> Void)?
    @ObservationIgnored private var hide: (() -> Void)?
    @ObservationIgnored private(set) var destination: UUID?
    private(set) var camera: CanvasCamera?

    func stop() {
        link?.invalidate()
        link = nil
        firstFrame = nil
        advance = nil
        hide?()
        hide = nil
        destination = nil
        camera = nil
    }

    func finish() { advance?(.infinity) }

    @objc private func tick(_ link: CADisplayLink) {
        guard link === self.link else { return }
        // Mounting a report can decode its first image. Count the animation
        // from the first display frame, not the time spent opening the report.
        let start = firstFrame ?? link.targetTimestamp
        firstFrame = start
        advance?(max(0, link.targetTimestamp - start))
    }

    private func play(reduced: Bool, _ frame: @escaping (TimeInterval) -> Void) {
        guard !reduced, let surface, let window = surface.window, window.isVisible,
              window.alphaValue > 0, window.occlusionState.contains(.visible) else {
            frame(.infinity)
            return
        }
        advance = frame
        frame(0)
        guard advance != nil else { return }
        let timer = surface.displayLink(target: self, selector: #selector(tick(_:)))
        link = timer
        timer.add(to: .main, forMode: .common)
    }

    func close(_ board: CanvasSpace, in store: CanvasStore, from: CanvasCamera, to target: CanvasCamera,
               reduced: Bool, finish: @escaping (CanvasCamera) -> Void) {
        stop()
        // A pan, zoom or new envelope can discard this presentation immediately.
        // Completing the fade must never close a page the owner just reopened.
        store.closingBoard = board.id
        hide = { store.closingBoard = nil }
        let offset = from.entrance.flatMap { $0.id == board.id ? $0.offset : nil } ?? .zero
        let fade = 0.18
        let travel = from.pan == target.pan && from.zoom == target.zoom ? 0.0 : 0.32
        play(reduced: reduced) { [weak self] elapsed in
            guard let self else { return }
            if elapsed >= fade + travel {
                self.stop()
                finish(target)
            } else if elapsed < fade {
                var frame = from
                frame.flight = nil
                frame.layoutZoom = from.layoutZoom ?? from.zoom
                let t = CGFloat(elapsed / fade)
                let opacity = from.opacity(for: board.id) * (1 - t * t * (3 - 2 * t))
                frame.entrance = (board.id, offset, opacity)
                self.camera = frame
            } else {
                self.hide?()
                self.hide = nil
                let t = CGFloat((elapsed - fade) / travel)
                let step = t * t * (3 - 2 * t)
                self.camera = from.interpolated(to: target, by: step)
            }
        }
    }

    func flyBack(_ board: CanvasSpace, from: CanvasCamera, in size: CGSize, reduced: Bool,
                 taskCard: @escaping () -> CGRect?, finish: @escaping (CanvasCamera) -> Void) {
        stop()
        guard let card = taskCard() else { finish(from); return }
        // A click can interrupt the entrance while the report is still offset.
        // Keep its displayed origin as the common starting point for the wire and the hosts.
        let board = from.displayed(board)
        let bounds = board.bounds
        let start = from.outline(board)
        let opacity = from.opacity(for: board.id)
        // Shrink around the visible part of a wide or tall report. Its actual
        // centre can be several screens away from the button the owner clicked.
        let visible = start.intersection(CGRect(origin: .zero, size: size))
        let anchor = visible.isNull ? start : visible
        var center = CGPoint(x: anchor.midX, y: anchor.midY)
        let initial = from.screen(card)
        let distance = hypot(initial.midX - center.x, initial.midY - center.y)
        let screens = Double(distance / max(1, hypot(size.width, size.height)))
        let travel = min(0.82, 0.34 + 0.27 * sqrt(screens))
        let fade = 0.16
        var previous: CGFloat = 0
        func eased(_ progress: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, progress)))
            return t * t * (3 - 2 * t)
        }
        play(reduced: reduced) { [weak self] elapsed in
            guard let self else { return }
            // A neighbouring task can leave for Done while this one is in flight.
            guard let card = taskCard() else {
                let last = self.camera ?? from
                self.stop()
                finish(last)
                return
            }
            let target = from.revealing(card, in: size)
            if elapsed >= travel + fade {
                self.stop()
                finish(target)
                return
            }
            let move = eased(elapsed / travel)
            let dissolve = eased((elapsed - travel) / fade)
            let step = move >= 1 ? 1 : (move - previous) / max(1 - previous, .ulpOfOne)
            previous = move
            var frame = (self.camera ?? from).interpolated(to: target, by: step)
            frame.layoutZoom = from.layoutZoom ?? from.zoom
            // Travel in screen coordinates so the camera never sweeps a distant
            // report out of view. Finish fitting inside the card before fading.
            let end = target.screen(card)
            center.x += (end.midX - center.x) * step
            center.y += (end.midY - center.y) * step
            let remaining = (1 - move) * (1 - move)
            let lift = min(48, anchor.midY * 0.5, distance * 0.09)
            let x = center.x + (start.midX - anchor.midX) * remaining
            let y = center.y + (start.midY - anchor.midY) * remaining - 4 * lift * move * (1 - move)
            let fit = min(end.width / bounds.width, end.height / bounds.height) * 0.52
            let zoom = fit * (1 - 0.5 * dissolve) + (from.zoom - fit) * remaining
            let pan = CGSize(width: x - bounds.midX * zoom, height: y - bounds.midY * zoom)
            frame.flight = (board, pan, zoom, opacity * (1 - dissolve), opacity * remaining)
            self.camera = frame
        }
    }

    func start(_ board: CanvasSpace, in store: CanvasStore, size: CGSize, from: CanvasCamera,
               entering: Bool, reduced: Bool, finish: @escaping (CanvasCamera) -> Void) {
        stop()
        let id = board.id
        let target = CanvasCamera.handoff(board.bounds, in: size)
        guard !store.manipulatingContent,
              entering || target.pan != from.pan || target.zoom != from.zoom else {
            finish(target)
            return
        }

        destination = id
        let initial = from.screen(board.bounds)
        let final = target.screen(board.bounds)
        // A new report may be several screens away. Let its near edge appear
        // first, then release the offset continuously as the camera catches up.
        func inset(_ start: CGFloat, _ length: CGFloat, _ viewport: CGFloat) -> CGFloat {
            let visible = min(180, length * 0.6, viewport * 0.28)
            return min(viewport - visible, max(visible - length, start)) - start
        }
        let reversing = from.entrance.flatMap { $0.id == id ? $0 : nil }
        let dx = reversing?.offset.width ?? inset(initial.minX, initial.width, size.width)
        let dy = reversing?.offset.height ?? inset(initial.minY, initial.height, size.height)
        let entry: TimeInterval = entering ? 0.24 : 0
        let distance = hypot(initial.midX - final.midX, initial.midY - final.midY)
        let screens = Double(distance / max(1, hypot(size.width, size.height)))
        let magnification = abs(log(Double(target.zoom / from.zoom)))
        let travel = min(1.05, 0.28 + 0.36 * sqrt(screens) + 0.14 * magnification)
        var previous: CGFloat = 0
        play(reduced: reduced) { [weak self] elapsed in
            guard let self else { return }
            guard !store.manipulatingContent,
                  let space = store.visibleSpaces.first(where: { $0.id == id }) else {
                let last = self.camera ?? from
                self.stop()
                finish(last)
                return
            }
            // The feedback field measures its actual height after the first layout.
            let end = CanvasCamera.handoff(space.bounds, in: size)
            if elapsed >= entry + travel {
                self.stop()
                finish(end)
                return
            }
            let t = CGFloat(max(0, (elapsed - entry) / travel))
            let move = t * t * (3 - 2 * t)
            // Apply this frame's share of the remaining distance so a late
            // height measurement cannot reset the path under the camera.
            let step = (move - previous) / max(1 - previous, .ulpOfOne)
            previous = move
            let current = self.camera ?? from
            var frame = current.interpolated(to: end, by: step)
            if entering {
                let remaining = CGFloat(1 - min(1, max(0, elapsed / entry)))
                let lift = remaining * remaining * remaining
                let offset = CGSize(width: dx * (1 - move), height: dy * (1 - move) + (reversing == nil ? 12 * lift : 0))
                frame.entrance = (id, offset, 1 - (1 - (reversing?.opacity ?? 0)) * lift)
            }
            self.camera = frame
        }
    }
}

struct ProjectBoard: View {
    let centerRequest: Int
    let actualSizeRequest: Int
    /// Dragging empty space pans. A click starts a discussion draft.
    let clickOpensInput: Bool
    let project: URL?
    let harnesses: Harnesses
    let limits: WeeklyLimits
    @Environment(\.colorScheme) private var scheme
    /// False where nothing is to be kept on disk, as in tests.
    var keeps = true
    /// How far each block is dragged right now, so the link stays on it while it is held.
    @State private var held: [String:CGSize] = [:]
    @State private var tasksHeld = CGSize.zero
    @Binding private var draft: BoardDraft
    @State private var input: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage private var panX: Double
    @AppStorage private var panY: Double
    /// How large the board is drawn: 1 is life size, less is farther away.
    @AppStorage private var zoom: Double
    @State private var initialBuildOrigin: CGPoint?
    @State private var landing = 0
    @AppStorage private var buildX: Double?
    @AppStorage private var buildY: Double?
    @AppStorage private var tasksX: Double?
    @AppStorage private var tasksY: Double?
    @AppStorage private var slotShown: Bool
    @State private var savedCanvas = CanvasStore()
    private var injectedCanvas: CanvasStore?
    var canvas: CanvasStore {
        get { injectedCanvas ?? savedCanvas }
        set { injectedCanvas = newValue }
    }
    @State private var restoredNodes: [String] = []
    @State private var restoredPages: [String] = []
    @State private var front = ""
    @State private var wireSelection: WireSelection?
    @State private var wirePointer: CGPoint?
    @State private var desk: TaskDesk
    @State private var handoffMotion = HandoffMotion()
    @GestureState private var drag: CGSize?
    @State private var hovered = false

    private struct HandoffPages: Equatable {
        let order: [String]
        let open: Set<HandoffBoardID>
        let request: Int
        let buildFocus: String?
    }

    init(project: URL?, centerRequest: Int, draft: Binding<BoardDraft>, clickOpensInput: Bool = true,
         desk: TaskDesk = TaskDesk(), harnesses: Harnesses = .shared, limits: WeeklyLimits = .shared,
         actualSizeRequest: Int = 0, canvas: CanvasStore? = nil) {
        injectedCanvas = canvas
        self.project = project
        self.harnesses = harnesses
        self.limits = limits
        self.centerRequest = centerRequest
        self.actualSizeRequest = actualSizeRequest
        self.clickOpensInput = clickOpensInput
        _draft = draft
        _desk = State(initialValue: desk)
        desk.runs.folder = project
        let key = project?.path ?? "welcome"
        // Leave room for the Workflow header on a fresh canvas. Saved views keep their pan.
        _panX = AppStorage(wrappedValue: 24, "board." + key + ".x")
        _panY = AppStorage(wrappedValue: 56, "board." + key + ".y")
        _zoom = AppStorage(wrappedValue: 1, Self.zoomKey(project))
        _buildX = AppStorage("build." + key + ".x")
        _buildY = AppStorage("build." + key + ".y")
        _tasksX = AppStorage("tasks." + key + ".x")
        _tasksY = AppStorage("tasks." + key + ".y")
        _slotShown = AppStorage(wrappedValue:false, "tasks." + key + ".slotShown")
    }

    private var currentCamera: CanvasCamera {
        handoffMotion.camera ?? CanvasCamera(pan: CGSize(width: panX, height: panY),
                                            zoom: Self.zoomRange.contains(zoom) ? zoom : 1)
    }

    private func persist(_ camera: CanvasCamera) {
        // Save all three coordinates, including defaults on a fresh canvas.
        zoom = camera.zoom
        panX = camera.pan.width
        panY = camera.pan.height
    }

    private func interruptMotion() {
        guard let camera = handoffMotion.camera else { return }
        handoffMotion.stop()
        persist(camera)
    }

    private func focusHandoff(_ board: CanvasSpace, in size: CGSize, entering: Bool = false, from: CanvasCamera? = nil) {
        handoffMotion.start(board, in: canvas, size: size, from: from ?? currentCamera,
                            entering: entering, reduced: reduceMotion, finish: persist)
    }

    private func cameraWithDrag(in size: CGSize) -> CanvasCamera {
        var camera = currentCamera
        camera.viewport = size
        camera.pan.width += drag?.width ?? 0
        camera.pan.height += drag?.height ?? 0
        return camera
    }

    var body: some View {
        GeometryReader { area in
            let camera = cameraWithDrag(in: area.size)
            let zoom = camera.zoom
            let tasks = CGRect(origin: tasksOrigin, size: TaskDesk.block(tasks: desk.displayTasks.count))
            let workers = project == nil ? CGRect.null : moved(tasks, tasksHeld, zoom)
            let layout = workflowLayout(workers, zoom: zoom)

            let pages = desk.handoffPages.compactMap { desk.task($0) }.filter { $0.handoff != nil }
            let handoffs = HandoffPages(order: desk.handoffPages,
                                        open: Set(pages.compactMap { HandoffBoardID($0.id, $0.chat) }),
                                        request: desk.handoffRequest, buildFocus: desk.buildFocus)
            let resting = held.isEmpty && tasksHeld == .zero && project != nil
                ? layout.rects.merging([TaskDesk.tasksPortID: workers]) { _, new in new } : [:]
            board(size: area.size, camera: camera, layout: layout, tasks: tasks)
            .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.11), value: landing)
            .onChange(of: resting, initial: true) { previous, frames in
                guard !frames.isEmpty else { return }
                if initialBuildOrigin == nil { initialBuildOrigin = frames[TaskDesk.buildID]?.origin }
                let grew = previous[TaskDesk.tasksPortID].map { $0.size != workers.size } ?? false
                let selected = front == "tasks" ? TaskDesk.tasksPortID : front
                let fixed = grew || frames[selected] == nil ? TaskDesk.tasksPortID : selected
                settle(frames, keeping: fixed, size: area.size, camera: camera)
            }
            .onAppear {
                canvas.bindDiscussions(to: desk)
                canvas.bindHandoff(to: desk, workflow: layout.bounds)
                if keeps, let project {
                    canvas.open(OrchestratorRun.journal(for: project))
                    desk.openWorkflow(OrchestratorRun.journal(for: project).appendingPathComponent("workflow.json"))
                    restoredNodes = desk.nodes.map(\.id)
                    restoredPages = desk.handoffPages
                    desk.restoreSupport(OrchestratorRun.journal(for: project).appendingPathComponent("support.json"))
                }
                if project != nil {
                    let restored = CGRect(origin: tasksOrigin, size: TaskDesk.block(tasks: desk.displayTasks.count))
                    NodeLayout.placeLegacyChecks(desk, workers: moved(restored, .zero, zoom))
                }
                canvas.archiveCompleted(Set(desk.support.done.map(\.id)))
                desk.explorer.board = desk
                desk.explorer.catalog = harnesses
                // Older versions hid empty Tasks and could leave its title above the viewport.
                // Reveal the slot once without moving the owner's blocks or resetting later pans.
                if project != nil, !slotShown, area.size.width > 0, area.size.height > 0 {
                    slotShown = true
                    if desk.tasks.isEmpty, canvas.spaces.isEmpty {
                        let slot = Self.card(0, in:workers)
                        let x = slot.midX * zoom + panX
                        let y = workers.minY * zoom + panY
                        if x < 0 || x > area.size.width { panX = area.size.width / 2 - slot.midX * zoom }
                        if y < 0 || y > area.size.height - 100 { panY = 64 - workers.minY * zoom }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                canvas.flush()
            }
            .onDisappear {
                wirePointer = nil
                interruptMotion()
                canvas.flush()
                if !desk.retainedByTab { desk.closeWorkers() }
            }
            .clipped()
            .onChange(of: area.size) { interruptMotion() }
            .onChange(of: reduceMotion) { if reduceMotion { handoffMotion.finish() } }
            .onChange(of: area.size.width, initial: true) {
                canvas.reportWidth = min(1000, max(520, area.size.width - 88))
            }
            .onChange(of: desk.support.done.map(\.id)) { _, ids in
                canvas.archiveCompleted(Set(ids))
            }
            .onChange(of: desk.tasks.map(\.id), initial: true) {
                canvas.activeTasks = Set(desk.tasks.map(\.id))
            }
            .onChange(of: handoffs, initial: true) { old, current in
                // Consume the queue event together with the page removal. A separate
                // camera move to Build would interrupt the return to the task.
                if let id = current.buildFocus {
                    desk.buildFocus = nil
                    if !old.order.contains(id), let frame = layout.rects[TaskDesk.buildID] {
                        activateBlock(TaskDesk.buildID)
                        reveal(frame.insetBy(dx: -16, dy: -16), in: area.size)
                    }
                }
                updateHandoffs(from: old, to: current, pages: pages, workflow: layout.bounds,
                               workers: workers, size: area.size)
            }
            .onChange(of: canvas.reveal) {
                guard let target = canvas.reveal else { return }
                canvas.reveal = nil
                interruptMotion()
                if let board = canvas.visibleSpaces.first(where: { $0.discussion != nil && !$0.collapsed && $0.bounds == target }) {
                    let view = canvas.discussionView(board, in: area.size, keeping: camera)
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
                        self.zoom = view.zoom
                        panX = view.pan.width
                        panY = view.pan.height
                    }
                } else { reveal(target, in: area.size) }
            }
            .onChange(of: canvas.focus) {
                guard let target = canvas.focus else { return }
                canvas.focus = nil
                if canvas.closingBoard != nil { interruptMotion() }
                let board = canvas.visibleSpaces.first { $0.bounds == target }
                if let board, board.handoff != nil {
                    focusHandoff(board, in: area.size)
                } else {
                    handoffMotion.stop()
                    if let board, board.discussion != nil, !board.collapsed {
                        persist(canvas.discussionView(board, in: area.size))
                    } else {
                        persist(.fitting(target, in: area.size))
                    }
                }
            }
            .environment(handoffMotion)
            .onChange(of: canvas.collaboration.moving) {
                if canvas.collaboration.moving != nil { interruptMotion() }
            }
            .onChange(of: centerRequest) {
                interruptMotion()
                guard !layout.bounds.isNull else { panX = 24; panY = 56; return }
                if desk.handoffPages.contains(front), let task = desk.task(front), let board = canvas.handoffSpace(task) {
                    canvas.focus = canvas.presented(board).bounds
                    return
                }
                let rect = layout.rects[front] ?? desk.agents.first.flatMap { layout.rects[$0.id] } ?? layout.bounds
                panX = area.size.width / 2 - rect.midX * zoom
                panY = area.size.height / 2 - rect.midY * zoom
            }
            .onChange(of: desk.nodes.map(\.id)) { old, new in
                defer { restoredNodes = [] }
                if old.isEmpty && new == restoredNodes { return }
                guard let id = new.last, !old.contains(id), let rect = layout.rects[id] else { return }
                interruptMotion()
                front = id
                let visible = CGRect(x: 0, y: 0, width: max(260, area.size.width - (desk.support.panel == nil ? 0 : 400)), height: area.size.height)
                let card = CGRect(x: rect.minX * zoom + panX, y: rect.minY * zoom + panY,
                                  width: rect.width * zoom, height: rect.height * zoom)
                if !visible.contains(card) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        panX = visible.midX - rect.midX * zoom
                        panY = visible.midY - rect.midY * zoom
                    }
                }
            }
            .onChange(of: workers, initial:true) {
                desk.tasksFrame = workers.isNull ? .null : workers.offsetBy(dx:-8,dy:0)
            }
            .onChange(of: desk.tasks.isEmpty) {
                guard !desk.tasks.isEmpty else { return }
                guard canvas.spaces.isEmpty else { return }
                if workers.minX * zoom + panX > area.size.width - 140 || workers.minX * zoom + panX < -100 ||
                    workers.minY * zoom + panY > area.size.height - 100 || workers.minY * zoom + panY < -100 {
                    panX = 36 - workers.minX * zoom
                    panY = 64 - workers.minY * zoom
                }
            }
        }
    }

    private func board(size: CGSize, camera: CanvasCamera, layout: NodeLayout, tasks: CGRect) -> some View {
        let zoom = camera.zoom
        let discussions = camera.discussionLayouts(canvas.visibleSpaces, viewport: size, workflow: layout.bounds,
                                                   keeping: canvas.collaboration.activeChat)
        let spaces = canvas.renderedSpaces
        let boardEnabled = desk.chat == nil && desk.changes == nil && desk.support.panel == nil && input == nil
        return scene(size: size, camera: camera, layout: layout, tasks: tasks,
              spaces: spaces, boardEnabled: boardEnabled)
        .contentShape(Rectangle())
        // Observe the common parent of cards and sockets without putting a hit layer over the board.
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): wirePointer = point
            case .ended: wirePointer = nil
            }
        }
        .overlay {
            if project != nil {
                // The discussion layer hosts the shared CanvasScene, including Handoff.
                CanvasDiscussionLayer(store: canvas, desk: desk, harnesses: harnesses,
                                      spaces: spaces, camera: camera, size: size, layout: layout,
                                      tasks: moved(tasks, tasksHeld, zoom), discussions: discussions)
                    .disabled(!boardEnabled || canvas.readOnly)
                    .allowsHitTesting(boardEnabled && !canvas.readOnly)
            }
        }
        .onChange(of: canvas.collaboration.focusChat) {
            guard let id = canvas.collaboration.focusChat, let offset = discussions[id]?.revealOffset,
                  offset != .zero else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { pan(offset) }
        }
        .onChange(of: size) { old, new in
            guard new.width < old.width || new.height < old.height,
                  let id = canvas.collaboration.activeChat, let panel = discussions[id],
                  panel.chat.intersects(CGRect(origin: .zero, size: old)), panel.revealOffset != .zero else { return }
            pan(panel.revealOffset)
        }
        .coordinateSpace(.named(TaskDesk.space))
        // While the chat is up, scrolling belongs to its answer, not to the board.
        .overlay {
            if desk.chat == nil, !desk.support.viewingDone {
                BoardScrollInput(onScroll: pan, onZoom: scale,
                                 pages: canvas.notes(camera) + discussions.values.map { $0.chat })
            }
        }
        .onDrop(of: [.fileURL, .image], delegate: CanvasDrop(store: canvas, camera: camera,
                                                            enabled: project != nil && boardEnabled))
        .overlay(alignment: .bottom) {
            if boardEnabled, canvas.drawing != nil {
                CanvasTools(store: canvas).padding(.bottom, 10)
            }
        }
        .onChange(of: boardEnabled) {
            if !boardEnabled { canvas.drawing = nil; wireSelection = nil }
        }
        .onChange(of: canvas.revision) { desk.scheduleSave() }
        .onChange(of: canvas.hideRequest) {
            guard let id = canvas.hideRequest else { return }
            canvas.hideRequest = nil
            hideBoard(id)
        }
        .onChange(of: canvas.drawing) { wireSelection = nil }
        // ⌘− and ⌘= step the zoom around the middle.
        .background {
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            Group {
                Button("Zoom Out") { scale(1 / 1.25, middle) }.keyboardShortcut("-", modifiers: .command)
                Button("Zoom In") { scale(1.25, middle) }.keyboardShortcut("=", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onChange(of: actualSizeRequest) {
            scale(1 / zoom, CGPoint(x: size.width / 2, y: size.height / 2))
        }
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if let input {
                    let point = camera.screen(input)
                    let walls = canvas.visibleSpaces.map(camera.outline) + discussions.values.map { $0.chat }
                        + [camera.workflowOutline(layout.bounds)].filter { !$0.isNull }
                    let area = DiscussionLayout.draftArea(at: point, viewport: size, obstacles: walls)
                    BoardInput(draft: $draft, point: point, area: area, harnesses: harnesses, submit: { confirmed in
                        if canvas.beginDiscussion(draft, at: input, camera: camera, viewport: size,
                                                  desk: desk, harnesses: harnesses, confirmed: confirmed) {
                            draft = BoardDraft()
                            self.input = nil
                        }
                    }) { self.input = nil }
                        .onChange(of: area, initial: true) {
                            let dx = max(0, 12 - area.minX) + min(0, size.width - 12 - area.maxX)
                            let dy = max(0, 12 - area.minY) + min(0, size.height - 12 - area.maxY)
                            if abs(dx) > 0.01 || abs(dy) > 0.01 { pan(CGSize(width: dx, height: dy)) }
                        }
                        .id(input)
                        .transition(.opacity.combined(with: .scale(scale: 0.975, anchor: .leading)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: input)
        }
        .overlay(alignment: .topTrailing) {
            if desk.chat == nil, desk.changes == nil, project != nil {
                SupportShelf(desk: desk, harnesses: harnesses, area: size, limits: limits, handoffBoard: showDoneBoard)
            }
        }
        // Boards and Triggers live in the header's canvas menu, outside the board.
        .onChange(of: layout.bounds, initial: true) { canvas.workflowFrame = layout.bounds }
        .overlay { TaskChatLayer(desk: desk, area: size, harnesses: harnesses, limits: limits) }
        .overlay(alignment: .bottom) {
            if let error = desk.saveError ?? desk.support.failure ?? canvas.error {
                Text(error).padding(10).background(.regularMaterial, in: Capsule()).padding()
            }
        }
        .overlay(alignment:.top) {
            let turn = desk.conversations.values.first(where: { $0.pendingCost != nil })
            let pending = desk.live.consent
            let followup = desk.followupConsent
            let conflict = desk.conflictConsents.values.first {
                !desk.handoffPages.contains($0.task.id) || canvas.handoffSpace($0.task) == nil
            }
            if let label = turn?.pendingCost ?? pending?.label ?? followup.map({ desk.followupCost($0) }) ?? conflict?.cost {
                VStack {
                    Text(label).font(.headline).lineLimit(5).frame(maxWidth:380)
                    HStack {
                        Button("Cancel") {
                            if let turn { desk.stopAgent(turn.source) }
                            else if let pending { _ = desk.live.send(.decline,pending.source,turn:pending.id) }
                            else if let followup { desk.failFollowup(followup, "API request cancelled.") }
                            else if let conflict { desk.declineConflict(conflict) }
                        }.controlStyle(SupportStyle())
                        Button("Send · API") {
                            if let turn { turn.approve?() }
                            else if let pending { _ = desk.live.send(.approve,pending.source,turn:pending.id) }
                            else if let followup { desk.approveFollowup(followup) }
                            else if let conflict { desk.startResolution(conflict) }
                        }.controlStyle(SupportStyle(strong:true))
                    }
                }.padding(16).background(.regularMaterial,in:.rect(cornerRadius:14)).padding(8)
            }
        }
        .overlay { DiffLayer(desk: desk, folder: project, area: size) }
        .environment(\.nodeSurface, .node(on: scheme))
    }

    private func wireLayer(anchors: RouteAnchors.Value, camera: CanvasCamera, tasks: CGRect,
                           boards: [CanvasSpace]) -> some View {
        let transform = CGAffineTransform(scaleX: 1 / camera.zoom, y: 1 / camera.zoom)
            .translatedBy(x: -camera.pan.width, y: -camera.pan.height)
        let panels = camera.discussionLayouts(canvas.visibleSpaces, viewport: camera.viewport ?? .zero, workflow: canvas.workflowFrame)
        var obstacles = panels.values.map { $0.chat.applying(transform) }
        // Use the exact same frame as the AppKit surface, including its fading
        // board. A saved report alone is never a wire destination.
        let spaces = boards.map(camera.displayed)
        let targets = camera.includingFlight(spaces)
        for space in spaces {
            let outline = camera.outline(space)
            let frame = outline.applying(transform)
            obstacles.append(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: camera.headerHeight(space) / camera.zoom))
            if !space.collapsed {
                if let frame = space.summaryFrame { obstacles.append(space.world(frame)) }
                else { obstacles.append(contentsOf: space.blocks.map { space.world($0.visibleFrame) }) }
            }
        }
        return GeometryReader { area in
            let frames = anchors.mapValues { area[$0].applying(transform) }
            // Resolve both ends in canvas points so zoom never shifts the worker port.
            ForEach(desk.displayTasks.filter { $0.handoff != nil }) { task in
                if let worker = frames[.node(task.id)], let key = HandoffBoardID(task.id, task.chat),
                   let board = targets.first(where: { $0.handoff == key }) {
                    let cards = frames.compactMap { $0.key == .node(task.id) ? nil : $0.value }
                    let boards = spaces.compactMap { $0.id == board.id ? nil : camera.outline($0).applying(transform) }
                    WorkerTrace(worker: worker, board: board, obstacles: cards + boards, camera: camera,
                                animate: !reduceMotion && !restoredPages.contains(task.id))
                        .id(board.id)
                        .transition(.identity)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            NodeWiresView(desk: desk, harnesses: harnesses, frames: frames, obstacles: obstacles,
                          tasks: tasks, camera: camera, size: area.size, selection: $wireSelection, pan: pan,
                          pointer: $wirePointer,
                          buildCaller: project.flatMap { AppUpdates.shared.status(for: $0).activeCaller })
        }
    }

    private func scene(size: CGSize, camera: CanvasCamera, layout: NodeLayout, tasks: CGRect,
                       spaces: [CanvasSpace], boardEnabled: Bool) -> some View {
        let offset = camera.pan, zoom = camera.zoom
        let tasksOrigin = tasks.origin
        let workflow = WorkflowFrame(contents: layout.bounds, camera: camera)
        return ZStack(alignment: .topLeading) {
            grid(offset: offset, zoom: zoom)
                .contentShape(Rectangle())
                .pointerStyle(drag == nil ? .grabIdle : .grabActive)
                .onHover { hovered = $0 }
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .exclusively(before: SpatialTapGesture())
                        .updating($drag) { value, state, _ in
                            if case .first(let motion) = value,
                               discussion(at: motion.startLocation, camera: camera) == nil {
                                state = motion.translation
                            }
                        }
                        .onChanged { value in
                            if case .first = value { interruptMotion() }
                            guard case .first(let motion) = value, canvas.drawing == nil, boardEnabled,
                                  let board = discussion(at: motion.startLocation, camera: camera) else { return }
                            let rect = CGRect(origin: motion.startLocation, size: motion.translation).standardized
                            canvas.collaboration.marquee = rect
                            let ids = board.blocks.filter { rect.intersects(camera.screen(board.world($0.visibleFrame))) }
                            canvas.collaboration.select(Set(ids.map(\.id)), on: board.id)
                        }
                        .onEnded { value in
                            switch value {
                            case .first(let motion):
                                if canvas.collaboration.marquee != nil { canvas.collaboration.marquee = nil }
                                else { pan(motion.translation) }
                            case .second(let tap):
                                if input != nil { input = nil; return }
                                canvas.collaboration.select([], on: nil)
                                canvas.editing = nil
                                guard boardEnabled, project != nil, !canvas.readOnly, canvas.drawing == nil else { return }
                                if let board = discussion(at: tap.location, camera: camera) {
                                    guard tap.location.y >= camera.outline(board).minY + camera.headerHeight(board),
                                          !board.blocks.contains(where: {
                                              camera.screen(board.world($0.visibleFrame)).contains(tap.location)
                                          }) else { return }
                                    interruptMotion()
                                    canvas.beginBoardText(on: board.id, at: camera.world(tap.location))
                                    return
                                }
                                guard clickOpensInput,
                                      isFreeCanvas(tap.location, workflow: workflow.rect, camera: camera) else { return }
                                interruptMotion()
                                canvas.collaboration.activeChat = nil
                                canvas.collaboration.focusChat = nil
                                input = camera.world(tap.location)
                            }
                        }
                )
                .overlay(alignment: .topLeading) {
                    if !workflow.rect.isNull {
                        workflow.allowsHitTesting(false)
                    }
                }
            if let project, let frame = layout.rects[TaskDesk.buildID] {
                buildCard(project, frame: frame, camera: camera)
            }
            ForEach(desk.nodes) { node in
                nodeCard(node, offset, zoom)
            }
            if project != nil {
                BoardBlock(title: "Tasks", size: tasks.size,
                           content: MockTasks(desk: desk, zoom: zoom,
                                              checklistsEnabled: boardEnabled && tasksHeld == .zero,
                                              newAgent: { NodeDefaults.name(NodeDefaults.task, harnesses: harnesses) },
                                              openPullRequest: openPullRequest, harnesses: harnesses, limits: limits),
                           activate: { activateBlock("tasks") }) { delta in
                    tasksX = tasksOrigin.x + delta.width / zoom
                    tasksY = tasksOrigin.y + delta.height / zoom
                }
                .zoom(zoom)
                .held { tasksHeld = $0 ?? .zero }
                .scaleEffect(zoom, anchor: .topLeading)
                .offset(x: (8 + tasksOrigin.x) * zoom + offset.width, y: tasksOrigin.y * zoom + offset.height)
                .zIndex(front == "tasks" ? 3 : 1)
                .onAppear {
                    if tasksX == nil { tasksX = tasksOrigin.x }
                    if tasksY == nil { tasksY = tasksOrigin.y }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .simultaneousGesture(TapGesture().onEnded { wireSelection = nil })
        .overlayPreferenceValue(RouteAnchors.self, alignment: .topLeading) { anchors in
            if project != nil {
                wireLayer(anchors: anchors, camera: camera, tasks: moved(tasks, tasksHeld, zoom), boards: spaces)
                    .disabled(!boardEnabled || canvas.drawing != nil)
                    .allowsHitTesting(boardEnabled && canvas.drawing == nil)
            }
        }
    }

    private func hideBoard(_ id: UUID) {
        guard let board = canvas.visibleSpaces.first(where: { $0.id == id }),
              board.handoff == nil, board.discussion == nil, canvas.endPageEditing(board),
              canvas.setHidden(true, on: id) else { return }
        handoffMotion.close(board, in: canvas, from: currentCamera, to: currentCamera,
                            reduced: reduceMotion, finish: persist)
    }

    /// Only open pages participate in layout, wires and hit testing. The original
    /// reports remain in the canvas for reopening, snapshots and later turns.
    private func updateHandoffs(from old: HandoffPages, to current: HandoffPages, pages: [BoardTask],
                                workflow: CGRect, workers: CGRect, size: CGSize) {
        defer { if old.order != current.order { restoredPages = [] } }
        if old.request != current.request, let task = pages.last {
            let existing = canvas.handoffSpace(task)
            if let existing, handoffMotion.destination == existing.id, canvas.pendingHandoffs == current.open { return }
            let from = currentCamera
            activateBlock(task.id)
            canvas.pendingHandoffs = current.open
            canvas.drawing = nil
            canvas.editing = nil
            if let board = canvas.openHandoff(task, root: desk.workFolder(task.id), workflow: workflow, pages: []) {
                let reopening = board.handoff.map { !old.open.contains($0) } ?? false
                focusHandoff(canvas.presented(board), in: size, entering: existing == nil || reopening, from: from)
            }
            return
        }

        // Capture the actual on-screen layout before removing its review row
        // and releasing the slot between neighbouring reports.
        if let id = current.buildFocus, old.order.contains(id), !current.order.contains(id),
           let board = canvas.visibleSpaces.first(where: { $0.handoff?.task == id }) {
            canvas.pendingHandoffs = current.open
            canvas.releaseInput(on: board)
            handoffMotion.flyBack(board, from: currentCamera, in: size, reduced: reduceMotion, taskCard: {
                guard let index = desk.displayTasks.firstIndex(where: { $0.id == id }) else { return nil }
                let block = CGRect(origin: tasksOrigin, size: workers.size)
                return Self.card(index, in: moved(block, tasksHeld, currentCamera.zoom))
            }, finish: persist)
            return
        }
        canvas.pendingHandoffs = current.open
        guard old.order != current.order else { return }
        if old.order.isEmpty && current.order == restoredPages {
            for task in pages {
                _ = canvas.openHandoff(task, root: desk.workFolder(task.id), workflow: workflow, pages: [])
            }
            return
        }
        if let drawing = canvas.drawing,
           let owner = canvas.spaces.first(where: { $0.id == drawing })?.handoff?.task,
           old.order.contains(owner), !current.order.contains(owner) {
            canvas.drawing = nil
        }
        guard let id = old.order.first(where: { !current.order.contains($0) }) else { return }
        let index = desk.displayTasks.firstIndex { $0.id == id }
        let card = index.map { Self.card($0, in: workers) } ?? .null
        if let task = desk.task(id), let board = canvas.handoffSpace(task),
           let key = board.handoff, old.open.contains(key) {
            canvas.releaseInput(on: board)
            let target = front == id ? currentCamera.revealing(card, in: size) : currentCamera
            handoffMotion.close(board, in: canvas, from: currentCamera, to: target,
                                reduced: reduceMotion, finish: persist)
        } else if front != TaskDesk.buildID {
            reveal(card, in: size)
        }
    }

    private func showDoneBoard(_ record: SupportRecord, history: AnyView) -> AnyView? {
        let boards = canvas.completedBoards(record)
        guard !boards.isEmpty else { return nil }
        return AnyView(DoneBoards(store: canvas, boards: boards, history: history, transcript: record.transcript ?? []))
    }

    private func reveal(_ rect: CGRect, in area: CGSize) {
        guard !rect.isNull, area.width > 64, area.height > 64 else { return }
        interruptMotion()
        let target = currentCamera.revealing(rect, in: area)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) {
            persist(target)
        }
    }

    private func activateBlock(_ block: String) {
        interruptMotion()
        input = nil
        wireSelection = nil
        front = block
    }

    // Resolve only the resting layout, never cards passed over during a drag.
    private func settle(_ frames: [String:CGRect], keeping id: String, size: CGSize, camera: CanvasCamera) {
        func world(_ rect: CGRect) -> CGRect {
            CGRect(x: (rect.minX - camera.pan.width) / camera.zoom, y: (rect.minY - camera.pan.height) / camera.zoom,
                   width: rect.width / camera.zoom, height: rect.height / camera.zoom)
        }
        let viewport = world(CGRect(origin: .zero, size: size).insetBy(dx: 16, dy: 16))
        let moves = NodeLayout.displacements(frames, keeping: id,
            avoiding: camera.discussionAreas(canvas.visibleSpaces, viewport: size, workflow: canvas.workflowFrame).map(world), viewport: viewport)
        guard !moves.isEmpty else { return }
        landing &+= 1
        for (key, point) in moves {
            // NodeLayout includes the 8 pt port inset on Tasks and agents.
            if key == TaskDesk.buildID {
                buildX = point.x
                buildY = point.y
            } else if key == TaskDesk.tasksPortID {
                tasksX = point.x - 8
                tasksY = point.y
            } else if let i = desk.nodes.firstIndex(where: { $0.id == key }) {
                desk.nodes[i].origin = CGPoint(x: point.x - 8, y: point.y)
            }
        }
    }

    private func workflowLayout(_ workers: CGRect, zoom: CGFloat) -> NodeLayout {
        var layout = NodeLayout(workers: workers, nodes: desk.nodes, held: held, zoom: zoom)
        guard let project, !desk.buildHandoffs.isEmpty || AppUpdates.shared.status(for: project).phase != .idle else {
            return layout
        }
        let point = buildX.flatMap { x in buildY.map { CGPoint(x: x, y: $0) } }
        layout.placeBuild(near: workers, origin: point ?? initialBuildOrigin, held: held[TaskDesk.buildID] ?? .zero,
                          zoom: zoom, avoiding: canvas.renderedSpaces.map(\.bounds))
        return layout
    }

    private func buildCard(_ project: URL, frame: CGRect, camera: CanvasCamera) -> some View {
        let id = TaskDesk.buildID
        let drag = held[id] ?? .zero
        let base = frame.offsetBy(dx: -drag.width / camera.zoom, dy: -drag.height / camera.zoom)
        let updates = AppUpdates.shared
        let card = BuildNode(desk: desk, status: updates.status(for: project), review: { task in
            canvas.drawing = nil
            canvas.editing = nil
            desk.showAcceptance(task)
        }, retry: { updates.retry() })
        return BoardBlock(title: "Build", size: frame.size, content: card.routeAnchor(.node(id)),
                          activate: { activateBlock(id) }) { delta in
            guard delta != .zero else { return }
            buildX = base.minX + delta.width / camera.zoom
            buildY = base.minY + delta.height / camera.zoom
        }
        .zoom(camera.zoom).held { held[id] = $0 }.plain()
        .scaleEffect(camera.zoom, anchor: .topLeading)
        .offset(x: base.minX * camera.zoom + camera.pan.width, y: base.minY * camera.zoom + camera.pan.height)
        .zIndex(front == id ? 3 : 1)
        .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
    }

    private func nodeCard(_ node: WorkflowNode, _ offset: CGSize, _ zoom: CGFloat) -> some View {
        let origin = node.origin ?? .zero
        return BoardBlock(title: node.name, size: node.cardSize,
                          content: AgentCard(node:node, desk:desk, harnesses:harnesses, limits:limits)
                            .routeAnchor(.node(node.id)),
                          activate: { activateBlock(node.id) }) { delta in
            guard let i = desk.nodes.firstIndex(where: { $0.id == node.id }) else { return }
            if node.role != .agent, abs(delta.width) < 3, abs(delta.height) < 3 {
                // A disabled picker can pass its click through to the block.
                // The role button still opens results and Stop during a run.
                if !desk.nodes[i].busy && !desk.agentOccupied(node.id) {
                    desk.support.panel = .builder(node.id)
                }
                return
            }
            guard delta != .zero else { return }
            desk.nodes[i].origin = CGPoint(x: origin.x + delta.width / zoom, y: origin.y + delta.height / zoom)
        }
        .zoom(zoom).held { held[node.id] = $0 }.plain()
        .accessibilityValue(desk.activeCallers(for: node).map(\.name).joined(separator: ", "))
        .onGeometryChange(for:CGRect.self) { $0.frame(in:.named(TaskDesk.space)) } action: { desk.frames[node.id] = $0 }
        .scaleEffect(zoom, anchor: .topLeading)
        .offset(x: (8 + origin.x) * zoom + offset.width, y: origin.y * zoom + offset.height)
        .zIndex(front == node.id ? 3 : 1)
    }

    /// On older boards the owner may already have moved Tasks under the orchestrator.
    static func explorerHome(below source: CGRect, avoiding tasks: CGRect, size: CGSize) -> CGPoint {
        let home = CGPoint(x: source.minX, y: source.maxY + 36)
        let space = tasks.insetBy(dx: -12, dy: -12)
        guard CGRect(origin: home, size: size).intersects(space) else { return home }
        let beside = CGPoint(x: source.maxX + 24, y: source.minY)
        if !CGRect(origin: beside, size: size).intersects(space) { return beside }
        return CGPoint(x: home.x, y: tasks.maxY + 24)
    }

    private var tasksOrigin: CGPoint { CGPoint(x: tasksX ?? 276, y: tasksY ?? 12) }

    // The outline and links follow the same live card positions throughout a drag.
    private func moved(_ block: CGRect, _ delta: CGSize, _ zoom: CGFloat) -> CGRect {
        block.offsetBy(dx: 8 + delta.width / zoom, dy: delta.height / zoom)
    }

    static func card(_ index: Int, in block: CGRect) -> CGRect {
        let size = TaskDesk.card
        let x = block.minX + 16 + CGFloat(index % TaskDesk.columns) * (size.width + TaskDesk.gap)
        let row = index / TaskDesk.columns
        let y = block.minY + 45 + CGFloat(row) * (size.height + TaskDesk.gap)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    private func isFreeCanvas(_ point: CGPoint, workflow: CGRect, camera: CanvasCamera) -> Bool {
        // CGRect.contains excludes the right and bottom edges.
        func hits(_ rect: CGRect) -> Bool {
            point.x >= rect.minX && point.x <= rect.maxX &&
            point.y >= rect.minY && point.y <= rect.maxY
        }
        return !hits(workflow) && !camera.discussionAreas(canvas.visibleSpaces.map(camera.displayed), viewport: camera.viewport ?? .zero, workflow: canvas.workflowFrame).contains(where: hits)
    }

    private func discussion(at point: CGPoint, camera: CanvasCamera) -> CanvasSpace? {
        guard let board = canvas.visibleSpaces.last(where: { camera.contains(point, in: $0) }),
              board.discussion != nil, !board.collapsed, camera.outline(board).contains(point) else { return nil }
        return board
    }

    private func pan(_ delta: CGSize) {
        wireSelection = nil
        var camera = currentCamera
        handoffMotion.stop()
        camera.pan.width += delta.width
        camera.pan.height += delta.height
        persist(camera)
    }

    static func zoomKey(_ project: URL?) -> String { "board." + (project?.path ?? "welcome") + ".zoom" }
    static let zoomRange = 0.25...1.5

    /// The pan and zoom after zooming by `factor` with `point` (in the view) staying where it is.
    static func zoomed(pan: CGSize, zoom: Double, by factor: Double, around point: CGPoint) -> (pan: CGSize, zoom: Double) {
        let from = zoomRange.contains(zoom) ? zoom : 1
        guard factor.isFinite, factor > 0 else { return (pan, from) }
        var to = min(max(from * factor, zoomRange.lowerBound), zoomRange.upperBound)
        // Life size is easy to land on.
        if abs(to - 1) < 0.02 { to = 1 }
        let ratio = to / from
        return (CGSize(width: point.x - (point.x - pan.width) * ratio, height: point.y - (point.y - pan.height) * ratio), to)
    }

    /// Opens a pull request of this project's repository in the browser.
    private func openPullRequest(_ number: Int) {
        guard let project else { return }
        Task.detached {
            guard let remote = GitDiff.remote(in: project), let url = GitDiff.pullRequest(number, remote: remote) else { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }

    private func scale(_ factor: Double, _ point: CGPoint) {
        let camera = currentCamera
        interruptMotion()
        let next = Self.zoomed(pan: camera.pan, zoom: camera.zoom, by: factor, around: point)
        // Keep the active draft visible if zooming around the pointer would
        // take its editor beyond the edge of the window.
        var pan = next.pan
        if let id = canvas.collaboration.activeChat, let view = canvas.collaboration.camera,
           let size = view.viewport, let space = canvas.space(id), space.hasDiscussionDraft {
            let spaces = canvas.visibleSpaces
            if let panel = view.discussionLayouts(spaces, viewport: size, workflow: canvas.workflowFrame)[id],
               panel.chat.intersects(CGRect(origin: .zero, size: size)), let board = spaces.first(where: { $0.id == id }) {
                let proposed = CanvasCamera(pan: pan, zoom: next.zoom, viewport: size)
                guard let visible = proposed.panForDraft(board, among: spaces, workflow: canvas.workflowFrame)
                else { return }
                pan = visible
            }
        }
        panX = pan.width
        panY = pan.height
        zoom = next.zoom
    }

    private func grid(offset: CGSize, zoom: Double) -> some View {
        Canvas { context, size in
            // The grid zooms with the board; far away every other dot goes so it never turns to noise.
            let step: CGFloat = 24 * zoom * (zoom < 0.5 ? 2 : 1)
            let startX = offset.width.truncatingRemainder(dividingBy: step)
            let startY = offset.height.truncatingRemainder(dividingBy: step)
            var dots = Path()
            for y in stride(from: startY, through: size.height, by: step) {
                for x in stride(from: startX, through: size.width, by: step) {
                    dots.addEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                }
            }
            let ink = Color.paper(drag != nil ? 0.73 : hovered ? 0.82 : 0.87)
            context.fill(dots, with: .color(ink))
        }
        .background(Color.paper(1))
        .accessibilityHidden(true)
    }
}

/// The space moves with its nodes. Keep the title legible even at 25% zoom.
private struct WorkflowFrame: View {
    let rect: CGRect
    private let inset, radius: CGFloat
    private let header: CGFloat = 24

    init(contents: CGRect, camera: CanvasCamera) {
        inset = max(14, 28 * camera.zoom)
        radius = max(16, 26 * camera.zoom)
        rect = camera.workflowOutline(contents)
    }

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        outline
            .fill(Color.indigo.opacity(0.035))
            .overlay { outline.strokeBorder(Color.paper(0.74, dark: 0.35), lineWidth: 1) }
            .frame(width: rect.width, height: rect.height)
            .overlay(alignment: .topLeading) {
                Text("Workflow")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.paper(0.24))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, inset)
                    .frame(height: header + inset)
            }
            .offset(x: rect.minX, y: rect.minY)
    }
}

private struct WorkerTrace: View {
    let worker: CGRect
    let board: CanvasSpace
    let obstacles: [CGRect]
    let camera: CanvasCamera
    let animate: Bool
    @State private var entered = false

    var body: some View {
        if let trace = HandoffTrace.Geometry(worker: worker, page: board.bounds, obstacles: obstacles) {
            let flight = camera.flight.flatMap { $0.board.id == board.id ? $0 : nil }
            WirePulse(route: trace.route, zoom: camera.zoom, offset: camera.pan,
                      both: false, active: false, busy: false,
                      projection: flight.map { returning(trace, pan: $0.pan, zoom: $0.zoom) })
                .overlay(alignment: .topLeading) {
                    if animate && flight == nil {
                        HandoffTrace(rim: trace.rim, progress: entered ? 1 : 0)
                            .animation(.linear(duration: 0.56).delay(WirePulse.travelTime), value: entered)
                            .scaleEffect(camera.zoom, anchor: .topLeading)
                            .offset(camera.pan)
                    }
                }
                .opacity(Double(flight?.wireOpacity ?? camera.opacity(for: board.id)))
                .onAppear { entered = true }
        }
    }

    // Keep the original curve and sockets instead of choosing a different
    // route each time the shrinking report crosses another task. Map the
    // source through the canvas camera and the far end through the flight.
    private func returning(_ trace: HandoffTrace.Geometry, pan: CGSize, zoom: CGFloat) -> CGAffineTransform {
        let source = trace.source, port = trace.port
        let x = port.x - source.x, y = port.y - source.y
        let lengthSquared = max(x * x + y * y, .ulpOfOne)
        let sx = source.x * camera.zoom + camera.pan.width
        let sy = source.y * camera.zoom + camera.pan.height
        let dx = port.x * zoom + pan.width - sx
        let dy = port.y * zoom + pan.height - sy
        let a = (x * dx + y * dy) / lengthSquared
        let b = (x * dy - y * dx) / lengthSquared
        return CGAffineTransform(a: a, b: b, c: -b, d: a,
                                 tx: sx - a * source.x + b * source.y,
                                 ty: sy - b * source.x - a * source.y)
    }
}

// Handle two-axis trackpad and wheel motion locally, including over a node.
// Clicks and drags pass through to the SwiftUI view beneath the pointer.
private struct BoardScrollInput: NSViewRepresentable {
    let onScroll: (CGSize) -> Void
    /// A factor and the point under the pointer, from the top left.
    let onZoom: (Double, CGPoint) -> Void
    let pages: [CGRect]

    final class Surface: NSView {
        var onScroll: ((CGSize) -> Void)?
        var onZoom: ((Double, CGPoint) -> Void)?
        var pages: [CGRect] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let type = NSApp.currentEvent?.type, type == .scrollWheel || type == .magnify else { return nil }
            if let event = NSApp.currentEvent, type == .scrollWheel, !event.modifierFlags.contains(.command),
               pages.contains(where: { $0.contains(place(event)) }) { return nil }
            return super.hitTest(point)
        }

        private func place(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        }

        // A pinch zooms around the pointer.
        override func magnify(with event: NSEvent) {
            onZoom?(1 + Double(event.magnification), place(event))
        }

        override func scrollWheel(with event: NSEvent) {
            // ⌘ with the wheel zooms around the pointer.
            if event.modifierFlags.contains(.command) {
                let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 24
                onZoom?(exp(Double(event.scrollingDeltaY * unit) * 0.004), place(event))
                return
            }
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 24
            onScroll?(CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.onScroll = onScroll
        view.onZoom = onZoom
        view.pages = pages
    }
}
