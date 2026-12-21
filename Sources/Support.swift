import SwiftUI

// Keep the original single-string wire format, including retired values in old files.
struct BoardTool: RawRepresentable, Codable, Hashable, Identifiable {
    let rawValue: String
    static let recall = Self(rawValue: "Session Recall")
    static let git = Self(rawValue: "Git changes")
    static let review = Self(rawValue: "Code review")
    static let research = Self(rawValue: "Research")
    static let tests = Self(rawValue: "Test plan")
    static let available: [Self] = [.recall]

    static var catalogDescription: String {
        """
        Built-in tools in Tools & Skills: \(available.map(\.rawValue).joined(separator: ", ")).
        Being listed does not attach a tool to every node. Links allow questions, not tool inheritance.
        When Session Recall is attached, whycode can fetch project excerpts before the model runs.
        This is distinct from a model calling a search tool or an instruction to look up similar tasks.
        """
    }

    var id: String { rawValue }
    var isSkill: Bool { rawValue.hasPrefix("skill:") }
    var token: String { "whycode-tool:" + rawValue }
    static func dropped(_ text: String) -> Self? { available.first { $0.token == text } }
    var symbol: String { self == .recall ? "clock.arrow.circlepath" : "book.closed" }
    var hint: String { self == .recall ? "Share matching project history with the selected models." : "" }
}

struct SupportMember: Codable, Equatable, Identifiable {
    let kind: HarnessKind
    let model: String
    let name: String
    var effort: String
    var speed: String?
    var window: Int?
    var id: String { SupportFavourites.id(kind, model) }
    var paid: Bool { choice.usesAPI }
    var choice: HarnessChoice { HarnessChoice(harness: kind, model: model, effort: effort, speed: speed ?? "", window: window ?? 0) }

    init(_ kind: HarnessKind, _ model: HarnessModel) {
        self.kind = kind
        self.model = model.id
        name = model.name
        effort = model.defaultEffort ?? model.efforts.first ?? ""
    }

