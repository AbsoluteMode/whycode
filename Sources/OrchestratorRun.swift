import Foundation

/// What Codex says while it works on one request: `codex exec --json` prints one JSON object a line.
enum CodexTurn {
    enum Event: Equatable {
        /// The conversation's id; the next request continues it.
        case thread(String)
        /// A piece of the answer.
        case message(String)
        case edit, command
        /// The turn is over; how many tokens of the context window the conversation now fills.
        case finished(context: Int?)
        case failed(String)
        /// Warnings, tool calls, reasoning: nothing the chat shows.
        case other
    }

    static func event(_ line: Data, onPlan: ((WorkerPlan.Event) -> Void)? = nil) -> Event {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let type = object["type"] as? String else { return .other }
        let item = object["item"] as? [String:Any]
        if let onPlan, ["item.started","item.updated","item.completed"].contains(type),
           let item, let kind = item["type"] as? String {
            switch kind {
            case "file_change": onPlan(.edit)
            case "todo_list": if let event = WorkerPlan.native(item) { onPlan(event) }
            case "agent_message":
                if type == "item.completed", item["phase"] as? String != "final_answer",
                   let text = item["text"] as? String, WorkerPlan.progress(text, emit: onPlan) { return .other }
                if let label = progress(type, item: item) { onPlan(.commentary(label)) }
            default:
                // A tool finishing ends its activity, never a step in the worker's plan.
                if let label = progress(type, item: item) {
                    onPlan(.activity(type == "item.completed" ? nil : label))
                }
            }
        }
        switch type {
        case "turn.started":
            onPlan?(.activity(progress(type, item: nil)))
            return .other
        case "thread.started":
            return (object["thread_id"] as? String).map(Event.thread) ?? .other
        case "item.completed":
            guard let item else { return .other }
            if item["type"] as? String == "file_change" { return .edit }
            if item["type"] as? String == "command_execution" { return .command }
            guard item["type"] as? String == "agent_message", let text = item["text"] as? String, !text.isEmpty else { return .other }
            return .message(text)
        case "turn.completed":
            return .finished(context: CodexContext.usage(object["usage"] as? [String:Any] ?? [:]))
        case "turn.failed":
            return .failed(((object["error"] as? [String: Any])?["message"] as? String) ?? "Codex could not finish the turn")
        case "error":
            return .failed(object["message"] as? String ?? "Codex reported an error")
        default:
            return .other
        }
    }

    /// Never echo tool arguments, reasoning, or a final board command as progress.
    static func progress(_ line: Data) -> String? {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event["type"] as? String else { return nil }
        return progress(type, item: event["item"] as? [String: Any])
    }

    private static func progress(_ type: String, item: [String: Any]?) -> String? {
        if type == "turn.started" { return "Processing request" }
        guard type == "item.started" || type == "item.completed",
              let item, let kind = item["type"] as? String else { return nil }
        if kind == "agent_message" {
            guard type == "item.completed", item["phase"] as? String == "commentary",
                  let text = item["text"] as? String, !text.contains("@"),
                  !text.contains("sk-") else { return nil }
            let message = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !message.isEmpty, !message.hasPrefix("{") else { return nil }
            return message.count > 240 ? String(message.prefix(239)) + "…" : message
        }
        let starting = type == "item.started"
        switch kind {
        case "command_execution": return starting ? "Running a command" : "Command finished"
        case "mcp_tool_call", "dynamic_tool_call": return starting ? "Using a tool" : "Tool finished"
        case "web_search": return starting ? "Searching the web" : "Search finished"
        case "file_change": return starting ? "Editing files" : "Files updated"
        default: return nil
        }
    }

    /// Older command-line versions omit the phase. Explicit commentary is
    /// never a final command, even when it happens to be the last message.
    static func final(_ line: Data, _ text: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let item = object["item"] as? [String: Any],
              let phase = item["phase"] as? String else { return text }
        return phase == "final_answer" ? text : nil
    }

