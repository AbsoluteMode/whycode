import AppKit
import UniformTypeIdentifiers
import Observation

struct CanvasBlock: Identifiable, Codable {
    var id = UUID()
    var title: String
    var frame: CGRect
    var text = ""
    // The image lives outside the JSON. The bytes are needed only until the first save.
    var imageData: Data?
    var imageID: UUID?
    var marks: [CanvasMark]?
    var collapsed = false
    struct Origin: Codable {
        let key: String
        let title: String
        var text: String
        let frame: CGRect
        let group: String?
        var marks: [CanvasMark]?
    }
    var worker: Origin?
    var source: Handoff.Board.Source?
    var artifact: String?
    var discussionLayout: String?
    var discussionFile: String?
    var discussionEdited: Bool?
    var discussionGenerated: Bool?
    var discussionFolded: Bool?
    var isImage: Bool { imageID != nil || imageData != nil }
    var visibleFrame: CGRect {
        collapsed ? CGRect(origin: frame.origin, size: CGSize(width: frame.width, height: 38)) : frame
    }

    private enum CodingKeys: CodingKey {
        case id, title, frame, text, imageID, collapsed, marks, worker, source, artifact
        case discussionLayout, discussionFile, discussionEdited, discussionGenerated, discussionFolded
    }
}

/// Only a local ID and validated name persist in canvas.json. Like image data,
/// attachment bytes live with the board, never in the worker transcript.
struct CanvasFile: Codable {
    var id = UUID()
    let name: String
    var data: Data?
    private enum CodingKeys: CodingKey { case id, name }
}

struct CanvasSpace: Identifiable, Codable {
    var id = UUID()
    var title: String
    var origin = CGPoint.zero
    var blocks: [CanvasBlock] = []
    var example: Int?
    var discussion: CanvasDiscussion?
    // Local to the board, separate from the conversation so Undo restores geometry.
    var discussionFrame: CGRect?
    var handoff: HandoffBoardID?
    // Includes deleted sections so subsequent patches never recreate them.
    var importedSources: Set<Handoff.Board.Source>?
    var importedFiles: Set<String>?
    var attachments: [CanvasFile]?
    var unavailable: [String]?
    var workerLinks: [String:CanvasMark]?
    var marks: [CanvasMark]?
    var collapsed = false
    // Live Handoffs use the task's open pages. Other boards have no task envelope.
    var hidden: Bool?

    func world(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    var occupiedContent: CGRect {
        if let summaryFrame { return summaryFrame }
        let blocksRect = blocks.reduce(CGRect.null) { $0.union($1.visibleFrame) }
        let base = blocksRect.isNull && discussion == nil ? CGRect(x: 0, y: 0, width: 400, height: 180) : blocksRect
        return (marks ?? []).filter { !$0.linked }.reduce(base) { $0.union($1.extent.insetBy(dx: -$1.width, dy: -$1.width)) }
    }

    var content: CGRect {
        let body = occupiedContent
        guard discussion != nil else { return body }
        let start = body.isNull ? CGPoint.zero : body.origin
        let frame = discussionFrame ?? CGRect(origin: start, size: DiscussionLayout.defaultBody)
        guard !body.isNull else { return frame }
        // Keep space below notes for a marquee or arrow, even after a resize.
        let workspace = CGRect(origin: body.origin, size: CGSize(width: body.width, height: max(212, body.height + 12)))
        return frame.union(workspace)
    }

    // Set on presentation copies only. Never shift the saved blocks, marks or undo snapshots.
    var composerHeight: CGFloat = 246
    var summaryFrame: CGRect?
    var reviewHeight: CGFloat?
    private enum CodingKeys: CodingKey {
        case id, title, origin, blocks, example, discussion, discussionFrame, handoff, importedSources, importedFiles
        case attachments, unavailable, workerLinks, marks, collapsed, hidden
    }
    private var boardWidth: CGFloat { max(reviewHeight == nil ? 360 : 560, content.width + 40) }

    // The freeform editor and archived boards also need the whole task name.
    var headerHeight: CGFloat {
        guard handoff != nil else { return 52 }
        let width = boardWidth
        return max(52, HandoffLayout.titleHeight(title, size: 14, width: width - 222) + 22) + (reviewHeight ?? 0)
    }

    var boardBounds: CGRect {
        let rect = world(content)
        let header = headerHeight
        return CGRect(x: rect.minX - 20, y: rect.minY - header, width: boardWidth,
                      height: header + (collapsed ? 0 : rect.height + 20))
    }

    var bounds: CGRect { boardBounds }
}

struct CanvasCamera: Equatable {
    var pan: CGSize
    var zoom: CGFloat
    var viewport: CGSize?

