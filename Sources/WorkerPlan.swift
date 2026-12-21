import SwiftUI

/// A snapshot belongs to one worker exchange. No command, timer or Handoff
/// implies completion. An edit before the first plan is a terminal violation
/// for this turn's checklist, not a reason to interrupt the user's task.
struct WorkerPlan: Codable, Equatable {
    enum Status: String, Codable { case pending, active, done }
    struct Step: Codable, Equatable {
        let title: String
        var status: Status
    }

    private(set) var steps: [Step] = []
    private(set) var editedBeforePlan = false
    private var explicit = false
    // Research is display-only. It must never satisfy the pre-edit plan check.
    private var research: [Step]?
    private var commentary: String?
    private var activity: String?
    var awaitingPlan: Bool { steps.isEmpty && !editedBeforePlan }

    func checklist(context: String?) -> [Step] {
        guard awaitingPlan else { return steps }
        if let context {
            // A lookup temporarily takes over the current row, not the completed checks.
            return [Step(title: context, status: .active)] + (research?.filter { $0.status == .done } ?? [])
        }
        if let research { return research }
        let current = activity ?? commentary ?? "Waiting for a research update"
        return [Step(title: current, status: .active)]
    }

    static let instructions = """
    Research FIRST, before any edit. Understand the goal and constraints. Use available
    Explorer evidence and read the relevant source files.
    As you start research and whenever its focus changes, send a standalone progress
    message with the actual current check and only checks you have already completed:
    @research {"current":"Checking where the status changes","done":[]}
    Use short, task-specific titles in the owner's language. Replace the example.
    Send a full snapshot with up to 23 completed checks, most recent first. No secrets,
    commands or tool output. Research updates never replace the required plan.
    Then, BEFORE writing any file, send a standalone progress message (never a final):
    @plan {"finding":"one concrete observation from research","steps":["implement the change","review the diff"]}
    Use 1–24 short concrete steps in the owner's language. No secrets. Keep their order.
    Immediately report the actual state in another progress message, e.g.
    @steps ["active","pending"]
    Send a fresh @steps array whenever a step starts, finishes or reopens.
    One status per step, at most one active. Mark only completed work done.
    Proceed without approval. Keep the final reply protocol unchanged.
    """

    enum Event {
        case commentary(String), activity(String?)
        case research([Step]), plan([String]), states([Status]), native([Step]), edit, board(String)
    }

    mutating func receive(_ event: Event) {
        guard !editedBeforePlan else { return }
        switch event {
        case .board: return
        case .commentary(let text):
            guard awaitingPlan, research == nil else { return }
            commentary = Self.title(text)
            activity = nil
        case .activity(let label):
            guard awaitingPlan, research == nil else { return }
            activity = label
        case .research(let checks):
            guard awaitingPlan else { return }
            research = checks
            commentary = nil
            activity = nil
        case .edit:
            if steps.isEmpty { editedBeforePlan = true }
        case .plan(let titles):
            guard !explicit else { return }
            steps = titles.map { Step(title: $0, status: .pending) }
            explicit = true
        case .states(let statuses):
            guard explicit, statuses.count == steps.count,
                  statuses.filter({ $0 == .active }).count <= 1 else { return }
            for i in steps.indices { steps[i].status = statuses[i] }
        case .native(let items):
            // Codex todo_list only reports completed flags, never infer an active step.
            if !explicit { steps = items }
        }
        if !awaitingPlan {
            research = nil
            commentary = nil
            activity = nil
        }
    }

    static func title(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 240, !value.contains(where: \.isNewline) else { return nil }
        return ExplorerQuestion.redacted(value)
    }

