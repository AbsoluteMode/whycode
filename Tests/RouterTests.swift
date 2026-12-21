import Foundation

@MainActor enum RouterTests {
    static func run() async throws {
        func data(_ text: String) -> Data { Data(text.utf8) }
        let limit = try RouterAccount.parse(data(#"{"data":{"limit":50,"limit_remaining":49.766205,"usage":0.233795}}"#))
        precondition(limit.balance == "Key limit · $49.77 left")
        let unbounded = try RouterAccount.parse(data(#"{"data":{"limit":null,"limit_remaining":null}}"#))
        precondition(unbounded.balance == "Balance unavailable")
        var bounded = limit
        bounded.credits = RouterAccount.funds(data(#"{"data":{"total_credits":42.00,"total_usage":30.498959}}"#))
        precondition(bounded.balance == "$11.50 available")
        bounded.credits = 60
        precondition(bounded.balance == "$49.77 available")
        do {
            _ = try RouterAccount.parse(data(#"{"data":{"expires_at":"2000-01-01T00:00:00.001Z","limit_remaining":21}}"#))
            fatalError("Expired key")
        } catch RouterError.expired {}
        do {
            _ = try RouterAccount.parse(data(#"{"data":{}}"#))
            fatalError("Missing balance")
        } catch RouterError.unavailable {}
        let catalog = try RouterAPI.catalog(data(#"{"data":[{"id":"other/model","name":"Other"},{"id":"anthropic/claude-fable-5.2:batch","name":"Batch"},{"id":"anthropic/claude-fable-5.2","name":"Anthropic: Claude Fable 5.2","supported_parameters":["reasoning"]}]}"#))
        precondition(catalog.count == 1 && catalog[0].name == "Fable 5.2" && catalog[0].defaultEffort == "medium")
        let suite = "whycode.RouterTest." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { store.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let cli = folder.appendingPathComponent("fake-claude")
        let script = #"""
        #!/bin/sh
        test "$ANTHROPIC_AUTH_TOKEN" = test-value || exit 1
        test "$ANTHROPIC_BASE_URL" = "https://openrouter.ai/api" || exit 2
        test -z "$ANTHROPIC_API_KEY" || exit 3
        test "$CLAUDE_CODE_DISABLE_1H_PROMPT_CACHE" = 1 || exit 4
        input=$(cat)
        case "$input" in
          "one independent review") ;;
          "owner prompt")
            case "$*" in *--append-system-prompt*"tool schema"*) ;; *) exit 9 ;; esac
            case "$*" in *"owner prompt"*) exit 10 ;; esac ;;
          "stream worker plan")
            case "$*" in *"stream-json"*--verbose*) ;; *) exit 8 ;; esac
            echo '{"type":"assistant","message":{"content":[{"type":"text","text":"@plan {\\"finding\\":\\"evidence\\",\\"steps\\":[\\"Fix\\",\\"Test\\"]}"}]}}'
            echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit"},{"type":"text","text":"@steps [\\"done\\",\\"active\\"]"}]}}'
            echo '{"type":"result","is_error":false,"result":"finished"}'
            exit 0 ;;
          *"approved revision"*)
            printf 'sent\n' >> revisions
            echo '{"type":"result","is_error":false,"result":"revised"}'
            exit 0 ;;
          *"lookup from API"*)
            case "$*" in *Edit*Write*) ;; *) exit 6 ;; esac
            printf '%s\n' "$PWD" >> calls
            case "$input" in
              *"local evidence"*) ;;
              *)
                lookup=$(printf '%s\n' "$input" | sed -n 's/^\(@explorer:[^ ]* [^ ]*\) QUESTION$/\1 Find tests/p')
                test -n "$lookup" || exit 7
                printf '{"is_error":false,"result":"%s"}\n' "$lookup"
                exit 0 ;;
            esac ;;
          *) exit 5 ;;
        esac
        echo '{"is_error":false,"result":"reviewed"}'
        """#
        try data(script).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        var saved: String?
        var balance = 12.0
        let router = RouterConnection(store: store, read: {
            guard let saved else { throw RouterError.missing }
            return saved
        }, write: { saved = $0 }, inspect: { value, _ in
            guard value == "test-value" else { throw RouterError.invalid }
            return (RouterAccount(remaining: balance, expires: nil), catalog)
        })
        let startup = RouterConnection(store: store, read: {
            precondition(!Thread.isMainThread, "A pending Keychain prompt must not freeze the board")
            throw RouterError.keychain
        })
        do { try await startup.connect(); preconditionFailure("Missing Keychain access") }
        catch RouterError.keychain { precondition(!startup.checking) }
        let harnesses = Harnesses(store: store, router: router) { kind in
            HarnessInfo(kind: kind, path: cli.path, models: [HarnessModel(id: "opus", name: "Opus")], checked: Date(), signedIn: true)
        }
        harnesses.refresh(.claude)
        while !harnesses.busy.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let chosen = HarnessChoice(harness: .claude)
        precondition(harnesses.subscriptionKinds() == [.claude] && harnesses.fit(chosen).model == "opus")
        try await router.connect(" test-value ")
        precondition(router.active && saved == "test-value" && router.account?.remaining == 12)
        precondition(harnesses.subscriptionKinds() == [.claude] && harnesses.fit(HarnessChoice()).harness == nil)
        precondition(!store.dictionaryRepresentation().description.contains("test-value"))
        let relaunched = Harnesses(store: store)
        precondition(relaunched.router.active && relaunched.fit(chosen) == chosen)
        do {
            try await router.connect("replacement")
            fatalError("Rejected replacement should fail")
        } catch RouterError.invalid {}
        precondition(saved == "test-value" && router.account?.remaining == 12 && router.problem == nil)
        let request = harnesses.fit(chosen)
        let launch = try ClaudeReview(choice: request, harnesses: harnesses)
        let subscription = HarnessChoice(harness: .claude, model: "opus")
        let nativeMember = SupportMember(.claude, harnesses.catalog(api: false)[.claude]!.models[0])
        let apiMember = SupportMember(.claude, catalog[0])
        precondition(nativeMember.available(harnesses) && apiMember.available(harnesses))
        precondition(!nativeMember.paid && apiMember.paid && nativeMember.id != apiMember.id)
        let board = TaskDesk()
        board.runs.folder = folder
        var caller = NodeTemplate.orchestrator.make(board,member:nativeMember)
        caller.message = "Ask for evidence"
        board.saveNode(caller)
        var paid = NodeTemplate.explorer.make(board,member:apiMember)
        paid.tools = []
        board.saveNode(paid)
        precondition(board.setWire(from: caller.id, to: paid.id, both: false))
        var calls = [String]()
        board.support.runMember = { member, prompt, finish in
            calls.append(member.id)
            if calls.count == 1 { finish(.success(board.conversations[caller.id]!.sendPrefix + paid.id + " Evidence?")) }
            else { finish(.success("Evidence received")) }
            return {}
        }
        board.askAgent(caller.id,harnesses:harnesses)
        for _ in 0..<4 { await Task.yield() }
        try await Task.sleep(for:.milliseconds(80))
        precondition(calls == [nativeMember.id] && board.conversations[caller.id]?.pendingCost != nil)
        precondition(board.incomingCaller(paid.id) == nil)
        let approve = board.conversations[caller.id]!.approve!
        approve()
        precondition(board.incomingCaller(paid.id)?.mark == caller.mark)
        approve()
        try await Task.sleep(for:.milliseconds(100))
        precondition(calls == [nativeMember.id,apiMember.id,nativeMember.id] && board.conversations.isEmpty)
        calls = []
        board.chatBinding(caller.id)!.wrappedValue.draft = "Ask again"
        board.askAgent(caller.id,harnesses:harnesses)
        try await Task.sleep(for:.milliseconds(80))
        let revoked = board.conversations[caller.id]!.approve!
        board.removeWire(board.wires[0])
        revoked()
        try await Task.sleep(for:.milliseconds(80))
        precondition(calls == [nativeMember.id] && board.conversations.isEmpty)
        let worker = board.draft(agent: "worker")
        precondition(board.binding(worker)!.wrappedValue.ask("Lookup"))
        precondition(board.setWire(from: TaskDesk.tasksPortID, to: paid.id, both: false))
        var cancelled = false
        let requestPeer = board.routeWorker(worker, request: paid.id + " Search", harnesses: harnesses) { result in
            if case .failure(.interrupted) = result { cancelled = true }
        }
        precondition(requestPeer != nil && board.conversations[worker]?.pendingCost != nil)
        let staleGroup = board.conversations[worker]!.approve!
        board.removeWire(board.wires[0])
        staleGroup()
        try await Task.sleep(for:.milliseconds(80))
        precondition(cancelled && calls == [nativeMember.id] && board.conversations.isEmpty)
        print("Peer API passed: explicit consent, no duplicate call, revoked direct and group links")
        let assigned = TaskDesk()
        assigned.runs.folder = folder
        assigned.openWorkflow(folder.appendingPathComponent("worker-board.json"))
        assigned.managesWorktrees = false
        assigned.writer = "busy"
        assigned.saveNode(caller)
        store.set("claude", forKey: "defaults.task.harness")
        store.set(request.model, forKey: "defaults.task.model")
        var apiCalls = 0
        assigned.support.runMember = { member, prompt, finish in
            if member.paid { apiCalls += 1 }
            else {
                let turn = assigned.conversations[caller.id]!
                precondition(!prompt.contains("@create-support:"))
                finish(.success(turn.createPrefix + #"Build | {"task":"Edit the project","sources":["current"]}"#))
            }
            return {}
        }
        func requestApproval() async throws -> () -> Void {
            assigned.chatBinding(caller.id)!.wrappedValue.draft = "Start"
            assigned.askAgent(caller.id, harnesses: harnesses)
            try await Task.sleep(for: .milliseconds(80))
            let turn = assigned.conversations[caller.id]!
            precondition(turn.pendingCost != nil && assigned.tasks.isEmpty && apiCalls == 0)
            return turn.approve!
        }
        let staleApproval = try await requestApproval()
        assigned.stopAgent(caller.id)
        staleApproval()
        let changed = try await requestApproval()
        store.set(subscription.model, forKey: "defaults.task.model")
        changed()
        precondition(assigned.tasks.isEmpty && assigned.conversations.isEmpty)
        store.set(request.model, forKey: "defaults.task.model")
        let allow = try await requestApproval()
        allow()
        allow()
        precondition(assigned.tasks.count == 1 && apiCalls == 0)
        assigned.stopChat(assigned.tasks[0].id)
        assigned.writer = nil
        let target = assigned.tasks[0].id
        assigned.tasks[0].chat[0].answer = "Ready"
        precondition(assigned.setWire(from: caller.id, to: target, both: false))
        let log = folder.appendingPathComponent("revisions")
        assigned.support.runMember = { member, prompt, finish in
            precondition(!member.paid)
            let turn = assigned.conversations[caller.id]!
            precondition(prompt.contains(turn.followupPrefix))
            finish(.success(turn.followupPrefix + target + #" {"task":"approved revision","sources":["current"]}"#))
            return {}
        }
        func requestFollowup() async throws -> WorkerFollowup {
            assigned.chatBinding(caller.id)!.wrappedValue.draft = "Continue"
            assigned.askAgent(caller.id, harnesses: harnesses)
            try await Task.sleep(for: .milliseconds(80))
            let item = assigned.followupConsent!
            precondition(assigned.followupCost(item).contains(request.model))
            precondition(assigned.tasks[0].chat.count == 1 && !FileManager.default.fileExists(atPath: log.path))
            return item
        }
        let denied = try await requestFollowup()
        assigned.failFollowup(denied, "API request cancelled.")
        assigned.approveFollowup(denied)
        let stale = try await requestFollowup()
        store.set(subscription.model, forKey: "defaults.task.model")
        assigned.approveFollowup(stale)
        precondition(assigned.followups.isEmpty && assigned.tasks[0].chat.count == 1)
        store.set(request.model, forKey: "defaults.task.model")
        let stopped = try await requestFollowup()
        assigned.writer = "busy"
        assigned.approveFollowup(stopped)
        precondition(assigned.followupConsent == nil && assigned.tasks[0].chat.count == 1)
        assigned.stopChat(target)
        assigned.writer = nil
        assigned.approveFollowup(stopped)
        precondition(assigned.followups.isEmpty && assigned.tasks[0].chat.count == 1)
        let permitted = try await requestFollowup()
        assigned.approveFollowup(permitted)
        assigned.approveFollowup(permitted)
        for _ in 0..<120 where assigned.tasks[0].answering { try await Task.sleep(for: .milliseconds(25)) }
        let sent = try String(contentsOf: log, encoding: .utf8)
        precondition(sent == "sent\n" && assigned.tasks[0].chat.count == 2 && assigned.followupConsent == nil)
        precondition(assigned.tasks[0].chat.last?.answer == "revised")
        print("Follow-up API passed: separate approval, decline, stale model, exactly one fake call")
        assigned.closeWorkers()
        store.removeObject(forKey: "defaults.task.harness")
        store.removeObject(forKey: "defaults.task.model")
        print("Worker API passed: approval, cancellation, model change and duplicate approval")
        let parallel = try ClaudeReview(choice: harnesses.fit(subscription), harnesses: harnesses)
        precondition(!parallel.usesAPI && launch.usesAPI && parallel.model == "opus")
        precondition(parallel.environment(config: folder)["ANTHROPIC_AUTH_TOKEN"] == nil)
        for (id, model) in [("native", subscription.model), ("paid", request.model)] {
            store.set("claude", forKey: "task." + id + ".harness")
            store.set(model, forKey: "task." + id + ".model")
        }
        precondition(TaskDesk.workerChoice("paid", harnesses, store)?.usesAPI == true)
        precondition(TaskDesk.workerChoice("native", harnesses, store)?.usesAPI == false)
        precondition(launch.arguments.contains("anthropic/claude-fable-5.2") && launch.arguments.contains("medium"))
        precondition(launch.arguments.contains("Read,Glob,Grep") && !launch.arguments.contains("test-value"))
        let editing = try ClaudeReview(choice: request, harnesses: harnesses, writable: true)
        precondition(editing.arguments.contains("Read,Glob,Grep,Edit,Write") && editing.arguments.contains("Read,Glob,Grep,Edit(./**),Write(./**)"))
        precondition(!launch.arguments.joined().contains("Edit"))
        let run = OrchestratorRun()
        let journal = folder.appendingPathComponent("journal")
        _ = run.open(journal)
        var result = ""
        run.send("one independent review", files: [], choice: request, folder: folder, review: launch) { result = $0 }
        let deadline = Date().addingTimeInterval(6)
        while run.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        precondition(result == "reviewed", result)
        let left = try FileManager.default.contentsOfDirectory(atPath: journal.path)
        precondition(left.isEmpty)
        result = ""
        run.send("owner prompt", files: [], choice: request, folder: folder,
                 review: launch, system: "tool schema") { result = $0 }
        let promptDeadline = Date().addingTimeInterval(6)
        while run.busy && Date() < promptDeadline { try await Task.sleep(for: .milliseconds(25)) }
        precondition(result == "reviewed" && run.succeeded)
        var plan = WorkerPlan()
        run.onPlan = { plan.receive($0) }
        run.send("stream worker plan", files: [], choice: request, folder: folder, review: editing) { result = $0 }
        let streamDeadline = Date().addingTimeInterval(6)
        while run.busy && Date() < streamDeadline { try await Task.sleep(for: .milliseconds(25)) }
        precondition(plan.steps.map(\.status) == [.done,.active] && !plan.editedBeforePlan)
        precondition(result == "finished" && run.succeeded)
        // The same worker also accepts legacy non-streaming JSON.
        // A paid sender resumes after the lookup, including on an existing task.
        let peers = TaskDesk(tasks: [])
        peers.runs.folder = folder
        peers.explorer.board = peers
        peers.explorer.catalog = harnesses
        var finder = NodeTemplate.explorer.make(peers,member:nativeMember)
        finder.tools = []
        peers.saveNode(finder)
        var sends = 0
        peers.support.runMember = { member, prompt, finish in
            precondition(member == nativeMember && prompt.contains("Find tests"))
            sends += 1
            finish(.success("local evidence"))
            return {}
        }
        let id = peers.draft(agent: "worker")
        precondition(peers.binding(id)!.wrappedValue.ask("lookup from API"))
        precondition(peers.setWire(from: id, to: finder.id, both: false))
        run.askWithExplorer("lookup from API", files: [], choice: request, folder: folder,
                            review: editing, explorer: peers.explorer, caller: id) { result = $0 }
        let end = Date().addingTimeInterval(8)
        while run.busy && Date() < end { try await Task.sleep(for:.milliseconds(25)) }
        let callsFile = try String(contentsOf:folder.appendingPathComponent("calls"), encoding:.utf8)
        let roots = callsFile.split(separator:"\n").map { URL(fileURLWithPath:String($0)).resolvingSymlinksInPath().path }
        precondition(roots == Array(repeating:folder.resolvingSymlinksInPath().path,count:2))
        precondition(sends == 1 && run.succeeded && result == "reviewed" && peers.conversations.isEmpty)
        caller.member = apiMember
        caller.message = "Look up test coverage"
        peers.saveNode(caller)
        precondition(peers.setWire(from: caller.id, to: finder.id, both: false))
        calls = []
        peers.support.runMember = { member, prompt, finish in
            calls.append(member.id)
            if calls.count == 1 { finish(.success(peers.conversations[caller.id]!.sendPrefix + finder.id + " Find tests")) }
            else if calls.count == 2 { finish(.success("local evidence")) }
            else {
                precondition(prompt.contains("local evidence") && !prompt.contains(peers.conversations[caller.id]!.sendPrefix))
                finish(.success("Completed"))
            }
            return {}
        }
        peers.askAgent(caller.id,harnesses:harnesses)
        while peers.conversations[caller.id] != nil && Date() < end { try await Task.sleep(for:.milliseconds(15)) }
        precondition(calls == [apiMember.id,nativeMember.id,apiMember.id] && peers.agent(caller.id)?.conversation?.last?.answer == "Completed")
        print("API continuation passed: task and orchestrator resume once after Explorer")
        balance = 0
        await router.refresh()
        precondition(router.problem == .empty && harnesses.fit(chosen).model.isEmpty)
        precondition((try? router.credential()) == nil)
        precondition(TaskDesk.workerChoice("paid", harnesses, store) == nil)
        precondition(!apiMember.available(harnesses) && nativeMember.available(harnesses))
        try router.subscription()
        precondition(!router.active && harnesses.fit(chosen).model == "opus" && router.hasKey)
        let native = try ClaudeReview(choice: harnesses.fit(chosen), harnesses: harnesses)
        precondition(native.environment(config: folder)["ANTHROPIC_AUTH_TOKEN"] == nil)
        balance = 10
        await router.refresh(forAgent: true)
        let explicit = try ClaudeReview(choice: harnesses.fit(request), harnesses: harnesses)
        precondition(!router.active && explicit.usesAPI && harnesses.fit(subscription) == subscription)
        precondition(nativeMember.available(harnesses) && apiMember.available(harnesses))
        let missing = HarnessChoice(harness: .claude, model: "anthropic/claude-missing")
        precondition((try? ClaudeReview(choice: harnesses.fit(missing), harnesses: harnesses)) == nil)
        try router.subscription(removeKey: true)
        precondition((try? ClaudeReview(choice: harnesses.fit(request), harnesses: harnesses)) == nil)
        precondition(TaskDesk.workerChoice("paid", harnesses, store) == nil)
        precondition(!router.hasKey && saved == nil)
        print("OpenRouter passed: funds, cap, expiry, replacement, routing, isolated read-only process, cleanup")
    }
}
