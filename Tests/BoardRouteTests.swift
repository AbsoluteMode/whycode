import SwiftUI

enum BoardRouteTests {
    static func run() {
        testSenderMark()
        let worker = CGRect(origin: .zero, size: TaskDesk.card)
        let step = worker.width + TaskDesk.gap
        let slot = worker.offsetBy(dx: step, dy: 0)
        let page = CGRect(x: 1130, y: -45, width: 800, height: 570)
        let start = CGPoint(x: worker.maxX, y: worker.midY)
        let end = CGPoint(x: page.minX, y: page.midY)

        // A clear route starts on the facing socket and keeps the Handoff curve and landing animation.
        let free = HandoffTrace.Geometry(worker: worker, page: page, obstacles: [])!
        var original = Path()
        original.move(to: start)
        let reach = (end.x - start.x) * 0.48
        original.addCurve(to: end, control1: CGPoint(x: start.x + reach, y: start.y),
                          control2: CGPoint(x: end.x - reach, y: end.y))
        precondition(free.wire == original && free.port == end && free.rim.currentPoint == end)
        let straight = BoardRoute(start: start, end: end, across: true, obstacles: [])!
        for i in 0...100 {
            let t = CGFloat(i) / 100
            let p = straight.point(t)
            let x = t + 0.17 * t * (1 - t) * (1 - 2 * t)
            let y = t * t * (3 - 2 * t)
            precondition(abs(p.x - start.x - x * (end.x - start.x)) < 1e-8)
            precondition(abs(p.y - start.y - y * (end.y - start.y)) < 1e-8)
        }

        // Two adjacent blockers have the same low edge. Only the two
        // outside corners belong to the shortest path, in either direction.
        let a = CGRect(x: 40, y: -30, width: 20, height: 40)
        let b = a.offsetBy(dx: 30, dy: 0)
        let origin = CGPoint.zero, target = CGPoint(x: 130, y: 0)
        let expected = [origin, CGPoint(x: 40, y: 10), CGPoint(x: 90, y: 10), target]
        precondition(BoardRoute.shortest(from: origin, to: target, walls: [a,b]) == expected)
        precondition(BoardRoute.shortest(from: target, to: origin, walls: [b,a]) == expected.reversed())
        let thin = CGRect(x: 49, y: -1, width: 0.01, height: 2)
        precondition(BoardRoute.shortest(from: origin, to: target, walls: [thin])!.count == 4)

        // The lower passage is only 12 pt high. Check the actual smoothed
        // wire, including the prefix followed by its moving tip.
        let row = worker.height + TaskDesk.gap
        let cards = [slot, slot.offsetBy(dx: step, dy: 0), worker.offsetBy(dx: 0, dy: row),
                     slot.offsetBy(dx: 0, dy: row), slot.offsetBy(dx: step, dy: row)]
        let dense = HandoffTrace.Geometry(worker: worker, page: page, obstacles: cards)!
        precondition(dense.rim == free.rim && dense.wire != free.wire)
        precondition(dense.wire.boundingRect.maxY <= worker.maxY + TaskDesk.gap)
        precondition(dense.wire.boundingRect.minY >= start.y)
        // At life size, Tasks has 16 pt side padding and Workflow adds 28 pt.
        let block = CGRect(origin: CGPoint(x: -16, y: -45), size: TaskDesk.block(tasks: 5))
        let workflow = block.insetBy(dx: -28, dy: -28).union(block.offsetBy(dx: 0, dy: -52))
        check(dense.wire, avoiding: cards, workflow: workflow)
        check(free.wire, avoiding: [], workflow: workflow)
        let node = CGRect(x: slot.minX + 32, y: slot.maxY, width: 240, height: 176)
        let moved = HandoffTrace.Geometry(worker: worker, page: page, obstacles: cards + [node])!
        precondition(moved.wire.boundingRect.minY < 0 && moved.wire != dense.wire)
        check(moved.wire, avoiding: cards + [node])
        let adjacent = HandoffTrace.Geometry(worker: worker, page: page, obstacles: [slot])!
        precondition(adjacent.wire != free.wire && adjacent.source == WireSide.bottom.center(in: worker))
        precondition(free.source == WireSide.right.center(in: worker))
        let folded = CGRect(x: 1020, y: 765, width: 720, height: 62)
        let short = HandoffTrace.Geometry(worker: worker, page: folded, obstacles: [slot])!
        precondition(short.source == adjacent.source && short.port == WireSide.left.center(in: folded))
        check(short.wire, avoiding: [slot])
        for route in [free, dense, moved, adjacent, short] {
            var first: CGPoint?
            route.wire.forEach { if case let .move(to: p) = $0 { first = p } }
            precondition(first == route.source && WireSide.allCases.contains { $0.center(in: worker) == first })
            check(route.wire, avoiding: [worker.insetBy(dx: 4, dy: 4)])
        }
        // A task and its empty neighbor sit above Build, with Handoff below right.
        // Build keeps the shared Tasks port. Only the purple worker socket feeds Handoff.
        let group = CGRect(x: -16, y: -45, width: 720, height: 360)
        let build = CGRect(x: 183, y: 497, width: 264, height: 128)
        let service = BoardLink.connection(from: group, to: build, obstacles: [])!
        precondition(service.start == WireSide.bottom.center(in: group))
        for dx: CGFloat in [-24, 0, 64] {
            let card = worker.offsetBy(dx: dx, dy: dx / 2)
            let neighbor = slot.offsetBy(dx: dx, dy: dx / 2)
            let target = folded.offsetBy(dx: -dx, dy: 80)
            let trace = HandoffTrace.Geometry(worker: card, page: target, obstacles: [neighbor, build])!
            precondition(trace.source == WireSide.bottom.center(in: card) && trace.source != service.start)
            check(trace.wire, avoiding: [card.insetBy(dx: 3.01, dy: 3.01), neighbor, build])
        }
        check(adjacent.wire, avoiding: [slot])
        let cleared = HandoffTrace.Geometry(worker: worker, page: page, obstacles: [slot.offsetBy(dx: 0, dy: 500)])!
        precondition(cleared.wire == free.wire)
        precondition(HandoffTrace.Geometry(worker: worker, page: page, obstacles: [worker]) == nil)

        // A message and its reply retrace the same bends. A node covering
        // the facing port must not suppress a trip to a node below it.
        let recipient = CGRect(x: 1130, y: 120, width: 240, height: 176)
        let trip = BoardLink.connection(from: worker, to: recipient, obstacles: cards)!
        precondition(!trip.direct && trip.point(0) == trip.start && trip.point(1) == trip.end)
        for i in 0...1000 {
            let p = trip.point(CGFloat(i) / 1000)
            precondition(!cards.contains { $0.insetBy(dx: -3, dy: -3).contains(p) })
        }
        let below = BoardLink.connection(from: slot, to: slot.offsetBy(dx: 0, dy: row + node.height), obstacles: [node])!
        check(below.path, avoiding: [node])
        print("Board routes passed: original curves, shortest detours, moving nodes, narrow rows, slot and covered ports")
    }