    /// Worker turns explicitly select their current policy, including when resuming
    /// an older thread. The exec-only flags must precede the resume subcommand.
    static func arguments(_ choice: HarnessChoice, thread: String?, folder: URL?, images: [URL] = [], writable: Bool = false,
                          worker: WorkerStartup? = nil, used: Int? = nil, defaultWindow: Int = 0) -> [String] {
        var list = ["exec"]
        var sandbox = writable && folder != nil ? "workspace-write" : "read-only"
        if let folder, writable, worker?.verifiedWorktree?(folder) == true { sandbox = "danger-full-access" }
        if worker != nil && thread != nil {
            list += ["-s", sandbox]
            if let folder { list += ["-C", folder.path] }
        }
        if let thread { list += ["resume", thread] }
        list += ["--json", "--skip-git-repo-check"]
        if !choice.model.isEmpty { list += ["-m", choice.model] }
        if !choice.effort.isEmpty { list += ["-c", "model_reasoning_effort=\(choice.effort)"] }
        if !choice.speed.isEmpty { list += ["-c", "service_tier=\(choice.speed)"] }
        if choice.window > 0 { list += ["-c", "model_context_window=\(choice.window)"] }
        let size = choice.window > 0 ? choice.window : defaultWindow
        if thread != nil, let limit = CodexContext.compactLimit(used: used, size: size) {
            if choice.window == 0 { list += ["-c", "model_context_window=\(size)"] }
            list += ["-c", "model_auto_compact_token_limit=\(limit)", "-c", "model_auto_compact_token_limit_scope=\"total\""]
        }
        if thread == nil {
            list += ["-s", sandbox]
            if let folder { list += ["-C", folder.path] }
        }
        for image in images { list += ["-i", image.path] }
        return list + ["-"]
    }

    /// The request as Codex gets it: the text, then the files put on it, by path. Pictures also
    /// go as images.
    static func prompt(_ text: String, files: [URL]) -> String {
        files.isEmpty ? text : ([text, "Attached files:"] + files.map { "- \($0.path)" }).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func images(_ files: [URL]) -> [URL] {
        files.filter { ["png", "jpg", "jpeg", "gif", "webp"].contains($0.pathExtension.lowercased()) }
    }
}

/// Runs the orchestrator's conversation on Codex, one request at a time.
///
/// With a journal (a folder of its own on disk) the run outlives whycode: Codex is started on
/// its own, reading the request from a file and writing its answer to a file, so it finishes
/// its turn even when whycode quits. What was started is written down; whycode started again
/// reads that, looks whether the run is still going, and reads the answer from the file.
@Observable final class OrchestratorRun {
    var writesProject = false
    var isolatedAgent = false
    private(set) var busy = false
    private(set) var commands = 0
    @ObservationIgnored var startup: WorkerStartup?
    @ObservationIgnored var onPlan: ((WorkerPlan.Event) -> Void)?
    @ObservationIgnored var onStage: ((Bool) -> Void)?
    @ObservationIgnored var onProgress: ((String) -> Void)?
    private func readEvent(_ line: Data) -> CodexTurn.Event {
        if let onProgress, let label = CodexTurn.progress(line) { onProgress(label) }
        let event = CodexTurn.event(line, onPlan: onPlan)
        switch event {
        case .edit: startup?.record(.firstEdit); onStage?(false)
        case .command: commands += 1
        case .message(let text):
            startup?.record(.firstReply)
            for line in text.split(separator: "\n") {
                if line.hasPrefix("@checking ") { startup?.record(.checking); onStage?(true) }
                if line.hasPrefix("@working ") { onStage?(false) }
            }
        default: break
        }
        return event
    }
    private(set) var contextUsed: Int? {
        didSet {
            if let contextUsed, oldValue != contextUsed { onUsage?(contextUsed) }
        }
    }
    @ObservationIgnored var onUsage: ((Int) -> Void)?
    @ObservationIgnored var defaultWindow = 0
    @ObservationIgnored var usageReader = CodexUsageReader()
    private func refreshUsage() {
        if let thread, let used = usageReader.update(thread: thread) { contextUsed = used }
    }
    var hasThread: Bool { thread != nil }
    private var thread: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private(set) var stopped = false
    @ObservationIgnored private var preparation: UUID?
    @ObservationIgnored private var cancelSearch: (() -> Void)?
    @ObservationIgnored private var ephemeral = false
    @ObservationIgnored private var scratch: UUID?
    @ObservationIgnored private var startedWorker: Started?
    @ObservationIgnored var onWorkerStart: (() -> Void)?
    @ObservationIgnored var workerID: String?
    @ObservationIgnored private var boardEvents = 0
    @ObservationIgnored private var skipBoards = 0
    @ObservationIgnored private var finalMessage: String?
    @ObservationIgnored private(set) var succeeded = false
    var hasPendingFinal: Bool { busy && finalMessage != nil }
    var resultText: String? { succeeded ? finalMessage : nil }

