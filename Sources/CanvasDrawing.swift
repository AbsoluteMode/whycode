import SwiftUI
import UniformTypeIdentifiers

/// Presentation only. Keep the two stored anchors at their exact positions,
/// including when a discussion is reopened at a different zoom.
private struct DiscussionArrow {
    let mark: CanvasMark
    private let line = CGMutablePath()
    private let head = CGMutablePath()
    private let scale: CGFloat
    var handleRadius: CGFloat { min(4, 1.65 * scale) }

    init?(_ mark: CanvasMark) {
        guard let start = mark.start, let end = mark.end, start.block != end.block,
              let a = mark.points.first, let b = mark.points.last, a != b else { return nil }
        self.mark = mark
        let dx = b.x - a.x, dy = b.y - a.y
        // Generated branches join opposite edge midpoints. Work along the
        // outgoing normal so even a very wide fork lands square to the card.
        let axis = CGVector(dx: start.point.x - end.point.x, dy: start.point.y - end.point.y)
        let across = abs(axis.dx) == 1 && start.point.y == 0.5 && end.point.y == 0.5
        let down = abs(axis.dy) == 1 && start.point.x == 0.5 && end.point.x == 0.5
        let gap = dx * axis.dx + dy * axis.dy
        let facing = (across || down) && gap > 3 * mark.width
        // Keep the exact aim of hand-placed pointers and overlapping cards.
        let span = facing ? gap : hypot(dx, dy)
        let direction = facing ? axis : CGVector(dx: dx / span, dy: dy / span)
        let offset = facing ? dy * axis.dx - dx * axis.dy : 0
        func point(_ along: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: a.x + along * direction.dx - side * direction.dy,
                    y: a.y + along * direction.dy + side * direction.dx)
        }

        scale = min(mark.width, span / (facing ? 14 : 7))
        let tail = facing ? 3 * scale : 0
        let tip = span - (facing ? 3 * scale : 0)
        let neck = tip - 3 * scale
        line.move(to: point(tail, 0))
        if offset != 0 {
            // Share the middle of the gutter, with two smooth shoulders.
            // As the cards line up the shoulders meet in one shallow S.
            let half = (neck - tail) / 2
            let mid = tail + half
            let radius = 1.4 * half
            let reach = max(-radius, min(radius, offset / 2))
            let inset = half * 0.4 * (1 - abs(reach) / radius)
            line.addCurve(to: point(mid, reach), control1: point(tail + half * 0.6, 0),
                          control2: point(mid - inset, reach * 0.4))
            line.addLine(to: point(mid, offset - reach))
            line.addCurve(to: point(neck, offset), control1: point(mid + inset, offset - reach * 0.4),
                          control2: point(neck - half * 0.6, offset))
        } else {
            line.addLine(to: point(neck, offset))
        }
        head.move(to: point(tip, offset))
        head.addLine(to: point(tip - 4.5 * scale, offset - 2.4 * scale))
        head.addQuadCurve(to: point(tip - 4.5 * scale, offset + 2.4 * scale),
                          control: point(tip - 2.6 * scale, offset))
        head.closeSubpath()
    }

    func hit(_ point: CGPoint) -> Bool {
        if head.contains(point) { return true }
        let path = CGMutablePath()
        path.addPath(line)
        path.addPath(head)
        return path.copy(strokingWithWidth: mark.width + 10, lineCap: .round,
                         lineJoin: .round, miterLimit: 1).contains(point)
    }

    // Scale the visible tint separately from the five-point hit tolerance.
    // Boost contrast as the stroke gets thinner at low zoom.
    func highlight(in context: CGContext, opacity: CGFloat) {
        let alpha = opacity + 0.12 / max(1, scale)
        context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(alpha).cgColor)
        context.addPath(line.copy(strokingWithWidth: 4 * scale, lineCap: .butt, lineJoin: .round, miterLimit: 1))
        context.addPath(head.copy(strokingWithWidth: 1.8 * scale, lineCap: .round, lineJoin: .round, miterLimit: 1))
        context.fillPath()
    }

    private var edge: NSColor {
        switch mark.ink {
        case .black: .white
        case .white: .black
        default: Paper.color(1)
        }
    }

    func draw(in context: CGContext, outline: Bool) {
        let color = outline ? edge.withAlphaComponent(0.68) : mark.ink.color
        let border: CGFloat = outline ? 0.55 : 0
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(mark.width * (1 + border))
        context.addPath(line)
        context.strokePath()
        context.setFillColor(color.cgColor)
        context.setLineWidth(mark.width * (0.45 + border))
        context.addPath(head)
        context.drawPath(using: .fillStroke)
    }
}