    func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - pan.width) / zoom, y: (point.y - pan.height) / zoom)
    }

    func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * zoom + pan.width, y: point.y * zoom + pan.height)
    }

    // SwiftUI also needs frames where just the board is fading under a stationary camera.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pan == rhs.pan && lhs.zoom == rhs.zoom && lhs.viewport == rhs.viewport &&
            lhs.layoutZoom == rhs.layoutZoom &&
            lhs.entrance?.id == rhs.entrance?.id && lhs.entrance?.offset == rhs.entrance?.offset &&
            lhs.entrance?.opacity == rhs.entrance?.opacity &&
            lhs.flight?.board.id == rhs.flight?.board.id && lhs.flight?.pan == rhs.flight?.pan &&
            lhs.flight?.zoom == rhs.flight?.zoom && lhs.flight?.opacity == rhs.flight?.opacity &&
            lhs.flight?.wireOpacity == rhs.flight?.wireOpacity
    }

    /// Keep hosted content laid out at a stable scale during a camera move.
    var layoutZoom: CGFloat?
    // Only the rendered copy moves during entry. Layout, undo and the saved
    // board always use its final canvas coordinates.
    var entrance: (id: UUID, offset: CGSize, opacity: CGFloat)?
    // The closed report travels above the live canvas. Its captured layout
    // no longer participates in placement, input or persistence.
    var flight: (board: CanvasSpace, pan: CGSize, zoom: CGFloat, opacity: CGFloat, wireOpacity: CGFloat)?

    // Both drawing layers see the same departing board. Keep it out of the
    // live spaces used for input, placement and routing around other boards.
    func includingFlight(_ spaces: [CanvasSpace]) -> [CanvasSpace] {
        guard let flight else { return spaces }
        // The task can reach Done before the last frame. Never mount two
        // sets of hosts for the same report while the archive catches up.
        var result = spaces
        result.removeAll { $0.id == flight.board.id }
        result.append(flight.board)
        return result
    }

    func projection(for id: UUID) -> Self {
        guard let flight, flight.board.id == id else { return self }
        var copy = self
        copy.pan = flight.pan
        copy.zoom = flight.zoom
        return copy
    }

    func displayed(_ space: CanvasSpace) -> CanvasSpace {
        guard let entrance, entrance.id == space.id else { return space }
        var copy = space
        copy.origin.x += entrance.offset.width / zoom
        copy.origin.y += entrance.offset.height / zoom
        return copy
    }

    func opacity(for id: UUID) -> CGFloat {
        if let flight, flight.board.id == id { return flight.opacity }
        guard let entrance, entrance.id == id else { return 1 }
        return entrance.opacity
    }

    func interpolated(to end: Self, by step: CGFloat) -> Self {
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * step }
        return Self(pan: CGSize(width: blend(pan.width, end.pan.width), height: blend(pan.height, end.pan.height)),
                    zoom: blend(zoom, end.zoom), layoutZoom: end.zoom)
    }

    /// Pan only as far as necessary, keeping the task in sight when space allows.
    func revealing(_ rect: CGRect, in area: CGSize) -> Self {
        guard !rect.isNull, area.width > 64, area.height > 64 else { return self }
        let scale = max(ProjectBoard.zoomRange.lowerBound, min(zoom, (area.width-48)/rect.width, (area.height-48)/rect.height))
        let x = min(max(pan.width, 24 - rect.minX * scale), area.width - 24 - rect.maxX * scale)
        let y = min(max(pan.height, 24 - rect.minY * scale), area.height - 24 - rect.maxY * scale)
        return Self(pan: CGSize(width: x, height: y), zoom: scale)
    }

    func screen(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * zoom + pan.width, y: rect.minY * zoom + pan.height,
               width: rect.width * zoom, height: rect.height * zoom)
    }

    func outline(_ space: CanvasSpace) -> CGRect {
        guard space.handoff == nil else { return screen(space.boardBounds) }
        return outline(space.boardBounds)
    }

    func contains(_ point: CGPoint, in space: CanvasSpace) -> Bool {
        outline(space).contains(point)
    }

    func headerHeight(_ space: CanvasSpace) -> CGFloat {
        space.handoff == nil ? 52 : space.headerHeight * zoom
    }

    static let minimumOutlineWidth: CGFloat = 248

    /// Ordinary board controls stay at window scale even when the content shrinks.
    func outline(_ rect: CGRect) -> CGRect {
        var result = screen(rect)
        let extra = 52 * (1 - zoom)
        result.origin.y -= extra
        result.size.height += extra
        result.size.width = max(Self.minimumOutlineWidth, result.width)
        return result
    }

    /// Keep a wide Handoff legible. Pan to evidence outside the first screen.
    static func handoff(_ rect: CGRect, in size: CGSize) -> Self {
        let scale = min(1, max(0.8, (size.width - 48) / rect.width))
        let x = max(8, (size.width - rect.width * scale) / 2)
        let y = max(44, (size.height - rect.height * scale) / 2 + 12)
        return Self(pan: CGSize(width: x - rect.minX * scale, height: y - rect.minY * scale), zoom: scale)
    }

    static func fitting(_ rect: CGRect, in size: CGSize) -> Self {
        let zoom = max(ProjectBoard.zoomRange.lowerBound,
                       min(1, (size.width - 48) / rect.width, (size.height - 116) / max(1, rect.height - 52)))
        var camera = Self(pan: .zero, zoom: zoom)
        let bounds = camera.outline(rect)
        // At minimum zoom a tall document can exceed the viewport. Keep its title
        // below the Boards button and let the owner pan through the rest.
        camera.pan = CGSize(width: max(8, (size.width - bounds.width) / 2) - bounds.minX,
                            height: max(44, (size.height - bounds.height) / 2 + 12) - bounds.minY)
        return camera
    }
}

@MainActor
final class OpenCanvases {
    private var tabs: [URL: CanvasStore] = [:]

    func store(for project: URL?) -> CanvasStore {
        guard let project else { return CanvasStore() }
        if let store = tabs[project] { return store }
        let store = CanvasStore()
        tabs[project] = store
        return store
    }

    func keep(_ projects: [URL]) {
        for project in Array(tabs.keys) where !projects.contains(project) {
            tabs.removeValue(forKey: project)?.flush()
        }
    }
}

@MainActor @Observable
final class CanvasStore {
    let collaboration = CanvasCollaboration()
    private(set) var revision: UInt64 = 0
    private(set) var spaces: [CanvasSpace] = [] {
        didSet { revision &+= 1 }
    }
    // Done owns these boards. Keep the same on-disk array and image files, but
    // exclude them from layout, hit testing, paste targets, menus and undo.
    private(set) var archived: [CanvasSpace] = []
    @ObservationIgnored private var archivedIDs = Set<UUID>()
    private(set) var readOnly = false
    var error: String?
    var pendingText: (board: UUID, block: CanvasBlock)?
    @ObservationIgnored private var readingCopies: [UUID: (original: CanvasBlock, pieces: [CanvasBlock])] = [:]
    @ObservationIgnored private var writingSizes: [UUID: (source: CanvasBlock, height: CGFloat)] = [:]
    var editing: UUID? {
        didSet {
            if let pendingText, editing != pendingText.block.id { self.pendingText = nil }
            if oldValue != editing { textSession = nil }
            if editing != nil { drawing = nil; collaboration.select([], on: nil) }
            if let editing, oldValue != editing,
               let i = spaces.firstIndex(where: { $0.discussion != nil && $0.blocks.contains { $0.id == editing } }),
               let j = spaces[i].blocks.firstIndex(where: { $0.id == editing }), spaces[i].blocks[j].discussionFolded == true {
                spaces[i].blocks[j].discussionFolded = false
                spaces[i].fitWriting(at: j, editing: true)
            }
        }
    }
    var drawing: UUID? {
        didSet { if oldValue != drawing { selected = nil } }
    }
    var tool = CanvasTool.pen
    var ink = CanvasInk.red
    var selected: UUID?
    var reveal: CGRect?
    @ObservationIgnored var obstacles: [CGRect] = []
    // A drag previews geometry without saving intermediate positions or
    // recording an undo step when the title lands on a recipient.
    var discussionPreview: (id: UUID, origin: CGPoint, frame: CGRect?)?

