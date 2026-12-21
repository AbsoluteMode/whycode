import Foundation

enum WireSide: String, Codable, CaseIterable {
    case top, right, bottom, left

    var normal: CGVector {
        switch self {
        case .left: CGVector(dx: -1, dy: 0)
        case .right: CGVector(dx: 1, dy: 0)
        case .top: CGVector(dx: 0, dy: -1)
        case .bottom: CGVector(dx: 0, dy: 1)
        }
    }

    func center(in frame: CGRect) -> CGPoint {
        switch self {
        case .left: CGPoint(x: frame.minX, y: frame.midY)
        case .right: CGPoint(x: frame.maxX, y: frame.midY)
        case .top: CGPoint(x: frame.midX, y: frame.minY)
        case .bottom: CGPoint(x: frame.midX, y: frame.maxY)
        }
    }
}

struct WireEnds: Codable, Equatable {
    let from: WireSide?
    let to: WireSide?
}

struct NodeWire: Identifiable, Codable, Equatable {
    let from: String
    let to: String
    var both: Bool
    var fromSide: WireSide?
    var toSide: WireSide?

    // Length prefix keeps the unordered pair unambiguous even for legacy IDs.
    var id: String {
        let a = min(from, to), b = max(from, to)
        return "\(a.utf8.count):" + a + b
    }

    func connects(_ a: String, _ b: String) -> Bool {
        from == a && to == b || from == b && to == a
    }

    func allows(_ source: String, _ target: String) -> Bool {
        from == source && to == target || both && from == target && to == source
    }

    func side(at endpoint: String) -> WireSide? { from == endpoint ? fromSide : toSide }
}

extension WorkflowNode {
    var checksAllTasks: Bool { links.contains(TaskDesk.tasksPortID) }

    func checks(_ task: String) -> Bool {
        role != .agent && (checksAllTasks || links.contains(task))
    }

    func checkWire(from source: String) -> NodeWire {
        let ends = checkSides?[source]
        return NodeWire(from: source, to: id, both: false, fromSide: ends?.from, toSide: ends?.to)
    }
}

extension TaskDesk {
    // A group port is a policy for resolving individual contacts, never a recipient.
    static let tasksPortID = "whycode:tasks"

    // Check membership remains authoritative for acceptance and older boards.
    var wires: [NodeWire] {
        let checks = nodes.filter { $0.role != .agent && !$0.links.isEmpty }
        return peerWires + checks.flatMap { node in
            var links = node.checksAllTasks ? [node.checkWire(from: Self.tasksPortID)] : []
            for task in tasks where node.links.contains(task.id) {
                links.append(node.checkWire(from: task.id))
            }
            return links
        }
    }

    private func isWorker(_ id: String) -> Bool { tasks.contains { $0.id == id } }
    private func isPeer(_ id: String) -> Bool {
        isWorker(id) || agent(id) != nil
    }

    func senderMark(_ id: String) -> Int? {
        agent(id)?.mark ?? task(id)?.shownMark
    }

    // Only marked trips follow edits. A nil mark controls when an unmarked trip ends.
    func displayTrip(_ trip: BoardTraffic.Trip, from id: String) -> BoardTraffic.Trip {
        var visible = trip
        if trip.senderMark != nil { visible.senderMark = senderMark(trip.senderID ?? id) ?? trip.senderMark }
        return visible
    }

    func showsSenderMark(from: String, to: String) -> Bool {
        !(agent(from)?.rights.orchestration == true && isWorker(to))
    }

    func canWire(from: String, to: String) -> Bool {
        guard from != to else { return false }
        if from == Self.tasksPortID { return nodes.contains { $0.id == to } }
        if to == Self.tasksPortID { return agent(from) != nil }
        guard isPeer(from) else { return false }
        return isPeer(to) || isWorker(from) && nodes.contains { $0.id == to && $0.role != .agent }
    }

    func canSetWire(from: String, to: String) -> Bool {
        guard canWire(from: from, to: to) else { return false }
        if let source = agent(from), source.rights.link != .send { return false }
        if let target = agent(to), target.rights.link == .off { return false }
        return true
    }

