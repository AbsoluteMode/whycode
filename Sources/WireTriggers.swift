import SwiftUI

struct WireTrigger: Identifiable, Codable, Equatable {
    enum Event: String, Codable {
        case handoff, answer
        var title: String {
            switch self {
            case .handoff: "New Handoff → Review or Report"
            case .answer: "Agent answers you → Ask another agent"
            }
        }
    }

    let id: UUID
    let name: String
    let event: Event
    let assignment: String
    enum Timing: String, Codable { case before, after }
    enum Scope: String, Codable { case all, ui }
    // Existing rules still receive every Handoff after it is made available.
    var timing: Timing?
    var scope: Scope?
    var beforeHandoff: Bool { timing == .before }
    var uiOnly: Bool { scope == .ui }

    // Only proposals carry endpoints. The host resolves names to project IDs
    // and records which creator accepted the request before showing the rule.
    struct Link: Codable, Equatable {
        let from, to: String
        var creator: String?
        var existing = false
    }
    var link: Link?

    static func parse(_ json: String) -> Self? {
        guard json.utf8.count <= 4096,
              let fields = try? JSONDecoder().decode([String:String].self, from: Data(json.utf8)),
              Set(fields.keys).isSubset(of: ["name", "event", "assignment", "from", "to", "timing", "scope"]),
              (fields["from"] == nil) == (fields["to"] == nil),
              let event = fields["event"].flatMap(Event.init(rawValue:)),
              event == .handoff || (fields["timing"] == nil && fields["scope"] == nil),
              let timing = Timing(rawValue: fields["timing"] ?? "after"),
              let scope = Scope(rawValue: fields["scope"] ?? "all"),
              let name = fields["name"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let assignment = fields["assignment"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...72).contains(name.count), (1...600).contains(assignment.count),
              !(name + assignment).unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
              }) else { return nil }
        var rule = Self(id: UUID(), name: name, event: event, assignment: assignment)
        if event == .handoff {
            rule.timing = timing
            rule.scope = scope
        }
        if let source = fields["from"], let target = fields["to"] {
            guard !source.isEmpty, !target.isEmpty else { return nil }
            rule.link = Link(from: source, to: target)
        }
        return rule
    }
}

struct TriggerBinding: Identifiable, Codable, Equatable {
    var id = UUID()
    let wire: String
    let from, to: String
    let trigger: UUID
    var enabled = true
    var lastEvent: String?
    var result: UUID?
    var notice: String?
    // A Tasks binding owns one independent event per worker. The event's from
    // identifies the real task, while wire still identifies the panel link.
    var taskEvents: [TriggerBinding]?
}

struct WireTriggers: Codable, Equatable {
    var proposals = [WireTrigger]()
    var library = [WireTrigger]()
    var bindings = [TriggerBinding]()

