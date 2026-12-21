import SwiftUI

/// The AppKit surface is the viewport. Only visible headers and blocks get a
/// hosting view. Empty pixels pass through to the existing board and its grid.
struct CanvasScene: NSViewRepresentable {
    let store: CanvasStore
    let desk: TaskDesk
    let harnesses: Harnesses
    let camera: CanvasCamera
    let size: CGSize
    let spaces: [CanvasSpace]
    let moving: UUID?
    let compact: UUID?
    let onDrag: (DiscussionDrag?, Bool) -> Void
    var obstacles: [CGRect] = []
    var enabled = true

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        store.obstacles = obstacles
        store.collaboration.camera = enabled ? camera : nil
        boardMotion?.surface = view
        view.onDrag = onDrag
        view.display(camera.includingFlight(spaces), moving: moving, compact: compact, store: store, desk: desk, harnesses: harnesses,
                     camera: camera, size: size, enabled: enabled)
    }

    @Environment(HandoffMotion.self) private var boardMotion: HandoffMotion?

    final class Surface: NSView {
        override var isFlipped: Bool { true }
        private enum Host: Hashable {
            case header(UUID), tile(UUID)
        }
        private struct Outline: Equatable {
            let rect: CGRect
            let opacity: CGFloat
            let backing: CGFloat
            let radius: CGFloat
            let discussion: Bool
        }
        private var hosts: [Host: NSHostingView<AnyView>] = [:]
        private var fadingHosts = Set<NSView>()
        private var outlines: [Outline] = []
        private var order: [Host] = []
        var onDrag: ((DiscussionDrag?, Bool) -> Void)?
        private var dragStart: CGPoint?
        private let drawing = CanvasDrawing()
        private var interactive = false
        private var lastRevision: UInt64?
        private var lastZoom: CGFloat?

        // The title's hosting view moves under the cursor. Only its first
        // translation is local. Subsequent points use the stationary viewport.
        private func track(_ board: UUID, _ value: DragGesture.Value?, final: Bool) {
            guard interactive, let value, let window else {
                if dragStart != nil { dragStart = nil; onDrag?(nil, false) }
                return
            }
            let event = NSApp.currentEvent
            let point = event.flatMap { $0.window === window ? $0.locationInWindow : nil }
                ?? window.mouseLocationOutsideOfEventStream
            let cursor = convert(point, from: nil)
            let start = dragStart ?? CGPoint(x: cursor.x - value.translation.width, y: cursor.y - value.translation.height)
            dragStart = final ? nil : start
            onDrag?(DiscussionDrag(board: board, start: start, cursor: cursor), final)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard interactive, let hit = super.hitTest(point), hit !== self else { return nil }
            // TextKit and gallery controls may return a native child of the host.
            if fadingHosts.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) { return nil }
            return hit
        }

        override func draw(_ dirtyRect: NSRect) {
            for outline in outlines where outline.rect.intersects(dirtyRect) {
                if outline.discussion {
                    // Continue the grid through the work area. Quiet boundary
                    // marks distinguish writing here from starting another board.
                    let rect = outline.rect.insetBy(dx: 0.5, dy: 0.5)
                    let boundary = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
                    boundary.setLineDash([2, 5], count: 2, phase: 0)
                    NSColor.labelColor.withAlphaComponent(0.23 * outline.opacity).setStroke()
                    boundary.stroke()
                    continue
                }
                let path = NSBezierPath(roundedRect: outline.rect, xRadius: outline.radius, yRadius: outline.radius)
                // While a distant report peeks over Workflow, keep the text
                // behind it from bleeding through the incoming report.
                if outline.backing > 0 {
                    Paper.color(1).withAlphaComponent(outline.backing * outline.opacity).setFill()
                    path.fill()
                }
                NSColor.labelColor.withAlphaComponent(0.024 * outline.opacity).setFill()
                path.fill()
                NSColor.labelColor.withAlphaComponent(0.20 * outline.opacity).setStroke()
                path.stroke()
            }
        }

        func display(_ spaces: [CanvasSpace], moving: UUID?, compact: UUID?,
                     store: CanvasStore, desk: TaskDesk, harnesses: Harnesses,
                     camera: CanvasCamera, size: CGSize, enabled: Bool) {
            let viewport = CGRect(origin: .zero, size: size).insetBy(dx: -72, dy: -72)
            // During the flight, scale the same AppKit hosts instead of laying
            // out TextKit, the feedback field and the gallery on every frame.
            let enabled = enabled && !store.readOnly
            let zoom = camera.layoutZoom ?? camera.zoom
            let refresh = lastRevision != store.revision || lastZoom != zoom || enabled != interactive
            interactive = enabled
            if !enabled || moving == nil { dragStart = nil }
            lastRevision = store.revision
            lastZoom = zoom
            var visible: [Host] = []
            var next: [Outline] = []
            var fading = Set<NSView>()
            func place<V: View>(_ id: Host, _ rect: CGRect, at scale: CGFloat? = nil,
                                opacity: CGFloat = 1, closing: Bool = false,
                                header: Bool = false, fixed: Bool = false, movingPart: Bool = false,
                                _ content: @autoclosure () -> V) {
                // Keep the editor mounted during a drag and preserve visible
                // tiles even if a drag briefly takes them outside the viewport.
                guard rect.intersects(viewport) || store.editing.map(Host.tile) == id ||
                      (movingPart && hosts[id] != nil) else { return }
                visible.append(id)
                let ratio = fixed ? 1 : zoom / (scale ?? camera.zoom)
                let layout = CGSize(width: rect.width * ratio, height: rect.height * ratio)
                let host: NSHostingView<AnyView>
                if let current = hosts[id] {
                    host = current
                    let resized = abs(host.bounds.width - layout.width) > 0.01 || abs(host.bounds.height - layout.height) > 0.01
                    let refreshHeader = header && moving == nil && camera.layoutZoom == nil
                    if refresh || resized || closing != fadingHosts.contains(host) || refreshHeader {
                        host.rootView = AnyView(content().disabled(!enabled || closing))
                    }
                } else {
                    host = NSHostingView(rootView: AnyView(content().disabled(!enabled || closing)))
                    host.sizingOptions = []
                    hosts[id] = host
                    addSubview(host)
                }
                if closing { fading.insert(host) }
                let hidden = movingPart && compact != nil
                let alpha: CGFloat = hidden ? 0 : opacity
                if host.alphaValue != alpha { host.alphaValue = alpha }
                if !hidden {
                    if host.frame != rect { host.frame = rect }
                    if host.bounds.size != layout { host.setBoundsSize(layout) }
                }
            }
            for board in spaces {
                let camera = camera.projection(for: board.id)
                let space = camera.displayed(board)
                let outline = camera.outline(space)
                let held = space.id == moving
                guard held || outline.intersects(viewport) ||
                    space.blocks.contains(where: { $0.id == store.editing }) else { continue }
                let opacity = camera.opacity(for: space.id)
                let flying = space.id == camera.flight?.board.id
                let closing = flying || space.id == store.closingBoard
                if space.id != compact {
                    let shift = space.origin == board.origin ? 0 :
                        hypot(space.origin.x - board.origin.x, space.origin.y - board.origin.y) * camera.zoom
                    let shrink = flying ? min(1, camera.zoom / zoom) : 1
                    let backing = flying ? min(1, (1 - shrink) * 4) : min(1, max(0, shift - 12) / 48)
                    next.append(Outline(rect: outline, opacity: opacity, backing: backing, radius: 16 * shrink,
                                        discussion: space.discussion != nil))
                }
                let scale = space.handoff == nil ? 1 : camera.zoom
                let layoutScale = space.handoff == nil ? 1 : zoom
                let heading = CGRect(x: outline.minX + 8 * scale, y: outline.minY + 6 * scale,
                                     width: outline.width - 16 * scale, height: camera.headerHeight(space) - 14 * scale)
                if space.discussion != nil {
                    // Insert every part of this discussion before the next
                    // board so rendering and hit testing use the same order.
                    let move: (DragGesture.Value?, Bool) -> Void = { [weak self, id = space.id] value, final in
                        self?.track(id, value, final: final)
                    }
                    // Keep Close inside the window when the board runs past its right edge.
                    var title = heading
                    title.size.width = min(heading.width, max(90, size.width - heading.minX - 34))
                    place(.header(space.id), title, header: true, fixed: true, movingPart: held,
                          DiscussionHeader(store: store, board: space, width: title.width, move: move))
                } else {
                    let width = heading.width / scale
                    let available = space.reviewHeight == nil ? width : min(width, max(310, (size.width - 16) / layoutScale - 16))
                    // Pan the content normally, but keep the trailing actions on the visible part of a wide report.
                    let titleWidth = space.handoff == nil ? width : min(width, max(310, (size.width - heading.minX - 8) / scale))
                    let region = space.summaryFrame != nil && !space.collapsed
                        ? heading.union(camera.screen(space.world(space.content))) : heading
                    place(.header(space.id), region, at: camera.zoom, opacity: opacity, closing: closing,
                          header: space.handoff != nil, fixed: space.handoff == nil,
                          CanvasBoardHeader(store: store, space: board, zoom: zoom, desk: desk,
                                            harnesses: harnesses, available: available, titleWidth: titleWidth)
                        .frame(width: width, height: region.height / scale, alignment: .topLeading)
                        .scaleEffect(layoutScale))
                }
                if !space.collapsed && space.summaryFrame == nil {
                    for block in space.blocks {
                        let frame = camera.screen(space.world(block.visibleFrame))
                        place(.tile(block.id), frame, at: camera.zoom, opacity: opacity, closing: closing, movingPart: held,
                              CanvasTile(store: store, desk: desk, space: board, block: block, zoom: zoom))
                    }
                }
            }
            fadingHosts = fading
            if order != visible || drawing.superview == nil {
                let keep = Set(visible)
                for id in order where !keep.contains(id) { hosts.removeValue(forKey: id)?.removeFromSuperview() }
                subviews = visible.compactMap { hosts[$0] } + [drawing]
                order = visible
            }
            drawing.frame = CGRect(origin: .zero, size: size)
            let drawn = compact == nil ? spaces : spaces.filter { $0.id != compact }
            drawing.update(store, spaces: drawn, camera: camera, enabled: enabled)
            if next != outlines {
                outlines = next
                needsDisplay = true
            }
        }
    }
}

