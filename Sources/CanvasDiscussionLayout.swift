import Foundation

/// Lay out only the new part of the drawing. The first incoming edge determines
/// placement. Cross-links are drawn afterwards and cannot move an existing note.
private struct DiscussionBranch {
    let root: CanvasBlock
    let children: [DiscussionBranch]

    init(_ block: CanvasBlock, notes: [CanvasBlock], parents: [UUID: UUID], placed: inout Set<UUID>) {
        root = block
        placed.insert(block.id)
        var branches: [DiscussionBranch] = []
        for child in notes where parents[child.id] == block.id && !placed.contains(child.id) {
            branches.append(DiscussionBranch(child, notes: notes, parents: parents, placed: &placed))
        }
        children = branches
    }

    struct Drawing {
        var frames: [UUID: CGRect]
        var size: CGSize
        var cost: CGFloat { max(size.width / 1.5, size.height) }
    }

    // Measure both directions with actual Markdown and diagram sizes. Center
    // each parent on its own children, leaving a clear gutter for the arrows.
    func drawing(across: Bool) -> Drawing {
        let branches = children.map { $0.drawing(across: across) }
        let axis: KeyPath<CGSize, CGFloat> = across ? \.height : \.width
        let span = branches.reduce(CGFloat.zero) { $0 + $1.size[keyPath: axis] } + CGFloat(max(0, branches.count - 1)) * 24
        let length = root.frame.size[keyPath: axis]
        let offset = max(0, (span - length) / 2)
        let frame = CGRect(origin: across ? CGPoint(x: 0, y: offset) : CGPoint(x: offset, y: 0), size: root.frame.size)
        var drawing = Drawing(frames: [root.id: frame], size: CGSize(width: frame.maxX, height: frame.maxY))
        var cursor = max(0, (length - span) / 2)
        for branch in branches {
            let dx = across ? frame.maxX + 64 : cursor
            let dy = across ? cursor : frame.maxY + 52
            for (id, rect) in branch.frames { drawing.frames[id] = rect.offsetBy(dx: dx, dy: dy) }
            drawing.size.width = max(drawing.size.width, dx + branch.size.width)
            drawing.size.height = max(drawing.size.height, dy + branch.size.height)
            cursor += branch.size[keyPath: axis] + 24
        }
        return drawing
    }
}

extension CanvasSpace {
    mutating func placeDiscussionBlocks(_ notes: [CanvasBlock], parents: [UUID: UUID]) -> [UUID: Bool] {
        let ids = Set(notes.map(\.id))
        let roots = notes.filter { note in parents[note.id].map { !ids.contains($0) } ?? true }
        // Place the point before its supporting pin, keeping reply order in
        // storage and honoring all explicit graph relationships.
        let ordered = parents.isEmpty ? roots.filter { !$0.isPin } + roots.filter(\.isPin) : roots
        var placed: Set<UUID> = []
        var reserved: [CGRect] = []
        var frames: [UUID: CGRect] = [:]
        var horizontal: [UUID: Bool] = [:]
        // A cycle has no root. Start it at the first unplaced note in reply order.
        for root in ordered + notes where !placed.contains(root.id) {
            let branch = DiscussionBranch(root, notes: notes, parents: parents, placed: &placed)
            let down = branch.drawing(across: false)
            let right = branch.drawing(across: true)
            let across = right.cost < down.cost
            let drawing = across ? right : down
            let anchor = blocks.first { $0.id == parents[root.id] }?.frame
            let origin = nextDiscussionBlock(size: drawing.size, near: anchor, reserving: reserved)
            reserved.append(CGRect(origin: origin, size: drawing.size))
            for (id, rect) in drawing.frames {
                frames[id] = rect.offsetBy(dx: origin.x, dy: origin.y)
                if id != root.id { horizontal[id] = across }
            }
        }
        // Keep reply order for selection, persistence and future turns.
        for var note in notes {
            if let frame = frames[note.id] { note.frame = frame }
            blocks.append(note)
        }
        return horizontal
    }
}

