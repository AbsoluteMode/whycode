import Foundation
import OSLog

/// Each submission has an independent, ephemeral trace. Only a random correlation ID,
/// a closed set of stages and elapsed milliseconds may reach the unified log.
final class WorkerStartup {
    enum Stage: String {
        case queue, worktree, explorer, reused, launch, firstReply, firstEdit, checking, worker, publish, merge, release
    }
    private static let log = Logger(subsystem: AppBuild.identifier, category: "latency")
    private let trace = UUID().uuidString
    private let started = ContinuousClock.now
    private var observed = Set<Stage>()
    var brief: ExplorerBrief?
    var followup: WorkerFollowup?
    var conflict: ConflictRequest?
    var resolution: TaskGit.Resolution?
    var conflictFiles: Set<String>? {
        guard let conflict, let resolution else { return nil }
        return conflict.later?.files ?? Set(resolution.conflicts.keys)
    }
    // Installed only after TaskGit.prepare. Check again at each CLI launch,
    // including continuations after asynchronous research.
    var verifiedWorktree: ((URL) -> Bool)?

    init(brief: ExplorerBrief? = nil) { self.brief = brief }

    func record(_ stage: Stage, since: ContinuousClock.Instant? = nil) {
        guard observed.insert(stage).inserted else { return }
        let duration = (since ?? started).duration(to: .now).components
        let ms = duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
        Self.log.info("run=\(self.trace, privacy: .public) stage=\(stage.rawValue, privacy: .public) ms=\(ms)")
    }
}

/// A host-created receipt for one orchestrator turn. Never persisted, indexed by prompt,
/// accepted from a model, or used to answer an explicit worker question.
struct ExplorerBrief {
    struct Revision: Equatable {
        let common: String
        let head: String

        static func clean(_ folder: URL, git: TaskGit.Command) -> Revision? {
            guard let paths = try? git("git", ["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"], folder)
                .components(separatedBy: "\n"), paths.count == 2, paths[0].hasPrefix("/"),
                URL(fileURLWithPath: paths[1]).resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path,
                let status = try? git("git", ["--no-optional-locks", "-c", "core.fsmonitor=false", "status",
                    "--porcelain=v2", "--branch", "--untracked-files=all", "--ignore-submodules=none"], folder)
            else { return nil }
            let lines = status.components(separatedBy: "\n")
            guard let first = lines.first, first.hasPrefix("# branch.oid "),
                  lines.allSatisfy({ $0.hasPrefix("# ") }) else { return nil }
            let head = String(first.dropFirst("# branch.oid ".count))
            guard head.range(of: "^[0-9a-f]{40}([0-9a-f]{24})?$", options: .regularExpression) != nil else { return nil }
            return Revision(common: paths[0], head: head)
        }
    }

    let project: URL
    let revision: Revision
    let sender: String
    let route: NodeWire
    let group: NodeWire
    let signal: TaskSignal
    let member: SupportMember
    let policy: AgentPolicy
    let instruction: String
    let tools: [BoardTool]
    let guidance: String
    let issued: ContinuousClock.Instant
    let evidence: String

    func matches(_ desk: TaskDesk, task: BoardTask, finder: WorkflowNode, now: ContinuousClock.Instant = .now) -> Bool {
        guard let owner = desk.agent(sender), owner.rights.orchestration, owner.rights.createTask,
              desk.runs.folder == project, desk.canContact(sender, finder.id),
              desk.wireForContact(sender, finder.id) == route,
              desk.canContact(task.id, finder.id), desk.wireForContact(task.id, finder.id) == group,
              finder.isExplorer, finder.member == member, !member.paid, finder.rights == policy,
              finder.tools == tools, desk.support.skills.guidance(tools) == guidance, finder.instruction == instruction,
              task.chat.count == 1, let asked = task.chat.first, asked.files.isEmpty,
              signal == .create(title: task.shownTitle, request: asked.request),
              now < issued.advanced(by: .seconds(120)) else { return false }
        return true
    }
}

extension TaskDesk {
    /// Of explicit peer questions only @brief may seed a transfer.
    func askForMap(_ turn: AgentTurn, request: String, harnesses: Harnesses, receive: @escaping (String) -> Void) {
        let parts = request.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard parts.count == 2, request.count <= 4000, parts[1].hasPrefix("@brief "), turn.files.isEmpty,
              let owner = agent(turn.source), owner.rights.orchestration, owner.rights.createTask,
              let finder = agent(String(parts[0])), finder.isExplorer, !finder.rights.orchestration,
              let signal = TaskSignal.signal("@task new: " + parts[1].dropFirst("@brief ".count)),
              case let .create(_, requestText) = signal, !requestText.isEmpty else {
            forward(turn, request, harnesses, then: receive)
            return
        }
        prepareMap(turn, finder: finder, signal: signal, harnesses: harnesses, receive: receive)
    }

    func prepareMap(_ turn: AgentTurn, finder: WorkflowNode, signal: TaskSignal,
                    harnesses: Harnesses, receive: @escaping (String) -> Void) {
        guard case let .create(title, request) = signal,
              let owner = agent(turn.source), let member = finder.member, let project = runs.folder,
              canContact(turn.source, finder.id), let route = wireForContact(turn.source, finder.id) else {
            end(turn, "Explorer or project changed. Send again.", failed: true)
            return
        }
        let query = finder.id + " " + ExplorerQuestion.brief(title: title, request: request)
        guard !member.paid, let group = wireForContact(Self.tasksPortID, finder.id) else {
            forward(turn, query, harnesses, then: receive)
            return
        }
        let timing = WorkerStartup()
        let issued = ContinuousClock.now
        let guidance = support.skills.guidance(finder.tools)
        let git = gitCommand
        DispatchQueue.global(qos: .userInitiated).async {
            let revision = ExplorerBrief.Revision.clean(project, git: git)
            DispatchQueue.main.async { [weak self, weak turn] in
                guard let self, let turn, self.conversations[turn.source] === turn else { return }
                guard self.runs.folder == project, self.agent(finder.id)?.member == member,
                      self.wireForContact(Self.tasksPortID, finder.id) == group,
                      self.wireForContact(turn.source, finder.id) == route else {
                    self.end(turn, "Explorer or project changed. Send again.", failed: true)
                    return
                }
                // No transferable snapshot. Leave the lookup to the worker in
                // its own checkout instead of automatically querying twice.
                if revision == nil, let resume = turn.resumeCreation { resume(); return }
                self.forward(turn, query, harnesses) { [weak turn] answer in
                    timing.record(.explorer)
                    if let revision {
                        turn?.brief = ExplorerBrief(project: project, revision: revision, sender: owner.id,
                            route: route, group: group, signal: signal, member: member, policy: finder.rights,
                            instruction: finder.instruction, tools: finder.tools, guidance: guidance, issued: issued,
                            evidence: ExplorerQuestion.evidence(answer))
                    }
                    receive(answer)
                }
            }
        }
    }
}