private struct CanvasTile: View {
    let store: CanvasStore
    let desk: TaskDesk
    let space: CanvasSpace
    let block: CanvasBlock
    let zoom: CGFloat
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @State private var image: NSImage?

    var body: some View {
        let rect = block.visibleFrame
        let editing = store.editing == block.id
        let updated = store.collaboration.highlights[space.id]?.contains(block.id) == true
        let visual = DiscussionVisual(block.text, layout: block.discussionLayout)
        let picked = space.discussion != nil && store.collaboration.selection.contains(block.id)
        let pick: ((NSEvent.ModifierFlags) -> Void)? = space.discussion == nil ? nil : {
            store.collaboration.pick(block.id, on: space.id, modifiers: $0)
        }
        let selectRow: (Int?) -> Void = { row in
            pick?(NSApp.currentEvent?.modifierFlags ?? [])
            if store.collaboration.selection == [block.id] { store.collaboration.selectedRow = row }
        }
        let selectedRow = picked ? store.collaboration.selectedRow : nil
        let writing = space.discussion != nil
        let withoutTitle = writing && block.title.isEmpty && !block.isPin && !block.collapsed && !block.isImage
        let shape = RoundedRectangle(cornerRadius: writing ? 10 : 14, style: .continuous)
        VStack(spacing: 0) {
            if writing && !withoutTitle {
                HStack(spacing: 0) {
                CanvasDrag(title: "Move " + block.title, zoom: zoom, pick: pick, picked: picked) { delta, final in
                    store.moveBlock(block.id, on: space.id, by: delta, final: final)
                } label: {
                    if block.isPin {
                        Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 26)
                    } else {
                        Text(verbatim: block.title).font(.system(size: 20, weight: .semibold)).lineLimit(2)
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: visual?.layout == .groups ? .center : .leading)
                            .frame(height: block.collapsed ? 38 : block.writingHeader).help(block.title)
                    }
                }
                .contextMenu { writingMenu }
                if block.introduction != nil && !block.collapsed && !editing {
                    let folded = block.discussionFolded == true
                    Button { store.toggleWriting(block.id, on: space.id) } label: {
                        Image(systemName: folded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 26, height: 28)
                    }
                    .controlStyle(ChoiceStyle())
                    .accessibilityLabel(folded ? "Show more" : "Show less")
                    .help(folded ? "Show more" : "Show less")
                }
                }
            } else if !writing {
                CanvasHeading(store: store, space: space, block: block, zoom: zoom)
                    .padding(.horizontal, 6).frame(height: 38)
            }
            if !block.collapsed {
                if block.isImage {
                    CanvasDrag(title: "Move " + block.title, zoom: zoom, pick: pick, picked: picked) { delta, final in
                        store.moveBlock(block.id, on: space.id, by: delta, final: final)
                    } label: {
                        Group {
                            if let image { Image(nsImage: image).resizable().scaledToFit() }
                            else { Label("Image unavailable", systemImage: "photo").foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .onAppear { image = store.image(block) }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { store.draw(on: space.id) }
                } else if !editing, let animation = DiscussionAnimation(block.text, layout: block.discussionLayout) {
                    DiscussionAnimationView(animation: animation, selectedRow: selectedRow, select: selectRow,
                                            edit: { store.editing = block.id })
                } else if !editing, let demo = DiscussionDemo(block.text, layout: block.discussionLayout) {
                    DiscussionDemoView(demo: demo, selectedRow: selectedRow, select: selectRow,
                                       edit: { store.editing = block.id })
                } else if let visual, !editing {
                    DiscussionDiagram(visual: visual, desk: desk, selectedRow: selectedRow,
                                      select: selectRow, edit: { store.editing = block.id })
                } else if editing || !block.isPin {
                    CanvasNote(text: Binding(get: {
                        let live = store.space(space.id)?.blocks.first { $0.id == block.id } ?? block
                        return store.editing == block.id ? live.text : live.readingCopy
                    }, set: { value in
                        store.updateText(value, space: space.id, block: block.id)
                    }), editing: Binding(get: { store.editing == block.id }, set: { value in
                        if value { store.editing = block.id }
                        else if store.editing == block.id { store.editing = nil }
                    }), pick: pick, onCanvas: writing)
                }
                if block.discussionLayout == "document", !editing {
                    DiscussionDocumentView(title: block.title, text: block.text)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if let file = block.discussionFile, !editing {
                    DiscussionSource(path: file, project: desk.runs.folder, assets: store.discussionAssets(space),
                                     caption: block.isPin ? block.title : nil)
                        .id(file)
                        .padding(.horizontal, block.isPin ? 6 : 14).padding(.bottom, 8)
                        .frame(height: DiscussionMedia.footerHeight(for: file))
                }
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .background {
            Color.paper(1).opacity(writing ? 0 : 1)
            Color.accentColor.opacity(updated ? 0.055 : 0)
            Color.primary.opacity(enabled && hovered ? 0.045 : 0)
            Color.focusTint.opacity(enabled && editing ? 0.12 : 0)
            Color.accentColor.opacity(picked ? 0.14 : 0)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(writing ? Color.accentColor.opacity(picked ? 0.8 : editing ? 0.45 : 0)
                                       : Color.primary.opacity(0.18)).allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            if withoutTitle && !editing {
                CanvasDrag(title: "Move text", zoom: zoom, pick: pick, picked: picked) { delta, final in
                    store.moveBlock(block.id, on: space.id, by: delta, final: final)
                } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                        .opacity(enabled && (hovered || picked) ? 0.75 : 0)
                        .frame(width: 14, height: 36)
                }.contextMenu { writingMenu }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !block.collapsed && (!writing || !editing) {
                CanvasDrag(title: "Resize " + block.title, zoom: zoom, resize: rect.size) { delta, final in
                    store.resizeBlock(block.id, on: space.id, by: delta, final: final)
                } label: {
                    Color.clear.frame(width: 28, height: 28)
                }
            }
        }
        .onHover { hovered = $0 }
        .scaleEffect(zoom, anchor: .topLeading)
        .frame(width: rect.width * zoom, height: rect.height * zoom, alignment: .topLeading)
    }

    @ViewBuilder private var writingMenu: some View {
        if !block.isImage && !block.isPin { Button("Edit") { store.editing = block.id } }
        Button("Remove Block", role: .destructive) { store.remove(space.id, block: block.id) }
    }
}

/// Window coordinates stay stable as the host moves beneath the pointer.
private struct CanvasDrag<Label: View>: View {
    let title: String
    let zoom: CGFloat
    var resize: CGSize?
    var reportTitle = false
    var pick: ((NSEvent.ModifierFlags) -> Void)?
    var picked = false
    @State private var moved = false
    @State private var pointerFocus = false
    let move: (CGSize, Bool) -> Void
    @ViewBuilder var label: () -> Label
    @State private var last: CGPoint?
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focus: Bool
    private var keyboardFocus: Bool { enabled && focus && !pointerFocus }

    private func track(_ final: Bool) {
        guard let point = NSApp.currentEvent?.locationInWindow else { return }
        let start = last ?? point
        last = final ? nil : point
        if let pick, !moved {
            if point == start {
                if final { pick(NSApp.currentEvent?.modifierFlags ?? []) }
                return
            }
            if !picked { pick([]) }
        }
        moved = !final
        move(CGSize(width: (point.x - start.x) / zoom, height: (start.y - point.y) / zoom), final)
    }

    var body: some View {
        label()
            .contentShape(Rectangle())
            .foregroundStyle(enabled && pick != nil && (last != nil || hover) ? Color.accentColor.opacity(last == nil ? 1 : 0.7) : Color.primary)
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.primary.opacity(!enabled ? 0 : last != nil ? 0.17 : hover ? 0.085 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { hover = $0 }
            .pointerStyle(enabled ? (resize != nil ? .frameResize(position: .bottomTrailing) : last == nil ? .grabIdle : .grabActive) : nil)
            .focusable(enabled).focused($focus)
            .focusFill(keyboardFocus, radius: 7)
            .onChange(of: focus) { if !focus { pointerFocus = false } }
            .accessibilityLabel(title)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                if reportTitle {
                    pointerFocus = true
                    if last == nil, let window = NSApp.currentEvent?.window,
                       window.firstResponder is MessageEditor.Editor { window.makeFirstResponder(nil) }
                }
                track(false)
            }.onEnded { _ in track(true) })
            .onMoveCommand { direction in
                pointerFocus = false
                switch direction {
                case .left: move(CGSize(width: -8, height: 0), true)
                case .right: move(CGSize(width: 8, height: 0), true)
                case .up: move(CGSize(width: 0, height: -8), true)
                case .down: move(CGSize(width: 0, height: 8), true)
                @unknown default: break
                }
            }
    }
}

struct CanvasPageClose: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .controlStyle(ChoiceStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// One host owns both the draggable title and the decisions for this worker turn.
/// Reading the desk here keeps drafts and approvals live even when the canvas is stationary.
private struct CanvasBoardHeader: View {
    let store: CanvasStore
    let space: CanvasSpace
    let zoom: CGFloat
    let desk: TaskDesk
    let harnesses: Harnesses
    let available: CGFloat
    let titleWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CanvasHeading(store: store, space: space, block: nil, zoom: zoom, compact: titleWidth < space.bounds.width - 16)
                .padding(.horizontal, space.handoff == nil ? 0 : 8)
                .frame(width: titleWidth, height: space.headerHeight - (space.reviewHeight ?? 0) - 14)
            if space.reviewHeight != nil, let key = space.handoff, let task = desk.task(key.task),
               HandoffBoardID(task.id, task.chat) == key, task.handoff != nil {
                TaskHandoffView(desk: desk, task: task, harnesses: harnesses,
                                attachments: store.attachments(space), saveBoard: {
                    guard store.handoffSpace(task)?.id == space.id,
                          NSApp.keyWindow?.makeFirstResponder(nil) != false else { return false }
                    store.save()
                    return !store.readOnly && store.error == nil
                }, width: available - 32)
                .padding(.horizontal, 16)
                .frame(width: available)
                .padding(.vertical, 8)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    store.measureReview(height, on: space)
                }
            }
            if let frame = space.summaryFrame, let key = space.handoff, !space.collapsed {
                let report = ReportSummary(space, transcript: desk.task(key.task)?.chat ?? [])
                CanvasReport(store: store, summary: report)
                    .frame(width: frame.width, height: frame.height)
                    .padding(.leading, 12).padding(.top, 8)
            }
        }
        .environment(desk)
    }
}

private struct CanvasHeading: View {
    @Environment(TaskDesk.self) private var desk: TaskDesk?
    @Environment(\.accessibilityReduceMotion) private var reduced
    let store: CanvasStore
    let space: CanvasSpace
    let block: CanvasBlock?
    let zoom: CGFloat
    var compact = false
    @State private var rename = false
    @State private var name = ""
    private var title: String { block?.title ?? space.title }
    private var folded: Bool { block?.collapsed ?? space.collapsed }
    private var isReport: Bool { block == nil && space.handoff != nil }

