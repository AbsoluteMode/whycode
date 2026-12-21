import SwiftUI

// AppKit also delivers the Mac Delete key as DEL, whereas SwiftUI's .delete is BS.
private let wireDeleteKeys: Set<KeyEquivalent> = [.delete, .deleteForward, "\u{7F}"]

enum WireSelection: Equatable {
    case start(WirePort.ID), edit(String)
}

/// A side is part of the layout, not the identity or permission of the link.
struct WirePort: Identifiable {
    struct ID: Hashable {
        let node: String
        let side: WireSide
    }
    let node: String
    let name: String
    let mark: Int?
    let frame: CGRect
    let side: WireSide
    let ink: Color
    var off = false
    var id: ID { ID(node: node, side: side) }
    var centerOfCard: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    var group: Bool { node == TaskDesk.tasksPortID }

    var normal: CGVector { side.normal }
    var center: CGPoint { side.center(in: frame) }

    func comesBefore(_ other: WirePort) -> Bool {
        (frame.midX, frame.midY, node) < (other.frame.midX, other.frame.midY, other.node)
    }
}

struct WireGeometry {
    let camera: CanvasCamera
    let walls: [CGRect]
    let ports: [WirePort]

    func screen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * camera.zoom + camera.pan.width, y: point.y * camera.zoom + camera.pan.height)
    }

    private func nearest(_ choices: [WirePort], _ point: CGPoint) -> WirePort? {
        func distance(_ port: WirePort) -> CGFloat {
            let p = screen(port.center)
            return hypot(point.x - p.x, point.y - p.y)
        }
        return choices.min { distance($0) < distance($1) }
    }

    var hitRadius: CGFloat { max(8, min(13, 14 * camera.zoom)) }

    // The part of a socket outside its card still belongs to that card. Use the same
    // clipped circle as WireDot so crossing the card edge cannot interrupt hover.
    func target(at point: CGPoint, excluding source: String? = nil) -> WirePort? {
        let radius = hitRadius
        for port in ports.reversed() where port.node != source {
            let center = screen(port.center)
            let dx = point.x - center.x, dy = point.y - center.y
            guard dx * dx + dy * dy <= radius * radius else { continue }
            if hitArea(port).contains(CGPoint(x: radius + dx, y: radius + dy)) { return port }
        }
        let inside = ports.filter { $0.node != source && camera.screen($0.frame).contains(point) }
        // A worker takes priority over the Tasks panel that contains it.
        if let card = inside.last(where: { !$0.group }) {
            return nearest(inside.filter { $0.node == card.node }, point)
        }
        return nearest(inside, point)
    }

    func endpoints(_ wire: NodeWire) -> (WirePort, WirePort)? {
        let a = ports.filter { $0.node == wire.from }, b = ports.filter { $0.node == wire.to }
        guard let x = a.first, let y = b.first else { return nil }
        // Old projects have no saved sides. A covered dot also falls back to the
        // nearest free one, restoring the saved end when the obstruction moves.
        let from = a.first { $0.side == wire.fromSide } ?? nearest(a, screen(y.centerOfCard))!
        let to = b.first { $0.side == wire.toSide } ?? nearest(b, screen(x.centerOfCard))!
        return (from, to)
    }

    func route(_ a: WirePort, _ b: WirePort, lane: Int = 0) -> BoardRoute? {
        let panel = [a, b].first(where: \.group)
        let obstacles = panel.map { walls + [$0.frame] } ?? walls
        return BoardRoute(port: a.center, normal: a.normal, to: b.center, arrival: b.normal,
                          obstacles: obstacles, lane: lane)
    }

    func preview(_ a: WirePort, to point: CGPoint, lane: Int) -> BoardRoute? {
        let end = CGPoint(x: (point.x - camera.pan.width) / camera.zoom,
                          y: (point.y - camera.pan.height) / camera.zoom)
        return BoardRoute(port: a.center, normal: a.normal, to: end, arrival: nil,
                          obstacles: a.group ? walls + [a.frame] : walls, lane: lane)
    }

    // Split the space between neighbouring dots at their midpoint. A port
    // remains draggable into its own card even in a 3 pt gap at 25% zoom.
    func hitArea(_ port: WirePort) -> CGRect {
        let p = screen(port.center)
        let radius = hitRadius
        var bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        for other in ports where other.id != port.id {
            let q = screen(other.center)
            let dx = q.x - p.x, dy = q.y - p.y
            guard abs(dx) < 2 * radius, abs(dy) < 2 * radius else { continue }
            if abs(dx) >= abs(dy) {
                if dx < 0 { bounds = bounds.intersection(CGRect(x: radius + dx / 2, y: 0, width: 2 * radius, height: 2 * radius)) }
                else { bounds.size.width = min(bounds.maxX, radius + dx / 2) - bounds.minX }
            } else {
                if dy < 0 { bounds = bounds.intersection(CGRect(x: 0, y: radius + dy / 2, width: 2 * radius, height: 2 * radius)) }
                else { bounds.size.height = min(bounds.maxY, radius + dy / 2) - bounds.minY }
            }
        }
        return bounds
    }

    func hitPath(_ route: BoardRoute) -> Path {
        let transform = CGAffineTransform(translationX: camera.pan.width, y: camera.pan.height)
            .scaledBy(x: camera.zoom, y: camera.zoom)
        var hit = route.path.applying(transform).strokedPath(StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round))
        let bounds = hit.boundingRect
        for rect in walls.map(camera.screen) where bounds.intersects(rect) {
            hit = hit.subtracting(Path(rect))
        }
        return hit
    }

    static func editor(at point: CGPoint, in size: CGSize, names: [String] = [], avoiding dots: [CGPoint] = []) -> CGRect {
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let longest = names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let nameWidth = min(105, max(58, ceil(longest)))
        // Two marks with label gaps, direction picker, two icon buttons, four gaps and insets.
        let controls: CGFloat = 2 * (21 + 5) + 105 + 2 * 28 + 4 * 7 + 2 * 13
        let width = min(controls + 2 * (nameWidth + 2), max(0, size.width - 16))
        let x = min(max(8, point.x - width / 2), size.width - width - 8)
        let below = CGRect(x: x, y: point.y + 24, width: width, height: 56)
        let above = below.offsetBy(dx: 0, dy: -104)
        for rect in [below, above] where rect.minY >= 8 && rect.maxY <= size.height - 8 {
            if !dots.contains(where: { rect.insetBy(dx: -10, dy: -10).contains($0) }) { return rect }
        }
        let y = below.maxY <= size.height - 8 ? below.minY : above.minY
        return CGRect(x: x, y: max(8, min(y, size.height - 64)), width: width, height: 56)
    }
}

