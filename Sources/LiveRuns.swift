import AppKit
import Observation

private extension SavedTask {
    // A worker can finish before the replacement opens the project. Its last
    // frame, not the journal of the already completed run, owns that delivery.
    func matchesTurn(_ previous: [BoardTask.Exchange]) -> Bool {
        guard let prior = previous.last, let result = chat.last,
              prior.request == result.request, prior.files == result.files,
              prior.to == result.to, prior.assignment == result.assignment,
              prior.worker == nil || prior.worker == result.worker,
              chat.count == previous.count else { return false }
        return chat.dropLast().elementsEqual(previous.dropLast())
    }

    // The worker had already answered when the app changed. Only a new
    // published head for that same held result can resume its pending checks.
    func completesPublication(_ task: BoardTask) -> Bool {
        guard id == task.id, let prior = task.workspace, prior.head == nil,
              workspace?.key == prior.key, workspace?.head != nil, gitFailure == nil,
              let held = task.chat.last?.preparedHandoff, held.uiChanged == true,
              chat.last?.designFeedback == task.chat.last?.designFeedback,
              case .handoff(let report) = chat.last?.flow, report == held else { return false }
        return matchesTurn(task.chat)
    }
}

private extension WorkflowNode {
    func finishesReview(_ prior: WorkflowNode, task id: String) -> Result? {
        guard let started = prior.results[id], started.status == .running,
              let result = results[id], result.status == .changes, result.id == started.id,
              result.revision == started.revision, matchesAssessment(prior) else { return nil }
        return result
    }
}

/// During an app update, the original process continues running the closures
/// which own the harnesses. Only the foreground app writes the board files.
@Observable final class LiveRuns {
    enum Action: String, Codable { case stop, stopReview, approve, decline }
    struct Consent: Codable, Equatable, Identifiable {
        let id: UUID
        let source: String
        let label: String
    }
    private struct Command: Codable {
        let action: Action
        let source: String
        let turn: UUID?
    }
    private struct Frame: Codable, Equatable {
        var serial = 0
        let pid: Int32
        let began: String
        var chat: String?
        var merge: String?
        var mergeTitle: String?
        var mergeNumber: Int?
        var mergeCaller: ExplorerCaller?
        var projectWriter: String?
        var queued: Set<String>
        var busy: Set<String>
        var sending: Set<String>
        var tasks: [SavedTask]
        var removed: Set<String>
        var nodes: [WorkflowNode]
        var records: [SupportRecord]
        var callers: [String:ExplorerCaller]
        var research: [String:String]
        var consents: [Consent]
        var reviews: Set<UUID>
        var git: [String:String]
        var work: [BoardTraffic.Work]?
        var finished: Bool { busy.isEmpty }

        // The last frame of a dead publisher can predate an entire later
        // session. A completed record or a newer local turn wins. Keep partial
        // output for work that was still active when this session ended.
        mutating func reconcileOrphan(with desk: TaskDesk) {
            var protected = Set(desk.support.records.filter { $0.completed != nil }.map(\.id))
            for saved in tasks {
                guard let local = desk.task(saved.id) else { continue }
                if local.chat.count > saved.chat.count ||
                    (local.chat.count == saved.chat.count &&
                     (local.chat.last?.request != saved.chat.last?.request ||
                      (!local.answering && (saved.interrupted || local.chat != saved.chat)))) {
                    protected.insert(saved.id)
                }
            }
            for record in records where removed.contains(record.id) {
                if let local = desk.task(record.id), local.chat.count > (record.transcript?.count ?? 0) {
                    protected.insert(record.id)
                }
            }
            tasks.removeAll { protected.contains($0.id) }
            removed.subtract(protected)
            for i in desk.tasks.indices where protected.contains(desk.tasks[i].id) && busy.contains(desk.tasks[i].id) {
                desk.tasks[i] = SavedTask(desk.tasks[i]).restore(i)
            }
            for i in nodes.indices {
                guard let local = desk.nodes.first(where: { $0.id == nodes[i].id }) else { continue }
                if (local.conversation?.count ?? 0) > (nodes[i].conversation?.count ?? 0) ||
                    (local.conversation?.count == nodes[i].conversation?.count && local.conversation?.last?.answer != nil) {
                    nodes[i].conversation = local.conversation
                    nodes[i].lastContext = local.lastContext
                }
                for (id, result) in local.results {
                    if protected.contains(id) || result.revision > (nodes[i].results[id]?.revision ?? -1) ||
                        (result.revision == nodes[i].results[id]?.revision && result.status != .running) {
                        nodes[i].results[id] = result
                    }
                }
            }
            records.removeAll { record in
                guard protected.contains(record.id) else { return false }
                // A question asked in Done may still be awaiting its answer.
                guard let previous = desk.support.records.first(where: { $0.id == record.id }),
                      let date = previous.completed, record.completed == date,
                      let question = previous.followUps?.last, question.answer == nil,
                      question.request == record.followUps?.last?.request,
                      previous.followUps?.count == record.followUps?.count else { return true }
                return false
            }
        }