    private func addNote() {
        store.insert(CanvasBlock(title: "Note", frame: CGRect(x: 0, y: 0, width: 400, height: 280)), into: space.id)
    }

    private func closeHandoff(_ desk: TaskDesk) {
        guard let key = space.handoff, let task = desk.task(key.task),
              store.handoffSpace(task)?.id == space.id, store.endPageEditing(space) else { return }
        // A previous import error need not block closing a saved page.
        if store.error == nil { store.flush() } else { store.save() }
        guard store.error == nil else { return }
        if desk.chat == key.task { desk.closeChat(reduceMotion: reduced) }
        desk.collapseHandoff(key.task)
        desk.flushWorkflow()
    }

    var body: some View {
        HStack(spacing: 3) {
            Button {
                if let block {
                    if store.editing == block.id { store.editing = nil }
                    store.change(space.id, block.id) { $0.collapsed.toggle() }
                } else {
                    store.editing = nil
                    store.change(space.id) { $0.collapsed.toggle() }
                }
            } label: {
                Image(systemName: folded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 28)
            }.controlStyle(ChoiceStyle()).help((folded ? "Expand " : "Collapse ") + title)
            CanvasDrag(title: "Move " + title, zoom: zoom, reportTitle: isReport) { delta, final in
                if let block {
                    store.moveBlock(block.id, on: space.id, by: delta, final: final)
                } else {
                    store.moveBoard(space, by: delta, final: final)
                }
            } label: {
                Text(verbatim: title).lineLimit(isReport && !compact ? nil : 1)
                    .help(title)
                    .font(.system(size: block == nil ? 14 : 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: isReport && zoom >= 1)
                    .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            }
            if let block {
                if !block.isImage && !folded {
                    let editing = store.editing == block.id
                    Button(editing ? "Done" : "Edit") { store.editing = editing ? nil : block.id }
                        .controlStyle(SupportStyle(bare: !editing))
                }
            }
            if isReport && !folded {
                let reading = space.summaryFrame != nil
                Button {
                    store.showBoard(space.id, expanded: reading)
                } label: {
                    if reading { Image(systemName: "square.and.pencil").frame(width: 26, height: 28) }
                    else { Text("Summary").padding(.horizontal, 6).frame(height: 28) }
                }
                .controlStyle(ChoiceStyle())
                .help(reading ? "Edit board" : "Back to summary")
                .accessibilityLabel(reading ? "Edit board" : "Back to summary")
            }
            if block == nil && !isReport {
                Button(action: addNote) {
                    if space.bounds.width * zoom < 330 { Image(systemName: "plus") }
                    else { Label("Note", systemImage: "plus") }
                }
                .controlStyle(SupportStyle()).help("Add Note").accessibilityLabel("Add Note")
                Button {
                    if store.drawing == space.id { store.drawing = nil }
                    else { store.draw(on: space.id) }
                } label: {
                    Image(systemName: "pencil").foregroundStyle(store.drawing == space.id ? Color.accentColor : .primary)
                }.controlStyle(SupportStyle()).help("Draw").accessibilityLabel("Draw")
                Button { store.importImage(into: space.id) } label: { Image(systemName: "photo") }
                    .controlStyle(SupportStyle()).help("Add Image")
            }
            Menu {
                if isReport {
                    Button("Arrange Blocks") {
                        store.arrangeHandoff(space.id)
                        store.showBoard(space.id, expanded: true)
                    }
                        .disabled(!space.canArrangeHandoff)
                    Button("Add Note", action: addNote)
                    Button("Draw") {
                        store.showBoard(space.id, expanded: true)
                        store.draw(on: space.id)
                    }
                    Button("Add Image") { store.importImage(into: space.id) }
                    Divider()
                }
                if let block, block.isImage {
                    Button("Add Caption") { store.draw(on: space.id); store.tool = .text }
                    Button("Draw on Image") { store.draw(on: space.id) }
                    Button("Copy with Markup") { store.copyImage(block) }
                    Divider()
                }
                Button("Rename…") { name = title; rename = true }
                if isReport, let desk {
                    Button("Hide from Canvas") { closeHandoff(desk) }
                        .help("Reopen from the task envelope. Edits and history are kept.")
                } else {
                    if block == nil {
                        Button("Hide from Canvas") { store.hideRequest = space.id }
                    }
                    Button(block == nil ? "Remove Board" : "Remove Block", role: .destructive) {
                        store.remove(space.id, block: block?.id)
                    }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 26, height: 28)
            }.menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .controlStyle(ChoiceStyle()).help("More Actions")
            if isReport, let desk {
                CanvasPageClose(label: "Close Handoff") { closeHandoff(desk) }
            } else if block == nil {
                CanvasPageClose(label: "Close board") { store.hideRequest = space.id }
            }
        }
        .alert("Rename", isPresented: $rename) {
            TextField("Title", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                if let block {
                    store.change(space.id, block.id) {
                        if space.discussion != nil && $0.title != text { $0.discussionEdited = true }
                        $0.title = text
                    }
                }
                else { store.change(space.id) { $0.title = text } }
            }
        }
    }
}

/// Boards in the canvas menu.
struct CanvasMenu<Label: View>: View {
    let store: CanvasStore
    var picked: () -> Void = {}
    @ViewBuilder let label: () -> Label
    private var workflow: CGRect { store.workflowFrame }
    private func create(_ example: Int?) {
        store.create(example, workflow: workflow, pages: [])
        picked()
    }