/// Measure the conversation in canvas points. Project it into the same window
/// coordinates as the board outline for placement, hit testing and routing.
struct DiscussionLayout {
    static let defaultBody = CGSize(width: 724, height: 408)
    private static let margin: CGFloat = 12
    private static let gap: CGFloat = 14
    private static let minimumChatWidth: CGFloat = 264
    private static let maximumChatWidth: CGFloat = 340

    // The close button sits above the first question. The caret lines up
    // with the model icon and the follow-up editor at every canvas zoom.
    private static let draftHeader: CGFloat = 28 + 12
    static let draftLine: CGFloat = 22
    static let draftCaret = CGPoint(x: 18, y: draftHeader + 16 + draftLine / 2)
    static let draftChrome = draftHeader + 16 + 6 + 5 + 28 + 10

    /// Reserve room for the first question, including wrapped lines. Keeping
    /// the width stable avoids a resize loop as the text view measures itself.
    static func draftArea(at point: CGPoint, viewport: CGSize, obstacles: [CGRect]) -> CGRect {
        let safe = CGRect(origin: .zero, size: viewport).insetBy(dx: margin, dy: margin)
        let minimum = min(200, safe.width)
        let minimumHeight = draftChrome + draftLine
        let height = max(minimumHeight, min(draftChrome + 10 * draftLine, safe.height))
        let top = max(safe.minY, min(point.y - draftCaret.y, safe.maxY - height))
        let start = CGRect(x: max(safe.minX, min(point.x - draftCaret.x, safe.maxX - minimum)),
                           y: top, width: minimum, height: height)
        var left = safe.minX, right = safe.maxX, bottom = start.maxY
        var y = top
        for wall in obstacles where wall.maxY + gap > top && wall.minY - gap < start.maxY {
            if wall.maxX <= point.x { left = max(left, wall.maxX + gap) }
            else if wall.minX >= point.x { right = min(right, wall.minX - gap) }
            else if wall.minY >= point.y { bottom = min(bottom, wall.minY - gap) }
            else { y = max(y, wall.maxY + gap) }
        }
        let x = max(left, min(start.minX, right - minimum))
        if right - x >= minimum && bottom - y >= minimumHeight {
            return CGRect(x: x, y: y, width: min(maximumChatWidth, right - x), height: min(height, bottom - y))
        }
        return NodeLayout.nearestSpace(start, among: obstacles, viewport: safe)
    }

    // Choose the wrapping width once per window size, before applying zoom.
    static func laneWidth(in size: CGSize) -> CGFloat {
        min(maximumChatWidth + gap, max(minimumChatWidth + gap, floor(size.width * 0.29)))
    }

    static func place(_ board: inout CanvasSpace, at point: CGPoint, camera: CanvasCamera, viewport: CGSize) {
        let click = camera.screen(point)
        let limit = viewport.width - margin - laneWidth(in: viewport) * camera.zoom
        let minimum = max(CanvasCamera.minimumOutlineWidth, 360 * camera.zoom)
        let titleX = max(margin, click.x - 18)
        // Fit the title near the click. At the right edge slide the pair left together.
        let width = max(minimum, limit - titleX, (limit - margin) * 0.82)
        let body = CGSize(width: max(320, min(defaultBody.width, width / camera.zoom - 40)),
                          height: max(156, min(defaultBody.height, (viewport.height - 2 * margin - 52 - 68) / camera.zoom - 20)))
        board.discussionFrame = CGRect(origin: .zero, size: body)
        let outline = camera.outline(board)
        let x = min(titleX, limit - outline.width)
        let y = max(margin, min(click.y - 26, viewport.height - margin - outline.height))
        board.origin.x += (x - outline.minX) / camera.zoom
        board.origin.y += (y - outline.minY) / camera.zoom
    }

