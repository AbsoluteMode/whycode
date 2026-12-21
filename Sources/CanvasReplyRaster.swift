import SwiftUI

/// Each complete 2 × 2 group turns around its own centre. The next group
/// joins a little later. Reversing the scroll retraces the same arcs.
enum ReplyRoll {
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.70, green: 0.69, blue: 1) : Color(red: 0.294, green: 0.271, blue: 0.725)
    }

    // One third of the 14 pt canvas grid. Columns run from the text outwards.
    static let step: CGFloat = 14 / 3
    static let radii: [[CGFloat]] = [
        [0.54, 1.09, 1.50, 1.84, 2.03, 1.90, 1.66, 1.37, 1.04],
        [0, 0.91, 1.30, 1.57, 1.67, 1.61, 1.43, 1.19, 0.86],
        [0, 0.54, 0.94, 1.17, 1.25, 1.20, 1.06, 0.83, 0.48],
        [0, 0, 0, 0.63, 0.71, 0.66, 0.51, 0, 0]
    ]

    static func dot(column: Int, row: Int, progress: CGFloat) -> CGRect {
        let home = CGPoint(x: -(CGFloat(column) + 0.5) * step, y: CGFloat(row - 4) * step)
        var point = home
        var radius = radii[column][row]
        // The small unpaired dots along the outline hold its silhouette.
        if row > 0 && (column < 2 || (3...6).contains(row)) {
            let pair = (row - 1) / 2
            let delay = CGFloat(pair) * 0.10 + (column < 2 ? 0 : 0.05)
            let turn = min(1, max(0, (progress - delay) / 0.70))
            let angle = turn * 2 * .pi
            let pivot = CGPoint(x: -CGFloat(column / 2 * 2 + 1) * step, y: (CGFloat(pair * 2) - 2.5) * step)
            let x = home.x - pivot.x, y = home.y - pivot.y
            // Round the corners of the orbit and leave daylight between neighbouring groups.
            let diagonal = sin(2 * angle)
            let scale = 1 - 0.09 * diagonal * diagonal
            let dx = (x * cos(angle) - y * sin(angle)) * scale
            let dy = (y * cos(angle) + x * sin(angle)) * scale
            point = CGPoint(x: pivot.x + dx, y: pivot.y + dy)
            radius = min(radius, step - max(abs(dx), abs(dy)) - 0.24)
        }
        return CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
    }
}

/// The dots occupy the reply's own margin, including when the board is zoomed.
private struct ReplyRaster: View, Animatable {
    let reduced: Bool
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let dark = scheme == .dark
            let base = ReplyRoll.ink(scheme)
            let light = dark ? Color(red: 0.62, green: 0.91, blue: 1) : Color(red: 0.23, green: 0.56, blue: 0.94)
            let center = 21.5 + max(0, size.height - 43) * progress
            // The highlight crosses the rows in scroll order. No clock runs at rest.
            let sweep = progress * 18 - 9
            for (column, radii) in ReplyRoll.radii.enumerated() {
                for (row, radius) in radii.enumerated() where radius > 0 {
                    let frame = ReplyRoll.dot(column: column, row: row, progress: reduced ? 0 : progress)
                    let distance = frame.midY / ReplyRoll.step - sweep + CGFloat(column) * 0.7
                    let shine = reduced ? 0 : max(0, 1 - abs(distance) / 2.4)
                    let dot = Path(ellipseIn: frame.offsetBy(dx: size.width, dy: center))
                    context.fill(dot, with: .color(base))
                    if shine > 0 { context.fill(dot, with: .color(light.opacity(shine))) }
                }
            }
        }
        .frame(width: 19)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep scroll state local to one answer. A different exchange starts at the top.
struct DiscussionAnswer: View {
    let summary: String
    let original: String?
    let available: CGFloat
    let placement: DiscussionLayout
    var history: ((Int) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @State private var expandedLimit: CGFloat?
    @State private var height: CGFloat = 24
    @State private var progress: CGFloat = 0
    private let leading: CGFloat = 36
    private let trailing: CGFloat = 10

    static func position(top: CGFloat, content: CGFloat, viewport: CGFloat) -> CGFloat {
        let travel = content - viewport
        guard viewport > 0, travel > 1 else { return 0 }
        // Clip views round to device pixels. Always reveal the last line fully.
        if travel - top <= 0.5 { return 1 }
        return min(1, max(0, top / travel))
    }

    private var brief: some View {
        Text(MarkdownText.inline(summary, code: .primary.opacity(0.08)))
            .font(.system(size: 16, weight: .medium))
            .lineSpacing(3).textSelection(.enabled)
    }

    @ViewBuilder private var reply: some View {
        if expandedLimit != nil, let original {
            // Board replies normally start with the conclusion. Keep that line
            // in place, but never prepend a generated summary to a legacy reply.
            let prefix = summary + "\n\n"
            let startsWithSummary = original.hasPrefix(prefix)
            VStack(alignment: .leading, spacing: 8) {
                if startsWithSummary { brief }
                MarkdownText(text: startsWithSummary ? String(original.dropFirst(prefix.count)) : original,
                             ink: CardInk(surface: scheme == .light ? .light : .dark),
                             tableWidth: placement.contentSize.width - leading - trailing)
            }
        } else {
            brief
        }
    }

    private var limit: CGFloat { min(expandedLimit ?? 144, available) }

    private func expand() {
        guard expandedLimit == nil else { return }
        // Measure the spare space once, before the composer grows into it.
        expandedLimit = min(318, min(height, limit) + floor(placement.expansionRoom))
    }

    var body: some View {
        let condensed = original != nil && expandedLimit == nil
        let tint = (scheme == .dark ? 0.24 : 0.10) + (condensed && enabled && hovered ? 0.08 : 0)
        let scrolls = height - limit > 1
        let fade = min(0.18, 18 / limit)
        ScrollView {
            reply
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, leading).padding(.trailing, trailing)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            Self.position(top: geometry.visibleRect.minY, content: geometry.contentSize.height,
                          viewport: geometry.containerSize.height)
        } action: { _, value in progress = value }
        .frame(height: min(height, limit))
        .mask {
            LinearGradient(stops: [
                .init(color: scrolls && progress > 0 ? .clear : .black, location: 0),
                .init(color: .black, location: fade),
                .init(color: .black, location: 1 - fade),
                .init(color: scrolls && progress < 1 ? .clear : .black, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .padding(.vertical, 11)
        .background {
            LinearGradient(colors: [Color.indigo.opacity(tint), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .background(Color.paper(1).opacity(0.94))
                .clipShape(.rect(bottomTrailingRadius: 19, topTrailingRadius: 19))
                .padding(.leading, 19)
        }
        .overlay(alignment: .leading) {
            ReplyRaster(reduced: reduced, progress: scrolls ? progress : 0)
                .animation(reduced || !scrolls ? nil : .smooth(duration: 0.16), value: progress)
        }
        .overlay {
            if condensed && enabled {
                DiscussionHistoryInput.expand(expand)
            } else if original == nil, !scrolls, let history {
                DiscussionHistoryInput.history(history)
            }
        }
        .onHover { hovered = $0 }
        .focusable(condensed).controlFocus(radius: 12)
        .onKeyPress(.downArrow) {
            guard condensed else { return .ignored }
            expand()
            return .handled
        }
        .accessibilityActions {
            if condensed { Button("Expand reply", action: expand) }
        }
    }
}
