import SwiftUI

private struct TriggerControlStyle: PrimitiveButtonStyle {
    var strong = false
    var bare = false
    var row = false
    @Environment(\.isEnabled) private var enabled

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let button = Button(configuration)
            .focusable(enabled)
            .onKeyPress(.space, phases: [.down, .repeat, .up]) { press in
                guard enabled, press.modifiers.isEmpty else { return .ignored }
                // A held key can outlive the page it opened.
                guard press.phase == .down else { return .handled }
                configuration.trigger()
                return .handled
            }
        if row {
            button.controlStyle(ChoiceStyle()).pointerStyle(enabled ? .link : .default)
        } else {
            button.controlStyle(SupportStyle(strong: strong, bare: bare))
        }
    }
}

/// The project's triggers with `wire == nil` (opened from the canvas menu), or one link's.
struct TriggerPanel: View {
    let desk: TaskDesk
    let harnesses: Harnesses
    let wire: NodeWire?

    private enum Focus: Hashable {
        case row(WireTrigger.ID), back, delete, create
    }

    @FocusState private var focus: Focus?
    @State private var selectedID: WireTrigger.ID?
    @State private var returnFocus: Focus?
    @State private var listPosition = ScrollPosition(edge: .top)
    @State private var listOffset: CGFloat = 0
    @State private var restoreOffset: CGFloat?
    @State private var removal: WireTrigger?
    @State private var hoveringDelete = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ViewBuilder private func creatorLabel(adding: Bool) -> some View {
        if wire == nil {
            Image(systemName: "plus").frame(width: 12, height: 28)
                .accessibilityLabel("Create Trigger")
        } else {
            Label(adding ? "Add Service Node" : "Ask Service Node",
                  systemImage: adding ? "plus" : "bubble.left")
        }
    }

    private func creator(draft: String = "") -> some View {
        let adding = desk.serviceNode == nil
        return Button {
            dismiss()
            desk.openTriggerCreator(harnesses, draft: draft, reduceMotion: reduced)
        } label: { creatorLabel(adding: adding) }
        .buttonStyle(TriggerControlStyle())
        .disabled(desk.workflowURL == nil || desk.live.publishing)
        .help(wire == nil ? "Create Trigger" :
              adding ? "Choose a model and create the node" : "Describe a new trigger in chat")
    }

    private func name(_ id: String) -> String {
        if id == TaskDesk.tasksPortID { return "Tasks" }
        return desk.nodes.first { $0.id == id }?.name ?? desk.task(id)?.shownTitle ?? "Unavailable"
    }