    // A taller review or a stacked gallery can outgrow the gap between
    // reports. Move only presentation copies, keeping saved positions and z-order.
    private var movingBoard: UUID?
    var hideRequest: UUID?
    var closingBoard: UUID?

    // Keep the fading card in its slot for drawing, but release its input
    // regions immediately, including note scrolling and clicks on empty canvas.
    var visibleSpaces: [CanvasSpace] {
        let spaces = renderedSpaces
        guard let closingBoard else { return spaces }
        return spaces.filter { $0.id != closingBoard }
    }

    var hiddenSpaces: [CanvasSpace] {
        spaces.filter { $0.hidden == true && $0.handoff == nil && $0.discussion == nil }
    }

    var renderedSpaces: [CanvasSpace] { layoutSpaces(excluding: nil) }

    private func layoutSpaces(excluding opening: UUID?) -> [CanvasSpace] {
        // Preserve previous turns for edits, patch inheritance and Done.
        // On the canvas each task occupies one place, even after a follow-up.
        var latest = [String: Int]()
        for key in spaces.compactMap(\.handoff) { latest[key.task] = max(latest[key.task] ?? -1, key.turn) }
        for key in pendingHandoffs { latest[key.task] = key.turn }
        var views = spaces.compactMap { space -> CanvasSpace? in
            if space.id == opening { return nil }
            if space.id == closingBoard { return projected(space) }
            if space.hidden == true || space.discussion?.hiddenFromCanvas == true { return nil }
            if let key = space.handoff, activeTasks.contains(key.task), !pendingHandoffs.contains(key) { return nil }
            if let key = space.handoff, key.turn != latest[key.task] { return nil }
            var view = projected(space)
            if let preview = discussionPreview, preview.id == space.id {
                view.origin = preview.origin
                view.discussionFrame = preview.frame
            }
            return view
        }
        let reports = views.indices.filter { views[$0].handoff != nil && views[$0].id != movingBoard }
        guard reports.count > 1 else { return views }
        let frames = reports.map { ($0, views[$0].bounds) }.sorted { $0.1.minY < $1.1.minY }
        var placed = [CGRect]()
        for (index, rect) in frames {
            var frame = rect
            while let above = placed.first(where: { frame.intersects($0) }) {
                frame.origin.y = above.maxY + 36
            }
            views[index].origin.y += frame.minY - rect.minY
            placed.append(frame)
        }
        return views
    }

    // Measure without the incoming board so a pre-saved Handoff cannot push
    // an already open report out of its slot before we check for a collision.
    func placeForOpening(_ board: inout CanvasSpace, workflow: CGRect? = nil, pages: [CGRect] = []) {
        let shown = projected(board)
        let others = layoutSpaces(excluding: board.id).filter { $0.id != closingBoard }
        let workflow = workflow ?? (workflowFrame.isNull ? obstacles.first ?? .null : workflowFrame)
        let discussion = shown.discussion != nil && !shown.collapsed
        var camera = collaboration.camera ?? CanvasCamera(pan: .zero, zoom: 1)
        let size = camera.viewport ?? CGSize(width: 1280, height: 760)
        // Ordinary headers keep a fixed height in window points. Allow for
        // their largest footprint both now and when the camera fits the board.
        if discussion {
            camera = .discussion(shown, in: size, keeping: camera)
        } else {
            let target = shown.handoff == nil ? CanvasCamera.fitting(shown.bounds, in: size)
                : CanvasCamera.handoff(shown.bounds, in: size)
            if target.zoom < camera.zoom { camera = target }
        }
        var walls = camera.discussionObstacles(others, excluding: board.id,
                                               workflow: workflow.isInfinite ? .null : workflow, in: size)
        walls += pages.filter { !$0.isNull && !$0.isInfinite }.map(camera.screen)
        let frame = discussion
            ? DiscussionLayout.reservation(shown, camera: camera, viewport: size) : camera.outline(shown)
        guard walls.contains(where: { $0.intersects(frame) }) else { return }
        // Retain the canvas gaps when zooming out to see neighbouring boards.
        // The ordinary board's header stays at window scale, unlike a report.
        let margin = max(24, (shown.handoff == nil ? 100 : 48) * camera.zoom)
        let free = NodeLayout.nearestSpace(frame, among: walls, viewport: CGRect(origin: .zero, size: size), margin: margin)
        board.origin.x += (free.minX - frame.minX) / camera.zoom
        board.origin.y += (free.minY - frame.minY) / camera.zoom
    }

    // Opening a saved board is independent of the owner's undo history.
    func placeOpenedBoard(_ id: UUID, workflow: CGRect? = nil, pages: [CGRect] = []) {
        guard !readOnly, let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        var board = spaces[index]
        placeForOpening(&board, workflow: workflow, pages: pages)
        guard board.origin != spaces[index].origin else { return }
        spaces[index].origin = board.origin
        save()
    }

    func releaseInput(on board: CanvasSpace) {
        if active == board.id { active = nil }
        if drawing == board.id { drawing = nil }
        if pendingText?.board == board.id || board.blocks.contains(where: { $0.id == editing }) { editing = nil }
        if collaboration.selectionBoard == board.id { collaboration.select([], on: nil) }
        if collaboration.focusChat == board.id { collaboration.focusChat = nil }
    }

    // Visibility is independent of edits, removal history and ongoing discussions.
    func setHidden(_ hidden: Bool, on id: UUID) -> Bool {
        guard !readOnly, let index = spaces.firstIndex(where: { $0.id == id }) else { return false }
        guard spaces[index].handoff == nil, spaces[index].discussion == nil else { return false }
        let previous = spaces[index]
        var board = previous
        board.hidden = hidden ? true : nil
        if !hidden { placeForOpening(&board) }
        spaces[index] = board
        save()
        if directory != nil && unsaved {
            spaces[index] = previous
            return false
        }
        return true
    }

    func reopen(_ id: UUID) {
        guard !readOnly, let board = space(id) else { return }
        if board.hidden == true, !setHidden(false, on: id) { return }
        active = id
        drawing = nil
        focus = space(id)?.bounds
    }