    // Layout and interaction with the surrounding canvas use window points.
    let chat: CGRect
    let revealOffset: CGSize
    // SwiftUI measures the composer and its scrollable content before scaling.
    let contentSize: CGSize
    let maximumHeight: CGFloat
    let expansionRoom: CGFloat

    init(board: CGRect, viewport: CGSize, obstacles: [CGRect], zoom: CGFloat = 1, chatHeight: CGFloat? = nil) {
        let safe = CGRect(origin: .zero, size: viewport).insetBy(dx: Self.margin, dy: Self.margin)
        maximumHeight = safe.height / zoom
        // Even at maximum zoom the input must fit in a narrow window.
        contentSize = CGSize(width: min(safe.width / zoom, Self.laneWidth(in: viewport) - Self.gap),
                             height: min(chatHeight ?? min(520, max(380, board.height / zoom)), maximumHeight))
        let height = contentSize.height * zoom
        let x = board.maxX + Self.gap * zoom
        let width = contentSize.width * zoom
        let y = board.minY

        // Old projects and a change of zoom can leave less room than was
        // reserved at creation. Stay on the same right edge and choose the
        // closest free vertical interval, without rewriting saved positions.
        let walls = obstacles.filter { $0.maxX > x && $0.minX < x + width }
        var top = y
        if walls.contains(where: { $0.maxY > y && $0.minY < y + height }) {
            var above = y, below = y
            for wall in walls.sorted(by: { $0.minY > $1.minY }) where wall.minY < above + height && wall.maxY > above {
                above = wall.minY - height - 8
            }
            for wall in walls.sorted(by: { $0.maxY < $1.maxY }) where wall.maxY > below && wall.minY < below + height {
                below = wall.maxY + 8
            }
            // Choose the side of a wall before clamping to the window. A pan
            // to reveal the composer must not flip it to the opposite side.
            top = y - above < below - y ? above : below
        }
        let ceiling = walls.filter { $0.maxY <= top }.map(\.maxY).max().map { min(top, $0 + 8) } ?? -.infinity
        let floor = walls.filter { $0.minY >= top + height }.map(\.minY).min().map { max(top + height, $0 - 8) } ?? .infinity
        if board.maxY >= 0 && board.minY <= viewport.height {
            let fit = max(safe.minY, min(top, safe.maxY - height))
            top = max(ceiling, min(fit, floor - height))
        }
        let rect = CGRect(x: x, y: top, width: width, height: height)
        chat = rect
        let upper = max(safe.minY, ceiling), lower = min(safe.maxY, floor)
        expansionRoom = max(0, lower - upper - height) / zoom
        revealOffset = CGSize(width: max(0, safe.minX - rect.minX) + min(0, safe.maxX - rect.maxX),
                              height: max(0, safe.minY - rect.minY) + min(0, safe.maxY - rect.maxY))
    }

    /// Keep a full-height lane available before the first answer arrives.
    static func reservation(_ board: CanvasSpace, camera: CanvasCamera, viewport: CGSize) -> CGRect {
        let target = camera.outline(board)
        let lane = DiscussionLayout(board: target, viewport: viewport, obstacles: [], zoom: camera.zoom,
                                    chatHeight: max(450, board.composerHeight))
        return target.union(lane.chat)
    }

    static func reserve(_ board: inout CanvasSpace, camera: CanvasCamera, viewport: CGSize, obstacles: [CGRect]) {
        guard !obstacles.isEmpty, viewport.width > 24, viewport.height > 24 else { return }
        let pair = reservation(board, camera: camera, viewport: viewport)
        guard obstacles.contains(where: { $0.insetBy(dx: -gap, dy: -8).intersects(pair) }) else { return }
        let safe = CGRect(origin: .zero, size: viewport).insetBy(dx: margin, dy: margin)
        let free = NodeLayout.nearestSpace(pair, among: obstacles, viewport: safe)
        board.origin.x += (free.minX - pair.minX) / camera.zoom
        board.origin.y += (free.minY - pair.minY) / camera.zoom
    }
}