private struct WireEdge: Identifiable {
    let wire: NodeWire
    let from: WirePort
    let to: WirePort
    let route: BoardRoute?
    let lane: Int
    let triggered: Bool
    var id: String { wire.id }
    var name: String { from.name + (wire.both ? " ↔ " : " → ") + to.name }
}

/// One row per recipient, independent of sockets (Build has none) and animation lifetime.
struct SenderRow: Identifiable {
    let id: String
    let name: String
    let items: [BoardTraffic.Work]
    let frame: CGRect

    static func layout(_ desk: TaskDesk, frames: [RouteAnchors.Item:CGRect], walls: [CGRect],
                       zoom: CGFloat, buildCaller: ExplorerCaller? = nil) -> [SenderRow] {
        let work = desk.activeWork(buildCaller: buildCaller)
        var obstacles = walls
        var rows: [SenderRow] = []
        for target in Set(work.map(\.target)).sorted() {
            guard let card = frames[.node(target)], !card.isEmpty else { continue }
            var seen = Set<String>()
            let items = work.filter {
                $0.target == target && desk.showsSenderMark(from: $0.sender.id, to: target)
                    && seen.insert($0.sender.id).inserted
            }
            guard !items.isEmpty else { continue }
            let name = desk.nodes.first { $0.id == target }?.name ?? desk.task(target)?.shownTitle ?? "Build"
            let frame = BoardLink.markFrame(above: card, avoiding: obstacles, zoom: zoom, count: min(4, items.count))
            rows.append(SenderRow(id: target, name: name, items: items, frame: frame))
            obstacles.append(frame)
        }
        return rows
    }

    func visible(on desk: TaskDesk, at time: TimeInterval, reduced: Bool) -> [ExplorerCaller] {
        items.filter { reduced || $0.arrival <= time }
            .map { desk.requestSender($0.sender.id) ?? $0.sender }
    }

    func slot(_ sender: String?) -> CGRect? {
        guard let index = items.firstIndex(where: { $0.sender.id == sender }) else { return nil }
        let step = (frame.width - frame.height) / CGFloat(max(1, min(4, items.count) - 1))
        return CGRect(x: frame.minX + step * CGFloat(min(index, 3)), y: frame.minY, width: frame.height, height: frame.height)
    }
}

private struct SenderMarks: View {
    let row: SenderRow
    let desk: TaskDesk
    let camera: CanvasCamera
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var arrivedThrough = Date.timeIntervalSinceReferenceDate

