import SwiftUI

@main
struct TaskCardTests {
    static func main() {
        BoardRouteTests.run()
        typealias Change = BoardTask.Change

        // The change line names its source: a pull request once there is one, a plain diff before.
        precondition(Change(pullRequest: 142, added: 214, removed: 38, files: 6).source == "PR 142")
        precondition(Change(pullRequest: nil, added: 3, removed: 0, files: 1).source == "Diff")
        precondition(Change(pullRequest: nil, added: 3, removed: 0, files: 1).fileCount == "1 file")
        precondition(Change(pullRequest: nil, added: 0, removed: 0, files: 0).fileCount == "0 files")
        // A broken count from a tool never shows as a negative number.
        let broken = Change(pullRequest: nil, added: -5, removed: -1, files: -2)
        precondition(broken.fileCount == "0 files" && broken.spoken == "Diff, 0 added, 0 removed, 0 files")
        precondition(Change(pullRequest: 7, added: 12000, removed: 1, files: 301).spoken == "PR 7, 12000 added, 1 removed, 301 files")

        // Two tasks may share a title; the hidden id keeps them apart.
        let first = BoardTask(id: "a", title: "Fix login", activity: "", agent: "Fable 5.2", phase: .working)
        let twin = BoardTask(id: "b", title: "Fix login", activity: "", agent: "Fable 5.2", phase: .working)
        precondition(first != twin && first.id != twin.id)
        precondition(Set(TaskSamples.samples.map(\.id)).count == TaskSamples.samples.count, "Sample ids must be unique")

        // Chat: a reply becomes a new request without an answer; blank text is not a request.
        var asked = TaskSamples.samples[0]
        let before = asked.chat.count
        precondition(!asked.ask("") && !asked.ask("  \n\t ") && asked.chat.count == before, "Blank text must not be sent")
        precondition(asked.ask("  Ship it \n") && asked.chat.last == .init(request: "Ship it", answer: nil), "A reply is trimmed and waits for an answer")
        // An unsent reply is remembered and marked; sending it clears both. Spaces alone are not a draft.
        asked.draft = "   "
        precondition(!asked.hasDraft)
        asked.draft = "half a thought"
        precondition(asked.hasDraft && !asked.ask(" ") && asked.draft == "half a thought", "A failed send keeps the draft")
        precondition(asked.ask(asked.draft) && asked.draft.isEmpty && !asked.hasDraft && asked.chat.last?.request == "half a thought")
        asked.chat.removeLast()
        // Closing the chat keeps the draft; opening another task's chat does not touch it.
        let desk = TaskDesk(tasks: TaskSamples.samples)
        // The orchestrator has a conversation of its own, opened by the same window.
        let orch = TaskDesk(tasks: TaskSamples.samples)
        precondition(orch.orchestrator.solo && orch.binding(TaskDesk.orchestratorID)?.wrappedValue.id == TaskDesk.orchestratorID && orch.binding("no such task") == nil && orch.binding(nil) == nil)
        orch.binding(TaskDesk.orchestratorID)?.wrappedValue.draft = "half a thought"
        precondition(orch.orchestrator.hasDraft && orch.tasks.allSatisfy { !$0.solo })
        if let first = orch.tasks.first {
            orch.binding(first.id)?.wrappedValue.draft = "for the task"
            precondition(orch.tasks[0].draft == "for the task" && orch.orchestrator.draft == "half a thought")
        }
        // A task made by hand is not on the board until its first request is sent.
        let count = orch.tasks.count
        let made = orch.draft(agent: "Codex · GPT-6.3-Astra")
        precondition(orch.tasks.count == count && orch.pending?.id == made && orch.draft(agent: "other") == made, "One task is written at a time; the slot reopens it")
        precondition(orch.binding(made)?.wrappedValue.title == "" && orch.binding(made)?.wrappedValue.agent == "Codex · GPT-6.3-Astra")
        let writing = orch.binding(made)!
        writing.wrappedValue.draft = "not sent"
        precondition(orch.tasks.count == count && orch.pending?.draft == "not sent" && orch.pending?.hasDraft == true, "Typing alone makes no card")
        precondition(orch.pending?.shownTitle == "New task")
        writing.wrappedValue.ask("   ")
        precondition(orch.tasks.count == count, "A blank request makes no card")
        writing.wrappedValue.ask("Build the thing")
        precondition(orch.tasks.count == count + 1 && orch.pending == nil && orch.tasks.last?.id == made && orch.tasks.last?.chat.first?.request == "Build the thing")
        precondition(orch.tasks.last?.shownTitle == "Build the thing" && BoardTask(id: "t", title: "Named", activity: "", agent: "", phase: .working).shownTitle == "Named", "An untitled task is headed by what was asked first")
        writing.wrappedValue.chat[0].answer = "On it"
        precondition(orch.tasks.last?.chat.first?.answer == "On it" && writing.wrappedValue.id == made, "The same window goes on with the task it made")
        precondition(orch.draft(agent: "") != made && orch.tasks.count == count + 1, "The slot then writes the next one")
        // Reading git's diff: files, their status, line numbers, and the changed part of a line.
        let patch = "diff --git a/Sources/App.swift b/Sources/App.swift\nindex 1..2 100644\n--- a/Sources/App.swift\n+++ b/Sources/App.swift\n@@ -10,4 +10,5 @@ struct App {\n     let a = 1\n-    let name = \"old value\"\n+    let name = \"new value\"\n+    let more = true\n \n     let z = 9\ndiff --git a/New.md b/New.md\nnew file mode 100644\n--- /dev/null\n+++ b/New.md\n@@ -0,0 +1,2 @@\n+# Title\n+text\ndiff --git a/old name.txt b/docs/new name.txt\nsimilarity index 90%\nrename from old name.txt\nrename to docs/new name.txt\ndiff --git a/Gone.swift b/Gone.swift\ndeleted file mode 100644\n--- a/Gone.swift\n+++ /dev/null\n@@ -1 +0,0 @@\n-bye\ndiff --git a/pic.png b/pic.png\nBinary files a/pic.png and b/pic.png differ\n"
        let read = GitDiff.parse(patch)
        precondition(read.map(\.path) == ["Sources/App.swift", "New.md", "docs/new name.txt", "Gone.swift", "pic.png"] && read.map(\.status) == [.modified, .added, .renamed, .deleted, .modified])
        precondition(read[0].added == 2 && read[0].removed == 1 && read[0].folder == "Sources" && read[0].name == "App.swift" && read[1].folder == "" && read[4].binary && read[2].lines.isEmpty)
        let appLines = read[0].lines
        precondition(appLines[0].kind == .hunk && appLines[0].text == "struct App {" && appLines[1].old == 10 && appLines[1].new == 10 && appLines[2].kind == .removed && appLines[2].old == 11 && appLines[3].kind == .added && appLines[3].new == 11 && appLines[4].new == 12 && appLines[5].kind == .context && appLines[5].text == "" && appLines[6].old == 13 && appLines[6].new == 14, "Line numbers follow both files")
        precondition(appLines[2].changed == nil && appLines[3].changed == nil, "One line replaced by two is not a pair")
        let pair = GitDiff.parse("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-    let name = \"old value\"\n+    let name = \"new value\"\n")[0].lines
        precondition(pair[1].changed == 16..<19 && pair[2].changed == 16..<19, "Only the word that changed is marked")
        precondition(GitDiff.changed("abc", "xyz").0 == nil && GitDiff.changed("same line", "same line").0 == nil && GitDiff.changed("let a = 1", "let a = 1 + 2").0 == nil && GitDiff.changed("let a = 1", "let a = 1 + 2").1 == 9..<13)
        precondition(GitDiff.parse("").isEmpty && GitDiff.parse("not a diff\nat all").isEmpty)
        // Links: both spellings of a remote, never a name or password, nothing from a broken one.
        precondition(GitDiff.web(remote: "https://github.com/owner/name.git\n")?.absoluteString == "https://github.com/owner/name" && GitDiff.web(remote: "git@github.com:owner/name.git")?.absoluteString == "https://github.com/owner/name" && GitDiff.web(remote: "ssh://git@github.com/owner/name")?.absoluteString == "https://github.com/owner/name")
        precondition(GitDiff.web(remote: "https://user:secret@github.com/owner/name.git")?.absoluteString == "https://github.com/owner/name" && GitDiff.web(remote: "") == nil && GitDiff.web(remote: "/local/path") == nil && GitDiff.web(remote: "https://github.com") == nil)
        precondition(GitDiff.pullRequest(142, remote: "git@github.com:owner/name.git")?.absoluteString == "https://github.com/owner/name/pull/142" && GitDiff.pullRequest(0, remote: "git@github.com:owner/name.git") == nil)
        precondition(GitDiff.pullRequest(7, remote: "git@gitlab.com:group/sub/name.git")?.absoluteString == "https://gitlab.com/group/sub/name/-/merge_requests/7" && GitDiff.pullRequest(7, remote: "https://gitlab.company.io/team/name.git")?.absoluteString == "https://gitlab.company.io/team/name/-/merge_requests/7", "GitLab keeps merge requests at its own address")
        // A real repository: a change, a new file, and a folder that is not one.
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("whycode-diff-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        precondition(GitDiff.load(repo).problem == "This folder is not a git repository." && GitDiff.load(nil).problem != nil)
        _ = GitDiff.git(["init", "-q", "-b", "main"], in: repo)
        try! "one\ntwo\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = GitDiff.git(["add", "."], in: repo); _ = GitDiff.git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "first"], in: repo)
        precondition(GitDiff.load(repo).problem == "Nothing has changed since the last commit." && GitDiff.load(repo).branch == "main")
        _ = GitDiff.git(["checkout", "-q", "-b", "feature"], in: repo)
        try! "one\nTWO\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try! "fresh\n".write(to: repo.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let real = GitDiff.load(repo)
        precondition(real.problem == nil && real.branch == "feature" && real.base == "main" && real.files.map(\.path) == ["a.txt", "new.txt"] && real.files[0].added == 1 && real.files[0].removed == 1 && real.files[1].status == .added && real.files[1].lines.map(\.text) == ["fresh"], "Uncommitted work and new files are changes too")
        try? FileManager.default.removeItem(at: repo)
        let shown = TaskDesk(tasks: TaskSamples.samples)
        shown.showChanges("task-170"); precondition(shown.changes == "task-170")
        shown.showChanges(nil); precondition(shown.changes == nil)

        // Signals from the orchestrator, as lines of its answer.
        let said = TaskSignal.parse("I made two tasks.\n\n@task new: Fix login | Find why the cookie is dropped\n- `@task NEW: Write notes`\n\n\n@task 2: Waiting for review\nDone.\n@task soon: not a signal\n@task 0: nothing\n@task new:   ")
        precondition(said.signals == [.create(title: "Fix login", request: "Find why the cookie is dropped"), .create(title: "Write notes", request: ""), .update(number: 2, activity: "Waiting for review")])
        precondition(said.text == "I made two tasks.\n\nDone.\n@task soon: not a signal\n@task 0: nothing\n@task new:", "Signal lines leave the text; what only looks like one stays")
        precondition(TaskSignal.parse("").signals.isEmpty && TaskSignal.parse("plain answer").text == "plain answer" && TaskSignal.parse("@task new: A | b | c").signals == [.create(title: "A", request: "b | c")])
        precondition(TaskSignal.brief(titles: []).contains("(none yet)") && TaskSignal.brief(titles: ["One", "Two"]).contains("1. One\n2. Two"))
        // On the board: the light goes first, then a new task lands in the slot, or an old one is touched.
        let wired = TaskDesk(tasks: TaskSamples.samples)
        var waits: [(TimeInterval, () -> Void)] = []
        wired.later = { delay, work in waits.append((delay, work)) }
        func runWaits() { while !waits.isEmpty { waits.removeFirst().1() } }
        let had = wired.tasks.count
        wired.deliver(.create(title: "Fix login", request: "Find the cookie"), agent: "Codex · Astra")
        precondition(wired.traffic.trips.last?.route == .assignment(had))
        precondition(wired.pulses == 1 && wired.tasks.count == had && wired.arriving == nil, "Nothing lands before the light has crossed")
        waits.removeFirst().1()
        precondition(wired.tasks.count == had + 1 && wired.arriving == wired.tasks.last?.id && wired.tasks.last?.title == "F" && wired.tasks.last?.activity == "", "The card burns in with its first letter; the rest is still to be written")
        runWaits()
        precondition(wired.arriving == nil && wired.tasks.last?.title == "Fix login" && wired.tasks.last?.activity == "Find the cookie" && wired.tasks.last?.chat.first?.request == "Find the cookie" && wired.tasks.last?.agent == "Codex · Astra", "Written out to the last letter")
        precondition(wired.glowing == nil)
        wired.deliver(.update(number: 1, activity: "In review"))
        runWaits()
        precondition(wired.traffic.trips.last?.route == .assignment(0))
        precondition(wired.pulses == 2 && wired.tasks[0].activity == "In review" && wired.tasks.count == had + 1)
        wired.deliver(.update(number: 99, activity: "x")); wired.deliver(.update(number: 0, activity: "x")); wired.deliver(.create(title: "No request", request: ""))
        runWaits()
        precondition(wired.tasks.count == had + 2 && wired.tasks.last?.chat.isEmpty == true && wired.tasks.last?.title == "No request" && wired.tasks.last?.activity == "Created by the orchestrator" && wired.tasks.allSatisfy { $0.activity != "x" }, "A number that names no task changes nothing")
        // A task deleted while its words are still being written stops the writing; a one-letter and an odd-length one end whole.
        wired.deliver(.create(title: "X", request: "abc")); runWaits()
        precondition(wired.tasks.last?.title == "X" && wired.tasks.last?.activity == "abc")
        wired.deliver(.create(title: "Gone soon", request: "never written")); waits.removeFirst().1()
        wired.tasks.removeLast(); runWaits()
        precondition(wired.tasks.last?.title == "X" && wired.arriving == nil)
        // The burning edge starts wholly off one side of the card and ends wholly off the other.
        let cardSize = TaskDesk.card
        precondition(stride(from: CGFloat(0), through: cardSize.height, by: 7).allSatisfy { BurnFront.x(at: $0, in: cardSize, progress: 0) < 0 && BurnFront.x(at: $0, in: cardSize, progress: 1) > cardSize.width })
        precondition(BurnFront(progress: 0.5, part: .behind).path(in: CGRect(origin: .zero, size: cardSize)).contains(CGPoint(x: 5, y: 150)) && BurnFront(progress: 0.5, part: .ahead).path(in: CGRect(origin: .zero, size: cardSize)).contains(CGPoint(x: 330, y: 150)) && !BurnFront(progress: 0.5, part: .ahead).path(in: CGRect(origin: .zero, size: cardSize)).contains(CGPoint(x: 5, y: 150)))
        // The link leaves by the facing sides, or by top and bottom when one block is over the other.
        let left = CGRect(x: 0, y: 0, width: 100, height: 100)
        precondition(BoardLink.ends(from: left, to: CGRect(x: 200, y: 50, width: 100, height: 100)).start == CGPoint(x: 100, y: 50) && BoardLink.ends(from: left, to: CGRect(x: 200, y: 50, width: 100, height: 100)).end == CGPoint(x: 200, y: 100))
        precondition(BoardLink.ends(from: left, to: CGRect(x: -300, y: 0, width: 100, height: 100)).start == CGPoint(x: 0, y: 50) && BoardLink.ends(from: left, to: CGRect(x: 20, y: 300, width: 100, height: 100)).start == CGPoint(x: 50, y: 100) && BoardLink.ends(from: left, to: CGRect(x: 20, y: -300, width: 100, height: 100)).end == CGPoint(x: 70, y: -200) && !BoardLink.ends(from: left, to: left).across)
        let route = BoardRoute(start: CGPoint(x: 100, y: 50), end: CGPoint(x: 280, y: 130), across: true, obstacles: [])!
        precondition(route.point(-1) == route.start && route.point(2) == route.end)
        precondition(route.point(0.5) == CGPoint(x: 190, y: 90))
        let cluster = BoardLink.cluster(left, port: route.start)
        precondition(cluster.count == 12 && cluster.allSatisfy { left.contains($0) })
        let traffic = BoardTraffic(), cookie = UUID()
        traffic.send(.lookup("task"), id: cookie)
        let outbound = traffic.trips[0]
        precondition(outbound.end == nil && outbound.leg(at: outbound.arrival + 1).progress == 1)
        traffic.reply(cookie)
        let back = traffic.trips[0]
        precondition(back.replied! > back.arrival && !back.leg(at: back.arrival).returning)
        precondition(back.leg(at: back.replied!).returning && back.leg(at: back.replied!).progress == 0)
        precondition(back.leg(at: back.end! + 1).progress == 1)
        traffic.cancel(cookie)
        traffic.reply(cookie)
        precondition(traffic.trips.isEmpty)
        // Cards keep their size; three stand in a row and the block grows by rows.
        precondition(TaskDesk.rows(cells: 0) == 1 && TaskDesk.rows(cells: 3) == 1 && TaskDesk.rows(cells: 4) == 2 && TaskDesk.rows(cells: 7) == 3)
        precondition(TaskDesk.block(tasks: 0) == CGSize(width: 370, height: 360) && TaskDesk.block(tasks: 1) == CGSize(width: 720, height: 360) && TaskDesk.block(tasks: 2) == CGSize(width: 1070, height: 360) && TaskDesk.block(tasks: 3) == CGSize(width: 1070, height: 670) && TaskDesk.block(tasks: -4) == CGSize(width: 370, height: 360))
        orch.toggleChat(TaskDesk.orchestratorID)
        precondition(orch.chat == TaskDesk.orchestratorID)
        orch.closeChat()
        precondition(orch.chat == nil && orch.orchestrator.draft == "half a thought", "Closing keeps what was typed")
        desk.toggleChat("task-170")
        desk.tasks[0].draft = "not sent yet"
        desk.closeChat()
        precondition(desk.chat == nil && desk.tasks[0].draft == "not sent yet" && desk.tasks[0].hasDraft)
        desk.closeChat()
        desk.toggleChat("task-171")
        precondition(desk.chat == "task-171" && desk.tasks[0].draft == "not sent yet" && !desk.tasks[1].hasDraft)
        desk.toggleChat("task-171")
        precondition(desk.chat == nil)
        precondition(NSImage(systemSymbolName: "scribble", accessibilityDescription: nil) != nil, "Missing the unsent mark")
        var silent = first
        precondition(silent.marks.isEmpty, "An empty chat has no marks")
        // The rail is the chat's scroll mark. At rest one exchange fills the view and has the long line.
        typealias Chat = TaskChat
        func box(_ y: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 400, height: height) }
        func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.0001 } }
        precondition(Chat.shares(frames: [box(-120, 60), box(-60, 60), box(0, 300)], viewport: 300, resting: 2) == [0, 0, 1])
        // Scrolling up, the earlier exchange comes into view right above: its line grows as the latest one's shrinks.
        let peek = Chat.shares(frames: [box(-30, 60), box(30, 60), box(90, 300)], viewport: 300, resting: 2)
        precondition(near(peek, [pow(30.0 / 210, 2), pow(60.0 / 210, 2), 1]), "A neighbor that peeks in stays short: \(peek)")
        let handover = Chat.shares(frames: [box(-100, 200), box(100, 300)], viewport: 300, resting: 1)
        precondition(near(handover, [0.25, 1]))
        let even = Chat.shares(frames: [box(-50, 200), box(150, 300)], viewport: 300, resting: 1)
        precondition(near(even, [1, 1]), "At the handover both lines are equal")
        let past = Chat.shares(frames: [box(0, 200), box(200, 300)], viewport: 300, resting: 0)
        precondition(near(past, [1, 0.25]))
        // Inside one long explanation the line stays full the whole way through.
        precondition(Chat.shares(frames: [box(-400, 1200)], viewport: 300, resting: 0) == [1])
        for share in peek + handover + past { precondition(share >= 0 && share <= 1) }
        // Not yet measured, or measured as garbage: the exchange the view rests on has the long line.
        precondition(Chat.shares(frames: [nil, nil, nil], viewport: 300, resting: 1) == [0, 1, 0])
        precondition(Chat.shares(frames: [nil, nil], viewport: 0, resting: nil) == [0, 1])
        precondition(Chat.shares(frames: [box(0, 300), .null, CGRect(x: 0, y: CGFloat.nan, width: 1, height: 1)], viewport: CGFloat.nan, resting: 9) == [0, 0, 0])
        precondition(Chat.shares(frames: [], viewport: 300, resting: nil).isEmpty)
        // A long conversation keeps the rail short: only the latest 24 requests get a mark.
        for index in 0..<100 { silent.ask("Request \(index)") }
        precondition(silent.marks == 76..<100 && asked.marks == 0..<(before + 1))
        // A very long reply is kept whole; the view shortens it, the data does not.
        let long = String(repeating: "word ", count: 4000)
        precondition(silent.ask(long) && silent.chat.last!.request.count == 4000 * 5 - 1)

        // The chat window is centered and never larger than the board; a board too small shows none.
        typealias Layer = TaskChatLayer
        precondition(Layer.frame(in: CGSize(width: 1200, height: 800)) == CGRect(x: 280, y: 140, width: 640, height: 520))
        precondition(Layer.frame(in: CGSize(width: 500, height: 300)) == CGRect(x: 24, y: 24, width: 452, height: 252))
        for small in [CGSize.zero, CGSize(width: 30, height: 30), CGSize(width: -5, height: 400), CGSize(width: CGFloat.infinity, height: 400), CGSize(width: CGFloat.nan, height: 400)] {
            let frame = Layer.frame(in: small)
            precondition(frame.width == 0 || frame.height == 0 || small.width == 30 && frame.isEmpty || frame == .zero, "No window on a board of \(small)")
        }
        // It grows from its card's outline to its own place, and without a known card it simply appears.
        let whole = CGRect(x: 200, y: 40, width: 640, height: 520), card = CGRect(x: 300, y: 96, width: 338, height: 300)
        precondition(Layer.Grow(from: card, whole: whole, progress: 0).visible == card)
        precondition(Layer.Grow(from: card, whole: whole, progress: 1).visible == whole)
        precondition(Layer.Grow(from: card, whole: whole, progress: 0.5).visible == CGRect(x: 250, y: 68, width: 489, height: 410))
        precondition(Layer.Grow(from: nil, whole: whole, progress: 0).visible == whole)
        precondition(Layer.Grow(from: .null, whole: whole, progress: 0.3).visible == whole)
        // A spring may dip below zero or pass one: the outline never turns inside out.
        let dip = Layer.Grow(from: card, whole: whole, progress: -0.2).visible, over = Layer.Grow(from: card, whole: whole, progress: 1.08).visible
        precondition(dip == card && over.width > whole.width && over.height > whole.height)

        // Markdown: an answer the way agents write them comes out as the right blocks, in order.
        typealias MD = MarkdownBlock
        let answer = """
        Found it. The cookie is **host-only**.

        ## What happens
        1. Sign-in runs on `example.com`
        2. Redirect goes to www
           and the browser sends nothing
        - top
          - nested
        - [x] done
        - [ ] todo

        ```swift
        let a = 1
        # not a heading
        - not a list
        ```
        | A | B |
        |---|:-:|
        | 1 | 2 |
        | 3 |
        > quoted
        > twice
        ---
        Last line
        continues
        """
        precondition(MD.parse(answer) == [
            .paragraph("Found it. The cookie is **host-only**."),
            .heading(level: 2, "What happens"),
            .item(depth: 0, marker: "1", done: nil, "Sign-in runs on `example.com`"),
            .item(depth: 0, marker: "2", done: nil, "Redirect goes to www and the browser sends nothing"),
            .item(depth: 0, marker: nil, done: nil, "top"),
            .item(depth: 1, marker: nil, done: nil, "nested"),
            .item(depth: 0, marker: nil, done: true, "done"),
            .item(depth: 0, marker: nil, done: false, "todo"),
            .code(language: "swift", "let a = 1\n# not a heading\n- not a list"),
            .table(header: ["A", "B"], rows: [["1", "2"], ["3", ""]]),
            .quote("quoted\ntwice"),
            .rule,
            .paragraph("Last line\ncontinues"),
        ], "Unexpected blocks: \(MD.parse(answer))")
        // An answer still arriving: the open code block shows what has come so far.
        precondition(MD.parse("Here:\n```bash\nmake te") == [.paragraph("Here:"), .code(language: "bash", "make te")])
        precondition(MD.parse("```") == [.code(language: nil, "")])
        // Things that only look like marks stay text.
        precondition(MD.parse("#hashtag") == [.paragraph("#hashtag")])
        precondition(MD.parse("1.5 times faster") == [.paragraph("1.5 times faster")])
        precondition(MD.parse("-") == [.paragraph("-")] && MD.parse("- ") == [.paragraph("-")])
        precondition(MD.parse("a | b") == [.paragraph("a | b")], "A pipe without a divider row is not a table")
        precondition(MD.parse("2024. That year") == [.item(depth: 0, marker: "2024", done: nil, "That year")])
        precondition(MD.parse("12345678901. no") == [.paragraph("12345678901. no")])
        // Empty and odd input gives nothing or plain text, never a crash.
        precondition(MD.parse("").isEmpty && MD.parse("\n\n  \n").isEmpty)
        precondition(MD.parse("a\r\nb\r\n\r\nc") == [.paragraph("a\nb"), .paragraph("c")])
        precondition(MD.parse("| A |\n|---|") == [.table(header: ["A"], rows: [])])
        precondition(MD.parse("\t\t\t\t\t\t- deep") == [.item(depth: 0, marker: nil, done: nil, "deep")], "Depth comes from the items above")
        // Found by rendering real agent answers: each of these used to lose or garble text.
        func items(_ text: String) -> [Int] { MD.parse(text).compactMap { if case .item(let depth, _, _, _) = $0 { depth } else { nil } } }
        precondition(items("1. a\n   - b\n     1. c\n        - d\n11. e\n    1) f") == [0, 1, 2, 3, 0, 1], "Nesting by 3, 4 or 5 spaces")
        precondition(items("- a\n  - b\n\ntext\n\n    - c") == [0, 1, 0], "A new list starts at the top")
        precondition(MD.parse("| Call | Verdict |\n|---|---|\n| `render(chunk: string | null)` | Avoid |\n| a \\| b | OR |")
            == [.table(header: ["Call", "Verdict"], rows: [["`render(chunk: string | null)`", "Avoid"], ["a | b", "OR"]])], "Pipes in code and escaped pipes stay in their cell")
        precondition(MD.parse("Choose `dark` | `light` surface\n---") == [.paragraph("Choose `dark` | `light` surface"), .rule], "A divider must have the header's columns")
        precondition(MD.parse("````markdown\n```swift\nlet a = 1\n```\n````\nafter") == [.code(language: "markdown", "```swift\nlet a = 1\n```"), .paragraph("after")], "A longer fence holds a shorter one")
        precondition(MD.parse("1. Step\n   ```zsh\n   make test\n     indented\n   ```") == [.item(depth: 0, marker: "1", done: nil, "Step"), .code(language: "zsh", "make test\n  indented")], "A fence inside a list item loses the item's indent")
        precondition(MD.parse("```swift\nlet a = 1\n") == [.code(language: "swift", "let a = 1")], "No blank line under code still arriving")
        precondition(MD.parse("```js title=\"a.js\"\nx\n```") == [.code(language: "js", "x")])
        precondition(MD.parse("`code` and ``` more") == [.paragraph("`code` and ``` more")])
        precondition(MD.parse("## Migrating from C#") == [.heading(level: 2, "Migrating from C#")] && MD.parse("## Title ##") == [.heading(level: 2, "Title")])
        precondition(MD.parse("<!-- agent note -->\n<details>\n<summary>Log</summary>\n\ntext\n</details>") == [.paragraph("**Log**"), .paragraph("text")], "HTML wrappers and comments are not shown")
        precondition(String(MarkdownText.inline("Opens<br>Closes <kbd>Esc</kbd> x<sup>1</sup> <!-- hidden -->").characters) == "Opens\nCloses Esc x1 ")
        precondition(String(MarkdownText.inline("a < b and x<y> stay").characters).contains("a < b"))
        let widths = MarkdownText.columns(["A", "Long"], [["1", String(repeating: "very long cell ", count: 20)], ["2"]])
        precondition(widths.count == 2 && widths[0] >= 28 && widths[0] < 60 && widths[1] == 220, "Columns fit their text, long cells wrap: \(widths)")
        precondition(MarkdownText.columns([], []).isEmpty)
        precondition(MarkdownText.alert("[!WARNING]\nDo not call it") == "**Warning**\nDo not call it" && MarkdownText.alert("[link] text") == "[link] text" && MarkdownText.alert("[!") == "[!")
        precondition(MD.parse("> - one\n> > deeper") == [.quote("- one\n> deeper")] && MD.parse("- one\n> deeper") == [.item(depth: 0, marker: nil, done: nil, "one"), .quote("deeper")])
        precondition(MD.parse(String(repeating: "word ", count: 20000)).count == 1)
        precondition(MD.parse(String(repeating: "- item\n", count: 3000)).count == 3000)
        // Inline marks: styled when well-formed, shown as typed when not.
        precondition(String(MarkdownText.inline("**bold** and `code`").characters) == "bold and code")
        precondition(String(MarkdownText.inline("**unclosed and `tick").characters).contains("unclosed"))
        precondition(String(MarkdownText.inline("[docs](https://example.com)").characters) == "docs")
        precondition(MarkdownText.inline("[docs](https://example.com)").runs.contains { $0.link != nil })
        precondition(String(MarkdownText.inline("").characters).isEmpty)
        // Copy puts exactly the code on the clipboard: no fence, no language line, line breaks kept.
        // A private clipboard, so the owner's own is not touched by the test.
        let board = NSPasteboard(name: NSPasteboard.Name("whycode.test.\(ProcessInfo.processInfo.processIdentifier)"))
        defer { board.releaseGlobally() }
        guard case .code(_, let fenced)? = MD.parse("Run:\n```bash\nsudo make install\n  echo \"done\"\n```").last else { fatalError("No code block") }
        precondition(MarkdownText.copy(fenced, to: board) && board.string(forType: .string) == "sudo make install\n  echo \"done\"")
        precondition(MarkdownText.copy("", to: board) && board.string(forType: .string) == "", "Copying an empty block replaces what was there")
        precondition(NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) != nil)
        precondition(MD.parse(TaskSamples.samples[0].chat.last!.answer!).count > 8, "The sample answer shows the formatting")

        // The grain's seed comes from the task's id: stable, and different between tasks.
        let seeds = Set(["task-170", "task-171", "task-172", "a", ""].map { BoardTask.seed(for: $0) })
        precondition(seeds.count == 5 && seeds.allSatisfy { $0 >= 0 && $0 < 1 }, "Every task gets its own seed")
        precondition(TaskSamples.samples[0].seed == TaskSamples.samples[0].seed && TaskSamples.samples[0].seed != TaskSamples.samples[1].seed)

        // Files on a message: real files only, each once, sent with the text or alone.
        let files = FileManager.default.temporaryDirectory.appendingPathComponent("whycode-files-\(getpid())")
        try! FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }
        let shot = files.appendingPathComponent("shot.png"), voice = files.appendingPathComponent("voice.m4a")
        try! Data([1, 2, 3]).write(to: shot)
        try! Data([4]).write(to: voice)
        var mail = TaskSamples.samples[1]
        precondition(mail.attach([shot, shot, files.appendingPathComponent("gone.png"), files, URL(string: "https://example.com/a.png")!]) == 1, "Only the real file, once")
        precondition(mail.attach([files.appendingPathComponent("./shot.png")]) == 0, "The same file by another spelling is not added twice")
        precondition(mail.attached.count == 1 && mail.hasDraft, "Files alone are an unsent message")
        precondition(!mail.ask("   ") == false && mail.chat.last?.files.count == 1 && mail.chat.last?.request == "", "Files can be sent without words")
        precondition(mail.attached.isEmpty && !mail.hasDraft)
        mail.attach([shot, voice])
        precondition(mail.ask("look") && mail.chat.last?.files.count == 2 && mail.chat.last?.request == "look")
        precondition(!mail.ask(" "), "Nothing typed and nothing attached is still not a request")
        var many = TaskSamples.samples[1]
        let lots = (0..<20).map { index -> URL in let file = files.appendingPathComponent("f\(index).txt"); try! Data().write(to: file); return file }
        precondition(many.attach(lots) == ChatFiles.limit && many.attach(lots) == 0)
        // A click plays a sound in place, opens a video in the player, previews anything else.
        precondition(ChatFiles.kind(voice) == .sound && ChatFiles.kind(URL(fileURLWithPath: "/a/clip.MOV")) == .video && ChatFiles.kind(shot) == .other && ChatFiles.kind(URL(fileURLWithPath: "/a/noext")) == .other)
        precondition(ChatFiles.kind(URL(fileURLWithPath: "/a/talk.mp3")) == .sound && ChatFiles.kind(URL(fileURLWithPath: "/a/doc.pdf")) == .other)
        // A file that is not a sound after all (4 bytes named .m4a) does not get stuck as playing.
        let sound = ChatSound()
        sound.toggle(voice)
        precondition(sound.playing == nil)
        // A real sound plays, pauses, goes on, and gives way to another.
        let tone = files.appendingPathComponent("tone.wav"), other = files.appendingPathComponent("other.wav")
        var wav = Data("RIFF".utf8)
        func le(_ value: UInt32, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) }) }
        let samples = Data(repeating: 0, count: 16_000)
        for part in [le(UInt32(36 + samples.count), 4), Data("WAVEfmt ".utf8), le(16, 4), le(1, 2), le(1, 2), le(8000, 4), le(16_000, 4), le(2, 2), le(16, 2), Data("data".utf8), le(UInt32(samples.count), 4), samples] as [Data] { wav.append(part) }
        try! wav.write(to: tone)
        try! wav.write(to: other)
        sound.toggle(tone)
        if sound.playing == tone {
            sound.toggle(tone)
            precondition(sound.playing == nil, "A click on the playing sound pauses it")
            sound.toggle(tone)
            sound.toggle(other)
            precondition(sound.playing == other, "Another sound takes over")
            sound.toggle(other)
        } else {
            print("note: no audio output here, playing was not exercised")
        }
        // Paste: copied files attach; a copied picture becomes a file; copied text is left to the field.
        let clip = NSPasteboard(name: NSPasteboard.Name("whycode.files.\(getpid())"))
        defer { clip.releaseGlobally() }
        clip.clearContents()
        clip.writeObjects([shot as NSURL, voice as NSURL])
        precondition(ChatFiles.pasted(from: clip, into: files).map(\.lastPathComponent) == ["shot.png", "voice.m4a"])
        clip.clearContents()
        clip.setString("just text", forType: .string)
        precondition(ChatFiles.pasted(from: clip, into: files).isEmpty)
        clip.clearContents()
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        clip.setData(picture.representation(using: .png, properties: [:]), forType: .png)
        let saved = ChatFiles.pasted(from: clip, into: files.appendingPathComponent("pasted"))
        precondition(saved.count == 1 && NSImage(contentsOf: saved[0]) != nil, "A pasted screenshot becomes a picture file")
        clip.clearContents()
        clip.setData(Data([0, 1, 2]), forType: .png)
        precondition(ChatFiles.pasted(from: clip, into: files).isEmpty, "Broken picture data attaches nothing")
        clip.clearContents()
        precondition(ChatFiles.pasted(from: clip, into: files).isEmpty)
        precondition(ChatFiles.file("https://example.com/a.png", in: files) == nil && ChatFiles.file("", in: files) == nil)
        precondition(ChatFiles.file("shots/a%20b.png", in: files)?.path == files.appendingPathComponent("shots/a b.png").path && ChatFiles.file("/tmp/a.png", in: nil)?.path == "/tmp/a.png" && ChatFiles.file("a.png", in: nil) == nil)

        for state in [WorkerMotion.question, .paused, .handoff] {
            precondition(state.action != nil && NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil) != nil)
        }
        for name in ["plus", "checkmark", "ellipsis"] {
            precondition(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "Missing symbol \(name)")
        }

        // The card keeps the light dim under its text and under its buttons at any moment.
        let size = CGSize(width: 340, height: 300)
        for phase in [TaskPhase.working, .reviewing, .needsYou] {
            for moment in stride(from: 0.0, to: 60, by: 2.5) {
                var field = GrainField(phase: phase, size: size, time: moment)
                field.calmHeight = 128
                field.calmBottom = 52
                for x in stride(from: 6.0, to: 340, by: 12) {
                    for y in [20.0, 60, 110, 262, 290] {
                        precondition(field.light(x: x, y: y, t: moment) <= 0.2001, "Light behind content, \(phase) at \(x),\(y)")
                    }
                }
            }
        }
        // Even with the pointer resting on the text or the buttons, the light there stays low.
        for target in [CGPoint(x: 120, y: 60), CGPoint(x: 80, y: 108), CGPoint(x: 290, y: 280)] {
            for moment in stride(from: 0.0, to: 30, by: 2.5) {
                var field = GrainField(phase: .working, size: size, time: moment)
                field.calmHeight = 128
                field.calmBottom = 52
                field.pointer = target
                field.pointerStrength = 1
                precondition(field.light(x: target.x, y: target.y, t: moment) <= 0.4, "The pointer must not flood the content at \(target)")
            }
        }
        // In the open band the pointer still pulls the light fully.
        var pulled = GrainField(phase: .working, size: size, time: 12)
        pulled.calmHeight = 128
        pulled.calmBottom = 52
        pulled.pointer = CGPoint(x: 170, y: 200)
        pulled.pointerStrength = 1
        precondition(pulled.light(x: 170, y: 200, t: 12) > 0.8, "The pointer pulls the light between the strips")

        // The board follows the system; a node's card is always the opposite of the board.
        precondition(CardSurface.node(on: .light) == .dark && CardSurface.node(on: .dark) == .light)
        precondition(Paper.mirrored(1) < 0.1 && Paper.mirrored(0.18) > 0.8 && Paper.mirrored(0.79) > Paper.mirrored(0.87), "White paper turns near black, ink turns pale, an edge stays stronger than a dot")
        for (look, paperWhite, inkWhite) in [(NSAppearance.Name.aqua, 1.0, 0.18), (.darkAqua, Paper.mirrored(1), Paper.mirrored(0.18))] {
            NSAppearance(named: look)!.performAsCurrentDrawingAppearance {
                let ground = Paper.color(1).usingColorSpace(.sRGB)!.redComponent, ink = Paper.color(0.18).usingColorSpace(.sRGB)!.redComponent
                precondition(abs(ground - paperWhite) < 0.02 && abs(ink - inkWhite) < 0.02, "The board's greys on \(look.rawValue)")
            }
        }
        precondition(BoardTask(id: "t", title: "", activity: "", agent: "", phase: .working).surface == nil, "A task has no ground of its own: the board gives it")

        // Every worker has one of a hundred patterns: the same for a task each time, and no two tasks share one.
        precondition(AgentMark.number(for: "task-a") == AgentMark.number(for: "task-a") && (1...100).contains(AgentMark.number(for: "task-a")))
        precondition(Set((0..<400).map { AgentMark.number(for: "task-\($0)") }).count > 90, "Ids spread over the whole set")
        let fallsOn = AgentMark.number(for: "task-a")
        precondition(AgentMark.free(for: "task-a", taken: []) == fallsOn && AgentMark.free(for: "task-a", taken: [fallsOn]) == fallsOn % 100 + 1)
        precondition(AgentMark.free(for: "task-a", taken: Set(1...100)) == 101, "A full board must not reuse a pattern")
        precondition(AgentMark.free(for: "x", taken: Set(1...99)) == 100)
        let colors = AgentMark.families
        precondition(colors.flatMap { $0 }.sorted() == Array(1...AgentMark.count))
        var selected = Set<Int>()
        for _ in colors {
            let mark = AgentMark.free(for: "same", taken: selected)
            precondition(colors.first { $0.contains(mark) }!.isDisjoint(with: selected))
            selected.insert(mark)
        }
        for number in 1...AgentMark.count {
            precondition(FileManager.default.fileExists(atPath: AgentMark.file(number).path), "Pattern \(number) is missing")
            precondition((AgentMark.image(number)?.size.width ?? 0) > 0, "Pattern \(number) cannot be drawn")
        }
        // These two icons share a palette. A recolored copy of 004 would make their headers identical.
        func header(_ mark: Int) -> Data {
            ImageRenderer(content: CardRosette(mark: mark)).nsImage!.tiffRepresentation!
        }
        precondition(header(4) != header(10))
        precondition(header(101) != header(100), "Keep the numbered overflow badge")
        precondition(AgentMark.file(0).lastPathComponent == "001.svg" && AgentMark.file(500).lastPathComponent == "100.svg")
        let markDesk = TaskDesk(tasks: TaskSamples.samples)
        let firstNew = markDesk.draft(agent: "A")
        precondition(markDesk.pending.map { !markDesk.tasks.map(\.shownMark).contains($0.shownMark) } == true && !firstNew.isEmpty, "A new task takes a pattern no task on the board has")
        precondition(Set(markDesk.tasks.map(\.shownMark)).count == markDesk.tasks.count, "The tasks on the board differ")

        // A draft opened while signals travel reserves its pattern until the first request.
        let crowded = TaskDesk(tasks: (1...98).map { number in
            BoardTask(id: "taken-\(number)", title: "", activity: "", agent: "", phase: .working, mark: number)
        })
        crowded.later = { delay, work in waits.append((delay, work)) }
        crowded.deliver(.create(title: "Last free", request: "Work"))
        crowded.deliver(.create(title: "Full", request: ""))
        let draftID = crowded.draft(agent: "A")
        let reserved = crowded.pending!.shownMark
        precondition([99, 100].contains(reserved))
        runWaits()
        precondition(crowded.tasks.count == 100 && crowded.pending?.id == draftID)
        let landed = crowded.tasks[98], overflow = crowded.tasks[99]
        precondition(Set([reserved, landed.mark]) == [99, 100], "The signal takes the only pattern left by the board and draft")
        precondition(overflow.shownMark == 101, "The draft counts toward all hundred patterns")
        crowded.binding(draftID)!.wrappedValue.ask("Send")
        precondition(crowded.pending == nil && crowded.tasks.last?.shownMark == reserved, "Sending keeps the draft's pattern")
        let overflowID = crowded.draft(agent: "B")
        precondition(crowded.task(overflowID)?.shownMark == 102, "A draft on a full board gets a distinct mark")

        // Paper and dark cards carry the same light; only the ink differs. Text always contrasts with its ground.
        var paper = GrainField(phase: .working, size: size, time: 12)
        paper.surface = .light
        let onDark = GrainField(phase: .working, size: size, time: 12).dots(), onPaper = paper.dots()
        precondition(onDark.map(\.light) == onPaper.map(\.light) && onDark.map(\.color) != onPaper.map(\.color))
        func luminance(_ color: Color) -> Double {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        }
        func blend(_ top: Color, over ground: Color) -> Color {
            let t = NSColor(top).usingColorSpace(.sRGB)!, g = NSColor(ground).usingColorSpace(.sRGB)!, a = t.alphaComponent
            return Color(red: t.redComponent * a + g.redComponent * (1 - a), green: t.greenComponent * a + g.greenComponent * (1 - a),
                         blue: t.blueComponent * a + g.blueComponent * (1 - a))
        }
        func contrast(_ a: Color, _ b: Color) -> Double {
            let x = luminance(a), y = luminance(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for surface in [CardSurface.dark, .light] {
            let ink = CardInk(surface: surface), plate = blend(ink.plate(), over: surface.ground)
            for (name, color) in [("title", ink.title), ("body", ink.body), ("quiet", ink.quiet), ("added", ink.added), ("removed", ink.removed)] {
                precondition(contrast(blend(color, over: surface.ground), surface.ground) >= 4.5, "\(name) on the \(surface) ground is too faint")
            }
            precondition(contrast(blend(ink.title, over: plate), plate) >= 7, "Plate text on \(surface) is too faint")
            precondition(contrast(blend(ink.quiet, over: plate), plate) >= 4.5, "Quiet plate mark on \(surface) is too faint")
            // A plate hides the brightest dot behind it: the label keeps its contrast even there.
            let brightest = surface == .dark ? Color.white : Color(red: 0.2, green: 0.25, blue: 0.6)
            let overDot = blend(ink.plate(), over: brightest)
            precondition(contrast(blend(ink.title, over: overDot), overDot) >= 4.5, "A dot shows through the \(surface) plate")
        }

        // Between the strips the grain still lives.
        var open = GrainField(phase: .working, size: size, time: 12)
        open.calmHeight = 128
        open.calmBottom = 52
        precondition(open.dots().contains { $0.light > 0.6 && $0.center.y > 150 && $0.center.y < 240 }, "The middle of the card must stay lit")
        // A card too short for both strips draws without failing.
        var short = GrainField(phase: .working, size: CGSize(width: 340, height: 90), time: 12)
        short.calmHeight = 128
        short.calmBottom = 52
        _ = short.dots()

        print("Task card passed: chat replies, drafts, rail and window, Markdown answers and copying code, files on a message, change line, hidden ids, buttons, calm strips under text and controls, pointer over content, contrast on dark and paper")
    }
}