    /// A failed turn, an intermediate message or an untrusted Explorer excerpt
    /// must never create a task or change a status.
    var boardSignals: [TaskSignal] {
        guard !busy, succeeded, let finalMessage,
              !ExplorerQuestion.containsMarker(finalMessage) else { return [] }
        return TaskSignal.parse(finalMessage).signals
    }
    @ObservationIgnored private let launch: ([String], URL?, String, @escaping (Data) -> Void, @escaping (Int32, String) -> Void) -> Process?
    /// Where this conversation's run and its words are kept. Nil: nothing is kept, and the run
    /// ends with whycode.
    @ObservationIgnored private(set) var journal: URL?
    /// What Codex is started with, before its own arguments. Replaced in tests.
    @ObservationIgnored var tool = ["/bin/zsh", "-lc", #"exec codex "$@""#, "codex"]
    @ObservationIgnored private var watch: Timer?
    @ObservationIgnored private var running: Int32?

    /// A run that was started and has not been seen to end.
    struct Started: Codable, Equatable {
        var id: String
        var pid: Int32
        /// Which request of the chat it answers.
        var index: Int
        /// When the process began, as `ps` tells it: a number alone may later belong to another program.
        var began = ""
        var claude: Bool?
        var worker: String?
        var folder: URL?
        var choice: HarnessChoice?
        var edits: Bool?
    }

    // Only the identity of an existing invocation, never an instruction to launch one.
    struct WorkerTicket: Codable {
        let scratch, invocation: UUID
        let boardEvents: Int
    }

    var workerTicket: WorkerTicket? {
        guard busy, !stopped, let scratch, let startedWorker, let id = UUID(uuidString: startedWorker.id),
              startup?.conflict == nil else { return nil }
        return WorkerTicket(scratch: scratch, invocation: id, boardEvents: max(boardEvents, skipBoards))
    }

    // The stream is re-read to reconstruct the final answer and Codex thread. Board edits
    // already delivered before shutdown must not be applied to the owner's canvas twice.
    func newBoardEvent() -> Bool {
        boardEvents += 1
        return boardEvents > skipBoards
    }

    private static func scratchFolder(_ id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("whycode-worker-" + id.uuidString)
    }

    func reconnect(_ ticket: WorkerTicket, worker: String, index: Int, folder: URL, choice: HarnessChoice,
                   edits: Bool) -> Bool {
        let directory = Self.scratchFolder(ticket.scratch)
        guard journal == nil, !busy, ticket.boardEvents >= 0,
              (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let data = try? Data(contentsOf: directory.appendingPathComponent("run.json")),
              let started = try? JSONDecoder().decode(Started.self, from: data),
              started.id == ticket.invocation.uuidString, started.worker == worker, started.index == index,
              started.folder?.path == folder.path, started.choice == choice, started.edits == edits,
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(started.id + ".jsonl").path)
        else { return false }
        scratch = ticket.scratch
        journal = directory
        ephemeral = true
        workerID = worker
        writesProject = edits
        startedWorker = started
        skipBoards = ticket.boardEvents
        return true
    }

    func followWorker(answer: @escaping (String) -> Void) {
        guard let startedWorker, !busy else { return }
        follow(startedWorker, answer: answer)
    }

    /// What is kept between launches: the conversation Codex can be resumed in, and the chat.
    struct Kept: Codable, Equatable {
        var thread: String?
        // Old state.json stored cumulative input under contextUsed.
        var lastContextTokens: Int?
        var chat: [BoardTask.Exchange] = []
    }

    init(launch: @escaping ([String], URL?, String, @escaping (Data) -> Void, @escaping (Int32, String) -> Void) -> Process? = OrchestratorRun.codex) {
        self.launch = launch
    }

    // A run with a journal is left to finish; one without ends with its owner.
    deinit {
        watch?.invalidate()
        if (journal == nil || ephemeral), process?.isRunning == true { process?.terminate() }
        if ephemeral, let journal { try? FileManager.default.removeItem(at: journal) }
    }

    /// Temporary files belong to the worker until the final answer or an explicit stop.
    func useScratchFiles() throws {
        guard journal == nil else { return }
        let id = UUID()
        let folder = Self.scratchFolder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        scratch = id
        ephemeral = true
        journal = folder
    }

    /// The folder a project's orchestrator keeps its run in.
    static func journal(for project: URL?, in root: URL? = nil) -> URL {
        let root = root ?? AppBuild.supportDirectory.appendingPathComponent("orchestrator", isDirectory: true)
        let path = project?.path ?? "welcome"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return root.appendingPathComponent((project?.lastPathComponent ?? "welcome") + "-" + String(hash, radix: 16), isDirectory: true)
    }

    /// Takes up what was kept in this journal: returns the chat, and if a run was under way,
    /// which request it answers. Call `follow` for that request to get its answer.
    func open(_ journal: URL) -> (chat: [BoardTask.Exchange], pending: Int?) {
        self.journal = journal
        try? FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        let kept = (try? Data(contentsOf: journal.appendingPathComponent("state.json"))).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        thread = kept.thread
        contextUsed = kept.lastContextTokens
        refreshUsage()
        let started = (try? Data(contentsOf: journal.appendingPathComponent("run.json"))).flatMap { try? JSONDecoder().decode(Started.self, from: $0) }
        guard let started, kept.chat.indices.contains(started.index) else {
            try? FileManager.default.removeItem(at: journal.appendingPathComponent("run.json"))
            return (kept.chat, nil)
        }
        return (kept.chat, started.index)
    }

    /// Keeps the chat as it stands.
    func remember(_ chat: [BoardTask.Exchange]) {
        guard let journal else { return }
        var kept = Kept(thread: thread, lastContextTokens: contextUsed, chat: chat)
        // An answer still on its way is not kept half-written: it is read again from the run.
        if busy, let last = kept.chat.indices.last { kept.chat[last].answer = nil }
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: journal.appendingPathComponent("state.json"), options: .atomic) }
    }