    var body: some View {
        let arrivals = row.items.map(\.arrival).sorted()
        let visible = row.visible(on: desk, at: arrivedThrough, reduced: reduced)
        let size = row.frame.height * camera.zoom
        ZStack(alignment: .topLeading) {
            ForEach(visible.prefix(3)) { sender in
                if let mark = sender.mark, let box = row.slot(sender.id) {
                    AgentMarkView(number: mark, size: size)
                        .help(sender.name)
                        .position(x: box.midX * camera.zoom + camera.pan.width, y: box.midY * camera.zoom + camera.pan.height)
                }
            }
            if visible.count > 3, let box = row.slot(visible[3].id) {
                Text("+\(visible.count - 3)").font(.system(size: max(9, size * 0.46), weight: .semibold))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: size, height: size).background(.regularMaterial, in: Circle())
                    .help(visible.dropFirst(3).map(\.name).joined(separator: ", "))
                    .position(x: box.midX * camera.zoom + camera.pan.width, y: box.midY * camera.zoom + camera.pan.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.name + " · Working for " + visible.map(\.name).joined(separator: ", "))
        .accessibilityHidden(visible.isEmpty || desk.nodes.contains { $0.id == row.id })
        // An initially empty row can miss the explicit timeline tick at landing.
        // Wake once per arrival, then keep the mark for the lifetime of the work.
        .task(id: arrivals) {
            for arrival in arrivals where arrival > arrivedThrough {
                let delay = arrival - Date.timeIntervalSinceReferenceDate
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                arrivedThrough = arrival
            }
        }
    }
}

struct NodeWiresView: View {
    let desk: TaskDesk
    let harnesses: Harnesses
    let frames: [RouteAnchors.Item: CGRect]
    let obstacles: [CGRect]
    let tasks: CGRect
    let camera: CanvasCamera
    let size: CGSize
    @Binding var selection: WireSelection?
    let pan: (CGSize) -> Void
    var pointer: Binding<CGPoint?> = .constant(nil)
    var buildCaller: ExplorerCaller?
    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Focus?
    private enum Focus: Hashable { case port(WirePort.ID), edge(String) }
    private struct Drag {
        let id: WirePort.ID
        let point: CGPoint
        let moved: Bool
    }

    private var geometry: WireGeometry {
        let walls = Array(frames.values) + obstacles
        var ports: [WirePort] = []
        func add(_ id: String, _ name: String, _ mark: Int?, _ ink: Color, off: Bool = false) {
            let group = id == TaskDesk.tasksPortID
            guard let frame = group ? tasks : frames[.node(id)], !frame.isEmpty else { return }
            for side in WireSide.allCases {
                let port = WirePort(node: id, name: name, mark: mark, frame: frame, side: side, ink: ink, off: off)
                if !walls.contains(where: { !frame.contains($0) && $0.contains(port.center) }) {
                    ports.append(port)
                }
            }
        }
        add(TaskDesk.tasksPortID, "Tasks", nil, .blue)
        for node in desk.nodes {
            let agent = node.role == .agent
            add(node.id, node.name, node.mark, node.isExplorer ? .teal : agent ? .indigo : .orange,
                off: agent && node.rights.link == .off)
        }
        for task in desk.tasks { add(task.id, task.shownTitle, task.shownMark, .purple) }
        return WireGeometry(camera: camera, walls: walls, ports: ports)
    }

    private func edges(_ map: WireGeometry) -> [WireEdge] {
        var occupied: [WirePort.ID: Int] = [:]
        return desk.wires.compactMap { wire in
            guard let (a, b) = map.endpoints(wire) else { return nil }
            let lane = max(occupied[a.id] ?? 0, occupied[b.id] ?? 0)
            occupied[a.id] = lane + 1
            occupied[b.id] = lane + 1
            return WireEdge(wire: wire, from: a, to: b, route: map.route(a, b, lane: lane),
                            lane: lane, triggered: desk.triggers.has(wire.id))
        }
    }