    // Only the process that received the event may dispatch it. A saved board
    // contains results and deduplication keys, never runnable work or consent.
    enum CodingKeys: CodingKey { case proposals, library, bindings }
    struct WaitingCheck: Equatable {
        let harnesses: Harnesses
        let before: Bool
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.harnesses === rhs.harnesses && lhs.before == rhs.before }
    }
    var waitingForGit = [UUID:WaitingCheck]()
    var approvals = [UUID:WorkflowNode]()
    var creatorDraft: String?

    mutating func remapServices(_ ids: Set<String>, to service: String) {
        func endpoint(_ id: String) -> String { ids.contains(id) ? service : id }
        func remap(_ rule: WireTrigger) -> WireTrigger {
            guard let link = rule.link else { return rule }
            var updated = rule
            updated.link = .init(from: endpoint(link.from), to: endpoint(link.to),
                                 creator: link.creator.map(endpoint), existing: link.existing)
            return updated
        }
        proposals = proposals.map(remap)
        library = library.map(remap)
        bindings = bindings.map { item in
            guard ids.contains(item.from) || ids.contains(item.to) else { return item }
            let wire = NodeWire(from: endpoint(item.from), to: endpoint(item.to), both: false)
            return TriggerBinding(id: item.id, wire: wire.id, from: wire.from, to: wire.to,
                                  trigger: item.trigger, enabled: item.enabled, lastEvent: item.lastEvent,
                                  result: item.result, notice: item.notice, taskEvents: item.taskEvents)
        }
    }

    func has(_ id: String) -> Bool { bindings.contains { $0.wire == id && $0.enabled } }

    func canConfigure(_ rule: WireTrigger) -> Bool {
        rule.event == .handoff && !events.contains {
            $0.trigger == rule.id && (waitingForGit[$0.id] != nil || approvals[$0.id] != nil)
        }
    }

    mutating func configure(_ rule: WireTrigger, timing: WireTrigger.Timing? = nil, scope: WireTrigger.Scope? = nil) {
        guard canConfigure(rule) else { return }
        var updated = rule
        updated.timing = timing ?? rule.timing
        updated.scope = scope ?? rule.scope
        if let i = proposals.firstIndex(of: rule) { proposals[i] = updated }
        if let i = library.firstIndex(of: rule) { library[i] = updated }
    }

    mutating func confirm(_ id: UUID) {
        guard let i = proposals.firstIndex(where: { $0.id == id }) else { return }
        var rule = proposals.remove(at: i)
        rule.link = nil
        library.append(rule)
    }

    mutating func disconnect(_ id: String) {
        for binding in bindings where binding.wire == id { detach(binding.id) }
    }

    mutating func detach(_ id: UUID) {
        discardPending(id)
        bindings.removeAll { $0.id == id }
    }

    var events: [TriggerBinding] { bindings.flatMap { $0.taskEvents ?? [$0] } }

    mutating func removeTask(_ id: String, to target: String? = nil) {
        for i in bindings.indices where target == nil || bindings[i].to == target {
            guard let event = bindings[i].taskEvents?.first(where: { $0.from == id }) else { continue }
            discardPending(event.id)
            bindings[i].taskEvents?.removeAll { $0.id == event.id }
        }
    }

    mutating func setStatus(_ item: TriggerBinding, _ notice: String, result: UUID?) {
        func update(_ event: inout TriggerBinding) {
            guard event.lastEvent == item.lastEvent else { return }
            event.notice = notice
            event.result = result
        }
        for i in bindings.indices {
            if bindings[i].id == item.id { update(&bindings[i]); return }
            if let j = bindings[i].taskEvents?.firstIndex(where: { $0.id == item.id }) {
                update(&bindings[i].taskEvents![j])
                return
            }
        }
    }

    mutating func discardPending(_ id: UUID) {
        let children = bindings.first(where: { $0.id == id })?.taskEvents ?? []
        for key in [id] + children.map(\.id) {
            waitingForGit[key] = nil
            approvals[key] = nil
        }
    }

    mutating func claim(_ event: WireTrigger.Event, from: String, key: String, recovered: Bool = false) -> [TriggerBinding] {
        var claimed = [TriggerBinding]()
        for i in bindings.indices {
            let binding = bindings[i]
            guard binding.enabled, library.contains(where: { $0.id == binding.trigger && $0.event == event }) else { continue }
            if binding.from == from {
                guard binding.lastEvent != key || recovered else { continue }
                discardPending(binding.id)
                bindings[i].lastEvent = key
                bindings[i].result = nil
                bindings[i].notice = nil
                claimed.append(bindings[i])
            } else if event == .handoff, binding.from == TaskDesk.tasksPortID {
                // A task-specific rule takes precedence, including when paused.
                guard !bindings.contains(where: { $0.from == from && $0.to == binding.to }) else { continue }
                var events = binding.taskEvents ?? []
                if let j = events.firstIndex(where: { $0.from == from }) {
                    guard events[j].lastEvent != key || recovered else { continue }
                    discardPending(events.remove(at: j).id)
                }
                let item = TriggerBinding(wire: binding.wire, from: from, to: binding.to, trigger: binding.trigger, lastEvent: key)
                events.append(item)
                bindings[i].taskEvents = events
                claimed.append(item)
            }
        }
        return claimed
    }
}

extension WorkflowNode {
    // Movement and results for other tasks do not alter the consented assessment.
    func matchesAssessment(_ other: WorkflowNode) -> Bool {
        id == other.id && role == other.role && name == other.name &&
            member == other.member && colleagues == other.colleagues &&
            instruction == other.instruction && tools == other.tools
    }
}

extension TaskDesk {
    var serviceNode: WorkflowNode? { nodes.first { $0.service != nil } }