    /// The same model can be reached through different harnesses or billing routes.
    func sameModel(as other: SupportMember) -> Bool {
        func key(_ value: String) -> String {
            String((value.split(separator: "/").last ?? "").lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let id = key(model), label = key(name)
        return id == key(other.model) || (!label.isEmpty && label == key(other.name))
    }

    func available(_ harnesses: Harnesses) -> Bool {
        guard let item = harnesses.info(for: choice)?.models.first(where: { $0.id == model }) else { return false }
        return effort.isEmpty || item.efforts.contains(effort)
    }
}

/// Decode historical consultations for the read-only Done archive. No launch or replay.
struct SupportRound: Codable, Identifiable, Equatable {
    enum Phase: String, Codable {
        case preparing = "Preparing", running = "Working", queued = "Waiting for worker"
        case sending = "Worker reviewing", delivered = "Delivered", failed = "No replies"
        case held = "Ready to send", cancelled = "Stopped", rejected = "Delivery failed"
        var busy: Bool { [.preparing, .running, .queued, .sending].contains(self) }
    }
    struct Report: Codable, Equatable, Identifiable {
        let member: SupportMember
        var id: String { member.id }
        var original: String?
        var error: String?
        var pending: Bool { original == nil && error == nil }
        var verdict: String? {
            guard let first = original?.split(whereSeparator: \.isNewline).first else { return nil }
            let word = first.trimmingCharacters(in: CharacterSet(charactersIn: "*# []\t")).uppercased()
            return ["OK", "RISK", "UNCLEAR"].contains(word) ? word : nil
        }
    }
    let id: UUID
    let question: String
    let tools: [BoardTool]
    var reports: [Report]
    var phase: Phase
    var research: Bool?
    var workerReply: String?
    var info: String?
    var replies: Int { reports.filter { $0.original != nil }.count }
    var comparison: String? {
        guard research != true else { return nil }
        let labels = reports.compactMap(\.verdict)
        guard labels.count > 1 else { return nil }
        return Set(labels).count > 1 ? "Verdicts differ" : "\(labels.count) marked \(labels[0])"
    }
}

struct SupportNode: Codable, Identifiable, Equatable {
    let id: String // stable worker id
    var mark: Int? // absent in consultations saved before Support had its own identity
    var members: [SupportMember] = []
    var draft = ""
    var history: [SupportRound] = []
    var latest: SupportRound? { history.last }
    var busy: Bool { latest?.phase.busy == true }
    var status: String {
        guard let r = latest else { return "New consultation" }
        return "\(r.replies)/\(r.reports.count)  ·  \(r.phase.rawValue)"
    }
}

struct SupportRecord: Codable, Equatable, Identifiable {
    let id: String
    var title: String
    var mark: Int
    var node: SupportNode?
    var completed: Date?
    var outcome: String?
    var pullRequestURL: URL?
    var researchWorkspace: TaskWorkspace?
    var transcript: [BoardTask.Exchange]?
    var reviews: [String]?
    // Keep the accepted transcript immutable. A question cannot become a
    // worker directive, invalidate HandoffBoardID or resume a merged PR.
    var followUps: [BoardTask.Exchange]?

    mutating func interruptQuestion(_ reason: String) {
        guard let last = followUps?.indices.last, followUps?[last].answer == nil else { return }
        followUps?[last].answer = reason
        followUps?[last].agentFailed = true
    }
}

extension SupportBook {
    var viewingDone: Bool {
        if case .record = panel { return true }
        return false
    }
}

@Observable final class SupportBook {
    enum Panel: Hashable { case builder(String?), worker, compose(NodeTemplate), configure(String), library, done, record(String), finish(String) }
    var panel: Panel?
    var toolDestination: String?
    var questionDrafts: [String: String] = [:]
    var records: [SupportRecord] = []
    var tools: [String:[BoardTool]] = [:]
    var skills = SkillLibrary.shared
    var failure: String?
    var done: [SupportRecord] { records.filter { $0.completed != nil }.reversed() }
    static func key(_ id: String) -> String { "support." + id }
    func record(_ id: String) -> SupportRecord? { records.first { $0.id == id } }
    func node(_ id: String) -> SupportNode? { record(id)?.node }
    func change(_ id: String, _ edit: (inout SupportNode) -> Void) {
        guard let i = records.firstIndex(where: { $0.id == id && $0.completed == nil }),
              var n = records[i].node else { return }
        edit(&n)
        records[i].node = n
        save()
    }

    func syncTitle(_ task: BoardTask) {
        guard let index = records.firstIndex(where: { $0.id == task.id && $0.completed == nil }),
              records[index].title != task.shownTitle else { return }
        records[index].title = task.shownTitle
        save()
    }

    func activeTools(for key: String) -> [BoardTool] { (tools[key] ?? []).filter(skills.contains) }

    func toggle(_ tool: BoardTool, on key: String, addOnly: Bool = false) {
        guard skills.contains(tool) else { return }
        if key == "explorer", tools[key] == nil { tools[key] = [.recall] }
        if tools[key, default: []].contains(tool) {
            if !addOnly { tools[key]?.removeAll { $0 == tool } }
        } else { tools[key, default: []].append(tool) }
        save()
    }

    // Includes completed transcripts. Never persist credentials, process handles or permission to replay.
    private struct Saved: Codable {
        let records: [SupportRecord]
        let tools: [String:[BoardTool]]
        let questions: [String:String]?
    }
    @ObservationIgnored private var destination: URL?
    @ObservationIgnored var publishing = false
    func load(_ file: URL, live: LiveRuns? = nil) {
        guard destination == nil else { return }
        destination = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            tools = saved.tools
            records = saved.records
            questionDrafts = saved.questions ?? [:]
            for i in records.indices where live?.owns(records[i].id) != true {
                records[i].interruptQuestion("Interrupted by restart.")
            }
            for record in records where record.node?.busy == true && live?.owns(record.id) != true { stop(record.id) }
        } catch {
            destination = nil
            failure = "Can’t read task history. Changes will stay in memory."
        }
    }
    func save() {
        guard !publishing, let file = destination else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(Saved(records: records, tools: tools, questions: questionDrafts.isEmpty ? nil : questionDrafts)).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            failure = nil
        } catch { failure = "Couldn’t save task history to disk." }
    }