    func moveBoard(_ space: CanvasSpace, by delta: CGSize, final: Bool) {
        let start = movingBoard != space.id
        if start && delta == .zero && space.handoff != nil { return }
        movingBoard = final ? nil : space.id
        raise(space.id, block: nil)
        change(space.id, save: final) { board in
            if start { board.origin.y = space.origin.y - (space.reviewHeight ?? 0) }
            board.origin.x += delta.width
            board.origin.y += delta.height
        }
    }

    var reportWidth: CGFloat = 1000
    var expandedReports = Set<UUID>()
    var gallerySelection = [UUID: UUID]()
    var reviewHeights: [UUID: CGFloat] = [:]

    func measureReview(_ height: CGFloat, on board: CanvasSpace) {
        guard height > 0 else { return }
        let first = reviewHeights[board.id] == nil
        reviewHeights[board.id] = height
        // The feedback row is estimated until its first SwiftUI layout.
        if first, height > (board.reviewHeight ?? 0), board.id != closingBoard {
            placeOpenedBoard(board.id)
        }
    }

    func showBoard(_ id: UUID, expanded: Bool, center: Bool = true) {
        guard let board = space(id), board.handoff != nil else { return }
        let changed = expandedReports.contains(id) != expanded
        if expanded { expandedReports.insert(id) }
        else {
            if drawing == id { drawing = nil }
            if board.blocks.contains(where: { $0.id == editing }) { editing = nil }
            expandedReports.remove(id)
        }
        if changed { placeOpenedBoard(id) }
        if center, let current = space(id) { focus = presented(current).bounds }
    }

    func presented(_ space: CanvasSpace) -> CanvasSpace {
        if space.handoff != nil, let shown = visibleSpaces.first(where: { $0.id == space.id }) { return shown }
        return projected(space)
    }

    private func projected(_ space: CanvasSpace) -> CanvasSpace {
        var copy = space
        if space.discussion != nil {
            if let pendingText, pendingText.board == space.id {
                if copy.discussionFrame == nil { copy.discussionFrame = copy.content }
                copy.blocks.append(pendingText.block)
            }
            if let height = collaboration.composerHeights[space.id] { copy.composerHeight = height }
        }
        guard let key = space.handoff else { return copy }
        if !expandedReports.contains(space.id), drawing != space.id {
            let frame = space.content
            let size = ReportSummary.size(for: space, width: reportWidth)
            copy.summaryFrame = CGRect(origin: frame.origin, size: size)
        }
        let fadingReview = closingBoard == space.id && activeTasks.contains(key.task)
        guard !space.collapsed, pendingHandoffs.contains(key) || fadingReview else { return copy }
        let estimate: CGFloat = copy.summaryFrame == nil ? (copy.content.width >= 960 ? 54 : 90)
            : copy.content.width < 660 ? 180 : 96
        let height = reviewHeights[space.id] ?? estimate
        copy.origin.y += height
        copy.reviewHeight = height
        return copy
    }
    /// Live Workflow bounds for the Boards menu.
    @ObservationIgnored var workflowFrame = CGRect.null
    @ObservationIgnored var active: UUID?
    @ObservationIgnored private var textSession: UUID?
    @ObservationIgnored private let images = NSCache<NSUUID, NSImage>()

    func draw(on space: UUID) {
        showBoard(space, expanded: true, center: false)
        editing = nil
        active = space
        selected = nil
        tool = .pen
        drawing = space
        if spaces.first(where: { $0.id == space })?.collapsed == true {
            change(space) { $0.collapsed = false }
        }
    }

    private struct Snapshot {
        let spaces: [CanvasSpace]
        let removed: [Removed]
    }
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    @ObservationIgnored private var dragging = false
    var manipulatingContent: Bool { dragging || drawing != nil || editing != nil }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    private var snapshot: Snapshot { Snapshot(spaces: spaces, removed: removed) }

    private func record() {
        past.append(snapshot)
        if past.count > 80 { past.removeFirst() }
        future.removeAll()
        textSession = nil
    }

    func archiveCompleted(_ tasks: Set<String>) {
        let finished = spaces.filter { $0.handoff.map { tasks.contains($0.task) } == true }
        let removedIDs = removed.compactMap { item -> UUID? in
            guard case .space(let board) = item, let key = board.handoff, tasks.contains(key.task) else { return nil }
            return board.id
        }
        let ids = Set(finished.map(\.id) + removedIDs)
        guard !ids.isEmpty else { return }
        expandedReports.subtract(ids)
        archivedIDs.formUnion(ids)
        if let active, ids.contains(active) { self.active = nil; dragging = false }
        if let drawing, ids.contains(drawing) { self.drawing = nil }
        if finished.contains(where: { $0.blocks.contains { $0.id == editing } }) { editing = nil }
        archived += finished
        spaces.removeAll { ids.contains($0.id) }
        removed.removeAll { ids.contains($0.spaceID) }
        flush()
    }

    func undo(redo: Bool = false) {
        guard !readOnly, let state = redo ? future.popLast() : past.popLast() else { return }
        if redo { past.append(snapshot) } else { future.append(snapshot) }
        editing = nil
        dragging = false
        selected = nil
        let live = spaces
        spaces = state.spaces.filter { !archivedIDs.contains($0.id) }.map { old in
            var restored = old
            if let current = live.first(where: { $0.id == old.id }) {
                restored.hidden = current.hidden
                if let thread = current.discussion { restored.discussion = thread }
            }
            return restored
        }
        // Undoing a local creation must not revoke a board already handed off.
        for board in live where board.discussion?.versions.isEmpty == false && !spaces.contains(where: { $0.id == board.id }) {
            spaces.append(board)
        }
        collaboration.select([], on: nil)
        collaboration.highlights.removeAll()
        removed = state.removed.filter { !archivedIDs.contains($0.spaceID) }
        if !spaces.contains(where: { $0.id == drawing && !$0.collapsed }) { drawing = nil }
        save()
    }

    func setMark(_ mark: CanvasMark, on space: UUID, image: UUID?) {
        func put(_ marks: inout [CanvasMark]?) {
            if let i = marks?.firstIndex(where: { $0.id == mark.id }) { marks?[i] = mark }
            else if marks == nil { marks = [mark] }
            else { marks?.append(mark) }
        }
        guard mark.valid else { return }
        if let image { change(space, image) { put(&$0.marks) } }
        else { change(space) { put(&$0.marks) } }
    }