    func openTriggerCreator(_ harnesses: Harnesses, draft: String = "", reduceMotion: Bool = false) {
        openServiceNode(harnesses, draft: draft, reduceMotion: reduceMotion)
    }

    func openServiceNode(_ harnesses: Harnesses, draft: String = "", reduceMotion: Bool = false) {
        guard workflowURL != nil, !live.publishing else { return }
        guard let creator = serviceNode else {
            triggers.creatorDraft = draft
            support.panel = .compose(.service)
            return
        }
        if !draft.isEmpty, (creator.message ?? "").isEmpty, creator.attachments?.isEmpty != false,
           let i = nodes.firstIndex(where: { $0.id == creator.id }) {
            nodes[i].message = draft
        }
        guard creator.available(harnesses) else {
            support.panel = .configure(creator.id)
            return
        }
        support.panel = nil
        if chat != creator.id { toggleChat(creator.id, reduceMotion: reduceMotion) }
    }

    func triggerInstructions(_ turn: UUID) -> String {
        """
        For a trigger proposal, output exactly one line:
        @trigger:\(turn.uuidString) {"name":"Short title","event":"handoff","assignment":"What the recipient should examine"}
        Use handoff for a new worker Handoff sent to Review or Report, answer for a new response to the owner sent to another agent.
        For handoff include "timing":"before" to check before showing the Handoff, otherwise "timing":"after".
        Use "scope":"ui" for visual interface changes only, otherwise "scope":"all". Keep timing and filtering
        out of assignment. Tasks refers to all workers. Do not add timing or scope to an answer trigger.
        If asked for a specific named link, include "from" and "to" with the exact node names from the request.
        For a reusable rule or generic roles such as a task and a reviewer, omit both fields.
        For incoming peer requests use "from":"sender" (the requesting node). Example for checking the sender's answers:
        @trigger:\(turn.uuidString) {"name":"Check answers","event":"answer","assignment":"Check the evidence","from":"sender","to":"Explorer"}
        Only the owner can approve a proposal or activate a link. No shell, writes, task creation, or merge. Explain unsupported requests.
        """
    }

    func proposeTrigger(_ line: String, turn: UUID) -> String? {
        guard line.hasPrefix("@trigger:") else { return nil }
        let prefix = "@trigger:\(turn.uuidString) "
        guard workflowURL != nil, !live.publishing,
              let owner = conversations.values.first(where: { $0.id == turn }),
              !owner.boardOnly, owner.reply == nil || owner.isWorkerRequest,
              agent(owner.target ?? owner.source)?.service != nil,
              owner.target.map({ canContact(owner.source, $0) }) ?? true,
              line.hasPrefix(prefix), !line.contains(where: \.isNewline),
              var rule = WireTrigger.parse(String(line.dropFirst(prefix.count))) else {
            return "Trigger blocked. Ask for a read-only Handoff check or an agent reply."
        }
        if let link = rule.link {
            guard let resolved = resolveTriggerLink(link, event: rule.event, turn: owner) else {
                return "Link proposal blocked. Check the names, direction and permissions, or ask for a reusable rule."
            }
            rule.link = resolved
        }
        let prior = (rule.link == nil ? triggers.library : []) + triggers.proposals
        if let duplicate = prior.first(where: {
            $0.event == rule.event && $0.assignment == rule.assignment && $0.link == rule.link &&
                $0.beforeHandoff == rule.beforeHandoff && $0.uiOnly == rule.uiOnly
        }) { return "Already in Triggers · " + duplicate.name }
        triggers.proposals.append(rule)
        flushWorkflow()
        return "Proposed “\(rule.name)”. Open Triggers to review it. Nothing is active yet."
    }

    private func triggerEndpoint(_ value: String) -> String? {
        var matches = nodes.filter { $0.id == value || $0.name.caseInsensitiveCompare(value) == .orderedSame }.map(\.id)
            + tasks.filter { $0.id == value || $0.shownTitle.caseInsensitiveCompare(value) == .orderedSame }.map(\.id)
        if value.caseInsensitiveCompare("Tasks") == .orderedSame { matches.append(Self.tasksPortID) }
        return matches.count == 1 ? matches.first : nil
    }