/// A single transparent view above the hosted blocks. All live feedback stays in
/// this view until mouse-up, so a long gesture produces one edit and one save.
final class CanvasDrawing: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    private weak var store: CanvasStore?
    private var camera = CanvasCamera(pan: .zero, zoom: 1)
    private var enabled = false
    private var monitor: Any?
    private struct Plane {
        let board: UUID
        let image: UUID?
        let frame: CGRect
        let marks: [CanvasMark]
        let coverStart: Int
        var links = false
        var discussion = false

        func arrow(_ mark: CanvasMark) -> DiscussionArrow? {
            discussion ? DiscussionArrow(mark) : nil
        }

        func clamp(_ point: CGPoint) -> CGPoint {
            guard image != nil else { return point }
            return CGPoint(x: min(frame.maxX, max(frame.minX, point.x)),
                           y: min(frame.maxY, max(frame.minY, point.y)))
        }
    }
    private struct Gesture {
        let plane: Plane
        let start: CGPoint
        let original: CanvasMark?
        let handle: Int?
        var mark: CanvasMark
    }

    private var editor: NSTextField?
    private var caption: (Plane, CanvasMark)?

    private func edit(_ label: CanvasMark, on plane: Plane) {
        window?.makeFirstResponder(nil)
        let field = NSTextField(string: label.text ?? "")
        field.focusRingType = .none
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor.blended(withFraction: 0.16, of: NSColor(Color.focusTint))
            ?? .textBackgroundColor
        field.placeholderString = "Caption"
        field.font = .systemFont(ofSize: 14, weight: .medium)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel("Image caption")
        field.frame = CGRect(x: max(0, min(bounds.width - 210, label.points[0].x - 105)),
                             y: max(0, min(bounds.height - 30, label.points[0].y - 15)), width: 210, height: 30)
        caption = (plane, label)
        field.delegate = self
        editor = field
        addSubview(field)
        field.selectText(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = editor, let (plane, label) = caption, let store else { return }
        caption = nil
        editor = nil
        field.removeFromSuperview()
        let text = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard obj.userInfo?["NSTextMovement"] as? Int != NSTextMovement.cancel.rawValue,
              !text.isEmpty, text != label.text else { return }
        var mark = label.relative(to: plane.frame)
        mark.text = text
        // Keep the entire label on the picture, even near a letterboxed edge.
        let box = mark.mapped(to: plane.frame).labelFrame
        let dx = min(0.5, box.width/2/plane.frame.width)
        let dy = min(0.5, box.height/2/plane.frame.height)
        mark.points[0].x = min(1-dx, max(dx, mark.points[0].x))
        mark.points[0].y = min(1-dy, max(dy, mark.points[0].y))
        store.setMark(mark, on: plane.board, image: plane.image)
        if store.drawing == plane.board { store.tool = .select; store.selected = mark.id }
    }

    private var planes: [Plane] = []
    private var covers: [CGRect] = []
    private var gesture: Gesture?
    private var active: UUID?
    private var tracking: NSTrackingArea?
    private var hovered: UUID? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard active != nil, enabled else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let plane = target(p) {
            if store?.tool == .select {
                let found = hit(p, in: plane)
                hovered = found?.0.id
                if found != nil { NSCursor.openHand.set() }
            } else {
                hovered = nil
                NSCursor.crosshair.set()
            }
        } else { hovered = nil }
    }

    override func mouseExited(with event: NSEvent) { hovered = nil }


    func update(_ store: CanvasStore, spaces: [CanvasSpace], camera: CanvasCamera, enabled: Bool) {
        if self.camera.zoom != camera.zoom || self.camera.pan != camera.pan ||
            !enabled || active != store.drawing { gesture = nil }
        if !enabled || store.tool != .select || active != store.drawing { hovered = nil }
        self.store = store
        self.camera = camera
        self.enabled = enabled
        active = store.drawing
        planes.removeAll(keepingCapacity: true)
        covers.removeAll(keepingCapacity: true)
        for board in spaces {
            let camera = camera.projection(for: board.id)
            let space = camera.displayed(board)
            let outline = camera.outline(space)
            if space.id != active && !outline.intersects(bounds) { continue }
            covers.append(CGRect(x: outline.minX, y: outline.minY, width: outline.width, height: camera.headerHeight(space)))
            if space.collapsed { continue }
            if let frame = space.summaryFrame {
                covers.append(camera.screen(space.world(frame)))
                continue
            }
            let unit = CGRect(origin: space.origin, size: CGSize(width: 1, height: 1))
            planes.append(Plane(board: space.id, image: nil, frame: camera.screen(unit), marks: (space.marks ?? []).filter { !$0.linked }, coverStart: covers.count))
            for block in space.blocks {
                let box = camera.screen(space.world(block.visibleFrame))
                guard box.intersects(bounds) else { continue }
                covers.append(box)
                guard block.isImage, !block.collapsed, (block.marks != nil || active == space.id),
                      let image = store.image(block) else { continue }
                let rect = camera.screen(space.world(block.pictureFrame(size: image.size)))
                guard rect.width > 0, rect.height > 0 else { continue }
                planes.append(Plane(board: space.id, image: block.id, frame: rect, marks: block.marks ?? [], coverStart: covers.count))
            }
            let links = (space.marks ?? []).filter(\.linked).compactMap { space.resolved($0, store: store) }
            planes.append(Plane(board: space.id, image: nil, frame: camera.screen(unit),
                                marks: links, coverStart: covers.count, links: true, discussion: space.discussion != nil))
        }
        // Selection changes alone must invalidate this AppKit view.
        _ = store.selected
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.key(event) else { return event }
            return nil
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        guard enabled, let store, let window, window === event.window, window.attachedSheet == nil,
              store.editing == nil, !((window.firstResponder as? NSTextView)?.isEditable ?? false) else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if modifiers == .command, event.keyCode == 9 {
            let at = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let hovered = store.visibleSpaces.last { camera.contains(at, in: $0) }
            let target = hovered ?? store.visibleSpaces.last { $0.id == store.active } ?? store.visibleSpaces.last
            guard target != nil || store.spaces.isEmpty else { return false }
            return store.pasteImage(from: .general, into: target?.id)
        }
        if event.keyCode == 6, modifiers == .command || modifiers == [.command, .shift] {
            let redo = modifiers.contains(.shift)
            guard redo ? store.canRedo : store.canUndo else { return false }
            gesture = nil
            store.undo(redo: redo)
            return true
        }
        guard active != nil, modifiers.isEmpty else { return false }
        if event.keyCode == 53 {
            if gesture != nil { gesture = nil; needsDisplay = true }
            else { store.drawing = nil }
            return true
        }
        if store.selected != nil, event.keyCode == 51 || event.keyCode == 117 {
            store.changeSelected()
            return true
        }
        return false
    }

    // Blank pixels return nil unless a drawing tool is explicitly armed.
    private func target(_ p: CGPoint) -> Plane? {
        guard enabled, let store, let active, let board = store.visibleSpaces.first(where: { $0.id == active }),
              !board.collapsed else { return nil }
        if let other = store.visibleSpaces.last(where: { camera.contains(p, in: $0) }), other.id != active { return nil }
        let outline = camera.outline(board)
        if p.y < outline.minY + camera.headerHeight(board) && outline.contains(p) { return nil }
        if let links = planes.first(where: { $0.board == active && $0.links }) {
            if store.tool == .select && hit(p, in: links) != nil { return links }
            if store.tool == .arrow && !store.obstacles.contains(where: { camera.screen($0).contains(p) }) {
                return links
            }
        }
        if let block = board.blocks.last(where: { camera.screen(board.world($0.visibleFrame)).contains(p) }) {
            let rect = camera.screen(board.world(block.visibleFrame))
            if p.x >= rect.maxX - 28*camera.zoom && p.y >= rect.maxY - 28*camera.zoom { return nil }
            return planes.last { $0.image == block.id && $0.frame.contains(p) }
        }
        if store.obstacles.contains(where: { camera.screen($0).contains(p) }) { return nil }
        return planes.first { $0.board == active }
    }

    private func hit(_ p: CGPoint, in plane: Plane) -> (CanvasMark, Int?)? {
        if let mark = plane.marks.first(where: { $0.id == store?.selected }), mark.tool != .pen, mark.tool != .text {
            let screen = mark.mapped(to: plane.frame)
            if let i = screen.points.firstIndex(where: { hypot($0.x-p.x, $0.y-p.y) < 9 }) { return (screen, i) }
        }
        for item in plane.marks.reversed() {
            let screen = item.mapped(to: plane.frame)
            if plane.arrow(screen)?.hit(p) ?? screen.hit(p, padding: 5) { return (screen, nil) }
        }
        return nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if let editor, editor.frame.contains(p) { return editor }
        guard bounds.contains(p), let plane = target(p), let store else { return nil }
        return store.tool != .select || hit(p, in: plane) != nil ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let plane = target(p), let store else { return }
        if editor != nil { window?.makeFirstResponder(nil); return }
        if store.tool == .text {
            if plane.image != nil {
                if let (label, _) = hit(p, in: plane), label.tool == .text {
                    edit(label, on: plane)
                } else {
                    edit(CanvasMark(tool: .text, ink: store.ink, width: 2.8 * camera.zoom, points: [p]), on: plane)
                }
            } else {
                let position = CGPoint(x: (p.x - camera.pan.width)/camera.zoom, y: (p.y - camera.pan.height)/camera.zoom)
                store.insert(CanvasBlock(title: "Note", frame: CGRect(x: 0, y: 0, width: 280, height: 176)),
                             into: plane.board, at: position)
            }
            return
        }
        if store.tool == .select {
            guard let (mark, handle) = hit(p, in: plane) else { return }
            if mark.tool == .text && event.clickCount > 1 { edit(mark, on: plane); return }
            NSCursor.closedHand.set()
            store.selected = mark.id
            store.ink = mark.ink
            gesture = Gesture(plane: plane, start: p, original: mark, handle: handle, mark: mark)
        } else {
            store.selected = nil
            let mark = CanvasMark(tool: store.tool, ink: store.ink, width: max(1.75, 3 * camera.zoom),
                                  points: store.tool == .pen ? [p] : [p,p])
            gesture = Gesture(plane: plane, start: p, original: nil, handle: nil, mark: mark)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag = gesture else { return }
        gesture = nil
        let p = drag.plane.clamp(convert(event.locationInWindow, from: nil))
        if let i = drag.handle {
            drag.mark.points[i] = p
        } else if let original = drag.original {
            var dx = p.x - drag.start.x, dy = p.y - drag.start.y
            if drag.plane.image != nil {
                let box = original.tool == .text ? original.labelFrame : original.extent
                let frame = drag.plane.frame
                dx = max(frame.minX-box.minX, min(dx, frame.maxX-box.maxX))
                dy = max(frame.minY-box.minY, min(dy, frame.maxY-box.maxY))
            }
            drag.mark.points = original.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        } else if drag.mark.tool == .pen {
            if let last = drag.mark.points.last, hypot(last.x-p.x, last.y-p.y) >= 1.5 {
                drag.mark.points.append(p)
            }
        } else {
            drag.mark.points[1] = p
        }
        gesture = drag
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let drag = gesture, let store else { return }
        gesture = nil
        needsDisplay = true
        let mark = drag.mark
        if drag.original != nil { NSCursor.openHand.set() }
        if mark.tool != .pen && mark.tool != .text {
            let size = mark.extent
            guard mark.tool == .arrow ? hypot(size.width, size.height) > 4 : min(size.width, size.height) > 2 else { return }
        }
        if drag.original == mark, mark.tool == .text {
            edit(mark, on: drag.plane)
            return
        }
        if drag.original != mark {
            var local = mark.relative(to: drag.plane.frame)
            if mark.tool == .arrow, drag.plane.image == nil,
               let space = store.spaces.first(where: { $0.id == drag.plane.board }) {
                local.start = space.anchor(at: local.points[0], store: store)
                local.end = space.anchor(at: local.points[1], store: store)
                if drag.original == nil, let id = local.start?.block, id == local.end?.block,
                   let plane = planes.first(where: { $0.image == id }) {
                    local = mark.relative(to: plane.frame)
                    store.setMark(local, on: space.id, image: id)
                    if space.discussion != nil {
                        store.drawing = nil
                        store.collaboration.point(at: id, on: space.id)
                        return
                    }
                    store.tool = .select
                    store.selected = mark.id
                    return
                }
            }
            store.setMark(local, on: drag.plane.board, image: drag.plane.image)
            if mark.tool == .arrow, store.space(drag.plane.board)?.discussion != nil {
                store.drawing = nil
                store.collaboration.point(at: local.end?.block ?? drag.plane.image, on: drag.plane.board)
                return
            }
        }
        if store.tool != .pen { store.tool = .select; store.selected = mark.id }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for plane in planes {
            let live = gesture?.plane.board == plane.board && gesture?.plane.image == plane.image && gesture?.plane.links == plane.links
            if plane.marks.isEmpty && !live { continue }
            context.saveGState()
            context.setAlpha(camera.opacity(for: plane.board))
            if plane.image != nil { context.clip(to: plane.frame) }
            // Clip each opaque host separately so overlapping covers never punch
            // an accidental hole through one another with even-odd winding.
            for cover in covers.dropFirst(plane.coverStart) where cover.intersects(context.boundingBoxOfClipPath) {
                context.addRect(bounds)
                context.addRect(cover)
                context.clip(using: .evenOdd)
            }
            var arrows: [DiscussionArrow] = []
            var selectedArrow: DiscussionArrow?
            func drawMark(_ mark: CanvasMark, highlight: CGFloat, selected: Bool = false) {
                if let arrow = plane.arrow(mark) {
                    if highlight > 0 { arrow.highlight(in: context, opacity: highlight) }
                    if selected { selectedArrow = arrow }
                    arrows.append(arrow)
                } else {
                    drawInk(mark, in: context, highlight: highlight)
                    if selected && mark.tool != .pen && mark.tool != .text {
                        drawHandles(mark, radius: 4, in: context)
                    }
                }
            }
            for item in plane.marks where item.id != gesture?.mark.id {
                let mark = item.mapped(to: plane.frame)
                let extent = mark.tool == .text ? mark.labelFrame : mark.extent
                guard extent.insetBy(dx: -max(12, mark.width*6), dy: -max(12, mark.width*6)).intersects(dirtyRect) else { continue }
                let selected = enabled && mark.id == store?.selected
                let pointed = enabled && mark.id == hovered
                drawMark(mark, highlight: (selected ? 0.16 : 0) + (pointed ? 0.10 : 0), selected: selected)
            }
            if let gesture, live {
                drawMark(gesture.mark, highlight: gesture.original == nil ? 0 : 0.30)
            }
            // A branch's contrast edge must never cut through a shared stem.
            for arrow in arrows { arrow.draw(in: context, outline: true) }
            for arrow in arrows { arrow.draw(in: context, outline: false) }
            if let arrow = selectedArrow {
                drawHandles(arrow.mark, radius: arrow.handleRadius, in: context)
            }
            context.restoreGState()
        }
    }

    // Keep interaction feedback in the editor, outside the drawing exported with the image.
    private func drawHandles(_ mark: CanvasMark, radius: CGFloat, in context: CGContext) {
        context.setFillColor(NSColor.controlAccentColor.cgColor)
        for point in mark.points {
            context.fillEllipse(in: CGRect(x: point.x - radius, y: point.y - radius,
                                           width: 2 * radius, height: 2 * radius))
        }
    }

    private func drawInk(_ mark: CanvasMark, in context: CGContext, highlight: CGFloat) {
        if highlight > 0 {
            let extent = mark.tool == .text ? mark.labelFrame : mark.extent
            let box = extent.insetBy(dx: -5, dy: -5)
            context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(highlight).cgColor)
            context.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
            context.fillPath()
        }
        mark.draw(context)
    }
}

