import SwiftUI

/// The line may cross the Workflow outline anywhere on its way to the page.
/// The same solver serves the trips between two nodes inside Workflow.
struct BoardRoute {
    let path: Path
    let length: CGFloat
    let across: Bool
    private let curve: Cubic
    private let samples: [(distance: CGFloat, point: CGPoint)]
    var direct: Bool { samples.isEmpty }
    var start: CGPoint { curve.a }
    var end: CGPoint { curve.d }

    /// A page can be moved over a node. Keep the usual port unless it is actually covered.
    static func ports(on rect: CGRect, preferred: CGPoint, obstacles: [CGRect]) -> [CGPoint] {
        func free(_ point: CGPoint) -> Bool {
            !obstacles.contains { $0.insetBy(dx: -0.01, dy: -0.01).contains(point) }
        }
        if free(preferred) { return [preferred] }
        return [CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.midX, y: rect.maxY)].filter(free)
    }

    /// The two existing effects have different tangents and timing. Keep the
    /// exact cubic (including its parametrisation) whenever it fits.
    init?(start: CGPoint, end: CGPoint, across: Bool, reach: CGFloat = 0.39,
          obstacles: [CGRect], boundaries: [CGRect] = []) {
        self.across = across
        let dx = across ? (end.x - start.x) * reach : 0
        let dy = across ? 0 : (end.y - start.y) * reach
        let curve = Cubic(a: start, b: CGPoint(x: start.x + dx, y: start.y + dy),
                          c: CGPoint(x: end.x - dx, y: end.y - dy), d: end)
        self.curve = curve
        var line = Path()
        line.move(to: start)
        // Leave the 12 pt channels between adjacent workers open. Only reduce
        // clearance if an unusually close pair of nodes seals off a port.
        for gap: CGFloat in [5.5, 2, 0.01] {
            let walls = obstacles.map { $0.insetBy(dx: -gap, dy: -gap) } + boundaries
            if !walls.contains(where: { curve.hits($0) }) {
                line.addCurve(to: end, control1: curve.b, control2: curve.c)
                path = line
                samples = []
                length = start.distance(to: end)
                return
            }
            guard let points = Self.shortest(from: start, to: end, walls: walls) else { continue }
            let rounded = Self.round(points, gap: gap, ports: false)
            path = rounded.path
            samples = rounded.samples
            length = rounded.samples.last!.distance
            return
        }
        // A covered port must not produce a line through the covering card.
        return nil
    }

    /// Wires leave a chosen side along its outward normal, even if the cursor is
    /// behind the card. Route between the ends of those leads so a corner can
    /// round off without crossing the actual card. Keep tight task rows open.
    init?(port start: CGPoint, normal: CGVector, to end: CGPoint, arrival: CGVector?,
          obstacles: [CGRect], lane: Int = 0) {
        guard start != end else { return nil }
        across = normal.dx != 0
        let distance = start.distance(to: end)
        func lead(_ p: CGPoint, _ n: CGVector, _ length: CGFloat) -> CGPoint {
            CGPoint(x: p.x + n.dx * length, y: p.y + n.dy * length)
        }
        // Opposite ports share the narrow channel between the two facing
        // edges. Their lateral separation must never push a lead past it.
        func reach(_ n: CGVector) -> CGFloat {
            let span = abs((end.x - start.x) * n.dx + (end.y - start.y) * n.dy)
            let opposite = arrival.map { normal.dx == -$0.dx && normal.dy == -$0.dy } ?? false
            return min(110, span * (opposite ? 0.39 : 0.72))
        }
        let first = lead(start, normal, reach(normal))
        let last = arrival.map { lead(end, $0, reach($0)) } ?? end
        let cubic = Cubic(a: start, b: first, c: last, d: end)
        curve = cubic
        // Cubic.hits relies on monotonicity on both axes. If the normals
        // disagree, use the same rounded detour as for an intervening card.
        let monotone = first != start && (arrival == nil || last != end) &&
            (first.x - start.x) * (last.x - first.x) >= 0 &&
            (first.y - start.y) * (last.y - first.y) >= 0 &&
            (end.x - last.x) * (last.x - first.x) >= 0 &&
            (end.y - last.y) * (last.y - first.y) >= 0
        if monotone, !obstacles.contains(where: { cubic.hits($0) }) {
            var line = Path()
            line.move(to: start)
            line.addCurve(to: end, control1: first, control2: last)
            path = line
            length = distance
            samples = []
            return
        }
        let preferred: CGFloat = 32 + CGFloat(min(lane, 3)) * 9
        let gaps: [CGFloat] = (preferred > 32 ? [preferred] : []) + [32, 22, 14, 9, 5.5, 2, 0.01]
        for gap in gaps {
            let a = lead(start, normal, gap)
            let b = arrival.map { lead(end, $0, gap) } ?? end
            let walls = obstacles.map { $0.insetBy(dx: -gap, dy: -gap) }
            guard !obstacles.contains(where: { $0.blocks(start, a) || $0.blocks(b, end) }),
                  !walls.contains(where: { $0.insetBy(dx: 0.001, dy: 0.001).contains(a) ||
                                           $0.insetBy(dx: 0.001, dy: 0.001).contains(b) }),
                  var points = Self.shortest(from: a, to: b, walls: walls) else { continue }
            points.insert(start, at: 0)
            if b != end { points.append(end) }
            let rounded = Self.round(points, gap: gap, ports: true)
            path = rounded.path
            samples = rounded.samples
            length = rounded.samples.last!.distance
            return
        }
        return nil
    }

    private static func round(_ points: [CGPoint], gap: CGFloat, ports: Bool)
        -> (path: Path, samples: [(distance: CGFloat, point: CGPoint)]) {
        let start = points[0], end = points[points.count - 1]
        var line = Path()
        line.move(to: start)
        var marks: [(CGFloat, CGPoint)] = [(0, start)]
        func append(_ p: CGPoint) {
            let last = marks[marks.count - 1]
            if p != last.1 { marks.append((last.0 + last.1.distance(to: p), p)) }
        }
        for i in 1..<(points.count - 1) {
            let turn = points[i], before = points[i - 1], after = points[i + 1]
            let incoming = turn.distance(to: before), outgoing = turn.distance(to: after)
            // A quadratic cuts at most half the trim distance off the
            // original segments. Even the inside of a turn stays clear.
            let trim = ports ? min(gap * 1.2, i == 1 ? incoming : incoming / 2,
                                   i == points.count - 2 ? outgoing : outgoing / 2)
                             : min(gap * 0.7, incoming / 2, outgoing / 2)
            let entry = turn.towards(before, trim / incoming)
            let exit = turn.towards(after, trim / outgoing)
            line.addLine(to: entry)
            append(entry)
            line.addQuadCurve(to: exit, control: turn)
            for step in 1...8 {
                let t = CGFloat(step) / 8
                append(entry.towards(turn, t).towards(turn.towards(exit, t), t))
            }
        }
        line.addLine(to: end)
        append(end)
        return (line, marks)
    }

    /// All particles, the wake and the returning head use the same distance
    /// along a detour, so a short corner never takes as long as a long run.
    func point(_ progress: CGFloat) -> CGPoint {
        if progress <= 0 { return start }
        if progress >= 1 { return end }
        if direct { return curve.point(progress) }
        let target = length * progress
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if samples[mid].distance < target { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        return a.point.towards(b.point, (target - a.distance) / (b.distance - a.distance))
    }

    /// Leave the wire a little before its socket and turn towards the sender mark.
    /// Route the last bend outside the recipient, including for side and bottom sockets.
    func landing(at point: CGPoint, avoiding walls: [CGRect]) -> BoardRoute? {
        let split = max(0, 1 - 64 / max(1, length))
        let pivot = self.point(split)
        guard split > 0, let tail = BoardRoute(start: pivot, end: point, across: across, obstacles: walls) else {
            return BoardRoute(start: start, end: point, across: across, obstacles: [], boundaries: walls)
        }
        return BoardRoute(prefix: self, through: split, tail: tail)
    }

    private init(prefix: BoardRoute, through split: CGFloat, tail: BoardRoute) {
        across = prefix.across
        curve = Cubic(a: prefix.start, b: prefix.start, c: tail.end, d: tail.end)
        var points = [(CGFloat.zero, prefix.start)]
        var line = Path()
        line.move(to: prefix.start)
        func append(_ p: CGPoint) {
            guard let last = points.last, last.1 != p else { return }
            points.append((last.0 + last.1.distance(to: p), p))
            line.addLine(to: p)
        }
        for (route, limit) in [(prefix, split), (tail, 1)] {
            if route.direct {
                for i in 1...32 { append(route.point(limit * CGFloat(i) / 32)) }
            } else {
                for sample in route.samples where sample.distance < route.length * limit { append(sample.point) }
                append(route.point(limit))
            }
        }
        path = line
        samples = points
        length = points.last!.0
    }

    private struct Cubic {
        let a, b, c, d: CGPoint
        func point(_ t: CGFloat) -> CGPoint {
            let mid = b.towards(c, t)
            return a.towards(b, t).towards(mid, t).towards(mid.towards(c.towards(d, t), t), t)
        }

        // Both cubics are monotone in x and y. Subdivide only boxes that
        // overlap a wall; sampling at fixed intervals could miss a thin one.
        func hits(_ rect: CGRect, depth: Int = 0) -> Bool {
            guard max(a.x, d.x) > rect.minX, min(a.x, d.x) < rect.maxX,
                  max(a.y, d.y) > rect.minY, min(a.y, d.y) < rect.maxY else { return false }
            if depth == 16 || rect.contains(a) || rect.contains(d) { return true }
            let ab = a.towards(b, 0.5), bc = b.towards(c, 0.5), cd = c.towards(d, 0.5)
            let left = ab.towards(bc, 0.5), right = bc.towards(cd, 0.5)
            let middle = left.towards(right, 0.5)
            return Cubic(a: a, b: ab, c: left, d: middle).hits(rect, depth: depth + 1)
                || Cubic(a: middle, b: right, c: cd, d: d).hits(rect, depth: depth + 1)
        }
    }

    /// A shortest free polyline can only turn at visible obstacle corners.
    /// Search that graph lazily with A*, preferring fewer bends on ties.
    static func shortest(from start: CGPoint, to end: CGPoint, walls: [CGRect]) -> [CGPoint]? {
        func visible(_ a: CGPoint, _ b: CGPoint) -> Bool {
            !walls.contains { $0.blocks(a, b) }
        }
        if visible(start, end) { return [start, end] }
        var vertices = [start, end]
        // Anchor preferences are dictionaries. Stable ordering keeps equally
        // short alternatives from switching sides during a drag.
        for r in walls.sorted(by: { ($0.minX, $0.minY, $0.maxX, $0.maxY) < ($1.minX, $1.minY, $1.maxX, $1.maxY) }) {
            vertices.append(contentsOf: [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                                         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
        }
        let estimate = vertices.map { $0.distance(to: end) }
        var cost = Array(repeating: CGFloat.infinity, count: vertices.count)
        var hops = Array(repeating: Int.max, count: vertices.count)
        var previous = Array(repeating: 0, count: vertices.count)
        var visited = Array(repeating: false, count: vertices.count)
        cost[0] = 0
        hops[0] = 0
        while true {
            var next: Int?
            for i in vertices.indices where !visited[i] && cost[i].isFinite {
                if let k = next {
                    let diff = cost[i] + estimate[i] - (cost[k] + estimate[k])
                    if diff > 1e-7 || (abs(diff) <= 1e-7 && hops[i] >= hops[k]) { continue }
                }
                next = i
            }
            guard var i = next else { return nil }
            if i == 1 {
                var result = [end]
                while i != 0 {
                    i = previous[i]
                    result.append(vertices[i])
                }
                return result.reversed()
            }
            visited[i] = true
            for j in vertices.indices where !visited[j] {
                let candidate = cost[i] + vertices[i].distance(to: vertices[j])
                let diff = candidate - cost[j]
                guard diff < -1e-7 || (abs(diff) <= 1e-7 && hops[i] + 1 < hops[j]),
                      visible(vertices[i], vertices[j]) else { continue }
                cost[j] = candidate
                hops[j] = hops[i] + 1
                previous[j] = i
            }
        }
    }
}

private extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
    func towards(_ p: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: x + (p.x - x) * t, y: y + (p.y - y) * t)
    }
}