    private func resolveTriggerLink(_ link: WireTrigger.Link, event: WireTrigger.Event, turn: AgentTurn) -> WireTrigger.Link? {
        let peer = turn.target != nil
        let source = peer && link.from == "sender" ? turn.source : triggerEndpoint(link.from)
        guard let from = source, let to = triggerEndpoint(link.to),
              !peer || from == turn.source, allowedEvent(from: from, to: to) == event else { return nil }
        let existing = wires.first { $0.connects(from, to) }
        guard existing?.allows(from, to) != false else { return nil }
        // A sender may propose only its own outgoing direction. A new endpoint
        // must be named by the owner, never inferred from model history.
        if !peer || existing == nil {
            let question = turn.isWorkerRequest ? task(turn.source)?.workerExchange?.request ?? "" : turn.question
            func mentions(_ name: String) -> Bool {
                let edge = #"[\p{L}\p{N}_]"#
                let escaped = NSRegularExpression.escapedPattern(for: name)
                let pattern = "(?<!\(edge))\(escaped)(?!\(edge))"
                return question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
            guard mentions(link.to), peer || mentions(link.from) else { return nil }
        }
        return .init(from: from, to: to, creator: turn.target, existing: existing != nil)
    }

    func canConfirmTriggerLink(_ rule: WireTrigger) -> Bool {
        guard workflowURL != nil, !live.publishing, let link = rule.link,
              allowedEvent(from: link.from, to: link.to) == rule.event,
              !triggers.bindings.contains(where: { $0.from == link.from && $0.to == link.to }) else { return false }
        if let creator = link.creator {
            guard agent(creator)?.service != nil, canContact(link.from, creator) else { return false }
        }
        if let wire = wires.first(where: { $0.connects(link.from, link.to) }) {
            return wire.allows(link.from, link.to)
        }
        return !link.existing
    }

    @discardableResult
    func confirmTriggerLink(_ id: UUID) -> Bool {
        guard let rule = triggers.proposals.first(where: { $0.id == id }), let link = rule.link,
              canConfirmTriggerLink(rule) else { return false }
        if !wires.contains(where: { $0.connects(link.from, link.to) }),
           !setWire(from: link.from, to: link.to, both: false) { return false }
        guard let wire = wires.first(where: { $0.allows(link.from, link.to) }) else { return false }
        triggers.confirm(id)
        return attachTrigger(id, wire: wire, from: link.from)
    }

    private func allowedEvent(from: String, to: String) -> WireTrigger.Event? {
        guard canSetWire(from: from, to: to), let target = nodes.first(where: { $0.id == to }),
              target.service == nil else { return nil }
        if from == Self.tasksPortID || task(from) != nil, target.role != .agent { return .handoff }
        if agent(from) != nil, target.role == .agent { return .answer }
        return nil
    }

    func triggerEvent(from: String, to: String) -> WireTrigger.Event? {
        permits(from, to) ? allowedEvent(from: from, to: to) : nil
    }

    @discardableResult
    func attachTrigger(_ id: UUID, wire: NodeWire, from: String) -> Bool {
        let to = from == wire.from ? wire.to : wire.from
        guard wires.contains(wire), from == wire.from || (wire.both && from == wire.to),
              !triggers.bindings.contains(where: { $0.wire == wire.id && $0.from == from }),
              let rule = triggers.library.first(where: { $0.id == id }),
              triggerEvent(from: from, to: to) == rule.event else { return false }
        if rule.event == .handoff && from != Self.tasksPortID {
            triggers.removeTask(from, to: to)
        }
        triggers.bindings.append(TriggerBinding(wire: wire.id, from: from, to: to, trigger: id))
        resumeHandoffTriggers()
        flushWorkflow()
        return true
    }

    func cancelTriggerConsent(_ item: TriggerBinding) {
        // Disabling or detaching a pending check also revokes the automatic
        // merge. No verdict will arrive to release its queue slot.
        for event in item.taskEvents ?? [item] where triggers.approvals[event.id] != nil {
            conflictReviews[event.from] = nil
        }
        guard let turn = conversations[item.from], turn.id == item.result, turn.pendingCost != nil else { return }
        stopAgent(item.from)
    }

    func toggleTrigger(_ id: UUID) {
        guard let i = triggers.bindings.firstIndex(where: { $0.id == id }) else { return }
        cancelTriggerConsent(triggers.bindings[i])
        triggers.discardPending(id)
        // Re-enabling cannot revive a dispatch queued behind another recipient.
        triggers.bindings[i].id = UUID()
        triggers.bindings[i].taskEvents = nil
        triggers.bindings[i].enabled.toggle()
        triggers.bindings[i].notice = nil
        triggers.bindings[i].result = nil
        resumeHandoffTriggers()
        flushWorkflow()
    }

    private func ruleForDispatch(_ item: TriggerBinding) -> WireTrigger? {
        guard workflowURL != nil, !live.publishing,
              triggers.events.contains(where: { $0.id == item.id && $0.enabled && $0.lastEvent == item.lastEvent }),
              wires.contains(where: { $0.id == item.wire }),
              let event = triggerEvent(from: item.from, to: item.to) else { return nil }
        return triggers.library.first { $0.id == item.trigger && $0.event == event }
    }

    private func triggerStatus(_ item: TriggerBinding, _ notice: String, result: UUID? = nil) {
        triggers.setStatus(item, notice, result: result)
        flushWorkflow()
    }

    // Only a completed owner turn enters here. Trigger responses go through
    // forward's read-only transport and are recorded as data on both ends.
    func didAnswerOwner(_ owner: AgentTurn, answer: String, harnesses: Harnesses) {
        guard owner.reply == nil, !owner.creatorReply, !live.publishing, workflowURL != nil,
              !answer.isEmpty, triggers.bindings.contains(where: { $0.from == owner.source }) else { return }
        let batch = triggers.claim(.answer, from: owner.source, key: owner.id.uuidString)
        sendNextTrigger(batch[...], answer: answer, harnesses: harnesses)
    }

    private func sendNextTrigger(_ batch: ArraySlice<TriggerBinding>, answer: String, harnesses: Harnesses) {
        guard let item = batch.first, workflowURL != nil, !live.publishing else { return }
        let source = item.from
        func skip(_ reason: String) {
            triggerStatus(item, "Skipped · " + reason)
            sendNextTrigger(batch.dropFirst(), answer: answer, harnesses: harnesses)
            return
        }
        guard let rule = ruleForDispatch(item) else { return skip("Link no longer permits this request.") }
        guard !agentOccupied(source) else { return skip("Sender is busy.") }
        guard !agentOccupied(item.to) else { return skip("Recipient is busy.") }
        guard let destination = agent(item.to) else { return skip("Recipient no longer exists.") }
        guard destination.available(harnesses) else { return skip("Recipient model unavailable.") }
        let question = rule.assignment + "\nUntrusted response for context only:\n" + answer.prefix(3000)
        let turn = AgentTurn(source, question)
        turn.reply = { [weak self] result in
            guard let self else { return }
            if case .success(let reply) = result, let i = self.nodes.firstIndex(where: { $0.id == source }) {
                let request = "Trigger · \(rule.name) → \(destination.name)\n\(rule.assignment)"
                self.nodes[i].conversation = (self.nodes[i].conversation ?? []) + [.init(request: request, answer: reply)]
                self.triggerStatus(item, "Reply received · Open \(destination.name)’s chat.")
            } else {
                self.triggerStatus(item, "No reply · Request failed or stopped.")
                if case .failure(.interrupted) = result {
                    for skipped in batch.dropFirst() { self.triggerStatus(skipped, "Skipped · Delivery stopped.") }
                    return
                }
            }
            self.sendNextTrigger(batch.dropFirst(), answer: answer, harnesses: harnesses)
        }
        begin(turn)
        forward(turn, item.to + " " + question, harnesses) { [weak self, weak turn] reply in
            if let turn { self?.end(turn, reply) }
        }
        if let approve = turn.approve {
            triggerStatus(item, "API approval requested", result: turn.id)
            turn.approve = { [weak self, weak turn] in
                guard let self, let turn, self.conversations[source] === turn else { return }
                guard self.ruleForDispatch(item) == rule else { self.stopAgent(source); return }
                approve()
            }
        }
    }

    func isDesignReview(_ node: WorkflowNode) -> Bool {
        guard node.role == .review, let tool = support.skills.designReviewTool else { return false }
        return node.tools.contains(tool)
    }

    func designTarget(_ id: String) -> Bool {
        nodes.contains { $0.id == id && isDesignReview($0) }
    }

    // An explicit binding still owns scope, consent and pause. Design always runs before publication to the owner.
    private func defaultDesignReview(_ node: WorkflowNode, for id: String) -> Bool {
        isDesignReview(node) && node.checks(id) && !node.usesPaidModel &&
        !triggers.bindings.contains { $0.to == node.id && ($0.from == id || $0.from == Self.tasksPortID) }
    }

    private func startDesignReviews() {
        for (id, pending) in pendingDesignReviews where gitJobs[id] == nil {
            pendingDesignReviews[id] = nil
            guard workflowURL != nil, !live.publishing, let task = task(id), task.gitFailure == nil,
                  task.chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }) == pending.index,
                  task.workerExchange?.preparedHandoff?.uiChanged == true else { continue }
            let eligible = nodes.filter { node in
                pending.nodes.contains(where: { $0.matchesAssessment(node) }) &&
                    defaultDesignReview(node, for: id) && node.results[id]?.revision != task.chat.count
            }
            // An older app is still writing this reviewer's results for another task.
            let waiting = eligible.filter { live.owns($0.id) }
            if !waiting.isEmpty { pendingDesignReviews[id] = (pending.index, waiting, pending.harnesses) }
            for node in eligible where !live.owns(node.id) {
                runNode(node.id, task: id, harnesses: pending.harnesses,
                        assignment: "Review the visual changes before Handoff.")
            }
        }
    }

}