struct CanvasTools: View {
    let store: CanvasStore

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CanvasTool.allCases, id: \.self) { tool in
                Button {
                    store.tool = tool
                    store.selected = nil
                } label: {
                    Image(systemName: tool.symbol).frame(width: 30, height: 30)
                        .foregroundStyle(Color.primary)
                        .background(Color.primary.opacity(store.tool == tool ? 0.14 : 0), in: .rect(cornerRadius: 8))
                }
                .controlStyle(ChoiceStyle())
                .help(tool.rawValue).accessibilityLabel(tool.rawValue)
                .accessibilityAddTraits(tool == store.tool ? .isSelected : [])
            }
            Menu {
                ForEach(CanvasInk.allCases, id: \.self) { ink in
                    Button {
                        store.ink = ink
                        if store.selected != nil { store.changeSelected(color: ink) }
                    } label: { Label(ink.rawValue.capitalized, systemImage: ink == store.ink ? "checkmark" : "circle") }
                }
            } label: {
                Circle().fill(Color(nsColor: store.ink.color)).frame(width: 15, height: 15)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.35)) }.frame(width: 28, height: 30)
            }
            .menuStyle(.button).menuIndicator(.hidden).controlStyle(ChoiceStyle()).help("Color")
            .accessibilityLabel("Color").accessibilityValue(store.ink.rawValue)
            Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 28, height: 30) }
                .controlStyle(ChoiceStyle()).help("Undo (⌘Z)").accessibilityLabel("Undo").disabled(!store.canUndo)
            Button { store.undo(redo: true) } label: { Image(systemName: "arrow.uturn.forward").frame(width: 28, height: 30) }
                .controlStyle(ChoiceStyle()).help("Redo (⇧⌘Z)").accessibilityLabel("Redo").disabled(!store.canRedo)
            Button { store.changeSelected() } label: { Image(systemName: "trash").frame(width: 28, height: 30) }
                .controlStyle(ChoiceStyle()).help("Delete").accessibilityLabel("Delete").disabled(store.selected == nil)
            Button { store.drawing = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 30) }
                .controlStyle(ChoiceStyle()).help("Finish drawing (Esc)").accessibilityLabel("Finish drawing")
        }
        .font(.system(size: 14, weight: .medium))
        .padding(4).background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.16)).allowsHitTesting(false) }
        .padding(.bottom, 8)
    }
}