    /// Goes on with the run found by `open`: whether Codex is still at it or has finished while
    /// whycode was away, the answer is read from its file.
    func follow(answer: @escaping (String) -> Void) {
        guard !busy, let journal, let data = try? Data(contentsOf: journal.appendingPathComponent("run.json")),
              let started = try? JSONDecoder().decode(Started.self, from: data) else { return }
        follow(started, answer: answer)
    }

    private func follow(_ started: Started, answer: @escaping (String) -> Void) {
        busy = true
        stopped = false
        // The number may by now belong to some other program; only the process that began then is ours.
        let ours = Self.alive(started.pid) && !started.began.isEmpty && Self.began(started.pid) == started.began
        watch(started.id, pid: ours ? started.pid : nil, own: nil, claude: started.claude == true, answer: answer)
    }

    static func alive(_ pid: Int32) -> Bool { pid > 0 && kill(pid, 0) == 0 }

    /// When a process began, as `ps` prints it. Empty when there is no such process.
    static func began(_ pid: Int32) -> String {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", String(pid), "-o", "lstart="]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Stops the answer on its way. What has arrived stays; the conversation can go on.
    func stop() {
        guard busy else { return }
        stopped = true
        if let cancelSearch { cancelSearch(); return }
        if let process, process.isRunning {
            process.terminate()
            // Only escalate a stop on the exact child we launched. A new
            // turn can already be using this runner when the grace period ends.
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        } else if process == nil, let running, Self.alive(running),
                  startedWorker.map({ !$0.began.isEmpty && Self.began(running) == $0.began }) ?? true {
            kill(running, SIGTERM)
        }
    }

    /// On a tab switch, leave a journaled Codex/Claude process alone for follow().
    /// An Explorer lookup is never resumed automatically or sent to another board.
    func detach(keepWorker: Bool = false) {
        if keepWorker && workerTicket != nil { ephemeral = false }
        if let cancelSearch { cancelSearch() }
        watch?.invalidate()
        watch = nil
        if ephemeral { stop() }
        succeeded = false
        busy = false
    }

    func askWithExplorer(_ text: String, files: [URL], choice: HarnessChoice, folder: URL?, index: Int = 0,
                         review: ClaudeReview? = nil, explorer: ExplorerRun, caller: String, tools: [BoardTool] = [], toolQuery: String? = nil,
                         answer: @escaping (String) -> Void) {
        guard !busy else { return }
        if !tools.isEmpty, let folder {
            busy = true
            succeeded = false
            let token = UUID()
            preparation = token
            let cancel = SupportRunner.context(tools, query: toolQuery ?? text, folder: folder) { [weak self] extra in
                DispatchQueue.main.async {
                    guard let self, self.preparation == token else { return }
                    self.preparation = nil
                    self.cancelSearch = nil
                    self.busy = false
                    self.askWithExplorer(text + "\n" + extra, files: files, choice: choice, folder: folder,
                                         index: index, review: review, explorer: explorer, caller: caller, answer: answer)
                }
            }
            cancelSearch = { [weak self] in
                self?.preparation = nil
                self?.cancelSearch = nil
                self?.busy = false
                cancel?()
                answer("Stopped.")
            }
            return
        }
        if explorer.board?.hasContacts(caller) == false {
            send(text, files: files, choice: choice, folder: folder, index: index, review: review, answer: answer)
            return
        }
        let question = ExplorerQuestion()
        let instructions = explorer.board.map { desk in
            question.directed(explorer.catalog.flatMap { desk.researcher($0, from: caller) }) + "\n" + desk.directory(for: caller)
        } ?? question.instructions
        let prompt = folder == nil ? text : instructions + "\n\n" + text
        send(prompt, files: files, choice: choice, folder: folder, index: index, review: review) { [weak self, weak explorer] output in
            guard let self else { return }
            // Only a completed final message, never a partial answer/tool event, can delegate.
            guard output.contains(question.prefix) else { answer(output); return }
            guard !self.busy else { return }
            guard self.succeeded, let final = self.finalMessage, let query = question.query(final),
                  let folder, let explorer else {
                answer(self.stopped ? "Stopped." : "Explorer request was not completed. Try again.")
                return
            }
            self.succeeded = false
            self.busy = true
            self.cancelSearch = { [weak self, weak explorer] in
                explorer?.cancel(caller)
                self?.cancelSearch = nil
                self?.busy = false
                answer("Stopped.")
            }
            explorer.request(from: caller, folder: folder, query: query) { [weak self, weak explorer] result in
                guard let self, self.cancelSearch != nil else { return }
                self.cancelSearch = nil
                self.busy = false
                let context: String
                switch result {
                case .failure(let failure):
                    guard explorer?.board != nil else { answer(failure.message); return }
                    context = "Lookup unavailable. Continue the original task independently using local sources. No further board calls this turn."
                case .success(let summary):
                    context = ExplorerQuestion.context(summary)
                }
                // Claude is stateless on both routes. Replay the task once, without a new lookup capability.
                let resume = review == nil && self.thread != nil
                self.send(resume ? context : context + "\n\n" + text,
                          files: resume ? [] : files, choice: choice, folder: folder, index: index, review: review) { response in
                    if !response.contains(question.prefix) { answer(response) }
                    else if !self.busy { answer("Explorer has already answered this request.") }
                }
            }
        }
    }

    /// The flag is scoped to the child process. Disabling only the plugin still leaves its
    /// registered server on this Mac. A complete disabled transport also works without a plugin.
    static let recallOff = ["-c", #"plugins."session-recall@personal".enabled=false"#,
                            "-c", #"mcp_servers.session-recall={command="/usr/bin/false",enabled=false}"#]

    /// Sends one request. `answer` gets the whole answer so far each time it grows, and once more
    /// at the end; it is always called on the main thread. `index` is the request's place in the
    /// chat, kept so the answer finds it after a restart.
    func send(_ text: String, files: [URL], choice: HarnessChoice, folder: URL?, index: Int = 0, review: ClaudeReview? = nil, system: String? = nil, answer: @escaping (String) -> Void) {
        guard !busy else { return }
        guard (choice.harness == .codex && review == nil) ||
                (choice.harness == .claude && review != nil && journal != nil) else {
            answer("Choose Codex or connect Claude Code in Settings for a one-off review.")
            return
        }
        busy = true
        stopped = false
        succeeded = false
        finalMessage = nil
        commands = 0
        if review == nil { refreshUsage() }
        var arguments = review?.arguments(stream: onPlan != nil) ?? CodexTurn.arguments(choice, thread: thread, folder: folder, images: CodexTurn.images(files), writable: writesProject,
                                                                  worker: startup, used: contextUsed, defaultWindow: defaultWindow)
        if review == nil && isolatedAgent {
            arguments.insert(contentsOf: ["--ignore-user-config", "-c", "features.multi_agent=false"], at: 1)
        }
        // Only the tool schema goes in CLI options. All owner and board data stays on stdin.
        if let system {
            if review != nil {
                arguments += ["--append-system-prompt", system]
            } else {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                guard let value = try? encoder.encode(system) else {
                    busy = false
                    answer("Cannot encode the board tools.")
                    return
                }
                arguments.insert(contentsOf: ["-c", "developer_instructions=" + String(decoding: value, as: UTF8.self)], at: 1)
            }
        }
        if review == nil { arguments.insert(contentsOf: Self.recallOff, at: arguments.count - 1) }
        if let journal {
            // On its own: the request comes from a file and the answer goes to a file, so the
            // run does not hang on whycode.
            let id = UUID().uuidString
            let request = journal.appendingPathComponent(id + ".in"), out = journal.appendingPathComponent(id + ".jsonl"), errors = journal.appendingPathComponent(id + ".err")
            let process = Process()
            do {
                try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
                try Data(CodexTurn.prompt(text, files: files).utf8).write(to: request)
                for file in [out, errors] { try Data().write(to: file) }
                if let review {
                    let config = journal.appendingPathComponent(id + ".config", isDirectory: true)
                    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    process.executableURL = URL(fileURLWithPath: review.path)
                    process.arguments = arguments
                    process.environment = review.environment(config: config)
                } else {
                    process.executableURL = URL(fileURLWithPath: tool[0])
                    process.arguments = Array(tool.dropFirst()) + arguments
                }
                process.currentDirectoryURL = folder ?? FileManager.default.temporaryDirectory
                process.standardInput = try FileHandle(forReadingFrom: request)
                process.standardOutput = try FileHandle(forWritingTo: out)
                process.standardError = try FileHandle(forWritingTo: errors)
                try process.run()
                var started = Started(id: id, pid: process.processIdentifier, index: index,
                                      began: Self.began(process.processIdentifier), claude: review == nil ? nil : true)
                if let workerID, scratch != nil {
                    started.worker = workerID
                    started.folder = folder
                    started.choice = choice
                    started.edits = writesProject
                }
                try JSONEncoder().encode(started).write(to: journal.appendingPathComponent("run.json"), options: .atomic)
                if started.worker != nil {
                    startedWorker = started
                    boardEvents = 0
                    skipBoards = 0
                    onWorkerStart?()
                }
            } catch {
                busy = false
                if process.isRunning { process.terminate() }
                for file in [request, out, errors, journal.appendingPathComponent(id + ".config")] { try? FileManager.default.removeItem(at: file) }
                answer(review == nil ? "Codex could not be started." : "Claude Code could not be started.")
                return
            }
            self.process = process
            watch(id, pid: process.processIdentifier, own: process, claude: review != nil, answer: answer)
            return
        }
        var said: [String] = [], problem: String?, ended = false
        process = launch(arguments, folder, CodexTurn.prompt(text, files: files), { [weak self] line in
            switch self?.readEvent(line) ?? .other {
            case .thread(let id): self?.thread = id
            case .message(let text):
                self?.finalMessage = CodexTurn.final(line, text)
                said.append(text)
                answer(said.joined(separator: "\n\n"))
            case .finished(let context): if let context { self?.contextUsed = context }; ended = true
            case .failed(let message): problem = message
            case .other, .command, .edit: break
            }
        }, { [weak self] status, errors in
            self?.refreshUsage()
            self?.succeeded = ended && status == 0 && problem == nil && self?.stopped == false
            self?.busy = false
            self?.process = nil
            if self?.stopped == true { said.append("Stopped.") }
            else if let problem { said.append("Codex could not answer: \(problem)") }
            else if said.isEmpty { said.append(status == 0 ? "Codex finished without an answer." : "Codex stopped (exit \(status)). \(errors)".trimmingCharacters(in: .whitespaces)) }
            answer(said.joined(separator: "\n\n"))
        })
        if process == nil {
            busy = false
            answer("Codex could not be started.")
        }
    }

    /// Reads a run's answer from its file as it grows, a few times a second, until the run is
    /// seen to end: Codex said so, or its process is gone.
    private func watch(_ id: String, pid: Int32?, own: Process?, claude: Bool, answer: @escaping (String) -> Void) {
        guard let journal else { return }
        let out = journal.appendingPathComponent(id + ".jsonl"), errors = journal.appendingPathComponent(id + ".err")
        var offset: UInt64 = 0, rest = Data(), said: [String] = [], problem: String?, ended = false
        var claudeResult: Data?
        let streaming = claude && onPlan != nil
        running = pid
        // Nothing here holds the run: when its owner lets it go, the watching stops with it.
        let read = { [weak self] in
            guard let handle = try? FileHandle(forReadingFrom: out) else { return }
            defer { try? handle.close() }
            try? handle.seek(toOffset: offset)
            let data = (try? handle.readToEnd()) ?? Data()
            offset += UInt64(data.count)
            rest.append(data)
            var grew = false
            while let cut = rest.firstIndex(of: 10) {
                let line = Data(rest[rest.startIndex..<cut])
                rest = Data(rest[rest.index(after: cut)...])
                if streaming {
                    if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String:Any] {
                        if object["type"] as? String == "result" { claudeResult = line }
                        else if let emit = self?.onPlan { WorkerPlan.claude(object, emit: emit) }
                    }
                    continue
                }
                switch self?.readEvent(line) ?? .other {
                case .thread(let id): self?.thread = id
                case .message(let text): self?.finalMessage = CodexTurn.final(line, text); said.append(text); grew = true
                case .finished(let context): if let context { self?.contextUsed = context }; ended = true
                case .failed(let message): problem = message; ended = true
                case .other, .command, .edit: break
                }
            }
            if grew { answer(said.joined(separator: "\n\n")) }
        }
        let tick = { [weak self] in
            guard let self else { return }
            let alive = own?.isRunning ?? pid.map(Self.alive) ?? false
            if !claude || streaming { read() }
            if !claude { self.refreshUsage() }
            guard !alive else { return }
            self.watch?.invalidate()
            self.watch = nil
            self.process = nil
            self.running = nil
            self.startedWorker = nil
            let tail = (try? String(contentsOf: errors, encoding: .utf8))?.split(separator: "\n").last.map(String.init) ?? ""
            if self.stopped { said.append("Stopped.") }
            else if claude {
                // Retain compatibility with a single JSON result from older CLIs.
                let data = claudeResult ?? ((try? Data(contentsOf: out)) ?? Data())
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
                if object?["is_error"] as? Bool != false || (object?["result"] as? String)?.isEmpty != false { problem = "Invalid Claude response" }
                said.append(ClaudeReview.answer(data))
            }
            else if let problem { said.append("Codex could not answer: \(problem)") }
            else if said.isEmpty { said.append(ended ? "Codex finished without an answer." : "Codex stopped before it answered. \(tail)".trimmingCharacters(in: .whitespaces)) }
            else if !ended { said.append("Codex stopped before it finished.") }
            if claude { self.finalMessage = said.last }
            self.succeeded = !self.stopped && problem == nil && (claude || ended) && (own?.terminationStatus ?? 0) == 0
            if claude && UUID(uuidString: id) != nil { try? FileManager.default.removeItem(at: journal.appendingPathComponent(id + ".config")) }
            for file in ["run.json", id + ".in", id + ".jsonl", id + ".err"] { try? FileManager.default.removeItem(at: journal.appendingPathComponent(file)) }
            self.busy = false
            answer(said.joined(separator: "\n\n"))
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in tick() }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    /// Starts `codex` with the owner's own shell environment, feeds it the request, and hands back
    /// its output line by line on the main thread.
    static func codex(_ arguments: [String], folder: URL?, prompt: String, line: @escaping (Data) -> Void, end: @escaping (Int32, String) -> Void) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", #"exec codex "$@""#, "codex"] + arguments
        process.currentDirectoryURL = folder ?? FileManager.default.temporaryDirectory
        let out = Pipe(), errors = Pipe(), into = Pipe()
        process.standardOutput = out
        process.standardError = errors
        process.standardInput = into
        var rest = Data(), complaint = Data()
        let queue = DispatchQueue(label: "whycode.orchestrator")
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            queue.async {
                rest.append(data)
                while let cut = rest.firstIndex(of: 10) {
                    let one = Data(rest[rest.startIndex..<cut])
                    rest = Data(rest[rest.index(after: cut)...])
                    if !one.isEmpty { DispatchQueue.main.async { line(one) } }
                }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            queue.async { complaint.append(data) }
        }
        process.terminationHandler = { done in
            out.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            queue.async {
                if !rest.isEmpty { let last = rest; DispatchQueue.main.async { line(last) } }
                let tail = String(decoding: complaint.suffix(300), as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
                DispatchQueue.main.async { end(done.terminationStatus, tail) }
            }
        }
        do { try process.run() } catch { return nil }
        into.fileHandleForWriting.write(Data(prompt.utf8))
        try? into.fileHandleForWriting.close()
        return process
    }
}