private extension CGRect {
    /// Intersect the open x/y intervals along the segment. Touching a
    /// padded corner or following its edge is allowed.
    func blocks(_ a: CGPoint, _ b: CGPoint) -> Bool {
        guard max(a.x, b.x) > minX, min(a.x, b.x) < maxX,
              max(a.y, b.y) > minY, min(a.y, b.y) < maxY else { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        if dx == 0 || dy == 0 { return true }
        let x1 = (minX - a.x) / dx, x2 = (maxX - a.x) / dx
        let y1 = (minY - a.y) / dy, y2 = (maxY - a.y) / dy
        return max(min(x1, x2), min(y1, y2)) < min(max(x1, x2), max(y1, y2))
    }
}

/// Resolve live bounds in the drawing view, including SwiftUI's intermediate
/// positions while dragging, zooming or removing a worker.
struct RouteAnchors: PreferenceKey {
    enum Item: Hashable {
        case node(String), slot
    }
    typealias Value = [Item: Anchor<CGRect>]
    static let defaultValue: Value = [:]
    static func reduce(value: inout Value, nextValue: () -> Value) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func routeAnchor(_ item: RouteAnchors.Item) -> some View {
        anchorPreference(key: RouteAnchors.self, value: .bounds) { [item: $0] }
    }
}
