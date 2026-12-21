import SwiftUI

@main
struct GrainTests {
    static func main() {
        let window = CGSize(width: 320, height: 150)
        func field(_ phase: TaskPhase, _ time: Double = 12, size: CGSize = window) -> GrainField {
            GrainField(phase: phase, size: size, time: time)
        }
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }

        // Agent cards breathe on a six-second cycle. A turn changes the same
        // dots into two lobes and can reverse direction partway through.
        let dim = AgentWave(seconds: 0, amount: 0)
        let peak = AgentWave(seconds: 3, amount: 0)
        precondition(peak.light(x: 0, y: 0) > dim.light(x: 0, y: 0) + 0.15)
        for t in stride(from: 0.0, to: 6, by: 0.25) {
            let idle = AgentWave(seconds: t, amount: 0)
            let next = AgentWave(seconds: t + 6, amount: 0)
            let mid = AgentWave(seconds: t, amount: 0.5)
            let active = AgentWave(seconds: t, amount: 1)
            for x in stride(from: -120.0, through: 120, by: 4) {
                let a = idle.light(x:x, y:0), b = active.light(x:x, y:0)
                precondition(abs(a - next.light(x:x, y:0)) < 0.00001)
                precondition(abs(mid.light(x:x, y:0) - (a+b)/2) < 0.00001)
            }
            precondition(idle.light(x:0, y:0) > idle.light(x:90, y:0))
            for x in [-active.separation, active.separation] {
                let crest = (-10...10).map { active.light(x:x, y:Double($0)) }.max()!
                precondition(crest > active.light(x:0, y:0) && crest > 0.84)
            }
        }

        // A task that is only discussed keeps its window dark.
        precondition(field(.discussing).dots().isEmpty, "Discussing must stay unlit")

        // A working task lights dots, and every dot stays inside the window.
        let working = field(.working).dots()
        precondition(working.count > 200, "Working must light the window")
        for dot in working {
            precondition(dot.center.x >= 0 && dot.center.x <= window.width, "Dot outside the window, x")
            precondition(dot.center.y >= 0 && dot.center.y <= window.height, "Dot outside the window, y")
            precondition(dot.radius > 0 && dot.radius <= GrainField.pitch * 0.43 + 0.0001, "Dots must not overlap")
            precondition(dot.light > 0 && dot.light <= 1, "Light out of range")
        }

        // The light flows: the same window looks different three seconds later.
        let later = field(.working, 15).dots()
        precondition(working.map(\.light) != later.map(\.light), "Working light must move")

        // "Needs you" gathers the light in the bottom-right corner, clear of the text, and moves far slower than work.
        let waiting = field(.needsYou).dots()
        let near = waiting.filter { $0.center.x > window.width * 2 / 3 && $0.center.y > window.height / 2 }
        let far = waiting.filter { $0.center.x < window.width / 3 && $0.center.y < window.height / 2 }
        precondition(mean(near.map(\.light)) > mean(far.map(\.light)) + 0.25, "Needs-you light must sit in the corner")
        func drift(_ phase: TaskPhase) -> Double {
            let a = field(phase, 12), b = field(phase, 12.5)
            var total = 0.0
            for y in stride(from: 10.0, to: 150, by: 20) {
                for x in stride(from: 10.0, to: 320, by: 20) {
                    total += abs(a.light(x: x, y: y, t: 12 * speed(phase)) - b.light(x: x, y: y, t: 12.5 * speed(phase)))
                }
            }
            return total
        }
        func speed(_ phase: TaskPhase) -> Double { phase == .working ? 1 : phase == .reviewing ? 0.5 : 0.16 }
        precondition(drift(.needsYou) < drift(.working) * 0.6, "Needs-you must be calmer than working")

        // A review shows the passing band: somewhere along its sweep a full-height column is fully lit.
        var sawBand = false
        for step in 0..<80 where !sawBand {
            let moment = field(.reviewing, Double(step) * 0.25)
            let t = Double(step) * 0.25 * 0.5
            sawBand = stride(from: 5.0, to: 320, by: 5).contains { x in
                stride(from: 5.0, to: 150, by: 10).allSatisfy { y in moment.light(x: x, y: y, t: t) > 0.9 }
            }
        }
        precondition(sawBand, "Review must show the sweeping band")

        // Text sits on a calm strip: the light under it stays dim at any moment, and returns below it.
        for moment in stride(from: 0.0, to: 40, by: 2.5) {
            var card = field(.working, moment, size: CGSize(width: 340, height: 220))
            card.calmHeight = 86
            for x in stride(from: 6.0, to: 340, by: 12) {
                precondition(card.light(x: x, y: 40, t: moment) <= 0.2001, "Light under the text must stay dim")
            }
        }
        var calmCard = field(.working, size: CGSize(width: 340, height: 220)), openCard = calmCard
        calmCard.calmHeight = 86
        precondition(calmCard.light(x: 170, y: 200, t: 12) == openCard.light(x: 170, y: 200, t: 12), "Below the text the light is untouched")

        // The light leans toward the pointer and leaves the far side alone.
        var hovered = field(.working, size: CGSize(width: 340, height: 220))
        let plain = hovered
        hovered.pointer = CGPoint(x: 80, y: 170)
        hovered.pointerStrength = 1
        precondition(hovered.light(x: 80, y: 170, t: 12) > max(plain.light(x: 80, y: 170, t: 12), 0.84), "The pointer must lift the light")
        precondition(abs(hovered.light(x: 330, y: 20, t: 12) - plain.light(x: 330, y: 20, t: 12)) < 0.01, "Far from the pointer nothing changes")