    var body: some View {
        let map = geometry
        let edges = edges(map)
        let rows = SenderRow.layout(desk, frames: frames, walls: map.walls, zoom: camera.zoom, buildCaller: buildCaller)
        let target = drag.flatMap { $0.moved ? map.target(at: $0.point, excluding: $0.id.node) : nil }
        let flights = desk.traffic.trips.compactMap { $0.route.nodePair }.map { from, to in
            desk.wireForContact(from, to)?.id ?? NodeWire(from: from, to: to, both: false).id
        }
        ZStack(alignment: .topLeading) {
            if let service = frames[.node(TaskDesk.buildID)],
               let route = BoardLink.connection(from: tasks, to: service, obstacles: obstacles + frames.values.filter {
                    $0 != service && !tasks.contains($0)
               }) {
                // A fixed service path, never a peer messaging permission.
                let deliveries = desk.traffic.trips.filter { $0.route.nodePair?.1 == TaskDesk.buildID }
                WirePulse(route: route, zoom: camera.zoom, offset: camera.pan, both: false,
                          active: desk.buildHandoffs.contains { desk.merging($0.id) }, busy: !deliveries.isEmpty)
                // Keep the arrival on the same dotted path and out of the service's text.
                ForEach(deliveries) { trip in
                    BoardLink(from: tasks, to: service, obstacles: obstacles + [tasks, service],
                              trip: trip, zoom: camera.zoom, offset: camera.pan, palette: .lagoon, wireRoute: route,
                              slot: rows.first { $0.id == TaskDesk.buildID }?.slot(trip.senderID))
                }
            }
            ForEach(edges) { edge in
                if let route = edge.route {
                    WireLine(route: route, map: map, viewport: size, both: edge.wire.both,
                             selected: selection == .edit(edge.id), busy: flights.contains(edge.id),
                             focused: focus == .edge(edge.id), pan: pan)
                    { toggle(edge) }
                    .focused($focus, equals: .edge(edge.id))
                    .contextMenu { disconnect(edge) }
                    .onKeyPress(keys: wireDeleteKeys) { _ in
                        guard selection == .edit(edge.id) else { return .ignored }
                        remove(edge)
                        return .handled
                    }
                    .onKeyPress(.escape) { close(edge); return .handled }
                    .accessibilityLabel(edge.name + (edge.triggered ? ", trigger" : ""))
                    .help(edge.name + (desk.canRemoveWire(edge.wire) ? " · Delete to disconnect" : " · Busy"))
                }
            }
            preview(map, edges, target).allowsHitTesting(false).accessibilityHidden(true)
            ForEach(desk.traffic.trips) { trip in
                traffic(trip, map, edges, rows)
            }
            ForEach(rows) { row in
                SenderMarks(row: row, desk: desk, camera: camera)
            }
            ForEach(map.ports) { port in
                socket(port, map, edges).position(map.screen(port.center))
            }
            .modifier(WireHover(map: map, obstacles: obstacles, pointer: pointer, dragPoint: drag?.point))
            if case let .edit(id) = selection, let edge = edges.first(where: { $0.id == id }) {
                let point = map.screen(edge.route?.point(0.5) ?? edge.from.center)
                let rect = WireGeometry.editor(at: point, in: size, names: [edge.from.name, edge.to.name],
                                              avoiding: map.ports.map { map.screen($0.center) })
                WireEditor(desk: desk, harnesses: harnesses, edge: edge, width: rect.width,
                           hintBelow: rect.minY < 40 || (rect.minY > point.y && rect.maxY + 40 <= size.height),
                           close: { close(edge) }, remove: { remove(edge) })
                    .id(id).contextMenu { disconnect(edge) }
                    .position(x: rect.midX, y: rect.midY)
                    .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .onChange(of: map.ports.map(\.id)) {
            if case let .start(id) = selection, !map.ports.contains(where: { $0.id == id }) { selection = nil }
        }
        .onChange(of: edges.map(\.id)) {
            if case let .edit(id) = selection, !edges.contains(where: { $0.id == id }) { selection = nil }
        }
    }

    @ViewBuilder private func traffic(_ trip: BoardTraffic.Trip, _ map: WireGeometry, _ edges: [WireEdge], _ rows: [SenderRow]) -> some View {
        if let (from, to) = trip.route.nodePair, to != TaskDesk.buildID {
            let id = desk.wireForContact(from, to)?.id ?? NodeWire(from: from, to: to, both: false).id
            let edge = edges.first { $0.id == id }
            let forward = edge?.from.node == from || edge?.to.node == to
            let source = forward ? edge?.from : edge?.to
            let endpoint = forward ? edge?.to : edge?.from
            // Tasks may grant access, but the mark belongs to the individual recipient.
            let target = endpoint?.group == true && trip.senderMark != nil ? nil : endpoint
            if let a = source?.frame ?? frames[.node(from)], let b = target?.frame ?? frames[.node(to)] {
                let walls = frames.compactMap { key, frame in
                    key == .node(source?.node ?? from) || key == .node(target?.node ?? to) ? nil : frame
                }
                let route = target == nil ? nil : edge.flatMap { forward ? $0.route : map.route($0.to, $0.from, lane: $0.lane) }
                BoardLink(from: a, to: b, obstacles: walls + obstacles, trip: desk.displayTrip(trip, from: from), zoom: camera.zoom,
                          offset: camera.pan, palette: .lagoon, wireRoute: route,
                          showsSenderMark: desk.showsSenderMark(from: trip.senderID ?? from, to: to),
                          slot: rows.first { $0.id == to }?.slot(trip.senderID))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func preview(_ map: WireGeometry, _ edges: [WireEdge], _ target: WirePort?) -> some View {
        let ink = scheme == .light ? Color(red: 0.35, green: 0.30, blue: 0.52) : Color(red: 0.8, green: 0.74, blue: 1)
        return Canvas { context, _ in
            guard let drag, drag.moved, let port = map.ports.first(where: { $0.id == drag.id }) else { return }
            context.translateBy(x: camera.pan.width, y: camera.pan.height)
            context.scaleBy(x: camera.zoom, y: camera.zoom)
            let lane = edges.filter { $0.from.id == port.id || $0.to.id == port.id }.count
            let route: BoardRoute?
            if let target {
                let valid = desk.canSetWire(from: port.node, to: target.node) ||
                    desk.canSetWire(from: target.node, to: port.node)
                let highlight = valid ? Color.focusTint.opacity(0.22) : Color.gray.opacity(0.16)
                context.fill(Path(roundedRect: target.frame, cornerRadius: 14), with: .color(highlight))
                route = valid ? map.route(port, target, lane: lane) : nil
            } else {
                route = map.preview(port, to: drag.point, lane: lane)
            }
            if let route {
                let step = max(4.8, 3.8 / camera.zoom)
                context.stroke(route.path, with: .color(ink),
                               style: StrokeStyle(lineWidth: max(2.4, 1.8 / camera.zoom), lineCap: .round, dash: [0.01, step]))
            }
        }
    }

    private func connect(_ a: WirePort.ID, _ b: WirePort.ID) {
        let wire = desk.wires.first { $0.connects(a.node, b.node) }
        let forward = wire.map { $0.from == a.node } ?? desk.canSetWire(from: a.node, to: b.node)
        let from = forward ? a : b, to = forward ? b : a
        // Moving a connection to another side only changes its layout.
        let saved = desk.setWire(from: from.node, to: to.node, both: wire?.both ?? false,
                                 fromSide: from.side, toSide: to.side)
        if saved || wire != nil {
            selection = .edit(NodeWire(from: a.node, to: b.node, both: false).id)
        }
    }

    private func choose(_ id: WirePort.ID) {
        if case let .start(first) = selection {
            if first.node == id.node { selection = nil } else { connect(first, id) }
        } else {
            selection = .start(id)
            focus = .port(id)
        }
    }

    private func toggle(_ edge: WireEdge) {
        if selection == .edit(edge.id) { close(edge) } else { selection = .edit(edge.id) }
    }

    private func close(_ edge: WireEdge) {
        selection = nil
        focus = .port(edge.from.id)
    }

    private func remove(_ edge: WireEdge) {
        guard desk.canRemoveWire(edge.wire) else { return }
        desk.removeWire(edge.wire)
        selection = nil
        focus = .port(edge.from.id)
    }

    private func disconnect(_ edge: WireEdge) -> some View {
        Button("Disconnect", role: .destructive) { remove(edge) }.disabled(!desk.canRemoveWire(edge.wire))
    }

    private func socket(_ port: WirePort, _ map: WireGeometry, _ edges: [WireEdge]) -> some View {
        let attached = edges.filter { $0.from.node == port.node || $0.to.node == port.node }
        let disabled = port.off && attached.isEmpty
        let hint = disabled ? "Harness Link is off. Enable it in the agent settings." :
            "Drag to a card or select two dots to connect."
        return WireDot(port: port, selected: selection == .start(port.id),
                       pressed: drag?.id == port.id, focused: focus == .port(port.id),
                       zoom: camera.zoom, radius: map.hitRadius, area: map.hitArea(port))
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .port(port.id))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(TaskDesk.space))
                .updating($drag) { value, state, _ in
                    state = Drag(id: port.id, point: value.location,
                                 moved: hypot(value.translation.width, value.translation.height) >= 5)
                }
                .onEnded { value in
                    // Hover events can pause while the mouse is down.
                    pointer.wrappedValue = CGRect(origin: .zero, size: size).contains(value.location) ? value.location : nil
                    if hypot(value.translation.width, value.translation.height) < 5 { choose(port.id) }
                    else if let target = geometry.target(at: value.location, excluding: port.node) {
                        connect(port.id, target.id)
                    } else { selection = nil }
                })
            .onKeyPress(keys: [.space, .return]) { _ in choose(port.id); return .handled }
            .onKeyPress(.escape) { selection = nil; return .handled }
            // With keyboard navigation off, focus may stay on the source after a drag.
            .onKeyPress(keys: wireDeleteKeys) { _ in
                guard case let .edit(id) = selection, let edge = attached.first(where: { $0.id == id })
                else { return .ignored }
                remove(edge)
                return .handled
            }
            .contextMenu {
                ForEach(attached) { edge in
                    Button(edge.name) { selection = .edit(edge.id) }
                    Button("Disconnect \(edge.name)", role: .destructive) { remove(edge) }
                        .disabled(!desk.canRemoveWire(edge.wire))
                }
            }
            .accessibilityLabel("Connect \(port.name), \(port.side.rawValue)")
            .accessibilityHint(hint)
            .accessibilityAddTraits(selection == .start(port.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { choose(port.id) }
            .disabled(disabled)
            .help(hint)
    }

}

/// Only the narrow stroke takes input. Drags beginning on it still pan the board.
private struct WireLine: View {
    let route: BoardRoute
    let map: WireGeometry
    let viewport: CGSize
    let both, selected, busy, focused: Bool
    let pan: (CGSize) -> Void
    let toggle: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @GestureState private var pressed = false
    @State private var previous = CGSize.zero

    var body: some View {
        // AppKit can use a focusable view's entire frame for drag tracking.
        // Keep the interactive surface local to the stroke, away from cards.
        let path = map.hitPath(route)
        let visible = path.boundingRect.intersection(CGRect(origin: .zero, size: viewport))
        let bounds = visible.isEmpty ? .zero : visible.integral
        let hit = path.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let active = enabled && (selected || hovered || pressed || focused)
        hit.fill(Color.primary.opacity(enabled && pressed ? 0.15 : 0))
        .frame(width: bounds.width, height: bounds.height)
        .contentShape(hit)
        .onContinuousHover { phase in
            if case let .active(point) = phase { hovered = hit.contains(point) }
            else { hovered = false }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(TaskDesk.space))
            .updating($pressed) { _, flag, _ in flag = true }
            .onChanged { value in
                let t = value.translation
                guard previous != .zero || hypot(t.width, t.height) >= 4 else { return }
                pan(CGSize(width: t.width - previous.width, height: t.height - previous.height))
                previous = t
            }
            .onEnded { _ in
                if previous == .zero { toggle() }
                previous = .zero
            })
        .focusable().focusEffectDisabled()
        .onKeyPress(keys: [.space, .return]) { _ in toggle(); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { toggle() }
        .background(alignment: .topLeading) {
            // This WirePulse clips in view coordinates. Translate the route
            // into the same local box as the hit path before placing both.
            let pan = map.camera.pan
            WirePulse(route: route, zoom: map.camera.zoom,
                      offset: CGSize(width: pan.width - bounds.minX, height: pan.height - bounds.minY),
                      both: both, active: active, busy: busy)
        }
        .offset(x: bounds.minX, y: bounds.minY)
    }
}

private extension BoardTraffic.Trip.Route {
    var nodePair: (String, String)? {
        switch self {
        case let .workflow(a, b): return (b, a)
        case let .creation(a, b), let .message(a, b): return (a, b)
        default: return nil
        }
    }
}

private extension EnvironmentValues {
    @Entry var hoveredWireNode: String? = nil
}

/// Only publish changes of node to the sockets. Moving within a card doesn't change the routes.
private struct WireHover: ViewModifier {
    let map: WireGeometry
    let obstacles: [CGRect]
    @Binding var pointer: CGPoint?
    let dragPoint: CGPoint?
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let hovered = (dragPoint ?? pointer).flatMap { point -> String? in
            guard enabled, !obstacles.contains(where: { map.camera.screen($0).contains(point) }) else { return nil }
            return map.target(at: point)?.node
        }
        content.environment(\.hoveredWireNode, hovered)
    }
}

private struct WireDot: View {
    let port: WirePort
    let selected, pressed, focused: Bool
    let zoom, radius: CGFloat
    let area: CGRect
    @Environment(\.hoveredWireNode) private var hoveredNode
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false
    @State private var keyboardFocus = false

    var body: some View {
        let ink = port.ink
        let lit = enabled && hovered
        let active = enabled && (selected || pressed)
        let highlight = (active ? 0.40 : lit ? 0.22 : 0) + (enabled && focused ? 0.18 : 0)
        let hit = radius * 2
        let clearance = min(radius - area.minX, radius - area.minY, area.maxX - radius, area.maxY - radius)
        let size = min(max(7, min(11, 11 * zoom)), max(3, clearance * 1.8))
        let shape = Path(ellipseIn: CGRect(x: 0, y: 0, width: hit, height: hit)).intersection(Path(area))
        // Keep the gesture, keyboard focus and hit shape mounted when the drag leaves its source.
        Color.clear.frame(width: hit, height: hit)
            .overlay {
                if hoveredNode == port.node {
                    Circle().fill(ink)
                        .overlay { Circle().strokeBorder(.white, lineWidth: min(1.7, size / 6)) }
                        .frame(width: size, height: size)
                        .shadow(color: .black.opacity(0.35), radius: 1)
                        .scaleEffect(!reduced && (lit || active) ? 1.22 : 1)
                        .frame(width: hit, height: hit)
                        .background(ink.opacity(highlight), in: shape)
                        .allowsHitTesting(false)
                        .transition(.identity)
                } else if enabled && focused && keyboardFocus {
                    // Tab can reach a side without a pointer. Mark only its direction, never the dots.
                    let horizontal = port.normal.dx != 0
                    Capsule().fill(ink.opacity(0.65))
                        .frame(width: horizontal ? hit : 5, height: horizontal ? 5 : hit)
                        .frame(width: hit, height: hit)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                        .transition(.identity)
                }
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .pointerStyle(enabled ? .link : .default)
            .onHover { hovered = $0 }
            .onChange(of: focused) {
                let event = NSApp.currentEvent?.type
                keyboardFocus = focused && (event == .keyDown || event == .keyUp)
            }
            .onChange(of: hoveredNode) { keyboardFocus = false }
            .animation(reduced ? nil : .easeOut(duration: 0.11), value: lit)
    }
}

private struct WireButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let lit = enabled && hovered
        let pressed = enabled && configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .foregroundStyle(Color.primary.opacity(selected || lit ? 1 : 0.73))
            .scaleEffect(pressed && !reduced ? 0.94 : 1)
            .background(shape.fill(Color.primary.opacity(pressed ? 0.23 : lit ? 0.12 : 0)))
            .contentShape(Rectangle())
            .pointerStyle(enabled ? .link : .default)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.11), value: lit)
    }
}

private struct UnlinkIcon: View {
    var body: some View {
        ZStack {
            Path { p in
                for point in [CGPoint(x: 2.45, y: 11.4), CGPoint(x: 13.55, y: 4.6)] {
                    p.addEllipse(in: CGRect(x: point.x - 1.65, y: point.y - 1.65, width: 3.3, height: 3.3))
                }
            }.stroke(lineWidth: 1.45)
            Path { p in
                for point in [CGPoint(x: 4.8, y: 8.9), CGPoint(x: 11.2, y: 7.1)] {
                    p.addEllipse(in: CGRect(x: point.x - 0.8, y: point.y - 0.8, width: 1.6, height: 1.6))
                }
            }.fill()
            Path { p in
                p.move(to: CGPoint(x: 7.1, y: 2.4))
                p.addLine(to: CGPoint(x: 8.9, y: 6.7))
                p.addLine(to: CGPoint(x: 7.1, y: 9.3))
                p.addLine(to: CGPoint(x: 8.9, y: 13.6))
            }.stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 16, height: 16)
    }
}

private struct WireEditor: View {
    private enum Action: String {
        case trigger = "Create Trigger"
        case unlink = "Remove Link"
    }