    func changeSelected(color: CanvasInk? = nil) {
        guard let drawing, let selected else { return }
        func update(_ marks: inout [CanvasMark]?) {
            guard let i = marks?.firstIndex(where: { $0.id == selected }) else { return }
            if let color {
                marks?[i].ink = color
                marks?[i].discussionLink = nil
            }
            else { marks?.remove(at: i) }
        }
        change(drawing) { board in
            update(&board.marks)
            for i in board.blocks.indices { update(&board.blocks[i].marks) }
        }
        if color == nil { self.selected = nil }
    }

    var focus: CGRect?
    var activeTasks: Set<String> = []
    var pendingHandoffs: Set<HandoffBoardID> = []
    private var directory: URL?
    private enum Removed {
        case space(CanvasSpace)
        case block(UUID, CanvasBlock)

        var spaceID: UUID {
            switch self {
            case .space(let board): board.id
            case .block(let id, _): id
            }
        }
    }
    private var removed: [Removed] = []
    var canRestore: Bool { !removed.isEmpty }

    func open(_ directory: URL) {
        guard self.directory == nil else { return }
        self.directory = directory
        let file = directory.appendingPathComponent("canvas.json")
        do {
            let saved = try JSONDecoder().decode([CanvasSpace].self, from: Data(contentsOf: file))
            let marks = saved.flatMap { $0.marks ?? [] } + saved.flatMap { $0.blocks }.flatMap { $0.marks ?? [] }
            let ids = marks.map(\.id) + saved.flatMap { [$0.id] + $0.blocks.map(\.id) }
            guard marks.allSatisfy(\.valid), Set(ids).count == ids.count,
                  saved.allSatisfy({ $0.blocks.allSatisfy { $0.frame.width > 0 && $0.frame.height > 0 } })
            else { throw CocoaError(.fileReadCorruptFile) }
            spaces = saved
            for i in spaces.indices where spaces[i].discussion != nil && spaces[i].blocks.count == 1 {
                spaces[i].prepareWriting()
                if spaces[i].blocks.count > 1 {
                    readingCopies[spaces[i].id] = (saved[i].blocks[0], spaces[i].blocks)
                }
            }
            // A discussion runner never survives relaunch. Keep a newer draft if one exists.
            for i in spaces.indices {
                guard var thread = spaces[i].discussion, let last = thread.messages.last,
                      last.answer == nil else { continue }
                thread.restore(last)
                spaces[i].discussion = thread
            }
            // Restore is available while the tab is open. Retire only our own orphan
            // images after successfully reading the document on its next open.
            let folder = directory.appendingPathComponent("CanvasImages")
            let versions = saved.flatMap { $0.discussion?.versions ?? [] }
            let retained = Set((saved.flatMap(\.blocks) + versions.flatMap(\.blocks)).compactMap(\.imageID))
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
            for file in files {
                guard let id = UUID(uuidString: file.lastPathComponent), !retained.contains(id),
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        } catch CocoaError.fileReadNoSuchFile {
            // A new project has no extra boards.
        } catch {
            readOnly = true
            self.error = "Couldn’t open boards. The saved file is unchanged. " + error.localizedDescription
        }
    }

    func attachmentURL(_ file: CanvasFile) -> URL? {
        guard !file.name.contains("/"), !file.name.utf8.contains(0), Consilium.Snapshot.safe(file.name),
              CanvasStore.discussionAttachmentTypes.contains((file.name as NSString).pathExtension.lowercased()) else { return nil }
        return directory?.appendingPathComponent("CanvasFiles/\(file.id.uuidString)/\(file.name)")
    }

    func attachments(_ board: CanvasSpace) -> [URL] {
        (board.attachments ?? []).compactMap { attachmentURL($0) }
    }

    private func imageURL(_ id: UUID) -> URL? {
        directory?.appendingPathComponent("CanvasImages/\(id.uuidString)")
    }

    func image(_ block: CanvasBlock) -> NSImage? {
        if let bytes = block.imageData { return NSImage(data: bytes) }
        guard let id = block.imageID, let url = imageURL(id) else { return nil }
        if let image = images.object(forKey: id as NSUUID) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        images.totalCostLimit = 96 * 1024 * 1024
        images.setObject(image, forKey: id as NSUUID, cost: image.representations.first.map {
            $0.pixelsWide * $0.pixelsHigh * 4
        } ?? 1)
        return image
    }

    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    func updateText(_ text: String, space: UUID, block: UUID) {
        if commitPendingText(text, space: space, block: block) { textSession = block; return }
        guard let i = spaces.firstIndex(where: { $0.id == space }),
              let j = spaces[i].blocks.firstIndex(where: { $0.id == block }),
              spaces[i].blocks[j].text != text else { return }
        if editing == block, textSession == block, spaces[i].discussion != nil,
           spaces[i].blocks[j].title.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let previous = past.last?.spaces.first(where: { $0.id == space }),
           !previous.blocks.contains(where: { $0.id == block }) {
            // Erasing a just-created note returns to the unsaved caret. Do
            // not erase changes to the conversation made during the edit.
            var note = spaces[i].blocks.remove(at: j)
            note.text = text
            note.frame.size.height = 40
            let frames = Dictionary(uniqueKeysWithValues: previous.blocks.map { ($0.id, $0.frame) })
            for k in spaces[i].blocks.indices {
                if let frame = frames[spaces[i].blocks[k].id] { spaces[i].blocks[k].frame = frame }
            }
            spaces[i].discussionFrame = previous.discussionFrame
            pendingText = (space, note)
            past.removeLast()
            textSession = nil
            save()
            return
        }
        active = space
        if textSession != block || editing == nil { record(); textSession = block }
        collaboration.highlights[space]?.remove(block)
        spaces[i].blocks[j].text = text
        if spaces[i].discussion != nil {
            spaces[i].blocks[j].discussionEdited = true
            spaces[i].blocks[j].discussionFolded = nil
            spaces[i].fitWriting(at: j, editing: editing == block, growOnly: true)
        }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { self?.save() }
        }
    }

    func flush() {
        if unsaved || pendingSave != nil { save() }
    }

    func endPageEditing(_ board: CanvasSpace) -> Bool {
        guard !readOnly, NSApp.keyWindow?.makeFirstResponder(nil) != false else { return false }
        releaseInput(on: board)
        return true
    }

