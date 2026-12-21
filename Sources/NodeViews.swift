import SwiftUI

struct NodeLayout {
    var bounds: CGRect
    var rects: [String:CGRect] = [:]
    init(workers: CGRect, nodes: [WorkflowNode], held: [String:CGSize], zoom: CGFloat) {
        bounds = workers
        for node in nodes {
            let origin = node.origin ?? .zero
            let drag = held[node.id] ?? .zero
            let frame = CGRect(origin: origin,size: node.cardSize)
                .offsetBy(dx: 8 + drag.width/zoom, dy: drag.height/zoom)
            rects[node.id] = frame
            bounds = bounds.union(frame)
        }
    }

    // Keep the dropped or expanding block under the owner's hand. Reserve all
    // unaffected positions first, so moving one neighbour never starts a chain.
    static func displacements(_ frames: [String:CGRect], keeping first: String,
                              avoiding boards: [CGRect], viewport: CGRect) -> [String:CGPoint] {
        let priority = [first, TaskDesk.tasksPortID] + frames.keys.sorted()
        var seen = Set<String>(), fixed = [CGRect](), displaced = [String]()
        for id in priority where seen.insert(id).inserted {
            guard let rect = frames[id], !rect.isEmpty else { continue }
            if fixed.contains(where: { !$0.intersection(rect).isEmpty }) { displaced.append(id) }
            else { fixed.append(rect) }
        }
        guard !displaced.isEmpty else { return [:] }
        fixed += boards.filter { !$0.isEmpty }
        var moves = [String:CGPoint]()
        for id in displaced {
            let frame = frames[id]!
            let free = nearestSpace(frame, among: fixed, viewport: viewport)
            moves[id] = free.origin
            fixed.append(free)
        }
        return moves
    }

    static func nearestSpace(_ rect: CGRect, among walls: [CGRect], viewport: CGRect, margin: CGFloat = 24) -> CGRect {
        // The closest available point lies on an edge, or where two edges
        // meet. Include the viewport edges for a visible landing near a corner.
        var xs = [rect.minX], ys = [rect.minY]
        for wall in walls {
            xs += [wall.minX - margin - rect.width, wall.maxX + margin]
            ys += [wall.minY - margin - rect.height, wall.maxY + margin]
        }
        let preferVisible = viewport.intersects(rect) && rect.width <= viewport.width && rect.height <= viewport.height
        if preferVisible {
            xs += [viewport.minX, viewport.maxX - rect.width]
            ys += [viewport.minY, viewport.maxY - rect.height]
        }
        var best = rect, distance = CGFloat.infinity
        let clearance = walls.map { $0.insetBy(dx: 1 - margin, dy: 1 - margin) }
        for x in xs {
            for y in ys {
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
                let cost = hypot(x - rect.minX, y - rect.minY) +
                    (preferVisible && !viewport.contains(candidate) ? max(rect.width, rect.height) : 0)
                guard cost < distance, !clearance.contains(where: { $0.intersects(candidate) }) else { continue }
                best = candidate
                distance = cost
            }
        }
        return best
    }

    /// Older checks had no coordinates. Keep their row order below the existing
    /// blocks, once, so dragging a neighbour never rearranges the rest.
    static func placeLegacyChecks(_ desk: TaskDesk, workers: CGRect) {
        let missing = desk.nodes.indices.filter { desk.nodes[$0].role != .agent && desk.nodes[$0].origin == nil }
        guard !missing.isEmpty else { return }
        let placed = desk.nodes.filter { $0.role == .agent || $0.origin != nil }
        let bounds = NodeLayout(workers: workers, nodes: placed, held: [:], zoom: 1).bounds
        let x = bounds.isNull ? 12 : bounds.minX - 8
        let y = bounds.isNull ? 12 : bounds.maxY + 24
        let size = TaskDesk.agentSize
        for (slot, index) in missing.enumerated() {
            desk.nodes[index].origin = CGPoint(x: x + CGFloat(slot % 3) * (size.width + 24),
                                               y: y + CGFloat(slot / 3) * (size.height + 16))
        }
    }
}