    var body: some View {
        Menu {
            Button("Workflow") { store.drawing = nil; store.focus = workflow.insetBy(dx: -28, dy: -44); picked() }
            ForEach(store.visibleSpaces) { board in
                Button(board.title) { store.active = board.id; store.drawing = nil; store.focus = board.bounds; picked() }
            }
            let hidden = store.hiddenSpaces
            if !hidden.isEmpty {
                Section("Hidden") {
                    ForEach(hidden) { board in
                        Button(board.title) { store.reopen(board.id); picked() }
                    }
                }
            }
            Button("Show All") { store.focus = store.visibleSpaces.map(\.bounds).reduce(workflow) { $0.union($1) }; picked() }
            let closed = store.spaces.filter { $0.discussion?.hiddenFromCanvas == true }
            if !closed.isEmpty {
                Section("Closed Discussions") {
                    ForEach(closed) { board in
                        Button(board.title) { store.openDiscussion(board.id); picked() }
                    }
                }
            }
            Divider()
            Button("New Board") { create(nil) }
            let examples = CanvasExamples.names.indices.filter { index in !store.spaces.contains { $0.example == index } }
            if !examples.isEmpty {
                Section("Examples") {
                    ForEach(examples, id: \.self) { index in
                        Button(CanvasExamples.names[index]) { create(index) }
                    }
                }
            }
            Divider()
            Button("Undo Board Change") { store.undo(); picked() }.disabled(!store.canUndo || store.editing != nil)
            Button("Redo Board Change") { store.undo(redo: true); picked() }.disabled(!store.canRedo || store.editing != nil)
            if store.canRestore {
                Divider()
                Button("Restore Last Removed") { store.restore(); picked() }
            }
        } label: { label() }
        .menuStyle(.button).menuIndicator(.hidden)
        .disabled(store.readOnly)
    }
}

/// The archive has its own viewport. It never writes to the project's camera,
/// restores a board to the live canvas or reopens paths in a removed worktree.
struct DoneBoards: View {
    let store: CanvasStore
    let boards: [CanvasSpace]
    let history: AnyView
    var transcript: [BoardTask.Exchange] = []
    @State private var showAll = false
    @Environment(\.colorScheme) private var scheme
    @State private var selected: UUID?
    @State private var actualSize = false

