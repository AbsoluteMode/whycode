import SwiftUI

/// A local service. It has no model, prompt, peer address or agent permissions.
/// Only the owner's Handoff action can start a merge.
struct BuildNode: View {
    static let size = CGSize(width: 264, height: 128)
    let desk: TaskDesk
    let status: BuildStatus
    let review: (BoardTask) -> Void
    let retry: () -> Void
    @Environment(\.nodeSurface) private var surface
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var choosing = false
    private var ink: CardInk { CardInk(surface: surface) }

    private var owner: BoardTask? {
        guard let entry = desk.mergeQueue.current, entry.desk === desk else { return nil }
        return desk.task(entry.task.id)
    }
    private var queued: Int { desk.mergeQueue.waiting.count }
    private var merging: BoardTask? { desk.buildHandoffs.first { desk.merging($0.id) } }
    private var pending: [BoardTask] { desk.buildHandoffs.filter { !desk.merging($0.id) && desk.waitingForMerge($0.id) == nil && $0.handoff != nil } }
    private var resolving: BoardTask? {
        if let owner, merging == nil { return owner }
        guard !running && status.phase != .failed else { return nil }
        return desk.buildHandoffs.first { $0.workerExchange?.resolvingConflict == true && $0.handoff == nil }
    }
    private var rejected: BoardTask? { pending.first { $0.gitFailure != nil || $0.pendingResolution } }
    private var currentPR: Int? {
        if let merging { return merging.workspace?.number }
        if let resolving { return resolving.workspace?.number }
        if let rejected, !running, status.phase != .failed { return rejected.workspace?.number }
        return status.phase == .idle && pending.count == 1 ? pending.first?.workspace?.number : status.number
    }
    private var running: Bool { owner != nil || merging != nil || [.building, .installing, .restarting].contains(status.phase) }
    private var rejection: [String]? {
        guard !running, status.phase != .failed, let rejected else { return nil }
        if rejected.pendingResolution {
            if let job = desk.gitJobs[rejected.id] { return ["Checking", job] }
            let message = rejected.pendingMergeNotice ?? desk.recoveryBlocker(rejected) ?? "Conflict verification pending."
            let parts = message.components(separatedBy: " · ")
            return parts.count > 1 ? parts : ["Not merged", message]
        }
        guard let text = rejected.gitFailure else { return nil }
        return text.components(separatedBy: " · ")
    }

    private var label: String {
        if merging != nil { return "Merging" }
        if let owner {
            if desk.conflictConsents[owner.id] != nil { return "Confirm API" }
            return desk.conflictReviews[owner.id] != nil ? "Reviewing" : "Resolving conflict"
        }
        if let resolving { return resolving.answering || desk.agentOccupied(resolving.id) ? "Resolving conflict" : "Check worker" }
        if let rejection { return rejection.count > 1 ? rejection[0] : "Merge unknown" }
        switch status.phase {
        case .idle: return "Local"
        case .building: return "Building"
        case .installing: return "Installing"
        case .restarting: return "Restarting"
        case .installed: return "Installed"
        case .failed: return status.failedStep?.failure ?? "Update failed"
        }
    }