    func closeDiscussion(_ id: UUID) {
        guard let board = space(id), let thread = board.discussion, thread.hiddenFromCanvas != true,
              endPageEditing(board) else { return }
        // Save the visibility change and any pending draft in the same write.
        updateDiscussion(id) { $0.hiddenFromCanvas = true }
        guard error == nil else {
            if let i = spaces.firstIndex(where: { $0.id == id }) { spaces[i].discussion?.hiddenFromCanvas = nil }
            return
        }
        if collaboration.activeChat == id { collaboration.activeChat = nil }
        if collaboration.focusChat == id { collaboration.focusChat = nil }
        if collaboration.selectionBoard == id { collaboration.select([], on: nil) }
    }

    func openDiscussion(_ id: UUID) {
        guard !readOnly, let index = spaces.firstIndex(where: { $0.id == id }),
              let thread = spaces[index].discussion else { return }
        var board = spaces[index]
        guard thread.hiddenFromCanvas == true else { focus = board.bounds; return }
        activateDiscussion(&board, at: index)
    }

    // A question submitted on empty canvas has a provisional board. Retire
    // only its untouched creation step, never a draft, drawing or shared page.
    func openSearchResult(_ id: UUID, from source: UUID, creating: Bool, member: SupportMember) -> Bool {
        guard !readOnly, id != source, let i = spaces.firstIndex(where: { $0.id == id && $0.handoff == nil }),
              let j = spaces.firstIndex(where: { $0.id == source }), let thread = spaces[j].discussion else { return false }
        let discard = creating && thread.messages.count == 1 && thread.messages[0].files.isEmpty &&
            thread.versions.isEmpty && !spaces[j].hasDiscussionDraft && spaces[j].blocks.isEmpty &&
            spaces[j].marks?.isEmpty != false && future.isEmpty && past.last?.spaces.contains { $0.id == source } == false
        let before = spaces
        if spaces[i].discussion == nil {
            // Bring the chat to the original freeform board, retaining its blocks and coordinates.
            spaces[i].discussionFrame = spaces[i].content
            spaces[i].discussion = CanvasDiscussion(member: member)
        }
        spaces[i].hidden = nil
        spaces[i].discussion?.hiddenFromCanvas = nil
        if discard { spaces.remove(at: j) }
        else { spaces[j].discussion?.finish(before[i].title) }
        save()
        if directory != nil && unsaved {
            spaces = before
            return false
        }
        if discard {
            past.removeLast()
            collaboration.composerHeights[source] = nil
        }
        collaboration.select([], on: nil)
        // Discarding the provisional board can shift the search result.
        let index = discard && j < i ? i - 1 : i
        var board = spaces[index]
        activateDiscussion(&board, at: index)
        collaboration.focusChat = id
        return true
    }