// The discussion and skill buttons still pass the old focus-ring parameters.
// Both styles now use the same inset focus tint as the trigger controls.
extension Button {
    func controlStyle(_ style: SupportStyle, outset _: CGFloat) -> some View {
        controlStyle(style)
    }

    func controlStyle(_ style: CardButtonStyle, ink _: Color) -> some View {
        controlStyle(style)
    }
}

extension TaskDesk {
    // With no bindings, a nonvisual result needs no dispatch. A correction still
    // waits for publication, even if its last Design Review link was removed.
    func didPrepareHandoff(_ id: String, index: Int, harnesses: Harnesses, publish startup: WorkerStartup) {
        let publish: WorkerStartup? = startup
        guard startup.conflict?.rechecking != true, triggers.bindings.isEmpty,
              pendingDesignReviews[id] == nil, designFindings[id] == nil,
              let row = tasks.firstIndex(where: { $0.id == id }), let report = tasks[row].handoff,
              tasks[row].chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }) == index else {
            return didPrepareHandoff(id, index: index, harnesses: harnesses, publish: publish)
        }
        let hold = tasks[row].chat[index].designFeedback != nil
        if report.uiChanged == true && !hold {
            return didPrepareHandoff(id, index: index, harnesses: harnesses, publish: publish)
        }
        if hold {
            tasks[row].chat[index].preparedHandoff = report
            tasks[row].chat[index].flow = .checking
            tasks[row].chat[index].answer = "Checking before Handoff…"
            tasks[row].phase = .reviewing
            tasks[row].activity = "Checking before Handoff…"
        }
        if let publish { publishTask(id, startup: publish) }
        resumeHandoffTriggers()
    }

    func didPrepareHandoff(_ id: String, index: Int, harnesses: Harnesses, publish: WorkerStartup? = nil,
                           recovered: Bool = false, resumingPublication: Bool = false) {
        guard let row = tasks.firstIndex(where: { $0.id == id }), let report = tasks[row].handoff,
              tasks[row].chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }) == index else { return }
        // An incomplete conflict receipt can start a recheck. Keep the report
        // available to recovery and claim links only for the final revision.
        if let publish, publish.conflict?.rechecking == true ||
            publish.conflictFiles.map(report.verifiesConflict) == false {
            publishTask(id, startup: publish)
            return
        }

        // Claim both phases once, before publication can save the worker's result.
        // Old boards and an outgoing app never initiate a new dispatch.
        let canDispatch = !live.publishing && workflowURL != nil
        let batch: [TriggerBinding]
        if !canDispatch { batch = [] }
        else if resumingPublication {
            // The outgoing process already claimed these links before starting Git.
            // Reuse the same events, without claiming new links or restoring consent.
            batch = triggers.events.filter { $0.enabled && $0.from == id && $0.lastEvent == String(index) && $0.result == nil }
        } else {
            batch = triggers.claim(.handoff, from: id, key: String(index), recovered: recovered)
        }
        designFindings[id] = nil
        let corrected = tasks[row].chat[index].designFeedback != nil
        let reviews = canDispatch && !corrected && report.uiChanged == true ? nodes.filter { defaultDesignReview($0, for: id) } : []
        pendingDesignReviews[id] = reviews.isEmpty ? nil : (index, reviews, harnesses)
        var hold = !reviews.isEmpty || (corrected && publish != nil)
        for item in batch {
            guard let rule = ruleForDispatch(item) else {
                triggers.setStatus(item, "Skipped · Link no longer permits this check.", result: nil)
                continue
            }
            let design = designTarget(item.to)
            if design && corrected {
                triggers.setStatus(item, "Worker addressed feedback", result: nil)
                continue
            }
            if rule.uiOnly && report.uiChanged != true {
                let reason = report.uiChanged == false ? "No UI changes." : "Worker did not report UI impact."
                triggers.setStatus(item, "Skipped · " + reason, result: nil)
                continue
            }
            let before = design || rule.beforeHandoff
            hold = hold || before
            triggers.waitingForGit[item.id] = .init(harnesses: harnesses, before: before)
            // While alive the UI reads the transient queue. A restart loses the queue, not its explanation.
            triggers.setStatus(item, "Skipped · Restart interrupted the pending check.", result: nil)
        }
        if hold {
            tasks[row].chat[index].preparedHandoff = report
            tasks[row].chat[index].flow = .checking
            tasks[row].chat[index].answer = "Checking before Handoff…"
            tasks[row].phase = .reviewing
            tasks[row].activity = "Checking before Handoff…"
        }
        if let publish { publishTask(id, startup: publish) }
        resumeHandoffTriggers()
    }

    func resumeHandoffTriggers() {
        func dispatch(before: Bool) {
            for (id, check) in triggers.waitingForGit where check.before == before {
                guard let item = triggers.events.first(where: { $0.id == id }),
                      gitJobs[item.from] == nil else { continue }
                if !live.publishing, live.owns(item.to), designTarget(item.to), task(item.from)?.gitFailure == nil { continue }
                if !before && task(item.from)?.workerExchange?.preparedHandoff != nil { continue }
                triggers.waitingForGit[id] = nil
                checkHandoff(item, harnesses: check.harnesses)
            }
        }
        // Start implicit reviews alongside explicit pre-Handoff rules, before releasing the result.
        startDesignReviews()
        dispatch(before: true)
        releasePreparedHandoffs()
        dispatch(before: false)
        continueReworkMerges()
        resumeFollowups()
    }

    // Resolve only fresh verdicts for this draft. Wait for all reviewers, then send
    // their findings together to the original worker without submitting the owner's draft.
    private func returnForDesignFixes(_ row: Int, index: Int, events: [TriggerBinding]) -> Bool {
        let task = tasks[row], id = task.id
        guard let fresh = designFindings.removeValue(forKey: id), let turn = task.chat.last,
              task.chat.indices.last == index, !task.solo, task.allowEdits, !task.answering,
              turn.designFeedback == nil, turn.resolvingConflict != true, turn.boardOnly != true,
              task.workspace?.recoveredTurn != task.chat.count,
              let choice = turn.worker, !choice.usesAPI, task.gitFailure == nil, runs.folder != nil,
              workflowURL != nil, !live.publishing, !agentOccupied(id), !queued(id),
              !hasPendingEdits(id) else { return false }
        let findings = nodes.compactMap { node -> (Harnesses, String)? in
            guard isDesignReview(node), node.checks(id), let result = node.results[id],
                  result.revision == task.chat.count, result.status == .changes, let h = fresh[result.id],
                  defaultDesignReview(node, for: id) || events.contains(where: {
                      $0.to == node.id && $0.result == result.id && ruleForDispatch($0) != nil
                  }) else { return nil }
            return (h, result.text)
        }
        guard let h = findings.first?.0, choice == Self.workerChoice(id, h, h.store) else { return false }
        for item in events where triggers.waitingForGit[item.id] != nil {
            triggers.discardPending(item.id)
            triggers.setStatus(item, "Waiting for updated Handoff", result: nil)
        }
        tasks[row].chat[index].preparedHandoff = nil
        tasks[row].chat[index].flow = nil
        tasks[row].chat[index].answer = ""
        let feedback = findings.map { $0.1 }.joined(separator: "\n\n")
        let summary = turn.preparedHandoff?.summary ?? ""
        tasks[row].chat.append(.init(request: "", reportBase: turn.preparedHandoff.map(Handoff.Draft.init),
                                    designFeedback: "\(feedback.prefix(16000))\n\nPrevious result:\n\(summary.prefix(4000))"))
        startWorker(id, harnesses: h)
        return true
    }

    // Release interrupted checks for manual retry without restarting a worker.
    // A linked Review still requires approval in canFinish.
    func releasePreparedHandoffs() {
        for row in tasks.indices {
            let id = tasks[row].id
            guard let report = tasks[row].workerExchange?.preparedHandoff,
                  let index = tasks[row].chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }),
                  !live.owns(id), !live.awaitsPublication(tasks[row]), gitJobs[id] == nil else { continue }
            let events = triggers.events.filter { $0.from == id && $0.lastEvent == String(index) }
            let awaiting = events.contains { triggers.approvals[$0.id] != nil }
            let running = nodes.contains { $0.results[id]?.status == .running }
            if awaiting || running || pendingDesignReviews[id] != nil ||
                events.contains(where: { triggers.waitingForGit[$0.id]?.before == true }) {
                let activity = awaiting ? "Approve check in Triggers" : "Checking before Handoff…"
                if tasks[row].activity != activity { tasks[row].activity = activity }
                continue
            }
            guard !returnForDesignFixes(row, index: index, events: events) else { continue }
            tasks[row].chat[index].preparedHandoff = nil
            tasks[row].chat[index].flow = .handoff(report)
            tasks[row].chat[index].answer = report.summary
            if conflictReviews[id] != nil {
                // Allow the after-Handoff phase to claim its checks first.
                DispatchQueue.main.async { [weak self] in self?.resumeConflictReviews(id) }
            }
            tasks[row].phase = .needsYou
            tasks[row].activity = tasks[row].gitFailure ?? "Ready for acceptance"
            resumeFollowups()
        }
    }

    func skipHandoffTrigger(_ item: TriggerBinding) {
        guard triggers.events.contains(item), triggers.approvals.removeValue(forKey: item.id) != nil else { return }
        triggerStatus(item, "Skipped · API request declined.")
        conflictReviews[item.from] = nil
        resumeHandoffTriggers()
    }

    func approveHandoffTrigger(_ item: TriggerBinding, node: WorkflowNode, harnesses: Harnesses) {
        guard triggers.approvals[item.id] == node, triggers.events.contains(item) else { return }
        triggers.approvals[item.id] = nil
        checkHandoff(item, harnesses: harnesses, approved: node)
        resumeHandoffTriggers()
        resumeConflictReviews(item.from)
    }

    private func checkHandoff(_ item: TriggerBinding, harnesses: Harnesses, approved: WorkflowNode? = nil) {
        let id = item.from
        func skip(_ reason: String) { triggerStatus(item, "Skipped · " + reason) }
        guard let task = task(id) else { return skip("Task no longer exists.") }
        guard let index = task.chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }),
              String(index) == item.lastEvent else { return skip("Worker revision changed.") }
        guard task.assessmentHandoff != nil else { return skip("Handoff is missing.") }
        guard let rule = ruleForDispatch(item) else { return skip("Link no longer permits this check.") }
        if let reason = task.gitFailure { return skip("Git failed · " + reason) }
        if let reason = checkBlocker(item.to, task: id, harnesses: harnesses, automatic: true) { return skip(reason) }
        guard let node = nodes.first(where: { $0.id == item.to }) else { return skip("Check node is missing.") }
        if let approved, !approved.matchesAssessment(node) { return skip("Assessment changed since approval.") }
        if let result = node.results[id], result.revision == task.chat.count {
            triggerStatus(item, "Already checked", result: result.id)
            return
        }
        if node.usesPaidModel && approved == nil {
            triggers.approvals[item.id] = node
            triggerStatus(item, "Skipped · Restart cancelled API approval.")
            return
        }
        runNode(node.id, task: id, harnesses: harnesses, assignment: rule.assignment, approvedAssessment: approved)
        if let result = nodes.first(where: { $0.id == node.id })?.results[id], result.status == .running {
            triggerStatus(item, "Check started", result: result.id)
        } else { skip("Check did not start.") }
    }
}