        // The pointer is followed with a lag, never a jump, and the pull fades out after it leaves.
        let ease = PointerEase()
        ease.step(toward: CGPoint(x: 10, y: 10), now: 0)
        ease.step(toward: CGPoint(x: 10, y: 10), now: 0.016)
        precondition(ease.point == CGPoint(x: 10, y: 10), "The first touch lands on the pointer")
        for frame in 2...20 { ease.step(toward: CGPoint(x: 10, y: 10), now: Double(frame) * 0.016) }
        ease.step(toward: CGPoint(x: 210, y: 10), now: 21 * 0.016)
        precondition(ease.point.x > 10 && ease.point.x < 60, "A jump of the pointer is eased, got \(ease.point.x)")
        let held = ease.strength
        precondition(held > 0.5, "The pull builds while hovering")
        for frame in 22...140 { ease.step(toward: nil, now: Double(frame) * 0.016) }
        precondition(ease.strength < 0.02, "The pull fades after the pointer leaves")
        // A clock that jumps backward (the timeline wraps) must not move anything.
        ease.step(toward: CGPoint(x: 0, y: 0), now: -500)
        precondition(ease.strength.isFinite && ease.point.x.isFinite)

        // Two tasks with different palettes look different while the light is the same.
        var other = field(.working)
        other.palette = .lagoon
        let mine = field(.working).dots(), theirs = other.dots()
        precondition(mine.map(\.light) == theirs.map(\.light) && mine.map(\.color) != theirs.map(\.color), "A palette changes color only")

        // The fast drawing shows the same picture as the exact one: the same number of dots, light within a hair.
        for phase in [TaskPhase.working, .reviewing, .needsYou] {
            for size in [CGSize(width: 338, height: 300), CGSize(width: 640, height: 520), CGSize(width: 37, height: 11)] {
                for moment in [0.0, 12, 47.3] {
                    var exact = field(phase, moment, size: size)
                    exact.calmHeight = 128
                    exact.calmBottom = 52
                    exact.pointer = CGPoint(x: size.width / 2, y: size.height / 2)
                    exact.pointerStrength = 0.7
                    let drawn = exact.batches().reduce(0) { $0 + $1.count }, wanted = exact.dots().count
                    precondition(abs(drawn - wanted) <= max(wanted / 50, 3), "Fast drawing lost dots: \(drawn) of \(wanted), \(phase) \(size)")
                    precondition(exact.batches().count <= 3 * GrainField.levels, "Too many fills a frame")
                    var worst = 0.0, total = 0.0, count = 0.0
                    let fast = exact.fastLight()
                    for y in stride(from: 1.0, to: size.height, by: 7.3) {
                        for x in stride(from: 1.0, to: size.width, by: 7.3) {
                            let gap = abs(fast(x, y) - exact.light(x: x, y: y, t: moment * speed(phase)))
                            worst = max(worst, gap); total += gap; count += 1
                        }
                    }
                    precondition(total / count < 0.012 && worst < 0.12, "Fast light strays: mean \(total / count), worst \(worst), \(phase) \(size)")
                }
            }
        }
        precondition(field(.discussing).batches().isEmpty)

        // Broken or empty sizes draw nothing instead of hanging or crashing.
        for size in [CGSize.zero, CGSize(width: 0.4, height: 80), CGSize(width: 200, height: 0),
                     CGSize(width: CGFloat.infinity, height: 100), CGSize(width: CGFloat.nan, height: 100),
                     CGSize(width: -40, height: -20)] {
            precondition(field(.working, size: size).batches().isEmpty, "Unusable size \(size) must draw nothing fast too")
            precondition(field(.working, size: size).dots().isEmpty, "Unusable size \(size) must draw nothing")
        }
        // A one-row window still works.
        _ = field(.reviewing, size: CGSize(width: 300, height: 3)).dots()
        _ = field(.reviewing, size: CGSize(width: 300, height: 3)).batches()
        _ = field(.working, size: CGSize(width: 1, height: 1)).batches()

        // Each task's grain is its own: same phase, size and moment, another seed, another picture
        // and another motion. Seed 0 is the plain field, so nothing else in these tests moved.
        func lights(_ seed: Double, _ time: Double) -> [Double] {
            let field = GrainField(phase: .working, size: CGSize(width: 320, height: 200), time: time, seed: seed)
            return stride(from: 20.0, to: 320, by: 30).flatMap { x in stride(from: 70.0, to: 150, by: 20).map { y in field.light(x: x, y: y, t: field.clock) } }
        }
        func apart(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.reduce(0, +) / Double(a.count) }
        precondition(apart(lights(0.21, 5), lights(0.67, 5)) > 0.08, "Two tasks must not show the same light")
        precondition(lights(0.21, 5) == lights(0.21, 5), "A task's grain is stable")
        // Not the same film shifted in time either: their changes over a second differ.
        let stepA = zip(lights(0.21, 5), lights(0.21, 6)).map { $1 - $0 }, stepB = zip(lights(0.67, 5), lights(0.67, 6)).map { $1 - $0 }
        precondition(apart(stepA, stepB) > 0.05, "Two tasks must not move in step")
        for seed in [0.0, 0.5, 0.9999] { precondition(lights(seed, 3).allSatisfy { $0 >= 0 && $0 <= 1 }) }
        print("Grain passed: each task its own motion, unlit discussion, bounded dots, flowing work light, corner light for needs-you, review band, calm text strip, pointer pull, palettes, fast drawing matches exact, unusable sizes")
    }
}