    private var primary: String {
        if let owner { return owner.shownTitle }
        if let merging { return merging.shownTitle }
        if let resolving { return resolving.gitFailure ?? resolving.shownTitle }
        if let rejection { return rejection.last ?? "" }
        if status.phase == .failed, let step = status.failedStep { return "PR merged. " + step.advice }
        if status.phase == .idle {
            if pending.count == 1 { return pending[0].shownTitle }
            return "\(pending.count) tasks awaiting approval"
        }
        return status.title ?? status.caller?.name ?? "whycode"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "square.3.layers.3d")
                    .font(.system(size: 17, weight: .semibold))
                    .symbolEffect(.pulse, isActive: running && !reduced)
                Text("Build").font(.system(size: 16, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    if status.phase == .installed && merging == nil && rejected == nil && resolving == nil { Image(systemName: "checkmark") }
                    Text(label)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(running ? ink.body : status.phase == .failed || rejected != nil ? ink.removed :
                                    status.phase == .installed && resolving == nil ? ink.added : ink.quiet)
            }
            Text(verbatim: primary).lineLimit(2).font(.system(size: 13))
                .foregroundStyle(ink.body).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .help(primary)
            HStack(spacing: 6) {
                if status.phase == .failed && merging == nil && owner == nil {
                    if let number = currentPR { Text("#\(number)").monospacedDigit() }
                    if let id = status.caller?.id, desk.support.record(id) != nil {
                        Button("Handoff") { desk.support.panel = .record(id) }
                            .controlStyle(ChoiceStyle(ink: ink.title))
                    }
                    Spacer()
                    Button(action: retry) {
                        Label("Retry build", systemImage: "arrow.clockwise").padding(.horizontal, 6).frame(height: 26)
                    }.controlStyle(ChoiceStyle(ink: ink.title))
                } else {
                    if let number = currentPR {
                        Text("#\(number)").monospacedDigit()
                    }
                    if queued > 0 {
                        Text("\(queued) queued").monospacedDigit()
                    } else if let revision = status.revision, status.phase == .installed, merging == nil, rejected == nil, resolving == nil {
                        Text(revision).font(.system(size: 11, design: .monospaced))
                    } else if status.phase == .building || merging != nil {
                        Text("main")
                    }
                    Spacer(minLength: 0)
                    if !pending.isEmpty {
                        Button {
                            if pending.count == 1 { review(pending[0]) }
                            else { choosing = true }
                        } label: {
                            HStack(spacing: 4) {
                                Text(pending.count == 1 ? "Handoff" : "Handoffs · \(pending.count)")
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                            }.padding(.horizontal, 7).frame(height: 26)
                        }
                        .controlStyle(ChoiceStyle(ink: ink.title))
                        .popover(isPresented: $choosing) {
                            ScrollView {
                                VStack(spacing: 4) {
                                    ForEach(pending) { task in
                                        Button {
                                            choosing = false
                                            review(task)
                                        } label: {
                                            Text(verbatim: task.shownTitle).lineLimit(2)
                                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                                        }.controlStyle(SupportStyle(bare: true))
                                    }
                                }.padding(8)
                            }.frame(width: 310, height: min(250, 16 + 52 * CGFloat(pending.count)))
                        }
                    }
                }
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(ink.body).frame(height: 26)
        }
        .padding(.horizontal, 15).padding(.vertical, 12)
        .foregroundStyle(ink.title)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(surface.ground, in: .rect(cornerRadius: 16))
        .overlay(alignment: .bottom) {
            if running && !reduced {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                    let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.9) / 1.9
                    Capsule().fill(LinearGradient(colors: [.clear, ink.added, .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 96, height: 2).offset(x: (phase - 0.5) * 350)
                }.allowsHitTesting(false)
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .animation(reduced ? nil : .easeInOut(duration: 0.2), value: label)
    }
}

extension NodeLayout {
    mutating func placeBuild(near tasks: CGRect, origin: CGPoint?, held: CGSize, zoom: CGFloat, avoiding: [CGRect]) {
        guard !tasks.isNull else { return }
        var rect = CGRect(origin: origin ?? CGPoint(x: tasks.minX, y: tasks.maxY + 56), size: BuildNode.size)
        let walls = Array(rects.values) + [tasks] + avoiding
        if origin == nil {
            while let wall = walls.first(where: { $0.insetBy(dx: -16, dy: -16).intersects(rect) }) {
                rect.origin.x = wall.maxX + 24
            }
        }
        rect = rect.offsetBy(dx: held.width / zoom, dy: held.height / zoom)
        rects[TaskDesk.buildID] = rect
        bounds = bounds.union(rect)
    }
}