    var body: some View {
        Group {
            if let wire {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Link triggers").font(.headline)
                    scrolling {
                        VStack(alignment: .leading, spacing: 12) {
                            direction(wire, from: wire.from, to: wire.to)
                            if wire.both {
                                Divider()
                                direction(wire, from: wire.to, to: wire.from)
                            }
                        }
                    }
                }
                .padding(16)
                .onExitCommand { dismiss() }
            } else {
                let rules = desk.triggers.proposals + desk.triggers.library
                ZStack(alignment: .topLeading) {
                    if let rule = rules.first(where: { $0.id == selectedID }) {
                        detail(rule)
                            .id(rule.id)
                            .onAppear { if returnFocus != nil { focus = .back } }
                            .transition(pageTransition)
                    } else {
                        names(rules)
                            .onAppear {
                                selectedID = nil
                                removal = nil
                                if let returnFocus { focus = returnFocus }
                                returnFocus = nil
                            }
                            .transition(pageTransition)
                    }
                }
                .onExitCommand {
                    if removal != nil { removal = nil }
                    else if let selectedID {
                        returnFocus = .row(selectedID)
                        backToList()
                    }
                    else { dismiss() }
                }
            }
        }
        .font(.system(size: 12))
        .frame(width: 360)
    }

    private var pageTransition: AnyTransition {
        // Fade in only the destination. Don't animate the restored scroll offset
        // or keep the outgoing page's controls under the pointer.
        reduced ? .identity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12)), removal: .identity)
    }

    private func scrolling(@ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            content()
                .lineLimit(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(wire == nil ? 0 : 3)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 370)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pendingIDs: Set<WireTrigger.ID> {
        var ids = Set(desk.triggers.proposals.map(\.id))
        // A Tasks link has one approval per worker, not one for the entire link.
        for event in desk.triggers.events {
            if desk.triggers.approvals[event.id] != nil || pendingReply(event)?.pendingCost != nil {
                ids.insert(event.trigger)
            }
        }
        return ids
    }

    // An answer trigger requests consent on the board. A saved notice alone
    // doesn't mean that the request is still open.
    private func pendingReply(_ event: TriggerBinding) -> AgentTurn? {
        guard let id = event.result, let turn = desk.conversations[event.from], turn.id == id else { return nil }
        return turn
    }

    private func row(_ rule: WireTrigger, pending: Bool) -> some View {
        Button {
            returnFocus = focus == .row(rule.id) ? focus : nil
            selectedID = rule.id
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: rule.name)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if pending {
                    Circle().fill(.primary).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
        }
        .buttonStyle(TriggerControlStyle(row: true))
        .focused($focus, equals: .row(rule.id))
        .accessibilityValue(pending ? "Awaiting your decision" : "")
        .help(pending ? "Awaiting your decision" : rule.name)
    }

    private func names(_ rules: [WireTrigger]) -> some View {
        let pending = pendingIDs
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Triggers").font(.headline).padding(.leading, 8)
                Spacer()
                creator().focused($focus, equals: .create)
            }
            if !rules.isEmpty {
                scrolling {
                    VStack(spacing: 2) {
                        ForEach(rules) { rule in
                            row(rule, pending: pending.contains(rule.id))
                        }
                    }
                }
                .scrollPosition($listPosition)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, offset in
                    guard selectedID == nil else { return }
                    listOffset = offset
                    // Back replaces the detail with a new ScrollView. Wait for its
                    // first layout so its initial offset cannot overwrite the saved one.
                    if let restoreOffset {
                        self.restoreOffset = nil
                        if offset != restoreOffset { listPosition.scrollTo(y: restoreOffset) }
                    }
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder private func timing(_ rule: WireTrigger, _ value: WireTrigger.Timing) -> some View {
        let targets = rule.link.map { [$0.to] } ?? desk.triggers.bindings.filter { $0.trigger == rule.id }.map(\.to)
        let design = targets.filter(desk.designTarget)
        if !design.isEmpty && design.count == targets.count {
            if value == .before {
                Text("Before Handoff").fontWeight(.medium)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.primary.opacity(0.08), in: Capsule())
            }
        } else {
            let selected = rule.beforeHandoff == (value == .before)
            let label = value == .before ? "Before Handoff" : "After Handoff"
            Button(label) {
                desk.triggers.configure(rule, timing: value)
                desk.flushWorkflow()
            }
            .buttonStyle(TriggerControlStyle(strong: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(design.isEmpty ? label : "Design Review always runs before Handoff.")
            .disabled(!desk.triggers.canConfigure(rule))
        }
    }

    private func summary(_ rule: WireTrigger, to target: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: rule.name).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            if rule.event == .handoff {
                Text(rule.uiOnly ? "Only Handoffs with UI changes" : "All Handoffs").foregroundStyle(.secondary)
                Text(desk.designTarget(target) || rule.beforeHandoff ? "Before Handoff" : "After Handoff")
                    .foregroundStyle(.secondary)
            } else {
                Text(rule.event.title).foregroundStyle(.secondary)
            }
            Text(verbatim: rule.assignment).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func backToList() {
        // Restore the viewport, including partial rows. Scrolling to the ID alone
        // would put a row from the middle of the list against an edge.
        restoreOffset = listOffset
        if let selectedID, returnFocus != nil || focus == .back {
            let rules = desk.triggers.proposals + desk.triggers.library
            returnFocus = rules.contains { $0.id == selectedID } ? .row(selectedID) : .create
        }
        selectedID = nil
    }

    private func detail(_ rule: WireTrigger) -> some View {
        let proposed = desk.triggers.proposals.contains { $0.id == rule.id }
        let items = desk.triggers.bindings.filter { $0.trigger == rule.id }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: backToList) {
                    Image(systemName: "chevron.left").frame(width: 12, height: 28)
                }
                .buttonStyle(TriggerControlStyle(bare: true))
                .focused($focus, equals: .back)
                .accessibilityLabel("Back to Triggers")
                .help("Back to Triggers")
                Text(verbatim: rule.name).fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                if !proposed {
                    deleteButton(rule, attached: !items.isEmpty)
                }
            }
            .zIndex(1)
            .overlay(alignment: .bottomTrailing) {
                if !proposed && items.isEmpty && removal == nil && (hoveringDelete || focus == .delete) {
                    Text("Delete trigger").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 9).frame(height: 26).fixedSize()
                        .background(.regularMaterial, in: .rect(cornerRadius: 7))
                        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                        .offset(y: 30).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            scrolling {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Prompt").fontWeight(.semibold).foregroundStyle(.secondary)
                        Text(verbatim: rule.assignment).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How it works").fontWeight(.semibold).foregroundStyle(.secondary)
                        logic(rule).fixedSize(horizontal: false, vertical: true)
                    }
                    if rule.event == .handoff {
                        HStack(spacing: 6) {
                            timing(rule, .before)
                            timing(rule, .after)
                        }
                        if !desk.triggers.canConfigure(rule) {
                            Text("Timing is locked while a check is pending.").foregroundStyle(.secondary)
                        }
                    }
                    if proposed { proposalControls(rule) }
                    ForEach(items) { item in
                        Divider()
                        endpoints(item.from, item.to)
                        management(item)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            }
        }
        .padding(12)
        .alert("Delete trigger?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { target in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Delete", role: .destructive) {
                guard selectedID == target.id,
                      !desk.triggers.bindings.contains(where: { $0.trigger == target.id }),
                      let index = desk.triggers.library.firstIndex(of: target) else { return }
                desk.triggers.library.remove(at: index)
                backToList()
                desk.flushWorkflow()
            }
        } message: { target in
            Text(verbatim: "“\(target.name)” will be deleted from the library. This can’t be undone.")
        }
    }

    @ViewBuilder private func deleteButton(_ rule: WireTrigger, attached: Bool) -> some View {
        let button = Button(role: .destructive) { removal = rule } label: {
            Image(systemName: "xmark").fontWeight(.semibold)
                .foregroundStyle(attached ? Color.secondary : Color.red)
                .frame(width: 12, height: 28)
        }
        .buttonStyle(TriggerControlStyle(bare: true))
        .accessibilityLabel("Delete trigger \(rule.name)")
        if attached {
            button.disabled(true).help("Detach this trigger from all links before deleting it")
        } else {
            button.focused($focus, equals: .delete)
                .onHover { hoveringDelete = $0 }
                .onDisappear { hoveringDelete = false }
        }
    }

    private func endpoints(_ from: String, _ to: String) -> some View {
        Text(verbatim: name(from) + " → " + name(to))
            .fontWeight(.medium)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func logic(_ rule: WireTrigger) -> Text {
        switch rule.event {
        case .handoff:
            rule.uiOnly
                ? Text("Review or Report checks the summary only when the Handoff reports UI changes.")
                : Text("Review or Report checks every Handoff summary, with or without UI changes.")
        case .answer:
            Text("When an agent replies to you, the linked agent receives up to 3,000 characters of the reply.")
        }
    }

    @ViewBuilder private func proposalControls(_ rule: WireTrigger) -> some View {
        if let link = rule.link {
            endpoints(link.from, link.to)
            disclosure(rule.event, to: link.to)
            if !desk.canConfirmTriggerLink(rule) {
                Text("Link unavailable. Check permissions, direction and existing triggers.")
            }
        }
        HStack {
            if let link = rule.link {
                let connected = desk.wires.contains { $0.allows(link.from, link.to) }
                Button(connected ? "Approve & attach" : "Connect & attach") {
                    desk.confirmTriggerLink(rule.id)
                }.buttonStyle(TriggerControlStyle(strong: true)).disabled(!desk.canConfirmTriggerLink(rule))
            } else {
                Button("Add to library") {
                    desk.triggers.confirm(rule.id)
                    desk.flushWorkflow()
                }.buttonStyle(TriggerControlStyle(strong: true))
            }
            Button("Dismiss") {
                desk.triggers.proposals.removeAll { $0.id == rule.id }
                backToList()
                desk.flushWorkflow()
            }.buttonStyle(TriggerControlStyle())
        }
    }

    @ViewBuilder private func disclosure(_ event: WireTrigger.Event, to id: String) -> some View {
        Text(event == .answer ? "Shares up to 3,000 characters of each new answer." : "Shares the Handoff summary when triggered.")
            .foregroundStyle(.primary.opacity(0.75))
        if let node = desk.nodes.first(where: { $0.id == id }), node.isConsilium {
            Text(verbatim: node.assessmentParticipants).fixedSize(horizontal: false, vertical: true)
        }
        if let node = desk.nodes.first(where: { $0.id == id && $0.role != .agent }), node.usesPaidModel {
            Text("Each run requires approval · " + node.assessmentCost).fontWeight(.medium)
        }
    }

    @ViewBuilder private func direction(_ wire: NodeWire, from: String, to: String) -> some View {
        endpoints(from, to)
        if let item = desk.triggers.bindings.first(where: { $0.wire == wire.id && $0.from == from }) {
            if let rule = desk.triggers.library.first(where: { $0.id == item.trigger }) { summary(rule, to: to) }
            management(item)
        } else if let event = desk.triggerEvent(from: from, to: to) {
            let rules = desk.triggers.library.filter { $0.event == event }
            if rules.isEmpty { Text(event.title).foregroundStyle(.primary.opacity(0.75)) }
            let condition = event == .handoff ? "a new Handoff" : "each answer to me"
            creator(draft: "Create a trigger from “\(name(from))” to “\(name(to))” for \(condition). ")

            ForEach(rules) { rule in
                summary(rule, to: to)
                disclosure(event, to: to)
                Button("Attach") { desk.attachTrigger(rule.id, wire: wire, from: from) }
                    .buttonStyle(TriggerControlStyle())
            }
        } else if desk.agent(to)?.service != nil {
            Text("The sender can ask Service Node to propose a trigger. Review it in Triggers.")
        } else {
            Text(desk.agent(from) != nil && desk.agent(to) != nil
                 ? "Requires Send & reply on the sender and Link enabled on the recipient."
                 : "Use a task linked to Review or Report, or connect two agents.")
            .foregroundStyle(.primary.opacity(0.75))
        }
    }

    @ViewBuilder private func management(_ item: TriggerBinding) -> some View {
        let blocked = desk.triggerEvent(from: item.from, to: item.to) == nil
        if !item.enabled {
            Text("Disabled · Still attached").foregroundStyle(.primary.opacity(0.75))
        } else {
            if blocked { Text("Blocked · Check link permissions.") }
            if let events = item.taskEvents, !events.isEmpty {
                ForEach(events) { event in
                    if !blocked || desk.triggers.approvals[event.id] != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: name(event.from)).fontWeight(.medium)
                                .fixedSize(horizontal: false, vertical: true)
                            eventStatus(event, blocked: blocked)
                        }
                    }
                }
            } else if !blocked || desk.triggers.approvals[item.id] != nil {
                eventStatus(item, blocked: blocked)
            }
        }
        HStack {
            Button(item.enabled ? "Disable" : "Enable") {
                desk.toggleTrigger(item.id)
            }.buttonStyle(TriggerControlStyle())
            Button("Detach") {
                desk.cancelTriggerConsent(item)
                desk.triggers.detach(item.id)
                desk.resumeHandoffTriggers()
                desk.flushWorkflow()
            }.buttonStyle(TriggerControlStyle())
        }
    }

    @ViewBuilder private func eventStatus(_ item: TriggerBinding, blocked: Bool) -> some View {
        if let node = desk.triggers.approvals[item.id] {
            let current = desk.nodes.first(where: { $0.id == item.to })
            let unchanged = current.map { node.matchesAssessment($0) } ?? false
            let reason = desk.checkBlocker(node.id, task: item.from, harnesses: harnesses, automatic: true)
            if !unchanged {
                Text("Assessment changed. Skip this request and run the check from Handoff.")
            } else {
                Text(verbatim: node.assessmentParticipants).fixedSize(horizontal: false, vertical: true)
                if node.isConsilium { Text("The leader also writes the final assessment.").foregroundStyle(.secondary) }
                if let reason, !blocked { Text(verbatim: reason).foregroundStyle(.secondary) }
            }
            HStack {
                Button(node.assessmentLabel("Run")) {
                    desk.approveHandoffTrigger(item, node: node, harnesses: harnesses)
                }
                .buttonStyle(TriggerControlStyle(strong: true))
                .disabled(blocked || !unchanged || reason != nil || !node.available(harnesses))
                Button("Skip") {
                    desk.skipHandoffTrigger(item)
                }.buttonStyle(TriggerControlStyle())
            }
        } else if desk.triggers.waitingForGit[item.id] != nil {
            Text(desk.gitJobs[item.from] != nil ? "Checking changes…" : "Waiting for Handoff…")
        } else if let turn = pendingReply(item) {
            Text(turn.pendingCost == nil ? "Waiting for reply…" : "Awaiting API approval on the board.")
                .foregroundStyle(.primary.opacity(0.75))
        } else if let cookie = item.result,
                  let result = desk.nodes.first(where: { $0.id == item.to })?.results[item.from], result.id == cookie {
            Text(result.status.rawValue)
        } else if item.result != nil, desk.agent(item.to) != nil {
            Text("The API request is no longer pending.")
        } else if let notice = item.notice {
            Text(verbatim: notice).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Enabled · Future events only").foregroundStyle(.primary.opacity(0.75))
        }
    }
}