    // An explicit task link overrides the group in BOTH directions. Never
    // fall through to the broader permission when this direction is absent.
    func wireForContact(_ from: String, _ to: String) -> NodeWire? {
        guard canSetWire(from: from, to: to) else { return nil }
        if let direct = peerWires.first(where: { $0.connects(from, to) }) {
            return direct.allows(from, to) ? direct : nil
        }
        if isWorker(from), agent(to) != nil {
            return peerWires.first { $0.allows(Self.tasksPortID, to) }
        }
        if agent(from) != nil, isWorker(to) {
            return peerWires.first { $0.allows(from, Self.tasksPortID) }
        }
        return nil
    }

    func permits(_ from: String, _ to: String) -> Bool {
        if let check = nodes.first(where: { $0.id == to && $0.role != .agent }) {
            return (from == Self.tasksPortID || isWorker(from)) && check.checks(from)
        }
        return wireForContact(from, to) != nil
    }

    // After an app update the retiring process can finish its current requests.
    // Only the foreground desk owns the graph and can initiate new requests.
    func canContact(_ source: String, _ target: String) -> Bool {
        !live.publishing && source != Self.tasksPortID && target != Self.tasksPortID &&
            wireForContact(source, target) != nil
    }

    func hasContacts(_ source: String) -> Bool {
        agents.contains { canContact(source, $0.id) } || tasks.contains { canContact(source, $0.id) }
    }

    func canRemoveWire(_ wire: NodeWire) -> Bool {
        guard !live.owns(wire.from), !live.owns(wire.to) else { return false }
        guard let node = nodes.first(where: { $0.id == wire.to }) else { return true }
        if wire.from == Self.tasksPortID && node.role != .agent { return !node.busy }
        return node.results[wire.from]?.status != .running
    }

    @discardableResult
    func setWire(from: String, to: String, both: Bool, fromSide: WireSide? = nil, toSide: WireSide? = nil) -> Bool {
        guard canSetWire(from: from, to: to), !both || canSetWire(from: to, to: from) else { return false }
        let old = wires.first { $0.connects(from, to) }
        let wire = NodeWire(from: from, to: to, both: both,
                            fromSide: fromSide ?? old?.side(at: from), toSide: toSide ?? old?.side(at: to))
        if old == wire { return true }
        if let old, !canRemoveWire(old) { return false }
        if let i = nodes.firstIndex(where: { $0.id == to && $0.role != .agent }) {
            nodes[i].links.insert(from)
            if wire.fromSide != nil || wire.toSide != nil {
                var sides = nodes[i].checkSides ?? [:]
                sides[from] = WireEnds(from: wire.fromSide, to: wire.toSide)
                nodes[i].checkSides = sides
            }
        } else if let i = peerWires.firstIndex(where: { $0.id == wire.id }) {
            let replaced = peerWires[i]
            peerWires[i] = wire
            revoked(replaced, replacement: wire)
        } else {
            // Adding a specific link can also revoke access through Tasks.
            if wireForContact(from, to) != nil || wireForContact(to, from) != nil {
                guard canRemoveWire(wire) else { return false }
            }
            peerWires.append(wire)
            cancelRevokedContacts()
        }
        flushWorkflow()
        return true
    }

    func removeWire(_ wire: NodeWire) {
        guard let current = wires.first(where: { $0.from == wire.from && $0.to == wire.to && $0.both == wire.both }),
              canRemoveWire(current) else { return }
        disconnect(current)
        flushWorkflow()
    }

    func disconnectWires(_ id: String) {
        for wire in wires where wire.from == id || wire.to == id { disconnect(wire) }
        // Done archives the individual result before removing the worker. Keep the panel wire.
        for i in nodes.indices where nodes[i].checksAllTasks && nodes[i].results[id] != nil {
            nodes[i].results[id] = nil
        }
        triggers.removeTask(id)
    }

