import SwiftUI

/// Values mirror workerField in Grain.metal. Only interactive states get a hit target.
enum WorkerMotion: Int {
    case discussing, working, checking, waiting, paused, question, handoff, accepted

    var symbol: String {
        switch self {
        case .waiting: "clock"
        case .paused: "pause.fill"
        case .question: "questionmark"
        case .handoff: "envelope"
        case .accepted: "checkmark"
        default: "waveform"
        }
    }

    var action: String? {
        switch self {
        case .handoff: "Open Handoff"
        case .question: "Answer question"
        case .paused: "Open paused task"
        default: nil
        }
    }
}

extension BoardTask {
    func motion(waiting: Bool, accepted: Bool) -> WorkerMotion {
        if accepted { return .accepted }
        if waiting { return .waiting }
        if answering { return flow == .checking ? .checking : .working }
        if handoff != nil { return .handoff }
        if flow?.isQuestion == true { return .question }
        if flow == .paused { return .paused }
        if phase == .reviewing { return .checking }
        if phase == .working { return .working }
        return .discussing
    }
}

struct WorkerField: View, Animatable {
    let motion: WorkerMotion
    let palette: TaskPalette
    let surface: CardSurface
    let seed: Double
    var pointer: CGPoint?
    var still = false
    var compact = false
    var animateAcceptanceOnAppear = false
    var hot = 0.0
    var animatableData: Double {
        get { hot }
        set { hot = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var prior: WorkerMotion?
    @State private var changed = Date.distantPast
    @State private var ease = PointerEase()
    @State private var settled = false

    var body: some View {
        // A newly opened chat or departing Build card inherits the finished check.
        let existingCheck = motion == .accepted && !animateAcceptanceOnAppear && prior == nil
        let frozen = reduced || still || settled || existingCheck
        TimelineView(.animation(minimumInterval: 1/30, paused: frozen)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7200)
            let age = frozen ? 1 : min(1, max(0, tick.date.timeIntervalSince(changed)))
            if let library = GrainShader.library {
                GeometryReader { area in
                    let pull = ease.stepped(toward: reduced || motion == .accepted ? nil : pointer, now: time)
                    Rectangle().fill(surface.ground)
                        .colorEffect(Shader(function: ShaderFunction(library: library, name: "workerField"), arguments: [
                            .float2(area.size), .float(frozen ? 0 : time + seed * 12),
                            .float3(Double((prior ?? motion).rawValue), Double(motion.rawValue), age),
                            .float3(palette.primary.0, palette.primary.1, palette.primary.2),
                            .float3(palette.secondary.0, palette.secondary.1, palette.secondary.2),
                            .float(surface == .dark ? 1 : 0), .float(hot),
                            .float3(pull.point.x, pull.point.y, frozen && motion == .accepted ? 0 : pull.strength),
                            .float(frozen ? 0 : 1), .float(compact ? 1 : 0)
                        ]))
                }
            } else {
                // A missing shader must not make an action invisible.
                Image(systemName: motion.symbol).resizable().scaledToFit()
                    .frame(width: compact ? 22 : 60, height: compact ? 18 : 54)
                    .foregroundStyle(surface == .dark ? .white : .black)
                    .opacity(0.8 + hot * 0.2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: compact ? .center : .bottom)
                    .padding(.bottom, compact ? 0 : 72)
                    .background(compact ? Color.clear : surface.ground)
            }
        }
        .onAppear {
            if animateAcceptanceOnAppear && motion == .accepted { prior = .handoff; changed = Date() }
        }
        .onChange(of: motion) { old, _ in
            prior = old
            changed = Date()
            settled = false
        }
        .task(id: changed) {
            guard !existingCheck, motion == .paused || motion == .accepted else { return }
            do { try await Task.sleep(for: .milliseconds(750)); settled = true } catch {}
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// The field supplies hover and press feedback. No chrome behind the dots.
struct SignalButtonStyle: ButtonStyle {
    @Binding var pressed: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
            .pointerStyle(enabled ? .link : .default)
            .onChange(of: configuration.isPressed) { _, down in pressed = down }
    }
}