    private func activateDiscussion(_ board: inout CanvasSpace, at index: Int) {
        let id = board.id
        drawing = nil
        if board.collapsed { record() }
        board.discussion?.hiddenFromCanvas = nil
        board.collapsed = false
        placeForOpening(&board)
        spaces[index] = board
        save()
        active = id
        collaboration.activeChat = id
        if collaboration.camera?.viewport != nil { reveal = board.bounds }
        else { focus = board.bounds }
    }

    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let directory, !readOnly else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            func saveMedia(_ spaces: inout [CanvasSpace]) throws {
                for i in spaces.indices {
                    for j in (spaces[i].attachments ?? []).indices {
                        guard let file = spaces[i].attachments?[j], let bytes = file.data else { continue }
                        guard let url = attachmentURL(file) else { throw CocoaError(.fileWriteInvalidFileName) }
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                                attributes: [.posixPermissions: 0o700])
                        try bytes.write(to: url, options: .atomic)
                        spaces[i].attachments?[j].data = nil
                    }
                    for j in spaces[i].blocks.indices {
                        guard let bytes = spaces[i].blocks[j].imageData,
                              let url = imageURL(spaces[i].blocks[j].id) else { continue }
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: url, options: .atomic)
                        spaces[i].blocks[j].imageID = spaces[i].blocks[j].id
                        spaces[i].blocks[j].imageData = nil
                    }
                }
            }
            try saveMedia(&spaces)
            if archived.contains(where: { $0.blocks.contains { $0.imageData != nil } || $0.attachments?.contains { $0.data != nil } == true }) {
                try saveMedia(&archived)
            }
            // Merely opening a project or changing a different board must not
            // rewrite a previous reply. Persist the pieces on the first edit.
            let saved = spaces.map { space -> CanvasSpace in
                guard let copy = readingCopies[space.id], space.marks?.isEmpty != false,
                      space.discussion?.versions.isEmpty == true, copy.pieces.count == space.blocks.count,
                      zip(copy.pieces, space.blocks).allSatisfy({ a, b in
                          a.id == b.id && a.frame == b.frame && a.text == b.text && a.title == b.title &&
                          b.discussionEdited != true && b.discussionFile == nil && b.discussionLayout == nil &&
                          b.marks?.isEmpty != false && a.discussionFolded == b.discussionFolded && !b.collapsed
                      }) else { return space }
                var original = space
                original.blocks = [copy.original]
                return original
            }
            try JSONEncoder().encode(saved + archived).write(to: directory.appendingPathComponent("canvas.json"), options: .atomic)
            unsaved = false
            error = nil
        } catch {
            unsaved = true
            self.error = "Boards not saved. " + error.localizedDescription
        }
    }

    // Canvas undo must not rewind conversations or deliveries.
    func updateDiscussion(_ id: UUID, draft: Bool = false, _ change: (inout CanvasDiscussion) -> Void) {
        guard !readOnly, let i = spaces.firstIndex(where: { $0.id == id }),
              var thread = spaces[i].discussion else { return }
        change(&thread)
        spaces[i].discussion = thread
        unsaved = true
        if draft {
            pendingSave?.cancel()
            pendingSave = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                if !Task.isCancelled { self?.save() }
            }
        } else { save() }
    }

    func add(_ space: CanvasSpace, preservingHistory: Bool = false) {
        if !preservingHistory {
            record()
            active = space.id
        }
        spaces.append(space)
        save()
        // A background import is independent of every pending owner edit.
        // Match all undo/redo states using the persisted media IDs.
        if preservingHistory, let saved = spaces.last {
            func includingBoard(_ state: Snapshot) -> Snapshot {
                Snapshot(spaces: state.spaces + [saved], removed: state.removed)
            }
            past = past.map(includingBoard)
            future = future.map(includingBoard)
        }
    }

    // If Undo or Remove hid an owner-created board, only the owner may
    // restore it. A second board for the same turn would duplicate it on Redo.
    func hasHandoffHistory(_ key: HandoffBoardID) -> Bool {
        func matches(_ item: Removed) -> Bool {
            if case .space(let board) = item { return board.handoff == key }
            return false
        }
        func recorded(_ state: Snapshot) -> Bool {
            state.spaces.contains { $0.handoff == key } || state.removed.contains(where: matches)
        }
        return removed.contains(where: matches) || past.contains(where: recorded) || future.contains(where: recorded)
    }

    // A GitHub merge already in flight cannot be recalled. Keep its saved
    // evidence in Done if the board disappeared while awaiting the response.
    func archiveIfMissing(_ board: CanvasSpace) {
        guard let key = board.handoff, !spaces.contains(where: { $0.handoff == key }),
              !archived.contains(where: { $0.handoff == key }) else { return }
        archivedIDs.insert(board.id)
        removed.removeAll { $0.spaceID == board.id }
        archived.append(board)
        save()
    }

    func change(_ id: UUID, save now: Bool = true, _ update: (inout CanvasSpace) -> Void) {
        guard let i = spaces.firstIndex(where: { $0.id == id }) else { return }
        if !dragging { record() }
        if !now { unsaved = true }
        dragging = !now
        active = id
        let wasCollapsed = spaces[i].collapsed
        update(&spaces[i])
        // The chevron, drawing tools and adding a note can all unfold a board.
        if wasCollapsed && !spaces[i].collapsed {
            var board = spaces[i]
            placeForOpening(&board)
            spaces[i].origin = board.origin
        }
        if spaces[i].collapsed && drawing == id { drawing = nil }
        if now { save() }
    }

    func change(_ space: UUID, _ id: UUID, save now: Bool = true, _ update: (inout CanvasBlock) -> Void) {
        change(space, save: now) { board in
            guard let j = board.blocks.firstIndex(where: { $0.id == id }) else { return }
            update(&board.blocks[j])
        }
    }

    func raise(_ id: UUID, block: UUID?) {
        guard let i = spaces.firstIndex(where: { $0.id == id }) else { return }
        if !dragging { record(); dragging = true }
        if let block, spaces[i].blocks.last?.id != block,
           let j = spaces[i].blocks.firstIndex(where: { $0.id == block }) {
            let item = spaces[i].blocks.remove(at: j)
            spaces[i].blocks.append(item)
        }
        if spaces.last?.id != id {
            let space = spaces.remove(at: i)
            spaces.append(space)
        }
    }

    // Commit the board and its chat together after the gesture. During a drag
    // only the object under the cursor moves. Ordinary boards keep their own layout.
    func adjustBoard(_ id: UUID, final: Bool = true, _ edit: (inout CanvasSpace) -> Void) {
        guard final, var board = space(id), board.discussion != nil else {
            change(id, save: final, edit)
            return
        }
        edit(&board)
        collaboration.activeChat = id
        if let camera = collaboration.camera, let size = camera.viewport {
            let walls = camera.discussionObstacles(visibleSpaces, excluding: id, workflow: workflowFrame)
            DiscussionLayout.reserve(&board, camera: camera, viewport: size, obstacles: walls)
            let shown = projected(board)
            let frame = camera.outline(shown)
            let lane = DiscussionLayout(board: frame, viewport: size, obstacles: walls,
                                        zoom: camera.zoom, chatHeight: shown.composerHeight)
            if !CGRect(origin: .zero, size: size).contains(frame.union(lane.chat)) { reveal = board.bounds }
        }
        change(id) { $0 = board }
    }

    func resizeBlock(_ id: UUID, on space: UUID, by delta: CGSize, final: Bool) {
        raise(space, block: id)
        adjustBoard(space, final: final) { board in
            guard let index = board.blocks.firstIndex(where: { $0.id == id }) else { return }
            let frame = board.blocks[index].frame
            let writing = board.discussion != nil && !board.blocks[index].isImage
            board.blocks[index].frame.size = CGSize(width: max(writing ? 160 : 240, frame.width + delta.width),
                                                    height: max(writing ? 40 : 156, frame.height + delta.height))
            if writing && final { board.fitWriting(at: index, growOnly: true) }
        }
    }

    func moveBlock(_ id: UUID, on space: UUID, by delta: CGSize, final: Bool) {
        raise(space, block: id)
        adjustBoard(space, final: final) { board in
            let group = board.blocks.first { $0.id == id }?.worker?.group
            let picked = collaboration.selectionBoard == space && collaboration.selection.contains(id)
                ? collaboration.selection : []
            for i in board.blocks.indices where board.blocks[i].id == id || picked.contains(board.blocks[i].id) ||
                (group != nil && board.blocks[i].worker?.group == group) {
                board.blocks[i].frame.origin.x += delta.width
                board.blocks[i].frame.origin.y += delta.height
            }
        }
    }

    func remove(_ space: UUID, block: UUID? = nil) {
        guard let i = spaces.firstIndex(where: { $0.id == space }) else { return }
        if collaboration.selectionBoard == space { collaboration.select([], on: nil) }
        if let block {
            guard let j = spaces[i].blocks.firstIndex(where: { $0.id == block }) else { return }
            record()
            removed.append(.block(space, spaces[i].blocks.remove(at: j)))
        } else {
            record()
            if drawing == space { drawing = nil }
            removed.append(.space(spaces.remove(at: i)))
        }
        editing = nil
        save()
    }

    func recoverHandoff(_ key: HandoffBoardID) {
        guard let index = removed.lastIndex(where: { value in
            if case let .space(board) = value { return board.handoff == key }
            return false
        }), case let .space(board) = removed[index] else { return }
        add(board)
        removed.remove(at: index)
    }

    func restore() {
        guard let item = removed.last else { return }
        switch item {
        case .space(var space):
            placeForOpening(&space)
            add(space)
            focus = presented(space).bounds
        case .block(let id, let block):
            change(id) { $0.collapsed = false; $0.blocks.append(block) }
            focus = visibleSpaces.first { $0.id == id }?.world(block.visibleFrame)
        }
        removed.removeLast()
    }

    func insert(_ block: CanvasBlock, into id: UUID, at point: CGPoint? = nil) {
        showBoard(id, expanded: true, center: false)
        guard let board = visibleSpaces.first(where: { $0.id == id }) else { return }
        let avoid = obstacles + visibleSpaces.filter { $0.id != id }.map(\.bounds)
        let occupied = board.blocks.map(\.visibleFrame) + (board.marks ?? []).map(\.extent)
        var next = block
        if let point {
            next.frame.origin = CGPoint(x: point.x - board.origin.x - next.frame.width/2,
                                        y: point.y - board.origin.y - next.frame.height/2)
        } else if board.discussion != nil {
            next.frame.origin = board.nextDiscussionBlock(size: next.frame.size)
        } else if !occupied.isEmpty {
            next.frame.origin = CGPoint(x: board.content.minX, y: board.content.maxY + 24)
        }
        // Prefer a nearby free slot. Extending an existing board down can cover Workflow.
        func clear(_ frame: CGRect) -> Bool {
            !occupied.contains { $0.insetBy(dx: -12, dy: -12).intersects(frame) }
                && !avoid.contains { $0.insetBy(dx: -24, dy: -56).intersects(board.world(frame)) }
        }
        if !clear(next.frame), !occupied.isEmpty {
            next.frame.origin = CGPoint(x: board.content.maxX + 24, y: board.content.minY)
            if !clear(next.frame) {
                next.frame.origin = CGPoint(x: board.content.minX, y: board.content.minY - next.frame.height - 24)
            }
        }
        while let hit = avoid.first(where: { $0.insetBy(dx: -24, dy: -56).intersects(board.world(next.frame)) }) {
            next.frame.origin.y = hit.minY - board.origin.y - next.frame.height - 76
        }
        adjustBoard(id) { $0.collapsed = false; $0.blocks.append(next) }
        if board.discussion == nil { reveal = board.world(next.frame).insetBy(dx: -20, dy: -20) }
        editing = block.isImage ? nil : block.id
    }

    func create(_ example: Int?, workflow: CGRect, pages: [CGRect]) {
        var board = example.map { CanvasExamples.space(index: $0) } ?? CanvasSpace(title: "Board \(spaces.count + 1)")
        board.example = example
        let anchor = workflow.isNull || workflow.isInfinite ? CGPoint.zero : workflow.origin
        board.origin.x = anchor.x - board.content.minX
        board.origin.y = anchor.y - 180 - board.content.maxY
        drawing = nil
        placeForOpening(&board, workflow: workflow, pages: pages)
        add(board)
        focus = board.bounds
    }

    func insertImage(_ bytes: Data, title: String, into id: UUID?, at point: CGPoint? = nil) {
        guard !readOnly else { return }
        guard let image = NSImage(data: bytes), image.isValid, image.size.width > 0, image.size.height > 0 else {
            error = "Couldn’t open this image."
            return
        }
        if id == nil, spaces.isEmpty, let workflow = obstacles.first, !workflow.isNull {
            create(nil, workflow: workflow, pages: Array(obstacles.dropFirst()))
            focus = nil
        }
        guard let target = id ?? spaces.last?.id else { return }
        let frame = CGRect(x: 0, y: 0, width: 480, height: min(660, max(156, 38 + 480 * image.size.height / image.size.width)))
        insert(CanvasBlock(title: title, frame: frame, imageData: bytes), into: target, at: point)
    }

    func copyImage(_ block: CanvasBlock, to board: NSPasteboard = .general) {
        guard let original = image(block), let data = block.png(original) else {
            error = "Couldn’t copy this image."
            return
        }
        board.clearContents()
        if !board.setData(data, forType: .png) { error = "Couldn’t copy this image." }
    }

    func readImage(_ url: URL, into id: UUID?, at point: CGPoint? = nil) {
        guard url.isFileURL else { return }
        do {
            try insertImage(Data(contentsOf: url, options: .mappedIfSafe), title: url.deletingPathExtension().lastPathComponent,
                            into: id, at: point)
        } catch { self.error = "Couldn’t add image. " + error.localizedDescription }
    }

    @discardableResult func pasteImage(from board: NSPasteboard, into id: UUID?) -> Bool {
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first,
           UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            readImage(url, into: id)
            return true
        }
        guard board.string(forType: .string) == nil,
              let data = board.data(forType: .png) ?? board.data(forType: .tiff) else { return false }
        insertImage(data, title: "Image", into: id)
        return true
    }

    func importImage(into id: UUID) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Add Image"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.readImage(url, into: id)
        }
    }
}