    var body: some View {
        let index = boards.firstIndex { $0.id == selected } ?? 0
        let board = boards[index]
        GeometryReader { area in
            let extent = board.blocks.reduce(board.content) { $0.union($1.frame) }
            let fit = min(1, max(0.25, (area.size.width - 32) / extent.width))
            let zoom = actualSize ? 1 : fit
            VStack(spacing: 0) {
                HStack {
                    if boards.count > 1 {
                        Menu {
                            ForEach(boards.indices, id: \.self) { i in
                                Button(i == 0 ? "Latest" : "Version \(boards.count - i)") { selected = boards[i].id }
                            }
                        } label: {
                            Text(index == 0 ? "Latest" : "Version \(boards.count - index)")
                        }.menuStyle(.button).controlStyle(SupportStyle())
                    }
                    Text(verbatim: board.title).lineLimit(area.size.height < 170 ? 1 : 3).font(.headline).help(board.title)
                    Spacer()
                    Button(showAll ? "Summary" : "Show board") { showAll.toggle() }
                        .controlStyle(SupportStyle())
                    if showAll && fit < 1 {
                        Button(actualSize ? "Fit width" : "100%") { actualSize.toggle() }
                            .controlStyle(SupportStyle()).help(actualSize ? "Fit width" : "Actual size")
                    }
                }.padding(.horizontal, 12).padding(.vertical, 6)
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !showAll {
                            let size = ReportSummary.size(for: board, width: max(1, area.size.width - 32))
                            CanvasReport(store: store, summary: ReportSummary(board, transcript: transcript))
                                .frame(width: size.width, height: size.height)
                                .padding(16)
                        } else {
                            fullBoard(board, extent: extent, zoom: zoom, width: area.size.width)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            HandoffFiles(files: store.attachments(board),
                                         ink: CardInk(surface: scheme == .dark ? .dark : .light))
                            history
                        }
                        .frame(width: max(1, area.size.width - 32), alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 16)
                    }
                }.defaultScrollAnchor(.top, for: .alignment).id(board.id)
            }
        }
    }