    /// Consume only dedicated messages. Never display malformed protocol as chat,
    /// or search tool output, quoted text or a final report for embedded commands.
    @discardableResult
    static func progress(_ message: String, emit: (Event) -> Void) -> Bool {
        let line = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("@board ") {
            if line.utf8.count <= 32768, !line.contains(where: \.isNewline) { emit(.board(String(line.dropFirst(7)))) }
            return true
        }
        let prefixes = ["@research ", "@plan ", "@steps "]
        guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { return false }
        guard line.utf8.count <= 16384 else { return true }
        // Some harnesses coalesce consecutive progress messages.
        let lines = line.split(whereSeparator: \.isNewline)
        if lines.count > 1, lines.allSatisfy({ part in prefixes.contains { part.hasPrefix($0) } }) {
            for part in lines { progress(String(part), emit: emit) }
            return true
        }
        let data = Data(line.dropFirst(prefix.count).utf8)
        if prefix == "@research " {
            struct Snapshot: Decodable { let current: String; let done: [String] }
            if let value = try? JSONDecoder().decode(Snapshot.self, from: data),
               value.done.count < 24, let current = title(value.current) {
                let done = value.done.compactMap(title)
                guard done.count == value.done.count, !done.contains(current) else { return true }
                emit(.research([Step(title: current, status: .active)] + done.map { Step(title: $0, status: .done) }))
            }
        } else if prefix == "@plan " {
            struct Proposal: Decodable { let finding: String; let steps: [String] }
            if let value = try? JSONDecoder().decode(Proposal.self, from: data),
               !value.finding.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               (1...24).contains(value.steps.count) {
                let titles = value.steps.compactMap(title)
                if titles.count == value.steps.count { emit(.plan(titles)) }
            }
        } else if let states = try? JSONDecoder().decode([Status].self, from: data) {
            emit(.states(states))
        }
        return true
    }

    static func native(_ item: [String:Any]) -> Event? {
        guard let rows = item["items"] as? [[String:Any]], (1...24).contains(rows.count) else { return nil }
        let steps = rows.compactMap { row -> Step? in
            guard let text = row["text"] as? String, let title = title(text),
                  let done = row["completed"] as? Bool else { return nil }
            return Step(title: title, status: done ? .done : .pending)
        }
        return steps.count == rows.count ? .native(steps) : nil
    }

    static func claude(_ object: [String:Any], emit: (Event) -> Void) {
        guard object["type"] as? String == "assistant", let message = object["message"] as? [String:Any],
              let blocks = message["content"] as? [[String:Any]] else { return }
        for block in blocks {
            if block["type"] as? String == "text", let text = block["text"] as? String {
                progress(text, emit: emit)
            } else if block["type"] as? String == "tool_use", let name = block["name"] as? String,
                      name == "Edit" || name == "Write" {
                emit(.edit)
            }
        }
    }
}

/// The popover is outside the card's clipping and the canvas' wheel handler.
struct WorkerStatus: View {
    let label: String
    let plan: WorkerPlan
    let context: String?
    let running: Bool
    let ink: Color
    let zoom: CGFloat?
    @Binding var presented: Bool
    let crossedRow: Bool
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var pointed = false
    @State private var inside = false
    @State private var anchorWidth: CGFloat?
    @State private var escapeMonitor: Any?

    private func stopMonitoring() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    private var shouldDismiss: Bool {
        presented && !inside && (crossedRow || (!pointed && !focused))
    }

    var body: some View {
        Button { presented = true } label: {
            Text(label).padding(.horizontal, 4).padding(.vertical, 3)
                // Keep the pointer over the same button when Researching shortens to Working.
                .frame(minWidth: presented ? anchorWidth : nil, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchorWidth = $0 }
        }
        .buttonStyle(ChoiceStyle(ink: ink, radius: 5))
        .background(ink.opacity(presented && enabled ? 0.07 : 0), in: .rect(cornerRadius: 5))
        .focused($focused)
        .focusFill(enabled && focused, radius: 5)
        .pointerStyle(enabled ? .link : .default)
        .onHover { over in
            pointed = enabled && over
            if pointed { presented = true }
        }
        .onChange(of: focused) {
            if focused && enabled { presented = true }
        }
        .onChange(of: enabled) {
            if !enabled { presented = false; pointed = false }
        }
        // Allow crossing the gap to the list. A new owner or re-entry cancels the wait.
        .task(id: shouldDismiss) {
            guard shouldDismiss else { return }
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            if shouldDismiss { presented = false }
        }
        .accessibilityLabel(label + ", task checklist")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            WorkerChecklist(plan: plan, context: context, running: running, zoom: zoom)
                .presentationBackground(WorkerChecklist.ground)
                .onHover { over in inside = over && presented }
                .onAppear {
                    // A hover popover must dismiss even when the editor retains focus.
                    guard escapeMonitor == nil else { return }
                    escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        guard event.keyCode == 53, presented else { return event }
                        presented = false
                        return nil
                    }
                }
                .onDisappear { inside = false; stopMonitoring() }
        }
        .onDisappear { presented = false; stopMonitoring() }
        .padding(.horizontal, -4).padding(.vertical, -3)
    }
}