    typealias Completion = (Result<String, ExplorerRun.Failure>) -> Void
    typealias Start = (SupportMember, String, @escaping Completion) -> (() -> Void)?
    @ObservationIgnored var runMember: Start?
    func update(_ id: String, _ round: UUID, _ edit: (inout SupportRound) -> Void) {
        guard var last = node(id)?.latest, last.id == round else { return }
        edit(&last)
        change(id) { $0.history[$0.history.count - 1] = last }
    }

    func stop(_ id: String) {
        guard let round = node(id)?.latest, round.phase.busy else { return }
        update(id, round.id) { last in
            last.phase = .cancelled
            for i in last.reports.indices where last.reports[i].pending { last.reports[i].error = "Stopped" }
        }
    }
}

extension TaskDesk {
    /// Keep existing workers stable when opening an old board with missing or duplicate marks.
    func reconcileMarks() {
        var taken = Set<Int>()
        func reserve(_ preferred: Int?, for id: String) -> Int {
            if let preferred, preferred > 0, taken.insert(preferred).inserted { return preferred }
            let mark = AgentMark.free(for: id, taken: taken)
            taken.insert(mark)
            return mark
        }
        for i in tasks.indices {
            let mark = reserve(tasks[i].shownMark, for: tasks[i].id)
            if tasks[i].shownMark != mark { tasks[i].mark = mark }
        }
        if let pending { taken.insert(pending.shownMark) }
        for i in nodes.indices {
            let mark = reserve(nodes[i].mark, for: nodes[i].id)
            if mark != nodes[i].mark { nodes[i].mark = mark }
        }
        var changed = false
        for i in support.records.indices {
            var record = support.records[i]
            guard record.completed == nil, let worker = task(record.id) else { continue }
            record.mark = worker.shownMark
            if let node = record.node {
                record.node?.mark = reserve(node.mark, for: SupportBook.key(worker.id))
            }
            if record != support.records[i] {
                support.records[i] = record
                changed = true
            }
        }
        if changed { support.save() }
    }

    // Before workers had UUIDs, opening Support on a sample saved it as a
    // real task. Some boards also saved that placeholder in workflow.json.
    private func migrateEmptySamples() {
        guard workflowURL != nil, saveError == nil, support.failure == nil else { return }
        for id in ["task-170", "task-171"] {
            guard !wires.contains(where: { $0.from == id || $0.to == id }),
                  !nodes.contains(where: { $0.links.contains(id) || $0.results[id] != nil }),
                  support.tools[id, default: []].isEmpty,
                  support.tools[SupportBook.key(id), default: []].isEmpty else { continue }
            if let t = task(id) {
                guard t.chat.isEmpty, t.workerPrompt.isEmpty, t.draft.isEmpty, t.attached.isEmpty, !t.answering,
                      t.agent.isEmpty, t.activity == "New consultation" else { continue }
            }
            if let record = support.record(id) {
                guard record.completed == nil, record.outcome == nil, record.transcript == nil,
                      record.reviews == nil, let node = record.node, node.members.isEmpty,
                      node.draft.isEmpty, node.history.isEmpty else { continue }
                support.records.removeAll { $0.id == id }
                support.save()
            }
            if tasks.contains(where: { $0.id == id }) {
                tasks.removeAll { $0.id == id }
                flushWorkflow()
            }
        }
    }

    func restoreSupport(_ file: URL) {
        support.load(file, live: live)
        live.sync(self)
        migrateEmptySamples()
        for record in support.records {
            if record.completed != nil {
                disconnectWires(record.id)
                tasks.removeAll { $0.id == record.id }
            } else if task(record.id) == nil {
                tasks.append(BoardTask(id: record.id, title: record.title, activity: "",
                                       agent: "", phase: .discussing, mark: record.mark))
            }
        }
        reconcileMarks()
    }