    private func fullBoard(_ board: CanvasSpace, extent: CGRect, zoom: CGFloat, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(board.blocks) { block in
                tile(block)
                    .offset(x: block.frame.minX - extent.minX, y: block.frame.minY - extent.minY)
            }
        }
        .frame(width: extent.width, height: extent.height, alignment: .topLeading)
        .overlay { marks(board.marks?.compactMap { board.resolved($0, store: store, expanded: true) }, frame: CGRect(x: -extent.minX, y: -extent.minY, width: 1, height: 1)) }
        .scaleEffect(zoom, anchor: .topLeading)
        .frame(width: extent.width * zoom, height: extent.height * zoom, alignment: .topLeading)
        .frame(minWidth: max(0, width - 32))
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func marks(_ items: [CanvasMark]?, frame: CGRect) -> some View {
        Canvas { context, _ in
            context.withCGContext { cg in
                for mark in items ?? [] { mark.mapped(to: frame).draw(cg) }
            }
        }.allowsHitTesting(false)
    }

    private func tile(_ block: CanvasBlock) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: block.title).font(.headline).lineLimit(1)
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            if block.isImage {
                if let image = store.image(block) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { Label("Image unavailable", systemImage: "photo").foregroundStyle(.secondary) }
            } else {
                CanvasNote(text: .constant(block.text), editing: .constant(false), readOnly: true)
            }
        }
        .frame(width: block.frame.width, height: block.frame.height)
        .overlay {
            if let items = block.marks, let image = store.image(block) {
                marks(items, frame: block.pictureFrame(size: image.size).offsetBy(dx: -block.frame.minX, dy: -block.frame.minY))
            }
        }
        .background(Color.paper(1), in: .rect(cornerRadius: 14))
        .clipShape(.rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.18)).allowsHitTesting(false) }
    }
}