struct WorkerChecklist: View {
    let plan: WorkerPlan
    let context: String?
    let running: Bool
    let zoom: CGFloat?
    static let ground = Color(red: 0.10, green: 0.115, blue: 0.125)
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var position = ScrollPosition(edge: .top)

    // Keep the chat size at 150% and the existing 80% size at actual zoom.
    private var scale: CGFloat {
        guard let zoom else { return 1 }
        return min(1, 0.2 + 0.6 * zoom)
    }

    // At 25% the card is only 84 pt wide. Keep room for wrapped words at 9 pt.
    private var width: CGFloat { max(144, (308 * scale).rounded()) }
    private var heightLimit: CGFloat { max(224, (312 * scale).rounded()) }
    private var textSize: CGFloat { max(9, (6 + 7 * scale).rounded()) }
    private var inset: CGFloat { (4 + 10 * scale).rounded() }

    var body: some View {
        ChecklistLayout(width: width, heightLimit: heightLimit - 2 * inset) {
            ViewThatFits(in: .vertical) {
                rows(scrolling: false)
                ScrollView {
                    rows(scrolling: true)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .scrollPosition($position)
        .onChange(of: plan.awaitingPlan) {
            if !plan.awaitingPlan { position.scrollTo(edge: .top) }
        }
        .padding(.vertical, inset)
        .background(Self.ground)
        .environment(\.colorScheme, .dark)
    }

    // A popover can ask for its ideal size with no proposed height. Give ViewThatFits
    // a finite viewport on that first pass so it can choose the scroll view immediately.
    private struct ChecklistLayout: Layout {
        let width: CGFloat
        let heightLimit: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let limit = min(proposal.height ?? heightLimit, heightLimit)
            let size = subviews[0].sizeThatFits(.init(width: width, height: limit))
            return CGSize(width: width, height: min(limit, ceil(size.height)))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
        }
    }

    private func rows(scrolling: Bool) -> some View {
        let steps = plan.checklist(context: context)
        return VStack(alignment: .leading, spacing: (9 * scale).rounded()) {
            if plan.editedBeforePlan {
                Text("The worker started editing before reporting a plan.")
            } else {
                ForEach(steps.indices, id: \.self) { i in
                    let step = steps[i]
                    HStack(alignment: .top, spacing: (10 * scale).rounded()) {
                        mark(step.status).frame(width: textSize, height: textSize).padding(.top, (2 * scale).rounded())
                        Text(verbatim: step.title).fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                    }
                    .opacity(step.status == .done ? 0.85 : 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(step.title)
                    .accessibilityValue(step.status == .active ? (running ? "In progress" : "Unfinished") :
                                        step.status == .done ? "Completed" : "Pending")
                }
            }
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: plan.awaitingPlan)
        .lineLimit(nil)
        .font(.system(size: textSize))
        .foregroundStyle(.white.opacity(0.94))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, inset)
        .padding(.trailing, scrolling ? 18 : inset)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func mark(_ status: WorkerPlan.Status) -> some View {
        ZStack {
            Circle().strokeBorder(lineWidth: 1).opacity(status == .active ? 0.24 : 1)
            if status == .done {
                Image(systemName: "checkmark").font(.system(size: textSize * 7 / 13, weight: .semibold))
            } else if status == .active {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: reduced || !running)) { tick in
                    let angle = reduced || !running ? 0 : tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) * 225
                    Circle().trim(from: 0.04, to: 0.74)
                        .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .padding(0.75).rotationEffect(.degrees(angle))
                }
            }
        }
    }
}