        mutating func interrupt() {
            tasks = tasks.enumerated().map { SavedTask($0.element.restore($0.offset)) }
            for i in nodes.indices { nodes[i].interruptPendingWork() }
            for i in records.indices { records[i].interruptQuestion("Interrupted by restart.") }
            projectWriter = nil
            busy.removeAll()
            queued.removeAll()
            sending.removeAll()
            git.removeAll()
            consents.removeAll()
            reviews.removeAll()
            callers.removeAll()
            research.removeAll()
        }
    }
    private var frames = [URL:Frame]()
    @ObservationIgnored private var orphaned = Set<URL>()
    @ObservationIgnored private var applied = [URL:Int]()
    @ObservationIgnored private var reader: Timer?
    @ObservationIgnored private var writer: URL?
    @ObservationIgnored private var previous: Frame?
    @ObservationIgnored private var knownTasks = Set<String>()
    @ObservationIgnored private var started = ""
    @ObservationIgnored var nextMerge: String?
    @ObservationIgnored var mergeTitle: String?
    @ObservationIgnored var mergeNumber: Int?
    @ObservationIgnored var mergeCaller: ExplorerCaller?
    var projectWriter: String? { frames.values.compactMap(\.projectWriter).first }
    func queued(_ id: String) -> Bool { frames.values.contains { $0.queued.contains(id) } }
    var publishing: Bool { writer != nil }
    var consent: Consent? { frames.values.flatMap(\.consents).first }
    func owns(_ id: String) -> Bool { frames.values.contains { $0.busy.contains(id) } }
    // A final frame can arrive before openWorkflow restores the held Handoff.
    func awaitsPublication(_ task: BoardTask) -> Bool {
        frames.values.contains { frame in frame.tasks.contains { $0.completesPublication(task) } }
    }
    func restores(_ saved: SavedTask) -> Bool {
        owns(saved.id) || (saved.interrupted && frames.values.contains { frame in
            frame.tasks.contains {
                guard $0.id == saved.id, !$0.interrupted, case .handoff = $0.chat.last?.flow else { return false }
                return $0.matchesTurn(saved.chat)
            }
        })
    }
    // Keep an in-flight check intact until the first sync can match its
    // completion to the same request. A stored verdict alone is not runnable.
    func restores(_ node: WorkflowNode) -> Bool {
        owns(node.id) || (node.role == .review && node.busy && frames.values.contains { frame in
            guard let next = frame.nodes.first(where: { $0.id == node.id }) else { return false }
            return node.results.keys.contains { next.finishesReview(node, task: $0) != nil }
        })
    }
    // The first sync can still replace a finished transcript. Wait for that
    // snapshot and any active service turns before consolidating identities.
    var hasPendingServiceFrame: Bool {
        frames.contains { directory, frame in
            frame.nodes.contains { $0.service != nil && (applied[directory] == nil || frame.busy.contains($0.id)) }
        }
    }
    func isSending(_ id: String) -> Bool { frames.values.contains { $0.sending.contains(id) } }
    func status(_ id: String) -> String? { frames.values.compactMap { $0.research[id] }.first }
    var hasLegacyWork: Bool { frames.values.contains { !$0.finished && $0.work == nil } }
    var work: [BoardTraffic.Work] { frames.values.filter { !$0.finished }.flatMap { $0.work ?? [] } }
    func caller(_ id: String) -> ExplorerCaller? { frames.values.compactMap { $0.callers[id] }.first }
    func gitStatus(_ id: String) -> String? { frames.values.compactMap { $0.git[id] }.first }

