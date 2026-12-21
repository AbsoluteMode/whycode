import SwiftUI

struct DiscussionResize: View {
    let store: CanvasStore
    let board: CanvasSpace
    let frame: CGRect
    let zoom: CGFloat
    @Environment(\.isEnabled) private var enabled
    @State private var hovered: FrameResizePosition?
    @State private var pressed: FrameResizePosition?
    @FocusState private var focused: FrameResizePosition?

    var body: some View {
        if enabled, pressed != nil || hovered != nil || focused != nil {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.accentColor.opacity(pressed != nil ? 1 : focused != nil ? 0.85 : 0.6), lineWidth: 2)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
        }
        ForEach(FrameResizePosition.allCases, id: \.rawValue) { edge in
            let axis = Self.direction(edge)
            let corner = axis.x != 0 && axis.y != 0
            let breadth: CGFloat = corner ? 24 : 12
            Color.clear
                .frame(width: axis.x == 0 ? frame.width - 32 : breadth,
                       height: axis.y == 0 ? frame.height - 32 : breadth)
                .contentShape(Rectangle())
                .pointerStyle(enabled ? .frameResize(position: edge) : .default)
                .onHover { inside in
                    if inside { hovered = edge } else if hovered == edge { hovered = nil }
                }
                .focusable().focused($focused, equals: edge).focusEffectDisabled()
                .accessibilityLabel("Resize " + board.title + " " + String(describing: edge))
                .onMoveCommand { command in
                    var step = CGSize.zero
                    switch command {
                    case .left: step.width = -8
                    case .right: step.width = 8
                    case .up: step.height = -8
                    case .down: step.height = 8
                    @unknown default: return
                    }
                    resize(edge, by: step, final: true)
                }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(TaskDesk.space))
                    .onChanged { resize(edge, by: $0.translation, final: false) }
                    .onEnded { resize(edge, by: $0.translation, final: true) })
                .position(x: frame.midX + axis.x * (frame.width / 2 - (corner ? 4 : 0)),
                          y: frame.midY + axis.y * (frame.height / 2 - (corner ? 4 : 0)))
        }
    }

    private func resize(_ edge: FrameResizePosition, by translation: CGSize, final: Bool) {
        guard enabled, let base = store.space(board.id) else { return }
        let rect = Self.resized(base, edge: edge, by: translation, zoom: zoom)
        if final {
            pressed = nil
            store.discussionPreview = nil
            if rect != base.content { store.adjustBoard(board.id) { $0.discussionFrame = rect } }
        } else {
            pressed = edge
            store.discussionPreview = (base.id, base.origin, rect)
        }
    }

    static func direction(_ edge: FrameResizePosition) -> CGPoint {
        switch edge {
        case .leading: CGPoint(x: -1, y: 0)
        case .trailing: CGPoint(x: 1, y: 0)
        case .top: CGPoint(x: 0, y: -1)
        case .bottom: CGPoint(x: 0, y: 1)
        case .topLeading: CGPoint(x: -1, y: -1)
        case .topTrailing: CGPoint(x: 1, y: -1)
        case .bottomLeading: CGPoint(x: -1, y: 1)
        case .bottomTrailing: CGPoint(x: 1, y: 1)
        }
    }

    // Change local bounds, not the board origin. Existing notes and ink
    // stay in place even when dragging the top or leading edge.
    static func resized(_ board: CanvasSpace, edge: FrameResizePosition, by delta: CGSize, zoom: CGFloat) -> CGRect {
        let axis = direction(edge)
        let body = board.content
        let minWidth = max(320, CanvasCamera.minimumOutlineWidth / zoom - 40)
        let minHeight: CGFloat = 120
        var left = body.minX, right = body.maxX, top = body.minY, bottom = body.maxY
        if axis.x != 0 { right = max(right, left + minWidth) }
        if axis.x < 0 { left = min(left + delta.width / zoom, right - minWidth) }
        if axis.x > 0 { right = max(right + delta.width / zoom, left + minWidth) }
        if axis.y < 0 { top = min(top + delta.height / zoom, bottom - minHeight) }
        if axis.y > 0 { bottom = max(bottom + delta.height / zoom, top + minHeight) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).union(board.occupiedContent)
    }
}
