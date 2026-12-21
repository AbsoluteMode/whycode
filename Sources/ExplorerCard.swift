import SwiftUI

/// The fixed mark of the orchestrator. The eight cut rays are distinct from the
/// worker rosettes even at the size of a single requester in Explorer.
struct OrchestratorMark: View {
    var size: CGFloat = 22

    var body: some View {
        Canvas { context, bounds in
            context.translateBy(x: bounds.width / 2, y: bounds.height / 2)
            context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
            let colors: [Color] = [
                .init(red: 0.30, green: 0.83, blue: 1), .init(red: 0.43, green: 0.50, blue: 1),
                .init(red: 0.73, green: 0.39, blue: 1), .init(red: 1, green: 0.42, blue: 0.63)
            ]
            for ray in 0..<8 {
                let tip = CGPoint(x: 0, y: ray.isMultiple(of: 2) ? -12 : -9.5)
                let hue = colors[ray / 2]
                for side: CGFloat in [-1, 1] {
                    var facet = Path()
                    facet.move(to: tip)
                    facet.addLine(to: CGPoint(x: side * 2.45, y: -5.9))
                    facet.addLine(to: CGPoint(x: 0, y: -2.25))
                    facet.closeSubpath()
                    context.fill(facet, with: .linearGradient(
                        Gradient(colors: [side < 0 ? .white : hue, side < 0 ? hue : .indigo]),
                        startPoint: tip, endPoint: .zero))
                }
                context.rotate(by: .degrees(45))
            }
            context.fill(Path(ellipseIn: CGRect(x: -1.5, y: -1.5, width: 3, height: 3)),
                         with: .color(Color(red: 1, green: 0.7, blue: 0.14)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A snapshot of the senders on this board. Order is independent of request timing.
struct ExplorerCaller: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let mark: Int?

    static func callers(on desk: TaskDesk, active: Set<String>) -> [Self] {
        guard !active.isEmpty else { return [] }
        var result: [Self] = []
        if active.contains(TaskDesk.orchestratorID) {
            result.append(Self(id: TaskDesk.orchestratorID, name: "Orchestrator", mark: nil))
        }
        for task in desk.tasks where active.contains(task.id) {
            result.append(Self(id: task.id, name: task.shownTitle, mark: task.shownMark))
        }
        return result
    }
}

extension TaskDesk {
    /// A target is reserved before API approval. Only show requests that actually started.
    func incomingCaller(_ target: String) -> ExplorerCaller? {
        if let caller = live.caller(target) { return caller }
        guard let turn = conversations.values.first(where: { $0.target == target && $0.pendingCost == nil && $0.phase != nil }) else { return nil }
        return requestSender(turn.source)
    }
}

struct ExplorerCard: View {
    let callers: [ExplorerCaller]
    @Environment(\.nodeSurface) private var node
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage private var effort: String

    init(project: URL?, callers: [ExplorerCaller]) {
        self.callers = callers
        _effort = AppStorage(wrappedValue: "high", ExplorerRun.effortKey(for: project))
    }

    static let columns = 4
    private static func extraHeight(for count: Int) -> CGFloat {
        CGFloat(max(0, count - 1) / columns) * 30
    }

    static func size(for count: Int) -> CGSize {
        CGSize(width: 240, height: 148 + extraHeight(for: count))
    }

    var body: some View {
        let ink = CardInk(surface: node)
        let active = !callers.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                AgentCardHeading(mark: 38, name: "Explorer")
                    .foregroundStyle(ink.title).lineLimit(1).padding(.bottom, -4)
                Spacer(minLength: 0)
                Text("Antigravity").font(.system(size: 12)).foregroundStyle(ink.body)
                HarnessLogo(kind: .antigravity, size: 18)
            }
            Text("Gemini 4 Hydrogen").font(.system(size: 12, weight: .medium)).foregroundStyle(ink.body)
                .accessibilityValue(active ? "Searching for " + callers.map(\.name).joined(separator: ", ") : "Idle")
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 0) {
                ExplorerReasoning(effort: $effort, ink: ink)
                Spacer(minLength: 6)
                if active {
                    let columns = min(Self.columns, callers.count)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 7), count: columns),
                              alignment: .trailing, spacing: 8) {
                        ForEach(callers) { caller in
                            Group {
                                if let number = caller.mark { AgentMarkView(number: number, size: 22) }
                                else { OrchestratorMark() }
                            }
                            .help(caller.name)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.8)))
                        }
                    }
                    .frame(width: CGFloat(columns * 29 - 7))
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(12)
        .background {
            GrainWindow(phase: .working, palette: .lagoon, surface: node,
                        calmHeight: 50, calmBottom: 42 + Self.extraHeight(for: callers.count),
                        minimumLight: 0.36, seed: 0.61)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: callers.map(\.id))
    }
}

/// Keep the level under the pointer when the slider opens above it.
struct ExplorerReasoning: View {
    @Binding var effort: String
    let ink: CardInk
    var levels = ExplorerRun.efforts
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var sliding = false

    var body: some View {
        let last = levels.count - 1
        let index = levels.firstIndex(of: effort) ?? levels.firstIndex(of: "high") ?? 0
        let title = OrchestratorCard.label(levels[index])
        let expanded = enabled && (hovered || sliding)
        VStack(spacing: 0) {
            if expanded && last > 0 {
                TrackSlider(value: Double(index) / Double(last), stops: levels.count,
                            dark: ink.surface == .dark, name: "Reasoning", words: title,
                            began: { sliding = true },
                            ended: { sliding = false }) { position in
                    effort = levels[Int((position * Double(last)).rounded())]
                }
                .transaction { if reduceMotion { $0.disablesAnimations = true } }
                .accessibilityHidden(true) // The level button below is always available to VoiceOver.
                .padding(.horizontal, 8)
                .frame(width: 98, height: 30)
                .background(ink.plate(), in: .rect(cornerRadius: 9))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                .padding(.bottom, 4)
                .transition(.opacity)
            }
            Button {
                effort = levels[(index + 1) % levels.count]
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cellularbars", variableValue: Double(index + 1) / Double(levels.count))
                        .font(.system(size: 13, weight: .medium))
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(ink.title)
                .frame(width: 98, height: 30)
                .contentShape(Rectangle())
            }
            .controlStyle(LevelStyle(ink: ink, hovered: expanded), radius: 9)
            .help("Reasoning · " + title)
            .accessibilityLabel("Explorer reasoning")
            .accessibilityValue(title)
            .accessibilityHint("Select the next level")
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: expanded)
    }

    private struct LevelStyle: ButtonStyle {
        let ink: CardInk
        let hovered: Bool
        @Environment(\.isEnabled) private var enabled

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            configuration.label
                .background(ink.plate(hovered: enabled && hovered, pressed: enabled && configuration.isPressed), in: shape)
                .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
                .opacity(enabled ? 1 : 0.5)
                .pointerStyle(enabled ? .link : .default)
        }
    }
}