    func send(_ action: Action, _ source: String, turn: UUID? = nil) -> Bool {
        guard let directory = frames.first(where: { $0.value.busy.contains(source) })?.key else { return false }
        let message = Command(action:action, source:source, turn:turn)
        do {
            try JSONEncoder().encode(message).write(to: directory.appendingPathComponent("action-" + UUID().uuidString), options: .atomic)
            return true
        } catch { return false }
    }

    func stopReview(_ id: UUID) -> Bool {
        for frame in frames.values where frame.reviews.contains(id) {
            if let node = frame.nodes.first(where: { $0.results.values.contains { $0.id == id } }) {
                return send(.stopReview,node.id,turn:id)
            }
        }
        return false
    }

    func connect(_ directory: URL, desk: TaskDesk) {
        disconnect()
        frames = [:]
        applied = [:]
        orphaned.removeAll()
        for dir in (try? FileManager.default.contentsOfDirectory(at:directory.resolvingSymlinksInPath(),includingPropertiesForKeys:nil)) ?? [] {
            guard dir.lastPathComponent.hasPrefix("live-"), UUID(uuidString:String(dir.lastPathComponent.dropFirst(5))) != nil,
                  (try? dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let frame = read(dir) else { continue }
            // Keep the last snapshot even if the previous app exited before
            // launch. sync reads once more in case a final frame raced ps.
            if !frame.finished && (frame.began.isEmpty || OrchestratorRun.began(frame.pid) != frame.began) {
                orphaned.insert(dir)
            }
            frames[dir] = frame
            if desk.chat == nil { desk.chat = frame.chat }
        }
        guard !frames.isEmpty else { return }
        let timer = Timer(timeInterval:0.35,repeats:true) { [weak desk, weak self] t in
            guard let desk, let self else { t.invalidate(); return }
            self.sync(desk)
        }
        RunLoop.main.add(timer,forMode:.common)
        reader = timer
    }

    func disconnect() { reader?.invalidate(); reader = nil }

    private func read(_ dir: URL) -> Frame? {
        guard let data = try? Data(contentsOf:dir.appendingPathComponent("frame.json")) else { return nil }
        return try? JSONDecoder().decode(Frame.self,from:data)
    }

    // The retiring process can finish a review but cannot start another writer.
    // Carry only a fresh verdict for the identical, still-held worker result.
    private func receiveReview(_ frame: Frame, on desk: TaskDesk, local: BoardTask, updated: inout BoardTask) {
        let id = local.id
        guard let held = local.chat.last?.preparedHandoff, local.chat.count == updated.chat.count,
              updated.assessmentHandoff == held, local.workspace == updated.workspace,
              local.workerPrompt == updated.workerPrompt, local.allowEdits && updated.allowEdits,
              local.gitFailure == nil, updated.gitFailure == nil else { return }
        var staged = updated.chat
        let last = staged.count - 1
        staged[last].flow = .checking
        staged[last].preparedHandoff = held
        staged[last].answer = local.chat[last].answer
        guard staged == local.chat else { return }
        for node in frame.nodes {
            guard let prior = desk.nodes.first(where: { $0.id == node.id }),
                  desk.isDesignReview(prior), prior.checks(id), node.checks(id),
                  let result = node.finishesReview(prior, task: id), result.revision == staged.count else { continue }
            desk.designFindings[id, default: [:]][result.id] = desk.explorer.catalog ?? .shared
        }
        // releasePreparedHandoffs waits for all reviewers and revalidates the
        // active binding, worker model, consent and correction limit.
        if desk.designFindings[id] != nil { updated.chat = staged }
    }

    func sync(_ desk: TaskDesk) {
        guard !publishing else { return }
        for directory in Array(frames.keys) {
            guard var frame = read(directory) ?? frames[directory] else { continue }
            if !frame.finished && (orphaned.contains(directory) || !OrchestratorRun.alive(frame.pid)) {
                if let last = read(directory) { frame = last }
                if orphaned.contains(directory) { frame.reconcileOrphan(with: desk) }
                if !frame.finished { frame.interrupt() }
            } else if applied[directory] == frame.serial { continue }
            let old = frames[directory]?.busy ?? []
            let initial = applied[directory] == nil
            let receipt = directory.appendingPathComponent("update")
            let previousWriter = projectWriter
            frames[directory] = frame
            var deliveries = [(String, Int, Bool)]()
            // The new UI owns unsent input, positions and any unrelated work.
            for saved in frame.tasks where initial || old.contains(saved.id) || frame.busy.contains(saved.id) || desk.task(saved.id) == nil {
                guard desk.support.record(saved.id)?.completed == nil else { continue }
                if let i = desk.tasks.firstIndex(where: { $0.id == saved.id }) {
                    let local = desk.tasks[i]
                    var updated = saved.restore(i,live:true)
                    // A late frame cannot replace a later request or an edited history.
                    guard local.chat.count <= saved.chat.count else { continue }
                    if let held = local.chat.last?.preparedHandoff, local.chat.count == saved.chat.count,
                       updated.assessmentHandoff != held { continue }
                    if updated.handoff != nil, local.chat.count == saved.chat.count {
                        guard saved.matchesTurn(local.chat) else { continue }
                        let published = saved.completesPublication(local)
                        if (local.answering || published) && !updated.answering && updated.handoff?.uiChanged == true {
                            // Keep the worker active until its publisher has settled Git.
                            // A busy frame can already contain the report but not the PR.
                            if frame.busy.contains(saved.id) { continue }
                            if updated.gitFailure == nil { deliveries.append((saved.id, saved.chat.count - 1, published)) }
                        } else if local.handoff != nil && !old.contains(saved.id) {
                            updated.chat = local.chat
                        }
                    }
                    if !orphaned.contains(directory) {
                        receiveReview(frame, on: desk, local: local, updated: &updated)
                    }
                    updated.mark = local.mark
                    updated.draft = local.draft
                    updated.attached = local.attached
                    updated.handoffOrigin = local.handoffOrigin
                    updated.handoffLayout = local.handoffLayout
                    desk.tasks[i] = updated
                } else { desk.tasks.append(saved.restore(desk.tasks.count,live:true)) }
            }
            for node in frame.nodes where initial || old.contains(node.id) || frame.busy.contains(node.id) {
                guard let i = desk.nodes.firstIndex(where: { $0.id == node.id }) else { continue }
                // A later restart can see the same legacy frame again while another
                // worker is still running. Its single chat predates consolidation.
                if desk.nodes[i].serviceNode == true && node.serviceNode != true { continue }
                desk.nodes[i].conversation = node.conversation
                desk.nodes[i].results = node.results
                desk.nodes[i].lastContext = node.lastContext
            }
            let previousRecords = desk.support.records
            for record in frame.records where initial || old.contains(record.id) || frame.busy.contains(record.id) || frame.removed.contains(record.id) {
                if record.completed == nil && desk.support.record(record.id)?.completed != nil { continue }
                var record = record
                if let worker = desk.task(record.id) { record.mark = worker.shownMark }
                if let i = desk.support.records.firstIndex(where: { $0.id == record.id }) {
                    desk.support.records[i] = record
                } else { desk.support.records.append(record) }
            }
            if !frame.removed.isEmpty {
                // Persist Done before transferring any links or dispatching a
                // successor. Leave this frame unacknowledged on a write failure.
                desk.support.save()
                guard desk.support.failure == nil else {
                    desk.support.records = previousRecords
                    continue
                }
                for id in frame.removed {
                    if desk.chat == id { desk.chat = nil }
                    desk.advanceTransferredWorker(id, records: frame.records, harnesses: desk.explorer.catalog ?? .shared)
                    desk.support.tools[id] = nil
                    desk.support.tools[SupportBook.key(id)] = nil
                    desk.disconnectWires(id)
                }
                desk.tasks.removeAll { frame.removed.contains($0.id) }
                desk.handoffPages.removeAll { frame.removed.contains($0) }
            }
            if !frame.records.isEmpty {
                desk.support.save()
                if desk.support.failure == nil { desk.resumeFollowups() }
            }
            // Only a new worker result can claim a check. Use the foreground
            // board's links, consent flow and normal single-correction policy.
            for (id, index, published) in deliveries where !owns(id) {
                desk.didPrepareHandoff(id, index: index, harnesses: desk.explorer.catalog ?? .shared,
                                       resumingPublication: published)
            }
            if !old.subtracting(frame.busy).isEmpty,
               !desk.pendingDesignReviews.isEmpty || !desk.triggers.waitingForGit.isEmpty {
                desk.resumeHandoffTriggers()
            } else { desk.releasePreparedHandoffs() }
            desk.flushWorkflow()
            guard desk.saveError == nil, desk.support.failure == nil else { continue }
            applied[directory] = frame.serial
            if let merge = frame.merge, let project = desk.runs.folder,
               (try? String(contentsOf:receipt,encoding:.utf8)) != merge {
                try? Data(merge.utf8).write(to:receipt,options:.atomic)
                var build = AppBuild(project: project, merge: merge)
                build.taskTitle = frame.mergeTitle
                build.number = frame.mergeNumber
                build.caller = frame.mergeCaller
                desk.enqueueBuild(build)
            }
            if previousWriter != nil && projectWriter == nil { desk.resumeWorkers() }
            if !old.subtracting(frame.busy).isEmpty { desk.resumeResearch() }
            if frame.finished {
                frames[directory] = nil
                try? FileManager.default.removeItem(at:directory)
            } else {
                try? Data(String(frame.serial).utf8).write(to:directory.appendingPathComponent("ack"),options:.atomic)
            }
        }
        if !hasPendingServiceFrame, desk.nodes.contains(where: { $0.service != nil && $0.serviceNode != true }),
           desk.migrateServices() {
            desk.restoreWires(desk.peerWires)
        }
        if frames.isEmpty { disconnect() }
    }

    // Only locally owned activity belongs to this process. A prior generation
    // can still be finishing a different worker in the same project.
    private func active(_ desk: TaskDesk) -> Set<String> {
        var ids = Set(desk.gitJobs.keys).union(desk.agentJobs.keys).union(desk.conversations.keys)
        if let writer = desk.writer { ids.insert(writer) }
        ids.formUnion(desk.explorer.active)
        ids.formUnion(desk.tasks.compactMap { $0.answering && !owns($0.id) ? $0.id : nil })
        ids.formUnion(desk.waitingWorkers.map(\.id))
        ids.formUnion(desk.conversations.values.compactMap(\.target))
        ids.formUnion(desk.workers.compactMap { $0.value.busy ? $0.key : nil })
        for n in desk.nodes where n.busy && !owns(n.id) {
            ids.insert(n.id)
            ids.formUnion(n.results.compactMap { $0.value.status == .running ? $0.key : nil })
        }
        return ids
    }

    /// The caller runs this synchronously on the main thread before launching the new app.
    func transfer(_ desk: TaskDesk) throws {
        sync(desk)
        // Settle receipts before taking any snapshot. A later update from an
        // active source would otherwise restore its old “Queued” answer.
        desk.interruptFollowups()
        if let edit = desk.messageEdit {
            let delivery = desk.messageDelivery
            desk.messageDelivery.removeAll()
            desk.finishMessageEdit(edit, save: !edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            desk.messageDelivery = delivery
        }
        // On a second update this process will disconnect from the first
        // writer. Leave waiting requests available for an explicit start.
        if projectWriter != nil, desk.writer == nil {
            for item in desk.waitingWorkers {
                desk.binding(item.id)?.wrappedValue.activity = "Queue interrupted · ready to start"
            }
            desk.waitingWorkers.removeAll()
        }
        desk.support.save()
        desk.flushWorkflow()
        guard desk.saveError == nil, desk.support.failure == nil else { throw TaskGit.Failure("Could not save board.") }
        guard let root = desk.workflowURL?.deletingLastPathComponent() else { return }
        let dir = root.appendingPathComponent("live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        knownTasks = Set(desk.tasks.map(\.id))
        started = OrchestratorRun.began(getpid())
        guard !started.isEmpty else { throw TaskGit.Failure("Could not identify the running app.") }
        writer = dir
        desk.support.publishing = true
        disconnect()
        _ = try publish(desk)
    }

    func rollback(_ desk: TaskDesk) {
        guard let dir = writer else { return }
        writer = nil
        previous = nil
        desk.support.publishing = false
        try? FileManager.default.removeItem(at:dir)
        connect(dir.deletingLastPathComponent(),desk:desk)
        desk.flushWorkflow()
        desk.support.save()
    }

    @discardableResult func publish(_ desk: TaskDesk) throws -> Bool {
        guard let dir = writer, previous?.finished != true else { return true }
        for file in try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil) where file.lastPathComponent.hasPrefix("action-") {
            defer { try? FileManager.default.removeItem(at:file) }
            guard let data = try? Data(contentsOf:file), let cmd = try? JSONDecoder().decode(Command.self,from:data),
                  previous?.busy.contains(cmd.source) == true else { continue }
            switch cmd.action {
            case .stop: desk.stopChat(cmd.source)
            case .stopReview: if let id = cmd.turn { desk.stopNode(id) }
            case .approve, .decline:
                guard let turn = desk.conversations[cmd.source], turn.consentID == cmd.turn, turn.pendingCost != nil else { continue }
                if cmd.action == .approve { turn.approve?() } else { desk.stopAgent(cmd.source) }
            }
        }
        let busy = active(desk)
        let current = Set(desk.tasks.map(\.id))
        var include = busy.union(previous?.busy ?? []).union(current.subtracting(knownTasks))
        var removed = knownTasks.subtracting(current)
        // Keep a finished result until the other app has persisted it. This also
        // covers a worker finishing between the last save and the first window.
        if let prior = previous, (try? String(contentsOf:dir.appendingPathComponent("ack"),encoding:.utf8)) != String(prior.serial) {
            include.formUnion(prior.tasks.map(\.id))
            include.formUnion(prior.nodes.map(\.id))
            removed.formUnion(prior.removed)
        }
        let consents = desk.conversations.values.compactMap { turn in
            turn.pendingCost.map { Consent(id:turn.consentID,source:turn.source,label:$0) }
        }
        var frame = Frame(serial:previous?.serial ?? 0, pid:getpid(), began:started, chat:desk.chat, merge:nextMerge,
                          mergeTitle:mergeTitle, mergeNumber:mergeNumber, mergeCaller:mergeCaller,
                          projectWriter:desk.writer, queued:Set(desk.waitingWorkers.map(\.id)), busy:busy,
                          sending:Set(desk.conversations.keys), tasks:desk.tasks.filter { include.contains($0.id) }.map(SavedTask.init),
                          removed:removed, nodes:desk.nodes.filter { include.contains($0.id) },
                          records:desk.support.records.filter { include.contains($0.id) || removed.contains($0.id) },
                          callers:[:], research:[:], consents:consents, reviews:Set(desk.nodeJobs.keys), git:desk.gitJobs)
        frame.work = desk.traffic.work
        for id in busy {
            frame.callers[id] = desk.incomingCaller(id)
            frame.research[id] = desk.researchStatus(id)
        }
        if frame != previous {
            frame.serial += 1
            try JSONEncoder().encode(frame).write(to:dir.appendingPathComponent("frame.json"),options:.atomic)
            knownTasks = current
            previous = frame
        }
        return frame.finished
    }
}