    private static func testSenderMark() {
        let target = CGRect(x: 440, y: 240, width: 240, height: 148)
        let side = CGRect(origin: CGPoint(x: 10, y: 160), size: TaskDesk.agentSize)
        let stacked = CGRect(x: 440, y: 46, width: 240, height: 176)
        let wall = CGRect(x: 320, y: 178, width: 55, height: 185)
        let trip = BoardTraffic.Trip(id: UUID(), route: .message("planner", "finder"), sent: 0,
                                     duration: 1, senderMark: 4, replied: 30)
        precondition(trip.markAmount(at: 0.6) == 0 && (0.01...0.99).contains(trip.markAmount(at: 0.85)))
        precondition(trip.markAmount(at: 1) == 1 && trip.markAmount(at: 29) == 1 && trip.markAmount(at: 30) == 1)
        precondition((0.01...0.99).contains(trip.markAmount(at: 30.12)) && trip.markAmount(at: trip.end!) == 0)
        for zoom: CGFloat in [0.25, 0.5, 1, 1.5] {
            for source in [side, stacked, target.offsetBy(dx: 0, dy: 250), target.offsetBy(dx: 340, dy: 12)] {
                let link = BoardLink(from: source, to: target, obstacles: [wall], trip: trip, zoom: zoom,
                                     offset: CGSize(width: 11, height: -30), palette: .lagoon)
                let box = link.landing!
                precondition(box.maxY < target.minY && !box.intersects(source) && !box.intersects(wall))
                precondition(target.minX <= box.minX && box.maxX <= target.maxX)
                let route = link.flightRoute(to: box)!
                precondition(route.end == CGPoint(x: box.midX, y: box.midY))
                for step in 0...200 {
                    let t = Double(step) / 200
                    let out = route.point(trip.leg(at: t).progress)
                    let back = route.point(1 - trip.leg(at: 30 + (1 - t) * 0.85).progress)
                    precondition(hypot(out.x - back.x, out.y - back.y) < 0.001)
                    precondition(!target.insetBy(dx: 0.01, dy: 0.01).contains(out) && !wall.contains(out))
                }
            }
        }
        print("Sender mark passed: gather, hold, scatter, reverse path, four sides, stacked cards, obstacles, 25–150% zoom")
    }

    private static func check(_ wire: Path, avoiding obstacles: [CGRect], workflow: CGRect? = nil) {
        var exited = false
        for step in 1...1000 {
            let tip = wire.trimmedPath(from: 0, to: CGFloat(step) / 1000).currentPoint!
            precondition(!obstacles.contains { $0.insetBy(dx: -3, dy: -3).contains(tip) },
                         "Trace crossed a card or lost its clearance at \(tip)")
            if let workflow {
                if workflow.contains(tip) { precondition(!exited, "Trace re-entered Workflow") }
                else { exited = true }
            }
        }
        if workflow != nil { precondition(exited, "Trace never left Workflow") }
    }
}