extension CanvasCamera {
    func workflowOutline(_ contents: CGRect) -> CGRect {
        guard !contents.isNull else { return .null }
        let inset = max(14, 28 * zoom)
        let area = screen(contents).insetBy(dx: -inset, dy: -inset)
        return CGRect(x: area.minX, y: area.minY - 24, width: area.width, height: area.height + 24)
    }

    func discussionObstacles(_ spaces: [CanvasSpace], excluding id: UUID, workflow: CGRect,
                             in size: CGSize? = nil) -> [CGRect] {
        let size = size ?? viewport ?? CGSize(width: 1280, height: 760)
        let others = spaces.filter { $0.id != id }
        let panels = discussionLayouts(others, viewport: size, workflow: workflow, visibleOnly: false)
        var walls = [CGRect]()
        for board in others {
            guard board.discussion != nil, !board.collapsed else {
                walls.append(outline(board))
                continue
            }
            let pair = DiscussionLayout.reservation(board, camera: self, viewport: size)
            walls.append(pair)
            // A neighbouring window can push the actual chat above or below its lane.
            if let chat = panels[board.id]?.chat, !pair.contains(chat) { walls.append(chat) }
        }
        if !workflow.isNull { walls.append(workflowOutline(workflow)) }
        return walls
    }

    // Only the active editor follows a viewport resize or draft zoom. Other
    // conversations remain on the canvas alongside their own boards.
    func panForDraft(_ board: CanvasSpace, among spaces: [CanvasSpace], workflow: CGRect) -> CGSize? {
        guard let viewport, viewport.width > 24, viewport.height > 24 else { return pan }
        let layouts = discussionLayouts(spaces, viewport: viewport, workflow: workflow, visibleOnly: false)
        guard let offset = layouts[board.id]?.revealOffset else { return nil }
        guard offset != .zero else { return pan }
        var proposed = self
        proposed.pan = CGSize(width: pan.width + offset.width, height: pan.height + offset.height)
        let preview = proposed.discussionLayouts(spaces, viewport: viewport, workflow: workflow, visibleOnly: false)
        guard preview[board.id]?.chat.intersects(CGRect(origin: .zero, size: viewport)) == true else { return nil }
        return proposed.pan
    }

    func discussionLayouts(_ spaces: [CanvasSpace], viewport: CGSize, workflow: CGRect,
                           visibleOnly: Bool = true, keeping editor: UUID? = nil) -> [UUID: DiscussionLayout] {
        guard viewport.width > 24, viewport.height > 24 else { return [:] }
        let visible = CGRect(origin: .zero, size: viewport)
        var walls = spaces.map(outline)
        if !workflow.isNull { walls.append(workflowOutline(workflow)) }
        var result: [UUID: DiscussionLayout] = [:]
        for board in spaces where !board.collapsed && board.discussion != nil {
            let frame = outline(board)
            let layout = DiscussionLayout(board: frame, viewport: viewport, obstacles: walls,
                                          zoom: zoom, chatHeight: board.composerHeight)
            walls.append(layout.chat)
            if !visibleOnly || board.id == editor || frame.intersects(visible) || layout.chat.intersects(visible) {
                result[board.id] = layout
            }
        }
        return result
    }

    func discussionAreas(_ spaces: [CanvasSpace], viewport: CGSize, workflow: CGRect) -> [CGRect] {
        let panels = discussionLayouts(spaces, viewport: viewport, workflow: workflow, visibleOnly: false)
        return spaces.map(outline) + panels.values.map(\.chat)
    }
}

extension CanvasSpace {
    var hasDiscussionDraft: Bool {
        guard let discussion else { return false }
        return !discussion.draft.isEmpty || discussion.draftFiles?.isEmpty == false
    }
}