extension CanvasStore {
    // Measure only when the content changes. Camera movement should never
    // parse Markdown. Keep a scroll fallback for older constrained notes.
    private func needsTextScroll(_ block: CanvasBlock) -> Bool {
        guard !block.collapsed && !block.isImage && !block.isPin else { return false }
        if block.id == editing { return true }
        if let prior = writingSizes[block.id] {
            let old = prior.source
            if old.text == block.text && old.title == block.title && old.frame.width == block.frame.width &&
                old.discussionFolded == block.discussionFolded && old.discussionLayout == block.discussionLayout &&
                old.discussionFile == block.discussionFile {
                return prior.height > block.frame.height
            }
        }
        let height = block.writingHeight()
        if writingSizes.count > 512 { writingSizes.removeAll(keepingCapacity: true) }
        writingSizes[block.id] = (block, height)
        return height > block.frame.height
    }

    func notes(_ camera: CanvasCamera) -> [CGRect] {
        visibleSpaces.filter { !$0.collapsed }.flatMap { board -> [CGRect] in
            let space = camera.displayed(board)
            var areas = [CGRect]()
            if let h = space.reviewHeight {
                let frame = space.bounds
                areas.append(camera.screen(CGRect(x: frame.minX, y: frame.minY + space.headerHeight - h,
                                                  width: frame.width, height: h)))
            }
            if let frame = space.summaryFrame { return areas + [camera.screen(space.world(frame))] }
            if space.discussion != nil {
                return space.blocks.filter { needsTextScroll($0) }.map { camera.screen(space.world($0.frame)) }
            }
            return areas + space.blocks.filter { !$0.collapsed && !$0.isImage }.map {
                let header = space.discussion == nil ? 38 : CanvasBlock.discussionHeader($0.title, width: $0.frame.width)
                return camera.screen(space.world($0.frame).insetBy(dx: 0, dy: header / 2).offsetBy(dx: 0, dy: header / 2))
            }
        }
    }
}