    let desk: TaskDesk
    let harnesses: Harnesses
    let edge: WireEdge
    let width: CGFloat
    let hintBelow: Bool
    let close, remove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focus: Int?
    @FocusState private var focusedAction: Action?
    @State private var hoveredAction: Action?
    @State private var triggerOpen = false

    private var compact: Bool { width < 365 }

    var body: some View {
        let forward = edge.from.comesBefore(edge.to)
        let left = forward ? edge.from : edge.to, right = forward ? edge.to : edge.from
        let current = edge.wire.both ? 1 : forward ? 0 : 2
        let step: CGFloat = compact ? 27 : 33
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        HStack(spacing: compact ? 4 : 7) {
            name(left)
            HStack(spacing: 0) {
                ForEach(0..<3) { index in
                    direction(index, from: index == 2 ? right : left, to: index == 2 ? left : right,
                              selected: index == current, width: step)
                }
            }
            .background(alignment: .leading) {
                RoundedRectangle(cornerRadius: 7).fill(Color.paper(1, dark: 0.35))
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                    .frame(width: step).offset(x: CGFloat(current) * step)
                    .animation(reduced ? nil : .easeOut(duration: 0.18), value: current)
                    .allowsHitTesting(false)
            }
            .padding(3).background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 10))
            name(right)
            actionButton(.trigger, perform: { triggerOpen.toggle() }) {
                Image(systemName: BoardMenuItem.triggers.symbol)
            }
            .popover(isPresented: $triggerOpen) {
                TriggerPanel(desk: desk, harnesses: harnesses, wire: edge.wire)
            }
            actionButton(.unlink, perform: remove) { UnlinkIcon() }
        }
        .padding(.horizontal, compact ? 9 : 13)
        .frame(width: width, height: 56)
        .background(shape.fill(Color.paper(1, dark: 0.15)).shadow(color: .black.opacity(0.17), radius: 12, y: 6))
        .overlay { shape.strokeBorder(Color.primary.opacity(0.16)).allowsHitTesting(false) }
        .onChange(of: focusedAction) {
            if focusedAction != nil { hoveredAction = nil }
        }
        // A mouse-dismissed popover can leave the host as first responder. Advance
        // its window's key loop explicitly when Tab reaches the last enabled action.
        .onKeyPress(keys: [.tab]) { press in
            guard !triggerOpen, focusedAction != nil else { return .ignored }
            if focusedAction == .unlink && press.modifiers == .shift {
                focusedAction = .trigger
            } else if !press.modifiers.isEmpty {
                return .ignored
            } else if focusedAction == .trigger && desk.canRemoveWire(edge.wire) {
                focusedAction = .unlink
            } else if let window = NSApp.currentEvent?.window {
                window.selectNextKeyView(nil)
            } else {
                return .ignored
            }
            return .handled
        }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(keys: wireDeleteKeys) { _ in remove(); return .handled }
        .task {
            await Task.yield()
            if !Task.isCancelled { focus = current }
        }
    }

    private func actionButton(_ action: Action, perform: @escaping () -> Void,
                              @ViewBuilder icon: () -> some View) -> some View {
        let enabled = action == .trigger || desk.canRemoveWire(edge.wire)
        let selected = action == .trigger && (triggerOpen || edge.triggered)
        return Button(role: action == .unlink ? .destructive : nil, action: perform) {
            icon().frame(width: 12, height: 28)
        }
        .focusable()
        .focused($focusedAction, equals: action)
        .onKeyPress(.space) { perform(); return .handled }
        .controlStyle(SupportStyle(selected: selected, groupHover: hoveredAction == action))
        .accessibilityLabel(action.rawValue)
        .onHover { inside in
            if inside && enabled { hoveredAction = action }
            else if hoveredAction == action { hoveredAction = nil }
        }
        .overlay(alignment: .trailing) {
            if enabled && !triggerOpen && (hoveredAction ?? focusedAction) == action {
                Text(verbatim: action.rawValue)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 9).frame(height: 26).fixedSize()
                    .background(Color.paper(1, dark: 0.18), in: .rect(cornerRadius: 7))
                    .foregroundStyle(Color.primary)
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                    .offset(y: hintBelow ? 47 : -47)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .disabled(!enabled)
    }

    private func name(_ port: WirePort) -> some View {
        HStack(spacing: compact ? 3 : 5) {
            if let mark = port.mark { AgentMarkView(number: mark, size: compact ? 17 : 21) }
            else { Image(systemName: "square.grid.2x2").foregroundStyle(port.ink) }
            Text(port.name).font(.system(size: compact ? 13 : 15, weight: .semibold)).tracking(-0.25).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(port.name)
    }

    private func direction(_ index: Int, from: WirePort, to: WirePort, selected: Bool, width: CGFloat) -> some View {
        let both = index == 1
        let allowed = desk.canSetWire(from: from.node, to: to.node) && (!both || desk.canSetWire(from: to.node, to: from.node))
        let enabled = allowed && desk.canRemoveWire(edge.wire)
        let description = from.name + (both ? " ↔ " : " → ") + to.name
        let hint: String
        if allowed {
            hint = "Wait for the current run to finish."
        } else if desk.agent(from.node)?.service != nil || (both && desk.agent(to.node)?.service != nil) {
            hint = "Service Node can only reply to requests."
        } else if !desk.canWire(from: from.node, to: to.node) || both && !desk.canWire(from: to.node, to: from.node) {
            hint = "Checks only receive requests from tasks."
        } else {
            hint = "Check Harness Link permissions in agent settings."
        }
        return Button {
            if !selected { desk.setWire(from: from.node, to: to.node, both: both) }
        } label: {
            Image(systemName: ["arrow.right", "arrow.left.arrow.right", "arrow.left"][index])
                .font(.system(size: 15, weight: .medium)).frame(width: width, height: 28)
        }
        .buttonStyle(WireButtonStyle(selected: selected))
        .focused($focus, equals: index)
        .fieldBorder(focused: focus == index, radius: 7, edge: .clear)
        .accessibilityLabel(description)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!enabled)
        .help(enabled ? description : hint)
    }
}