    private func disconnect(_ wire: NodeWire) {
        if let i = nodes.firstIndex(where: { $0.id == wire.to && $0.role != .agent }) {
            nodes[i].links.remove(wire.from)
            nodes[i].checkSides?[wire.from] = nil
            // Preserve a verdict while the other link still covers this task.
            if wire.from == Self.tasksPortID {
                let direct = nodes[i].links
                nodes[i].results = nodes[i].results.filter { direct.contains($0.key) }
            } else if !nodes[i].checksAllTasks {
                nodes[i].results[wire.from] = nil
            }
        } else {
            peerWires.removeAll { $0.id == wire.id }
        }
        revoked(wire)
    }

    private func revoked(_ wire: NodeWire, replacement: NodeWire? = nil) {
        for item in triggers.bindings where item.wire == wire.id {
            if replacement?.allows(item.from, item.to) == true { continue }
            cancelTriggerConsent(item)
            if replacement != nil { triggers.detach(item.id) }
        }
        if replacement == nil { triggers.disconnect(wire.id) }
        resumeHandoffTriggers()
        cancelRevokedContacts()
    }

    private func cancelRevokedContacts() {
        cancelRevokedFollowups()
        // Never transfer a queued request or API approval to a different wire.
        for turn in Array(conversations.values) {
            guard let target = turn.target ?? turn.waitingFor, let id = turn.peerWireID,
                  wireForContact(turn.source, target)?.id != id else { continue }
            stopAgent(turn.source)
        }
    }

    func restoreWires(_ saved: [NodeWire]) {
        var seen = Set<String>()
        peerWires = saved.filter { wire in
            canWire(from: wire.from, to: wire.to) && canWire(from: wire.to, to: wire.from) && seen.insert(wire.id).inserted
        }
        let valid = Set(wires.map(\.id))
        for item in triggers.bindings where !valid.contains(item.wire) { triggers.disconnect(item.wire) }
    }
}

extension TaskDesk {
    /// The port can represent all tasks, but it never identifies the worker.
    func requestSender(_ id: String) -> ExplorerCaller? {
        if let source = agent(id) { return ExplorerCaller(id: id, name: source.name, mark: source.mark) }
        guard let task = task(id) else { return nil }
        return ExplorerCaller(id: id, name: task.shownTitle, mark: task.shownMark)
    }

    func beginRequest(_ id: UUID, from source: String, to target: String,
                      route: BoardTraffic.Trip.Route? = nil, duration: TimeInterval = BoardLink.travel) {
        guard let sender = requestSender(source) else { return }
        traffic.begin(route ?? .message(source, target), id: id, sender: sender, target: target, duration: duration)
    }

    /// The previous app may still own work. Frames from older builds have only
    /// individual callers, running check results and Git job identifiers.
    func activeWork(buildCaller: ExplorerCaller? = nil) -> [BoardTraffic.Work] {
        var work = live.work + traffic.work
        func include(_ sender: ExplorerCaller, _ target: String, _ id: UUID? = nil) {
            guard !work.contains(where: { $0.target == target && $0.sender.id == sender.id }) else { return }
            work.append(.init(id: id, sender: sender, target: target, started: 0, arrival: 0))
        }
        if live.hasLegacyWork {
            for target in nodes.map(\.id) + tasks.map(\.id) where live.owns(target) {
                if let sender = live.caller(target) { include(sender, target) }
            }
            for node in nodes where live.owns(node.id) {
                for (id, result) in node.results where result.status == .running {
                    if let sender = requestSender(id) { include(sender, node.id, result.id) }
                }
            }
            for task in buildHandoffs where live.gitStatus(task.id) == Self.mergingStatus {
                if let sender = requestSender(task.id) { include(sender, Self.buildID) }
            }
        }
        if let buildCaller { include(buildCaller, Self.buildID) }
        return work.sorted { $0.started < $1.started }
    }

    func activeCallers(for node: WorkflowNode) -> [ExplorerCaller] {
        var seen = Set<String>()
        return activeWork().compactMap { item in
            guard item.target == node.id, seen.insert(item.sender.id).inserted else { return nil }
            return requestSender(item.sender.id) ?? item.sender
        }
    }
}
