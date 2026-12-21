import SwiftUI

/// The dots stay anchored to the wire. A soft leading edge fills them in order,
/// leaving a quieter trail until the whole link has been read.
struct WirePulse: View {
    let route: BoardRoute
    let zoom: CGFloat
    let offset: CGSize
    let both: Bool
    let active: Bool
    let busy: Bool
    var elapsed: TimeInterval? = nil
    // A returning Handoff moves relative to its worker, independently of zoom.
    var projection: CGAffineTransform? = nil

    static let cycle: TimeInterval = 3.2
    static let travelTime: TimeInterval = 1.80
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()

    var body: some View {
        GeometryReader { area in
            let transform = projection ?? CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: offset.width, ty: offset.height)
            let bounds = route.path.boundingRect.applying(transform).insetBy(dx: -4, dy: -4)
                .intersection(CGRect(origin: .zero, size: area.size)).integral
            if !bounds.isEmpty {
                // Keep each canvas local to its visible route. Clip and sample
                // once per geometry change, outside the timeline's drawing closure.
                let dots = samples(transform, in: bounds)
                if !dots.isEmpty {
                    Group {
                        if reduced || busy || elapsed != nil {
                            paint(dots, time: elapsed ?? 0)
                        } else {
                            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                                paint(dots, time: tick.date.timeIntervalSince(start))
                            }
                        }
                    }
                    .frame(width: bounds.width, height: bounds.height)
                    .offset(x: bounds.minX, y: bounds.minY)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Dot {
        let point: CGPoint
        let progress: CGFloat
    }

    private func samples(_ transform: CGAffineTransform, in bounds: CGRect) -> [Dot] {
        // Detours already use arc length. Direct Beziers use their parameter t,
        // so tabulate their arc length to keep the pitch even through a bend.
        var length = route.length
        var distance: [CGFloat] = [0]
        if route.direct {
            var previous = route.start
            for i in 1...32 {
                let p = route.point(CGFloat(i) / 32)
                distance.append(distance[i - 1] + hypot(p.x - previous.x, p.y - previous.y))
                previous = p
            }
            length = distance[32]
        }
        guard length > 0, length.isFinite else { return [] }
        let pitch = max(4.4, 5.6 * zoom)
        // Keep the same dots on the curve as the report retracts. Resampling
        // with the flight scale would shift every dot each time the count drops.
        let count = max(1, Int(min(8192, (length * zoom / pitch).rounded())))
        let clip = bounds.insetBy(dx: -3, dy: -3)
        var segment = 1
        var dots: [Dot] = []
        for i in 0..<count {
            let progress = (CGFloat(i) + 0.5) / CGFloat(count)
            var parameter = progress
            if route.direct {
                let target = progress * length
                while segment < 32 && distance[segment] < target { segment += 1 }
                let width = distance[segment] - distance[segment - 1]
                parameter = (CGFloat(segment - 1) + (target - distance[segment - 1]) / max(width, 0.0001)) / 32
            }
            let point = route.point(parameter).applying(transform)
            if clip.contains(point) {
                dots.append(Dot(point: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY),
                                progress: progress))
            }
        }
        return dots
    }

    private func paint(_ dots: [Dot], time: TimeInterval) -> some View {
        let t = time.truncatingRemainder(dividingBy: Self.cycle)
        let radius = max(0.82, zoom) * (active ? 1.17 : 1)
        let dark = scheme == .dark
        let ink = dark ? CGColor(red: 0.76, green: 0.71, blue: 1, alpha: 1)
                       : CGColor(red: 0.32, green: 0.24, blue: 0.69, alpha: 1)
        return Canvas { context, _ in
            context.withCGContext { cg in
                cg.setFillColor(ink)
                for dot in dots {
                    let p = dot.progress
                    // A directed link has one receiving end. A two-way link has
                    // two, and a single mirrored wave avoids doubling the centre.
                    let end = Self.ease((0.22 - (both ? min(p, 1 - p) : 1 - p)) / 0.22)
                    let d = both ? 2 * min(p, 1 - p) : p
                    let intensity: CGFloat
                    if reduced {
                        intensity = both ? abs(2 * p - 1) : p
                    } else if busy {
                        intensity = 0
                    } else {
                        let front = (t - Self.travelTime * d) / 0.34
                        let rise = Self.ease(front)
                        let wake = 1 - Self.ease((t - 2.01 - 0.48 * d) / 0.70)
                        intensity = rise * wake * (1 - 0.42 * Self.ease(front - 1))
                    }
                    let dimmed = busy && !reduced
                    let alpha = (active ? 0.55 : 0.36) + 0.12 * end + intensity * 0.56
                    let r = radius * (0.90 + end * 0.18 + intensity * 0.52)
                    cg.setAlpha(dimmed ? 0.23 : min(alpha, 1))
                    cg.fillEllipse(in: CGRect(x: dot.point.x - r, y: dot.point.y - r,
                                              width: 2 * r, height: 2 * r))
                }
            }
        }
    }

    private static func ease(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