/// The card body moves the node. Its role button opens the inspector and
/// remains a drag source for tasks, alongside the four wire ports.
struct CheckButton: View {
    let node: WorkflowNode
    let desk: TaskDesk
    let ink: CardInk

    var body: some View {
        let active = desk.support.panel == .builder(node.id)
        Button { desk.support.panel = active ? nil : .builder(node.id) } label: {
            HStack(spacing: 4) {
                Image(systemName: node.role == .review ? "checkmark.shield" : "doc.text")
                Text(node.role.rawValue)
                if node.checksAllTasks { Text("All") }
                else if !node.links.isEmpty { Text("\(node.links.count)").monospacedDigit() }
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8).frame(height: 30).fixedSize()
        }
        .controlStyle(CardButtonStyle(ink: ink, active: active))
        .accessibilityLabel("Project node · " + node.name)
        .help("Open project node or drag to a task")
        .draggable(node.token) { Label(node.name, systemImage: "link").padding(9) }
    }
}

struct NodeInspector: View {
    let desk: TaskDesk
    let harnesses: Harnesses
    let limits: WeeklyLimits
    let id: String
    private var library: SkillLibrary { desk.support.skills }

    var body: some View {
        if let node = desk.nodes.first(where: { $0.id == id }) {
            let locked = node.busy || desk.agentOccupied(id) || desk.live.publishing
            HStack {
                CardRosette(mark: node.mark)
                Text(node.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Edit") { desk.support.panel = .configure(node.id) }
                    .controlStyle(SupportStyle()).disabled(locked)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0...node.colleagues.count, id: \.self) { index in
                    if index > 0 { Divider().padding(.vertical, 4) }
                    InspectorModel(node: node, index: index, harnesses: harnesses, limits: limits) { choice in
                        desk.chooseNodeModel(id, choice: choice, harnesses: harnesses, index: index)
                    }
                }
                if node.isConsilium && node.usesPaidModel {
                    Text("\(node.paidCount) paid API \(node.paidCount == 1 ? "call" : "calls") per check")
                        .font(.callout)
                }
                if desk.isDesignReview(node) {
                    Text("Before Handoff").font(.callout.weight(.medium))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.primary.opacity(0.08), in: Capsule())
                }
                skills(node)
            }
            .disabled(locked)
            if node.tools.contains(.recall) { Text(BoardTool.recall.rawValue) }
            if !node.instruction.isEmpty {
                Text(node.instruction).foregroundStyle(.primary.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}

// The participant picker and worker editor still use the older focus labels.
// Keep the tint inside each control, including buttons that requested an outset.
extension View {
    func neutralFocus() -> some View { controlFocus() }

    func controlStyle(_ style: BuilderButton, outset _: CGFloat) -> some View {
        controlStyle(style, radius: 9)
    }
}

extension NodeInspector {
    @ViewBuilder private func skills(_ node: WorkflowNode) -> some View {
        let skills = node.tools.filter(\.isSkill)
        if !skills.isEmpty || !library.entries.isEmpty {
            InspectorRow(skills.count > 1 ? "Skills" : "Skill") {
                Menu {
                    ForEach(library.entries) { skill in
                        Button { desk.toggleAgentTool(skill.tool, node.id) } label: {
                            if skills.contains(skill.tool) { Label(skill.name, systemImage: "checkmark") }
                            else { Text(skill.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(skills.isEmpty ? "None" : skills.map(library.title).joined(separator: ", "))
                            .lineLimit(2).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden).controlStyle(SupportStyle())
                .disabled(library.entries.isEmpty)
                .accessibilityLabel("Skills").accessibilityValue(skills.map(library.title).joined(separator: ", "))
            }
        }
    }
}

private struct InspectorRow<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.primary.opacity(0.72))
                .frame(width: 74, alignment: .leading)
            content
        }.frame(minHeight: 28)
    }
}

/// Each participant edits the same saved choice as its card on the canvas.
private struct InspectorModel: View {
    let node: WorkflowNode
    let index: Int
    let harnesses: Harnesses
    let limits: WeeklyLimits
    let save: (HarnessChoice) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var picking = false

    private var member: SupportMember? { index == 0 ? node.member : node.colleagues[index - 1] }

    var body: some View {
        let choice = member?.choice ?? HarnessChoice()
        let title = index > 0 ? "Model \(index + 1)" : node.isConsilium ? "Leader" : "Model"
        InspectorRow(title) {
            Button { picking = true } label: {
                HStack(spacing: 6) {
                    if let member { HarnessLogo(kind: member.kind, size: 15) }
                    Text(member?.name ?? "Choose model").lineLimit(1).truncationMode(.middle)
                    if choice.usesAPI { Text("API").fontWeight(.semibold) }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
            }
            .controlStyle(SupportStyle(selected: picking))
            .accessibilityLabel(title).accessibilityValue(member?.name ?? "Choose model")
            .help(member.map { "\(choice.label) · \($0.name)" } ?? "Choose model")
            .onChange(of: enabled) { if !enabled { picking = false } }
            .popover(isPresented: $picking) {
                SupportPicker(harnesses: harnesses, selected: Set([member?.id].compactMap { $0 }),
                              initialAPI: choice.usesAPI, excluding: node.participants.filter { $0.id != member?.id }) { kind, model in
                    var next = choice
                    next.harness = kind
                    next.model = model.id
                    update(next)
                    picking = false
                }
                .environment(\.colorScheme, .dark).presentationBackground(Color(white: 0.13))
            }
        }
        if let model = harnesses.info(for: choice)?.models.first(where: { $0.id == choice.model }) {
            parameters(choice, model)
        }
        if let member, !member.available(harnesses), !harnesses.busy.contains(member.kind) {
            Text("Model unavailable").foregroundStyle(.orange)
        }
    }

    private func update(_ choice: HarnessChoice) {
        let fitted = harnesses.fit(choice)
        guard enabled, fitted != member?.choice, fitted.harness == choice.harness, fitted.model == choice.model else { return }
        save(fitted)
    }

    @ViewBuilder private func parameters(_ choice: HarnessChoice, _ model: HarnessModel) -> some View {
        let levels = model.efforts
        if levels.count > 1 {
            let last = Double(levels.count - 1)
            let current = levels.firstIndex(of: choice.effort) ?? 0
            let label = OrchestratorCard.label(levels[current])
            InspectorRow("Reasoning") {
                TrackSlider(value: Double(current) / last, stops: levels.count, dark: scheme == .dark,
                            name: "Reasoning", words: label) { position in
                    var next = choice
                    next.effort = levels[Int((position * last).rounded())]
                    update(next)
                }
                value(label)
            }
        }
        if let own = model.window, let range = model.windowRange {
            let size = choice.window == 0 ? own : choice.window
            let label = OrchestratorCard.tokens(size)
            InspectorRow("Context") {
                TrackSlider(value: OrchestratorCard.place(size, in: range), dark: scheme == .dark,
                            name: "Context window", words: label) { position in
                    var next = choice
                    next.window = OrchestratorCard.window(at: position, in: range, own: own)
                    update(next)
                }
                value(label)
            }
        }
        if !model.speeds.isEmpty {
            let paid = choice.harness == .claude
            let credits = limits.claudeCredits
            let speed = OrchestratorCard.speedName(choice.speed, model.speeds, paid: paid, credits: credits)
            InspectorRow("Speed") {
                Button {
                    let level = OrchestratorCard.bolts(choice.speed, model.speeds)
                    var next = choice
                    next.speed = level < model.speeds.count ? model.speeds[level].id : ""
                    update(next)
                } label: {
                    Label(speed, systemImage: choice.speed.isEmpty ? "bolt" : "bolt.fill")
                }
                .controlStyle(SupportStyle())
                .disabled(paid && credits == false)
                .accessibilityLabel("Speed").accessibilityValue(speed)
                .help(OrchestratorCard.speedWords(choice.speed, model.speeds, paid: paid, credits: credits))
            }
        }
    }

    private func value(_ label: String) -> some View {
        Text(label).font(.system(size: 12, weight: .medium)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.8).frame(width: 65, alignment: .trailing)
            .opacity(enabled ? 1 : 0.45)
    }
}