    func showAcceptance(_ task: BoardTask) {
        if task.handoff == nil { support.panel = .finish(task.id) }
        else {
            support.panel = nil
            closeChat()
            if task.handoffLayout?.collapsed == true { binding(task.id)?.wrappedValue.handoffLayout?.collapsed = false }
            handoffPages.removeAll { $0 == task.id }
            handoffPages.append(task.id)
            handoffRequest &+= 1
        }
    }

    func completeTask(_ id: String, accepted: Bool = false, beforeRemoval: ((BoardTask, [BoardTool]?) -> Void)? = nil) {
        guard let task = task(id), canFinish(task), tasks.contains(where: { $0.id == id }) else { return }
        if task.handoff != nil && !accepted {
            showAcceptance(task)
            return
        }
        let previous = support.records
        support.panel = nil
        if let i = support.records.firstIndex(where: { $0.id == id }) {
            support.records[i].title = task.shownTitle
            support.records[i].completed = Date()
        } else {
            support.records.append(SupportRecord(id: id, title: task.shownTitle, mark: task.shownMark, completed: Date()))
        }
        if let index = support.records.firstIndex(where: { $0.id == id }), task.chat.last?.request.hasPrefix("Support · ") != true {
            support.records[index].outcome = task.chat.last?.answer
        }
        if let index = support.records.firstIndex(where: { $0.id == id }) {
            let accepted = handoffSnapshot(task)
            if task.handoff != nil {
                support.records[index].outcome = accepted.chat.last { $0.supportReply != true && $0.to.isEmpty }?.answer
            }
            if let workspace = task.workspace, workspace.research {
                support.records[index].researchWorkspace = workspace
            } else if let workspace = task.workspace, let number = workspace.number {
                support.records[index].pullRequestURL = URL(string: "https://github.com/\(workspace.repository)/pull/\(number)")
            }
            support.records[index].transcript = accepted.chat
            support.records[index].reviews = nodes.compactMap { node in
                guard let result = node.results[id] else { return nil }
                let summary = node.name + " · " + result.status.rawValue + "\n" + result.text
                return summary + (result.details.map { "\n\n" + $0 } ?? "")
            }
        }
        let oldTools = support.tools
        support.tools.removeValue(forKey: id)
        support.tools.removeValue(forKey: SupportBook.key(id))
        support.save()
        guard support.failure == nil else {
            support.records = previous
            support.tools = oldTools
            support.panel = .finish(id)
            return
        }
        beforeRemoval?(task, oldTools[id])
        disconnectWires(id)
        collapseHandoff(id)
        workers.removeValue(forKey: id)?.detach()
        tasks.removeAll { $0.id == id }
        flushWorkflow()
    }

    static func workerChoice(_ id: String?, _ harnesses: Harnesses, _ store: UserDefaults = .standard) -> HarnessChoice? {
        let own = id.map { NodeDefaults.choice("task." + $0, store: store) } ?? HarnessChoice()
        let requested = own.harness == nil ? NodeDefaults.choice(NodeDefaults.task, store: store) : own
        let fitted = harnesses.fit(requested)
        guard fitted.matches(requested), fitted.harness != nil,
              harnesses.info(for: fitted)?.models.contains(where: { $0.id == fitted.model }) == true else { return nil }
        return fitted
    }
}

/// Keep jobs and conversations alive while their project tab exists. Closing a tab
/// is an explicit lifecycle boundary. Switching between two open tabs is not.
final class OpenTaskDesks {
    private(set) var open: [URL:TaskDesk] = [:]
    func desk(for project: URL?) -> TaskDesk {
        guard let project else { return TaskDesk() }
        if let desk = open[project] { return desk }
        let desk = TaskDesk()
        desk.runs.folder = project
        desk.retainedByTab = true
        open[project] = desk
        return desk
    }

    func keep(_ projects: [URL], quitting: Bool = false) {
        for key in Array(open.keys) where !projects.contains(key) {
            open.removeValue(forKey: key)?.closeWorkers(quitting: quitting)
        }
    }
}