struct CanvasDrop: DropDelegate {
    let store: CanvasStore
    let camera: CanvasCamera
    let enabled: Bool

    func validateDrop(info: DropInfo) -> Bool {
        guard enabled, !store.readOnly, info.hasItemsConforming(to: [.fileURL, .image]) else { return false }
        return store.editing == nil || store.visibleSpaces.last { camera.contains(info.location, in: $0) }?.discussion != nil
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info),
              let provider = info.itemProviders(for: [.fileURL, .image]).first else { return false }
        let over = store.visibleSpaces.last { camera.contains(info.location, in: $0) }
        if let over, over.discussion != nil, !over.collapsed {
            store.dropDiscussionFiles(info.itemProviders(for: [.fileURL, .image]), on: over.id,
                                      at: camera.world(info.location))
            return true
        }
        let target = over?.id ?? store.visibleSpaces.last(where: { $0.id == store.active })?.id ?? store.visibleSpaces.last?.id
        guard target != nil || store.spaces.isEmpty else { return false }
        let point = over == nil ? nil : CGPoint(x: (info.location.x-camera.pan.width)/camera.zoom,
                                               y: (info.location.y-camera.pan.height)/camera.zoom)
        let file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let type: UTType = file ? .fileURL : .image
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { [weak store] data, _ in
            DispatchQueue.main.async {
                guard let store else { return }
                if let data, file, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL,
                   UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                    store.readImage(url, into: target, at: point)
                } else if let data, !file {
                    store.insertImage(data, title: "Image", into: target, at: point)
                } else { store.error = "Drop an image file here." }
            }
        }
        return true
    }
}
