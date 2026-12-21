import SwiftUI

/// What the orchestrator can tell the Tasks node.
enum TaskSignal: Equatable {
    /// Make a task: its title and what is to be done.
    case create(title: String, request: String)
    /// Say what is happening with the task that stands at this place on the board, counted from 1.
    case update(number: Int, activity: String)

    static let orange = Color(red: 1, green: 0.58, blue: 0.16)

    /// What the orchestrator is told about the board with every request: the tasks there are, and
    /// the two lines it writes to act on them.
    static func brief(titles: [String]) -> String {
        let list = titles.isEmpty ? "(none yet)" : titles.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        You are the orchestrator of this project's task board. Tasks on the board now:
        \(list)
        To create a task, write a line by itself: @task new: <short title> | <what is to be done>
        To update a task, write a line by itself: @task <number>: <its new status, one short line>
        Write such lines only when the owner asks you to create or update tasks. Say in plain words what you did.

        The owner writes:
        """
    }

    /// Takes the signal lines out of an answer. Returns what is left to show, and the signals in
    /// the order written. A line that only looks like a signal stays in the text.
    static func parse(_ answer: String) -> (text: String, signals: [TaskSignal]) {
        var kept: [String] = [], signals: [TaskSignal] = []
        for line in answer.components(separatedBy: "\n") {
            if let signal = signal(line) { signals.append(signal) } else { kept.append(line) }
        }
        var text: [String] = []
        for line in kept where !(line.trimmingCharacters(in: .whitespaces).isEmpty && text.last?.trimmingCharacters(in: .whitespaces).isEmpty != false) {
            text.append(line)
        }
        return (text.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), signals)
    }

    static func signal(_ line: String) -> TaskSignal? {
        let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t`-*>"))
        guard bare.lowercased().hasPrefix("@task "), let colon = bare.firstIndex(of: ":") else { return nil }
        let target = bare[bare.index(bare.startIndex, offsetBy: 6)..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let rest = bare[bare.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        if target == "new" {
            let parts = rest.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let title = parts.first, !title.isEmpty else { return nil }
            return .create(title: title, request: parts.count > 1 ? parts[1] : "")
        }
        guard let number = Int(target), number > 0 else { return nil }
        return .update(number: number, activity: rest)
    }
}

/// A contact outlives a fast reply just long enough for both legs to be visible.
/// Keep each caller separate, even when two workers finish in the same frame.
@Observable final class BoardTraffic {
    /// Execution owns this record. Animation can be disabled or discarded independently.
    struct Work: Codable, Equatable {
        let id: UUID?
        let sender: ExplorerCaller
        let target: String
        let started: TimeInterval
        let arrival: TimeInterval
    }

    private(set) var work: [Work] = []

    func begin(_ route: Trip.Route, id: UUID, sender: ExplorerCaller, target: String,
               duration: TimeInterval = BoardLink.travel) {
        let now = Date.timeIntervalSinceReferenceDate
        let duration = max(0.01, duration)
        let first = work.first { $0.sender.id == sender.id && $0.target == target }
        work.append(Work(id: id, sender: sender, target: target, started: first?.started ?? now,
                         arrival: first?.arrival ?? (now + duration)))
        trips.append(Trip(id: id, route: route, sent: now, duration: duration, senderMark: sender.mark, senderID: sender.id))
    }

    struct Trip: Identifiable {
        enum Route: Equatable {
            case assignment(Int), workflow(String, String), creation(String,String), message(String,String)
            case lookup(String)
        }
        let id: UUID
        let route: Route
        let sent: TimeInterval
        let duration: TimeInterval
        var senderMark: Int?
        var replied: TimeInterval?
        var senderID: String?

        var arrival: TimeInterval { sent + duration }
        var end: TimeInterval? {
            if case .creation = route, senderMark == nil { return arrival }
            if case .assignment = route { return arrival }
            return replied.map { $0 + duration * 0.85 }
        }

        func leg(at time: TimeInterval) -> (progress: Double, returning: Bool) {
            if let replied, time >= replied {
                return (smooth((time - replied) / (duration * 0.85)), true)
            }
            return (smooth((time - sent) / duration), false)
        }

        func markAmount(at time: TimeInterval) -> Double {
            guard senderMark != nil else { return 0 }
            let leg = leg(at: time)
            let head = leg.returning ? 1 - leg.progress : leg.progress
            return smooth((head - 0.88) / 0.12)
        }
    }

    private(set) var trips: [Trip] = []

    func send(_ route: Trip.Route, id: UUID = UUID(), duration: TimeInterval = BoardLink.travel, senderMark: Int? = nil) {
        let trip = Trip(id: id, route: route, sent: Date.timeIntervalSinceReferenceDate,
                        duration: max(0.01, duration), senderMark: senderMark)
        trips.append(trip)
        retireAfterLanding(trip)
    }

    func reply(_ id: UUID) {
        work.removeAll { $0.id == id }
        guard let i = trips.firstIndex(where: { $0.id == id && $0.replied == nil }) else { return }
        trips[i].replied = max(Date.timeIntervalSinceReferenceDate, trips[i].arrival + 0.12)
        retireAfterLanding(trips[i])
    }

    func cancel(_ id: UUID) {
        work.removeAll { $0.id == id }
        trips.removeAll { $0.id == id }
    }

    private func retireAfterLanding(_ trip: Trip) {
        guard let end = trip.end else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, end - Date.timeIntervalSinceReferenceDate) + 0.9) { [weak self] in
            self?.trips.removeAll { $0.id == trip.id && $0.sent == trip.sent }
        }
    }
}

private func smooth(_ value: Double) -> Double {
    let u = min(1, max(0, value))
    return u * u * (3 - 2 * u)
}

/// Draw in board coordinates. The fine grid belongs to the canvas, not the moving pulse.
struct BoardLink: View {
    static let travel = 0.9
    let from: CGRect
    let to: CGRect
    let obstacles: [CGRect]
    let trip: BoardTraffic.Trip
    let zoom: CGFloat
    let offset: CGSize
    let palette: TaskPalette
    var wireRoute: BoardRoute? = nil
    var showsSenderMark = true
    var slot: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    @State private var waiting = false

    /// Keep the mark clear of the top socket. In a narrow row, slide it to
    /// either side of the socket before reducing its size to fit the gap.
    static func markFrame(above card: CGRect, avoiding walls: [CGRect], zoom: CGFloat, count: Int = 1) -> CGRect {
        let socket = max(9, 4 / zoom)
        let slots = CGFloat(max(1, count))
        let gap = max(4, 1 / zoom)
        let side = min(max(28, 14 / zoom), (card.width - gap * (slots - 1)) / slots)
        let minSide = min(side, max(12, 10 / zoom))
        func row(_ side: CGFloat, _ dx: CGFloat) -> CGRect {
            let width = side * slots + gap * (slots - 1)
            let inset: CGFloat = abs(dx) < width / 2 + socket ? socket + 2 : 2
            return CGRect(x: card.midX + dx - width / 2, y: card.minY - inset - side, width: width, height: side)
        }
        for size in [side, (side + minSide) / 2, minSide] {
            for dx: CGFloat in [0, 32, -32, 64, -64, 96, -96] {
                let box = row(size, dx)
                if box.minX >= card.minX, box.maxX <= card.maxX,
                   !walls.contains(where: { $0.intersects(box.insetBy(dx: -1, dy: -1)) }) { return box }
            }
        }
        var box = row(side, 0)
        while let hit = walls.first(where: { $0.intersects(box) }) { box.origin.y = hit.minY - box.height - 2 }
        return box
    }

    var landing: CGRect? {
        guard showsSenderMark, trip.senderMark != nil else { return nil }
        return slot ?? Self.markFrame(above: to, avoiding: obstacles + [from], zoom: zoom)
    }

    func flightRoute(to box: CGRect?) -> BoardRoute? {
        let wire = wireRoute ?? Self.connection(from: from, to: to, obstacles: obstacles)
        guard let box else { return wire }
        let end = CGPoint(x: box.midX, y: box.midY)
        let walls = obstacles + [from, to]
        if let route = wire?.landing(at: end, avoiding: walls) { return route }
        let port = Self.ends(from: from, to: box)
        return BoardRoute(start: port.start, end: end, across: port.across, obstacles: obstacles, boundaries: [from, to])
    }

    var body: some View {
        let box = landing
        // A hidden mark still fades the flight at the port and waits for the return leg.
        let stationary = waiting && trip.replied == nil
        Group {
            if !reduceMotion, !(stationary && trip.senderMark != nil), let route = flightRoute(to: box) {
                TimelineView(.animation(minimumInterval: stationary ? 1.0 / 12 : 1.0 / 60)) { frame in
                    flight(route, box, at: frame.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .task(id: trip.id) {
            guard !reduceMotion, !waiting, trip.end == nil else { return }
            let delay = max(0, trip.arrival + (trip.senderMark == nil ? 0.6 : 0.1) - Date.timeIntervalSinceReferenceDate)
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { waiting = true }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func flight(_ route: BoardRoute, _ box: CGRect?, at time: TimeInterval) -> some View {
        let amount = trip.markAmount(at: time)
        return Canvas { context, _ in
            guard amount < 1 else { return }
            context.translateBy(x: offset.width, y: offset.height)
            context.scaleBy(x: zoom, y: zoom)
            // The lens and the spreading particles extend beyond the centreline.
            var mask = Path()
            mask.addRects(obstacles)
            if box != nil { mask.addRect(to) }
            context.clip(to: mask, options: .inverse)
            context.opacity = 1 - amount
            paint(&context, route: route, at: time)
        }
        .overlay(alignment: .topLeading) {
            // SenderMarks owns the settled icon. A reply releases its slot even
            // if it arrives before the outbound animation has finished.
            if amount > 0, time < trip.arrival || slot == nil, let box, let mark = trip.senderMark {
                AgentMarkView(number: mark, size: box.width * zoom)
                    .scaleEffect(0.48 + 0.52 * amount)
                    .opacity(amount)
                    .position(x: box.midX * zoom + offset.width, y: box.midY * zoom + offset.height)
            }
        }
    }

    /// Where the line leaves one block and enters the other: the facing sides when the blocks
    /// stand side by side, top and bottom when one is above the other.
    static func ends(from a: CGRect, to b: CGRect, neighbor: CGRect? = nil) -> (start: CGPoint, end: CGPoint, across: Bool) {
        let line = midpoints(from: a, to: b)
        guard let neighbor else { return line }
        func port(_ point: CGPoint, on source: CGRect, toward target: CGRect) -> CGPoint {
            guard midpoints(from: source, to: neighbor).start == point else { return point }
            // Stay level with nearby nodes even if Tasks grows to many rows.
            // Keep a gap between the sockets when the two targets line up.
            func socket(_ edge: ClosedRange<CGFloat>, target: CGFloat, other: CGFloat, first: Bool) -> CGFloat {
                let inset = min(edge.upperBound - edge.lowerBound, min(a.width, b.width, neighbor.width)) / 8
                let split = (target + other) / 2
                let before = target < other || (target == other && first)
                let low = edge.lowerBound + (before ? 1 : 3) * inset
                let high = edge.upperBound - (before ? 3 : 1) * inset
                let goal = before ? min(target, split - inset) : max(target, split + inset)
                return min(high, max(low, goal))
            }
            if line.across {
                let y = socket(source.minY...source.maxY, target: target.midY, other: neighbor.midY,
                               first: target.midX < neighbor.midX)
                return CGPoint(x: point.x, y: y)
            }
            let x = socket(source.minX...source.maxX, target: target.midX, other: neighbor.midX,
                           first: target.midY < neighbor.midY)
            return CGPoint(x: x, y: point.y)
        }
        return (port(line.start, on: a, toward: b), port(line.end, on: b, toward: a), line.across)
    }

    private static func midpoints(from a: CGRect, to b: CGRect) -> (start: CGPoint, end: CGPoint, across: Bool) {
        if b.minX >= a.maxX { return (CGPoint(x: a.maxX, y: a.midY), CGPoint(x: b.minX, y: b.midY), true) }
        if b.maxX <= a.minX { return (CGPoint(x: a.minX, y: a.midY), CGPoint(x: b.maxX, y: b.midY), true) }
        if b.midY >= a.midY { return (CGPoint(x: a.midX, y: a.maxY), CGPoint(x: b.midX, y: b.minY), false) }
        return (CGPoint(x: a.midX, y: a.minY), CGPoint(x: b.midX, y: b.maxY), false)
    }

    // The title and model controls occupy more space on a worker than on the two small nodes.
    private static func grainBand(_ rect: CGRect) -> CGRect {
        if rect.size == TaskDesk.card {
            return CGRect(x: rect.minX, y: rect.maxY - 112, width: rect.width, height: 54)
        }
        return rect.insetBy(dx: 0, dy: rect.height * 0.39)
    }

    /// Three rows of four samples leave the card and settle in the recipient's grain.
    static func cluster(_ rect: CGRect, port: CGPoint) -> [CGPoint] {
        let band = grainBand(rect)
        let inset = band.insetBy(dx: min(25, rect.width / 4), dy: band.height * 0.22)
        let x = min(inset.maxX, max(inset.minX, port.x))
        let y = min(inset.maxY, max(inset.minY, port.y))
        return (0..<12).map { i in
            let row = i / 4, column = i % 4
            let dx = (CGFloat(column) - 1.5) * 4.8 + (row == 1 ? 1.2 : -1.2)
            return CGPoint(x: x + dx, y: y + CGFloat(row - 1) * 4.16)
        }
    }

    // Two samples per petal and two in the centre of the pinwheel.
    static func petals(at center: CGPoint) -> [CGPoint] {
        (0..<12).map { i in
            let angle = Double(i % 5) * 2 * .pi / 5 - 1.28
            let r: CGFloat = i < 5 ? 8 : i < 10 ? 4 : 0
            return CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
        }
    }

    static func connection(from: CGRect, to: CGRect, obstacles: [CGRect]) -> BoardRoute? {
        let ports = ends(from: from, to: to)
        let starts = BoardRoute.ports(on: from, preferred: ports.start, obstacles: obstacles)
        let ends = BoardRoute.ports(on: to, preferred: ports.end, obstacles: obstacles)
        var best: BoardRoute?
        for start in starts {
            for end in ends {
                let across = start.x == from.minX || start.x == from.maxX
                if let path = BoardRoute(start: start, end: end, across: across,
                                         obstacles: obstacles, boundaries: [from, to]),
                   path.length < (best?.length ?? .infinity) { best = path }
            }
        }
        return best
    }

    private var explorer: Color {
        scheme == .dark ? Color(red: 0.28, green: 0.95, blue: 0.84) : Color(red: 0.0, green: 0.58, blue: 0.54)
    }

    private func color(_ rgb: (Double, Double, Double), onBoard: Bool) -> Color {
        let dark = onBoard ? scheme == .dark : scheme != .dark
        let gain = dark ? 1.06 : 0.77
        return Color(red: min(1, rgb.0 * gain), green: min(1, rgb.1 * gain), blue: min(1, rgb.2 * gain))
    }

    func paint(_ context: inout GraphicsContext, route: BoardRoute, at time: TimeInterval) {
        guard time >= trip.sent, time < (trip.end ?? .infinity) + 0.9 else { return }
        let a = Self.cluster(from, port: route.start)
        let b = trip.senderMark == nil ? Self.cluster(to, port: route.end) : Self.petals(at: route.end)
        let (progress, returning) = trip.leg(at: time)
        let head = returning ? 1 - progress : progress
        let request = color(palette.primary, onBoard: true)
        let ink = returning ? explorer : request
        let fade = trip.end.map { smooth(($0 + 0.88 - time) / 0.78) } ?? 1
        let appear = smooth((time - trip.sent) / 0.16)
        let visibility = appear * fade
        let flight = sin(.pi * progress)
        let hot = route.point(head)
        let landing = returning ? (trip.end ?? trip.arrival) : trip.arrival
        let arrival = (time - landing + 0.1) / 0.68
        let departure = (time - (returning ? (trip.replied ?? trip.sent) : trip.sent)) / 0.36

        // The small dark patch is the space left by the borrowed dots.
        let paper = CardSurface.node(on: scheme).ground
        let hole = CGRect(x: a[0].x - 3, y: a[0].y - 3, width: 23, height: 15)
        context.fill(Path(roundedRect: hole, cornerRadius: 6), with: .color(paper.opacity(visibility * 0.94)))
        let trail = smooth((time - trip.sent - 0.22) / (trip.duration * 0.8)) *
            (trip.end.map { smooth(($0 + 0.42 - time) / 0.56) } ?? 1)
        if trail > 0 { wake(&context, route: route, time: time - trip.sent, ink: ink, strength: trail) }
        field(&context, route: route, head: hot, progress: head, intensity: flight, ink: ink)
        if !returning || trip.senderMark == nil {
            contact(&context, rect: returning ? to : from, port: returning ? route.end : route.start,
                    age: departure, incoming: false, ink: ink)
        }
        if returning || trip.senderMark == nil {
            contact(&context, rect: returning ? from : to, port: returning ? route.start : route.end,
                    age: arrival, incoming: true, ink: ink)
        }

        // Stagger the samples along the curve. Use the same positions on both legs.
        for i in a.indices {
            let rank = CGFloat(i) / 11
            let q = min(1, max(0, (progress - rank * 0.20) / 0.80))
            let u = returning ? 1 - q : q
            // On a detour, gather the cluster at its port before the first
            // turn. Carrying the card offset around a bend cuts the corner.
            let gather: CGFloat = route.direct ? 0 : 0.10
            var point = route.point((u - gather) / (1 - 2 * gather))
            let blend = route.direct ? 0.30 : gather
            let near = 1 - smooth(u / blend), far = smooth((u - (1 - blend)) / blend)
            point.x += (a[i].x - route.start.x) * near + (b[i].x - route.end.x) * far
            point.y += (a[i].y - route.start.y) * near + (b[i].y - route.end.y) * far
            let spread = CGFloat(i % 3 - 1) * sin(.pi * u) * 3.2
            if route.across { point.y += spread } else { point.x += spread }
            let outside = !from.contains(point) && !to.contains(point)
            let hue = returning ? (0.25, 0.89, 0.81) : (i.isMultiple(of: 3) ? palette.secondary : palette.primary)
            let breathing = 0.93 + 0.07 * cos((time - trip.sent) * 2.62)
            let radius = max(1.05 / zoom, 1.92 + 0.27 * flight)
            let sample = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
            context.fill(Path(ellipseIn: sample), with: .color(color(hue, onBoard: outside).opacity(visibility * breathing)))
        }
    }

    /// A low-contrast trace while Explorer holds the request. Limit samples for distant cards.
    private func wake(_ ctx: inout GraphicsContext, route: BoardRoute, time: Double, ink: Color, strength: Double) {
        let count = Int(min(480, route.length / (zoom < 0.5 ? 9.6 : 4.8)))
        guard count > 1 else { return }
        let crest = (time / 1.82).truncatingRemainder(dividingBy: 1)
        var faint = Path(), bright = Path()
        for i in 1..<count {
            let t = Double(i) / Double(count)
            let p = route.point(t)
            let wave = exp(-pow((t - crest) / 0.074, 2))
            let r = max(0.7 / zoom, 1 + 0.35 * wave)
            let dot = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            faint.addEllipse(in: dot)
            if wave > 0.3 { bright.addEllipse(in: dot) }
        }
        ctx.fill(faint, with: .color(ink.opacity(0.125 * strength)))
        ctx.fill(bright, with: .color(ink.opacity(0.125 * strength)))
    }

    /// A travelling lens over fixed board points. Bound the work to its footprint, even across a very long link.
    private func field(_ ctx: inout GraphicsContext, route: BoardRoute, head: CGPoint, progress: CGFloat,
                       intensity: CGFloat, ink: Color) {
        guard intensity > 0.01 else { return }
        let left = route.point(progress - 0.01), right = route.point(progress + 0.01)
        let length = max(0.001, hypot(right.x - left.x, right.y - left.y))
        let ux = (right.x - left.x) / length, uy = (right.y - left.y) / length
        let step = zoom < 0.5 ? 9.6 : 4.8
        var levels = Array(repeating: Path(), count: 8)
        let x0 = floor((head.x - 56) / step) * step
        let y0 = floor((head.y - 56) / step) * step
        for y in stride(from: y0, through: head.y + 56, by: step) {
            for x in stride(from: x0, through: head.x + 56, by: step) {
                let p = CGPoint(x: x, y: y)
                if from.contains(p) || to.contains(p) { continue }
                let dx = x - head.x, dy = y - head.y
                let along = (dx * ux + dy * uy) / 31
                let normal = (dy * ux - dx * uy) / 10
                let strength = exp(-along * along - normal * normal) * intensity
                let bucket = Int(strength * 7.99)
                guard bucket > 0 else { continue }
                let r = (0.72 + strength * 1.12) * step / 4.8
                levels[bucket].addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
        }
        for i in 1..<levels.count where !levels[i].isEmpty {
            ctx.fill(levels[i], with: .color(ink.opacity(Double(i) * 0.095)))
        }
    }

    /// Only illuminate the grain band. Keep the title and controls legible.
    private func contact(_ ctx: inout GraphicsContext, rect: CGRect, port: CGPoint,
                         age: Double, incoming: Bool, ink: Color) {
        guard age >= 0, age < 1 else { return }
        let flash = sin(.pi * min(1, age * (incoming ? 2.8 : 1.5)))
        if flash > 0.001 {
            let side = port.x == rect.minX || port.x == rect.maxX
            let length = 9 + 14 * flash
            let x = side ? 0.95 : length, y = side ? length : 0.95
            let a = CGPoint(x: port.x - x, y: port.y - y)
            let b = CGPoint(x: port.x + x, y: port.y + y)
            ctx.fill(Path(CGRect(origin: a, size: CGSize(width: x * 2, height: y * 2))),
                     with: .linearGradient(Gradient(colors: [.clear, ink.opacity(flash), .clear]), startPoint: a, endPoint: b))
        }
        let peak = incoming ? 100 * (1 - pow(1 - age, 2)) : 52 * (1 - age)
        let center = Self.cluster(rect, port: port)[5]
        let region = Self.grainBand(rect).insetBy(dx: 2, dy: 0)
        let radius = 1.84 * (1 - age * 0.48)
        var wave = Path()
        for row in -7...7 {
            let y = center.y + CGFloat(row) * 4.16
            for col in -24...24 {
                let x = center.x + CGFloat(col) * 4.8 + (row.isMultiple(of: 2) ? 0 : 2.4)
                guard region.contains(CGPoint(x: x, y: y)),
                      abs(hypot(x - center.x, y - center.y) - peak) < 6 else { continue }
                wave.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
            }
        }
        ctx.fill(wave, with: .color(ink.opacity((1 - age) * 0.84)))
    }
}

/// An orange light that runs once around a card's edge: something just happened to this task.
/// A bright head with a tail behind it, and the whole edge warm while it runs.
struct EdgeRun: View {
    var radius: CGFloat = 12
    @State private var head = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let live = head > 0 && head < 1.4
        ZStack {
            shape.strokeBorder(TaskSignal.orange.opacity(live ? 0.45 : 0), lineWidth: 1.5)
            shape.fill(TaskSignal.orange.opacity(live ? 0.07 : 0))
            ForEach(0..<4, id: \.self) { piece in
                let length = 0.34 - Double(piece) * 0.08
                shape.inset(by: 1).trim(from: max(0, head - length), to: min(1, head))
                    .stroke(piece == 3 ? Color(red: 1, green: 0.93, blue: 0.8) : TaskSignal.orange.opacity(0.35 + Double(piece) * 0.2),
                            style: StrokeStyle(lineWidth: 1.5 + CGFloat(piece), lineCap: .round))
            }
            .shadow(color: TaskSignal.orange.opacity(0.9), radius: 8)
        }
        .animation(.easeOut(duration: 0.4), value: live)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: 1.5)) { head = 1.4 } }
    }
}

/// A new task burning its way into the slot: a ragged glowing edge crosses the place; behind it
/// is the new card, ahead of it what stood there before.
struct BurnIn<New: View, Old: View>: View {
    let new: New
    let old: Old
    /// Holds the fire at one place, for a still picture of it.
    var showing: Double?
    var delay: TimeInterval = 0
    @State private var moving = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var time: TimeInterval { 1.15 }

    var body: some View {
        let progress = showing ?? moving
        ZStack {
            new.mask(BurnFront(progress: progress, part: .behind))
            old.mask(BurnFront(progress: progress, part: .ahead)).allowsHitTesting(false)
            Embers(progress: progress)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)
        }
        .onAppear { withAnimation(reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: Self.time).delay(delay)) { moving = 1 } }
    }
}

/// The fire itself: a scorched rim ahead of it, a wide glow, a thin white-hot line, and sparks
/// that fall behind and rise as they cool.
struct Embers: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            // Test the interpolated value. Both endpoints of the parent transaction are dark.
            guard progress > 0, progress < 1 else { return }
            let rect = CGRect(origin: .zero, size: size)
            let edge = BurnFront(progress: progress, part: .edge).path(in: rect)
            let ahead = BurnFront(progress: progress, part: .ahead).path(in: rect)
            // Charred paper, only on the side not yet burnt.
            context.drawLayer { layer in
                layer.clip(to: ahead)
                layer.addFilter(.blur(radius: 5))
                layer.stroke(edge, with: .color(Color(red: 0.3, green: 0.13, blue: 0.03).opacity(0.5)), lineWidth: 16)
            }
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 14))
                layer.stroke(edge, with: .color(TaskSignal.orange.opacity(0.75)), lineWidth: 20)
            }
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 3))
                layer.stroke(edge, with: .color(TaskSignal.orange), style: StrokeStyle(lineWidth: 4, lineJoin: .round))
            }
            context.stroke(edge, with: .color(Color(red: 1, green: 0.95, blue: 0.8)), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            for spark in 0..<22 {
                let seed = Double(spark)
                let age = (progress * 5 + seed * 0.618).truncatingRemainder(dividingBy: 1)
                let y = size.height * CGFloat((seed * 0.377 + floor(progress * 5 + seed * 0.618) * 0.29).truncatingRemainder(dividingBy: 1))
                let x = BurnFront.x(at: y, in: size, progress: progress - age * 0.1) - CGFloat(age * 10)
                let radius = 1.6 * (1 - age) + 0.4
                context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - CGFloat(age * 26) - radius, width: radius * 2, height: radius * 2)),
                             with: .color(Color(red: 1, green: 0.75 - 0.3 * age, blue: 0.35 - 0.3 * age).opacity(1 - age)))
            }
        }
    }
}

/// The burning edge, and the two sides of it. The edge leans, and is ragged like burning paper;
/// before the start it is wholly off one side, at the end wholly off the other.
struct BurnFront: Shape {
    enum Part { case behind, ahead, edge }
    var progress: Double
    let part: Part
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// Where the edge is at this height.
    static func x(at y: CGFloat, in size: CGSize, progress: Double) -> CGFloat {
        let lean = (y / max(size.height, 1) - 0.5) * -70
        let ragged = 10 * sin(Double(y) * 0.045 + progress * 9) + 5 * sin(Double(y) * 0.12 + progress * 21) + 2 * sin(Double(y) * 0.29 - progress * 33)
        return size.width * (progress * 1.5 - 0.25) + lean + ragged
    }

    func path(in rect: CGRect) -> Path {
        var edge = Path()
        var y: CGFloat = 0
        while y <= rect.height {
            let point = CGPoint(x: Self.x(at: y, in: rect.size, progress: progress), y: y)
            if y == 0 { edge.move(to: point) } else { edge.addLine(to: point) }
            y += min(2, max(rect.height - y, 0.001))
            if y >= rect.height { edge.addLine(to: CGPoint(x: Self.x(at: rect.height, in: rect.size, progress: progress), y: rect.height)); break }
        }
        switch part {
        case .edge: return edge
        case .behind:
            edge.addLine(to: CGPoint(x: -100, y: rect.height)); edge.addLine(to: CGPoint(x: -100, y: 0)); edge.closeSubpath()
        case .ahead:
            edge.addLine(to: CGPoint(x: rect.width + 100, y: rect.height)); edge.addLine(to: CGPoint(x: rect.width + 100, y: 0)); edge.closeSubpath()
        }
        return edge
    }
}

/// The first pulse lights up the page perimeter once it reaches the landing port.
struct HandoffTrace: View, Animatable {
    let rim: Path
    var progress: Double
    @Environment(\.colorScheme) private var scheme
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    struct Geometry {
        let route: BoardRoute
        let rim: Path
        var source: CGPoint { route.start }
        var wire: Path { route.path }
        var port: CGPoint { route.end }

        init?(worker: CGRect, page: CGRect, obstacles: [CGRect]) {
            guard !worker.isNull, !worker.intersects(page), !page.isEmpty else { return nil }
            guard let route = Self.connection(worker, page, obstacles) else { return nil }
            self.route = route
            let port = route.end

            // Begin the perimeter at the landing point, whichever edge faces the worker.
            let corners = [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX, y: page.minY),
                           CGPoint(x: page.maxX, y: page.maxY), CGPoint(x: page.minX, y: page.maxY)]
            let first = port.x == page.minX ? 0 : port.y == page.minY ? 1 : port.x == page.maxX ? 2 : 3
            var outline = Path()
            outline.move(to: port)
            for i in first..<(first + 4) {
                outline.addArc(tangent1End: corners[i % 4], tangent2End: corners[(i+1) % 4], radius: 18)
            }
            outline.addLine(to: port)
            rim = outline
        }

        // Use the very same socket centers as the worker's interactive wires.
        // Leave through the lower or upper socket if the next card blocks the side.
        private static func connection(_ worker: CGRect, _ page: CGRect, _ obstacles: [CGRect]) -> BoardRoute? {
            let ends = BoardLink.ends(from: worker, to: page)
            let walls = obstacles + [worker, page]
            let curve = BoardRoute(start: ends.start, end: ends.end, across: ends.across, reach: 0.48,
                                   obstacles: obstacles, boundaries: [worker, page])
            if let curve, curve.direct { return curve }
            let ports = BoardRoute.ports(on: page, preferred: ends.end, obstacles: obstacles)
            let bend = curve?.path.boundingRect ?? page
            let horizontal: WireSide = bend.midX > worker.midX ? .right : .left
            let vertical: WireSide = bend.midY > worker.midY ? .bottom : .top
            let sides = ends.across ? [vertical, horizontal] : [horizontal, vertical]
            for side in sides + WireSide.allCases.filter({ !sides.contains($0) }) {
                let start = side.center(in: worker)
                guard !obstacles.contains(where: { $0.insetBy(dx: -0.01, dy: -0.01).contains(start) }) else { continue }
                for port in ports {
                    guard let end = WireSide.allCases.first(where: { $0.center(in: page) == port }) else { continue }
                    if let route = BoardRoute(port: start, normal: side.normal, to: port, arrival: end.normal,
                                              obstacles: walls) { return route }
                }
            }
            return nil
        }
    }

    var body: some View {
        if progress > 0 && progress < 1 {
            let ink = scheme == .dark ? Color(red: 0.78, green: 0.72, blue: 1) : Color(red: 0.45, green: 0.35, blue: 0.82)
            let edge = 0.5 * smooth(progress / 0.6)
            let settle = smooth((progress - 0.42) / 0.58)
            ZStack(alignment: .topLeading) {
                ForEach(0..<2, id: \.self) { side in
                    rim.trimmedPath(from: side == 0 ? 0 : 1 - edge, to: side == 0 ? edge : 1)
                        .stroke(ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .shadow(color: ink.opacity(0.6), radius: 4)
                        .opacity(1 - settle)
                }
            }
        }
    }
}
