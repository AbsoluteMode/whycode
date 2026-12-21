import SwiftUI

/// Only immutable repository data and task identity are stored. No model-chosen paths or refs.
struct TaskWorkspace: Codable, Equatable {
    let key: UUID
    let repository: String
    let target: String
    let base: String
    var number: Int?
    var head: String?
    var added = 0
    var removed = 0
    var files = 0
    // A pending merge outlives its initiating worker turn. These are inputs for
    // revalidation only. No queue entry, worker consent or merge approval is saved.
    struct PendingConflict: Codable, Equatable {
        var head: String? // Unknown only for a legacy Handoff, verified against the open PR.
        var reviewBase: String?
    }
    var conflict: PendingConflict?
    var recoveredTurn: Int?
    // While editing, HEAD may include local commits that were never on GitHub.
    // Retain the last confirmed PR revision across an interrupted publication.
    var previousPRHead: String?
    mutating func beginEditing() {
        if hasPR && conflict == nil { previousPRHead = head }
        head = nil
    }
    var branch: String { "codex/task-" + key.uuidString.lowercased() }
    var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/worktrees/whycode-" + key.uuidString.lowercased())
            .appendingPathComponent(String(repository.split(separator: "/").last ?? "project"))
    }
    // A linked checkout has a .git file, a matching backlink and its own HEAD.
    // Recheck these cheap invariants if the board waited for a context lookup.
    var linkedCheckout: Bool {
        func line(_ file: URL) -> String? {
            try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines)
        }
        let marker = folder.appendingPathComponent(".git")
        guard marker.resolvingSymlinksInPath().path == marker.path,
              let entry = line(marker), entry.hasPrefix("gitdir: /") else { return false }
        let git = URL(fileURLWithPath: String(entry.dropFirst("gitdir: ".count)))
        return line(git.appendingPathComponent("gitdir")) == marker.path &&
            line(git.appendingPathComponent("HEAD")) == "ref: refs/heads/" + branch
    }
    var buildsApp: Bool {
        repository.lowercased() == AppBuild.repository.lowercased() && target == "main"
    }
    // A verified, unchanged checkout is distinct from a pending publication (nil head).
    var research: Bool { number == nil && head == base }
    var hasPR: Bool { number != nil && head != nil && head != base }
    var change: BoardTask.Change {
        .init(pullRequest: number, added: added, removed: removed, files: files)
    }
}

struct TaskGit {
    // Only these messages and local validation literals can leave the Git boundary.
    enum Issue: String, CaseIterable {
        case access = "Access denied. Check gh auth status."
        case rules = "Branch rules block merging. Review PR requirements."
        case conflict = "Merge conflict. Check the worker’s reply."
        case checks = "Checks haven’t passed. Open the PR’s Checks tab."
        case network = "GitHub unreachable. Check your connection."
        case timeout = "Request timed out. Check the PR on GitHub."
        case missingCLI = "GitHub CLI missing. Install gh."
        case unknown = "Git request failed. Check the PR on GitHub."

        static func classify(_ text: String, exit: Int32, tool: String) -> Self {
            let lower = text.lowercased()
            func matches(_ terms: String...) -> Bool { terms.contains { lower.contains($0) } }
            if matches("timed out", "timeout", "deadline exceeded") { return .timeout }
            if matches("could not resolve", "no such host", "network is unreachable", "connection reset",
                       "connection refused", "failed to connect", "error connecting", "unexpected eof",
                       "connection closed", "http 502", "http 503", "tls handshake") { return .network }
            if matches("conflict", "not mergeable", "cannot be cleanly created") { return .conflict }
            if matches("status check", "checks failed", "checks are", "required check", "failing checks") { return .checks }
            if matches("branch protection", "protected branch", "branch policy", "base branch policy",
                       "repository rule", "review is required", "changes requested", "approving review",
                       "pull request review", "gh006", "gh013", "merge queue") { return .rules }
            if (tool == "gh" && exit == 4) || matches("gh auth login", "not logged", "authentication",
                       "permission denied", "not accessible", "access denied", "bad credentials",
                       "not authorized", "http 401", "http 403", "not permitted", "must have write") { return .access }
            return .unknown
        }
    }

    struct Failure: LocalizedError {
        let detail: String
        let issue: Issue?
        init(_ text: String) { detail = text; issue = nil }
        init(_ issue: Issue) { detail = issue.rawValue; self.issue = issue }
        var errorDescription: String? { detail }
    }

    // Drain both streams concurrently so a full stderr pipe cannot block stdout.
    // Keep only a bounded tail in memory. Never save, display or log command output.
    private final class Diagnostics: @unchecked Sendable {
        private let group = DispatchGroup()
        private var tail = Data()

        init(_ file: FileHandle) {
            DispatchQueue.global().async(group: group) {
                while true {
                    let bytes = file.availableData
                    if bytes.isEmpty { return }
                    self.tail.append(bytes)
                    self.tail = self.tail.suffix(16_384)
                }
            }
        }

        func issue(exit: Int32, tool: String) -> Issue {
            group.wait()
            return .classify(String(decoding: tail, as: UTF8.self), exit: exit, tool: tool)
        }
    }

    typealias Command = (String, [String], URL) throws -> String
    let project: URL
    var run: Command = execute

    static func execute(_ name: String, _ arguments: [String], _ cwd: URL) throws -> String {
        let process = Process()
        // Use the same Git and credential helper as a Homebrew shell. Mixing
        // Apple's helper with Homebrew's can block a background fetch in Keychain.
        let tool = name == "git" ? "git" : "gh"
        let paths = ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"].map { $0 + tool }
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else {
            throw tool == "gh" ? Failure(.missingCLI) : Failure("Git missing. Install the command line tools.")
        }
        process.executableURL = URL(fileURLWithPath: path)
        process.currentDirectoryURL = cwd
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR","GIT_WORK_TREE","GIT_INDEX_FILE","GIT_COMMON_DIR","GH_REPO","GH_HOST"] { env[key] = nil }
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GH_PROMPT_DISABLED"] = "1"
        env["LC_ALL"] = "C"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        return try capture(process, tool: tool)
    }

    static func capture(_ process: Process, tool: String, timeout: TimeInterval = 120) throws -> String {
        let pipe = Pipe(), errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors
        do { try process.run() } catch { throw Failure(.unknown) }
        let diagnostics = Diagnostics(errors.fileHandleForReading)
        let expired = DispatchSemaphore(value: 0)
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            expired.signal()
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now()+timeout, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        if expired.wait(timeout: .now()) == .success { throw Failure(.timeout) }
        // merge-tree returns 1 *with a tree and a conflict list*. Only the
        // reconstruction below may consume that particular result.
        let conflictTree = tool == "git" && process.terminationStatus == 1 &&
            process.arguments?.starts(with: mergeTreeCommand) == true
        guard process.terminationStatus == 0 || conflictTree else {
            throw Failure(diagnostics.issue(exit: process.terminationStatus, tool: tool))
        }
        let output = String(decoding: data, as: UTF8.self)
        if tool == "git", process.arguments?.first == "cat-file" { return output }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func repo() throws -> String {
        let remote = try run("git", ["remote","get-url","origin"], project)
        let push = try run("git", ["remote","get-url","--push","--all","origin"], project)
        guard let url = GitDiff.web(remote: remote), url.host == "github.com", url.pathComponents.count == 3,
              url.pathComponents.dropFirst().allSatisfy({ $0 != "." && $0 != ".." && $0.range(of: "^[A-Za-z0-9_.-]+$", options:.regularExpression) != nil }),
              GitDiff.web(remote: push) == url, !push.contains("\n") else {
            throw Failure("Set a single GitHub origin for this project.")
        }
        return url.pathComponents.dropFirst().joined(separator: "/")
    }

    func prepare(_ saved: TaskWorkspace?, after previous: TaskWorkspace? = nil) throws -> TaskWorkspace {
        if let saved {
            try validate(saved)
            return saved
        }
        let repo = try repo()
        let target: String
        var required: String?
        if let previous {
            guard repo == previous.repository else { throw Failure("The queued task’s repository changed.") }
            target = previous.target
            if previous.research {
                required = previous.base
            } else {
                guard previous.hasPR else { throw Failure("Missing completed PR.") }
                let receipt = try pull(previous)
                guard receipt.state == "MERGED", let commit = receipt.mergeCommit?.oid, Self.oid(commit) else {
                    throw Failure("Cannot confirm the previous PR’s merge commit.")
                }
                required = commit
            }
        } else {
            let sym = try run("git", ["ls-remote","--symref","origin","HEAD"], project)
            guard let first = sym.split(separator:"\n").first, first.hasPrefix("ref: refs/heads/"), first.hasSuffix("\tHEAD") else {
                throw Failure("The remote has no default branch.")
            }
            target = String(first.dropFirst("ref: refs/heads/".count).dropLast(5))
        }
        _ = try run("git", ["check-ref-format","--branch",target], project)
        let ref = "refs/remotes/origin/" + target
        _ = try run("git", ["fetch","--no-tags","origin","refs/heads/" + target + ":" + ref], project)
        let base = try run("git", ["rev-parse","--verify",ref + "^{commit}"], project)
        if let required {
            guard Self.oid(required), Self.oid(base),
                  (try? run("git", ["merge-base", "--is-ancestor", required, base], project)) != nil else {
                throw Failure("The target branch does not contain the previous task.")
            }
        }
        let w = TaskWorkspace(key: UUID(), repository: repo, target: target, base: base)
        _ = try run("git", ["worktree","add","-b",w.branch,w.folder.path,base], project)
        try validate(w)
        return w
    }

    private func validate(_ w: TaskWorkspace) throws {
        guard try repo() == w.repository, w.base.range(of:"^[0-9a-f]{40,64}$",options:.regularExpression) != nil else {
            throw Failure("The task’s repository changed.")
        }
        let common = ["rev-parse","--path-format=absolute","--git-common-dir"]
        guard try TaskGit(project: w.folder, run: run).repo() == w.repository else {
            throw Failure("The worktree origin changed.")
        }
        guard try run("git",common,project) == run("git",common,w.folder),
              try run("git",["rev-parse","--show-toplevel"],w.folder) == w.folder.path,
              try run("git",["branch","--show-current"],w.folder) == w.branch else {
            throw Failure("Wrong worktree or branch. Restore the original task checkout.")
        }
        _ = try run("git",["merge-base","--is-ancestor",w.base,"HEAD"],w.folder)
    }

    private struct Pull: Decodable {
        let number: Int
        let headRefOid, headRefName, baseRefName, state: String
        let isDraft, isCrossRepository: Bool
        struct Commit: Decodable { let oid: String }
        let mergeCommit: Commit?
        let mergeable, mergeStateStatus, reviewDecision: String?
        struct Check: Decodable {
            let status, conclusion, state: String?
            var passed: Bool {
                if let state { return state == "SUCCESS" }
                return status == "COMPLETED" && ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(conclusion)
            }
            var waiting: Bool { state == "PENDING" || (state == nil && status != "COMPLETED") }
        }
        let statusCheckRollup: [Check]?
    }
    // Short waits for the common case, then at most one read every five seconds.
    var confirmationDelays: [TimeInterval] = [0.25, 0.5, 1, 2, 4] + Array(repeating: 5, count: 10)

    private func taskTip(_ w: TaskWorkspace) throws -> String {
        let ref = "refs/heads/" + w.branch
        let line = try run("git", ["ls-remote","--exit-code","origin",ref], project)
        let head = String(line.prefix(40))
        guard Self.oid(head), line == head + "\t" + ref else {
            throw Failure("PR changed. Check the task branch.")
        }
        return head
    }

    private func pull(_ w: TaskWorkspace, checks: Bool = false, replacing previous: String? = nil,
                      current: () -> Bool = { true }) throws -> Pull {
        let ref = w.number.map(String.init) ?? w.branch
        let fields = "number,headRefOid,headRefName,baseRefName,state,isDraft,isCrossRepository,mergeCommit,mergeable"
        let args = ["pr","view",ref,"-R",w.repository,"--json",
                    fields + (checks ? ",mergeStateStatus,reviewDecision,statusCheckRollup" : "")]
        let deadline = ContinuousClock.now + .seconds(60)
        var delays = confirmationDelays.makeIterator()
        var waiting = false
        while true {
            let text = try run("gh", args, project)
            let p = try JSONDecoder().decode(Pull.self, from: Data(text.utf8))
            guard p.headRefName == w.branch, p.baseRefName == w.target, !p.isCrossRepository,
                  w.number == nil || w.number == p.number else { break }
            if p.headRefOid == w.head {
                if waiting {
                    guard p.state == "OPEN", try taskTip(w) == w.head else { break }
                    guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
                }
                return p
            }
            // Only a known predecessor of this open PR can be stale. Confirm the
            // pushed branch independently before waiting and again on convergence.
            guard w.number != nil, let previous, Self.oid(previous), p.headRefOid == previous,
                  p.state == "OPEN" else { break }
            guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
            if !waiting {
                guard try taskTip(w) == w.head else { break }
                waiting = true
            }
            guard let delay = delays.next(), ContinuousClock.now + .seconds(delay) < deadline else {
                guard try taskTip(w) == w.head else { break }
                let retry = w.buildsApp ? "Choose Merge & Build again." : "Choose Retry."
                throw Failure("Commit pushed. GitHub still shows the previous commit. \(retry)")
            }
            Thread.sleep(forTimeInterval: delay)
            guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
        }
        throw Failure("PR changed. Check its branch and commit before accepting.")
    }

    func publish(_ original: TaskWorkspace, title: String, resolution: Resolution? = nil,
                 verifiedFiles: [String:String]? = nil, current: () -> Bool = { true }) throws -> TaskWorkspace {
        var w = original
        try validate(w)
        let dir = w.folder
        let subject = String(title.prefix(140)).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Task"
        if let resolution {
            try verifyResolution(resolution, workspace: w)
        } else if w.buildsApp, w.conflict != nil ||
                    (try? run("git", ["rev-parse","--verify","MERGE_HEAD"], dir)) != nil {
            throw Failure("Interrupted merge. Continue with Merge & Build.")
        }
        guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
        if let resolution {
            // Keep follow-up edits out of the merge index. Recovery reviews
            // them against the resolved tree before it can publish either part.
            let files = Set(resolution.conflicts.keys)
            guard try run("git", ["ls-files","--others","--exclude-standard","-z"], dir).isEmpty else {
                throw Failure("Untracked files. Check the task worktree before retrying.")
            }
            guard try editedPaths([], in: dir).isSubset(of: files) else {
                throw Failure("Unexpected edits. Continue with Merge & Build for separate verification.")
            }
            _ = try run("git", ["--literal-pathspecs","add","--"] + files.sorted(), dir)
        } else {
            _ = try run("git", ["add","-A","--","."],dir)
        }
        let expectedTree = try resolution.map { try checkScope($0, verifiedFiles: verifiedFiles) }
        let paths = try run("git",["diff","--cached","--name-only","-z",w.base],dir)
        if paths.isEmpty {
            guard w.number == nil, w.head == nil else {
                throw Failure("The task PR has no remaining changes. Check the branch before continuing.")
            }
            w.head = w.base
            try clean(w)
            return w
        }
        try checkPaths(paths)
        var previous = resolution?.original.head
        if try !run("git",["diff","--cached","--name-only","-z"],dir).isEmpty || resolution != nil {
            // After an interruption the local parent may be either unpublished
            // or already pushed but unconfirmed. Pin the actual predecessor.
            if previous == nil, w.number != nil {
                let parent = try run("git",["rev-parse","HEAD"],dir)
                previous = parent
                if let saved = w.previousPRHead, saved != parent {
                    let remote = try taskTip(w)
                    guard remote == parent || remote == saved else { throw Failure("PR changed. Check the task branch.") }
                    previous = remote
                }
            }
            _ = try run("git",["commit","-m",subject],dir)
        }
        let head = try run("git",["rev-parse","HEAD"],dir)
        if let resolution {
            guard let prior = resolution.original.head,
                  try run("git",["show","-s","--format=%P",head],dir) == prior + " " + resolution.base,
                  try run("git",["rev-parse",head + "^{tree}"],dir) == expectedTree else {
                throw Failure("PR changed. Check the merge parents.")
            }
            w = TaskWorkspace(key: w.key, repository: w.repository, target: w.target, base: resolution.base,
                              number: w.number)
        }
        w.head = head
        return try publishHead(w, title: subject, previous: previous, checkedPR: resolution?.original, current: current)
    }

    private func checkPaths(_ paths: String) throws {
        for path in paths.split(separator:"\0") {
            // Fail closed even if the worker removed the local ignore or force-added a capture.
            if path.lowercased().hasPrefix(HandoffOutput.prefix) {
                throw Failure("Keep Handoff output out of the PR. Restore its local .gitignore.")
            }
            let file = path.split(separator:"/").last?.lowercased() ?? ""
            if file == ".env" || (file.hasPrefix(".env.") && file != ".env.example") || file.hasSuffix(".pem") || file.hasSuffix(".key") || file == "id_rsa" || file == "id_ed25519" {
                throw Failure("Check sensitive files in the worktree before publishing.")
            }
        }
    }

    private func publishHead(_ workspace: TaskWorkspace, title subject: String, previous: String?,
                             checkedPR: TaskWorkspace?, current: () -> Bool = { true }) throws -> TaskWorkspace {
        var w = workspace
        guard let head = w.head else { throw Failure("Missing task commit.") }
        let dir = w.folder
        try clean(w)
        let stats = try run("git",["diff","--numstat",w.base,"HEAD"],dir)
        w.files = 0; w.added = 0; w.removed = 0
        for line in stats.split(separator:"\n") {
            let parts = line.split(separator:"\t")
            guard parts.count >= 3 else { continue }
            w.files += 1
            w.added += Int(parts[0]) ?? 0
            w.removed += Int(parts[1]) ?? 0
        }
        w.previousPRHead = nil
        var predecessor = previous
        if let checkedPR {
            let latest = try pull(checkedPR, replacing: checkedPR.conflict?.head, current: current)
            guard latest.state == "OPEN", try mainTip() == w.base else {
                throw Failure("PR or main changed. Check the latest diff.")
            }
            try validate(w)
            try clean(w)
            guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
            if checkedPR.head == head { return w } // A prior push succeeded before interruption.
        } else if w.number != nil && previous == nil {
            // No new commit on an ordinary retry. Reconcile a completed push
            // before considering any write, even after reopening the project.
            let remote = try taskTip(w)
            if remote == head {
                guard try pull(w, replacing: workspace.previousPRHead, current: current).state == "OPEN" else {
                    throw Failure("The task PR is no longer open.")
                }
                try clean(w)
                return w
            }
            if let saved = workspace.previousPRHead, saved != remote { throw Failure("PR changed. Check the task branch.") }
            predecessor = remote
        }
        guard current() else { throw Failure("Task changed. Check the latest Handoff.") }
        _ = try run("git",["push","origin",head + ":refs/heads/" + w.branch],dir)
        if w.number == nil, (try? pull(w)) == nil {
            _ = try run("gh",["pr","create","--draft","-R",w.repository,"--head",w.branch,"--base",w.target,"--title",subject,
                               "--body","Prepared in a dedicated whycode task worktree. Awaiting owner acceptance."],dir)
        }
        let p = try pull(w, replacing: predecessor, current: current)
        guard p.state == "OPEN" else { throw Failure("The task PR is no longer open.") }
        w.number = p.number
        return w
    }

    func verifyResearch(_ w: TaskWorkspace) throws -> TaskWorkspace {
        guard w.research else { throw Failure("This task requires a PR.") }
        try validate(w)
        try clean(w)
        return w
    }

    func removeEmptyResearch(_ w: TaskWorkspace) throws {
        _ = try verifyResearch(w)
        // Git's ordinary clean check allows ignored files. Keep those worktrees in Done.
        let status = try run("git", ["status","--porcelain","--ignored","--untracked-files=all","--ignore-submodules=none"], w.folder)
        guard status.isEmpty else { return }
        _ = try run("git", ["worktree","remove",w.folder.path], project)
    }

    private func clean(_ w: TaskWorkspace) throws {
        guard try run("git",["rev-parse","HEAD"],w.folder) == w.head,
              try run("git",["status","--porcelain","--untracked-files=all"],w.folder).isEmpty else {
            throw Failure(w.research ? "The worktree changed. Ask the worker to check the changes before finishing." :
                          "The worktree changed. Publish the updates before merging.")
        }
    }

    enum Submission { case sentHere, unknown, verifyOpen }
    static let unverifiedPR = "Not merged · PR status unconfirmed"

    // A successful CLI exit or a lost response may precede GitHub's final state.
    // Poll only the exact PR and head, never repeat the mutation.
    private func settle(_ first: Pull, for w: TaskWorkspace) throws -> Pull {
        var latest = first
        for delay in [0.25, 0.5, 1.0] where latest.state == "OPEN" {
            Thread.sleep(forTimeInterval: delay)
            latest = try pull(w)
        }
        guard latest.state == "MERGED" else {
            throw Failure(latest.state == "OPEN" ? "Merge pending. Check the PR on GitHub." : "PR closed. Check the PR on GitHub.")
        }
        return latest
    }

    @discardableResult
    func merge(_ w: TaskWorkspace, checkLatestMain: Bool = false, verifySubmission: Submission? = nil,
               continuation: () -> Bool = { true },
               claim: () -> Bool = { true }) throws -> AppBuild? {
        var submitted = verifySubmission == .sentHere
        var outcome = verifySubmission == .sentHere || verifySubmission == .unknown ? "Merge unknown" : Self.unverifiedPR
        do {
            guard let number = w.number, w.head != nil, try repo() == w.repository else {
                throw Failure("PR mismatch. Check the repository.")
            }
            var p: Pull
            do { p = try pull(w, checks: true) }
            catch let failure as Failure where failure.issue == .network || failure.issue == .timeout {
                p = try pull(w, checks: true)
            }
            // A fresh Merge & Build click may accept a PR already merged at
            // the first read. A passive status check or a lost approval may not.
            let acceptedExisting = verifySubmission == nil && p.state == "MERGED" &&
                w.buildsApp && continuation() && claim()
            if verifySubmission == .verifyOpen, p.state != "MERGED" {
                guard p.state == "OPEN" else { throw Failure("PR closed. Reopen it on GitHub.") }
                outcome = "Not merged"
                throw Failure("PR is open. Continuing the queued correction.")
            } else if verifySubmission != nil {
                p = try settle(p, for: w)
            } else if p.state != "MERGED" {
                guard p.state == "OPEN" else { throw Failure("PR closed. Reopen it on GitHub.") }
                outcome = "Not merged"
                // Ordinary approvals pin today's main on the first read. A conflict
                // resolution already has the exact main it incorporated.
                var expectedMain = checkLatestMain ? nil : w.base
                p = try checkedPull(w, first: p, main: &expectedMain, current: continuation)
                try validate(w)
                try clean(w)
                let ref = [String(number), "-R", w.repository]
                // A failed response can follow a successful write. Re-read the same
                // repository, PR, branch and SHA. Never replay a mutation.
                guard continuation() else { throw Failure("Task changed. Check the latest Handoff.") }
                outcome = Self.unverifiedPR
                var rejection: Error?
                do {
                    if p.isDraft {
                        _ = try run("gh",["pr","ready"] + ref,project)
                        p = try checkedPull(w, main: &expectedMain, current: continuation)
                        try validate(w)
                        try clean(w)
                    }
                    guard continuation() else { throw Failure("Task changed. Check the latest Handoff.") }
                    guard claim() else { throw Failure("Merge interrupted for rework.") }
                    submitted = true
                    _ = try run("gh",["pr","merge"] + ref + ["--merge","--match-head-commit",p.headRefOid],project)
                } catch { rejection = error }
                let rejected = (rejection as? Failure)?.issue.map {
                    [.rules, .access, .checks, .conflict, .missingCLI].contains($0)
                } == true
                if rejected { submitted = false }
                if submitted { outcome = "Merge unknown" }
                do { p = try pull(w) }
                catch let failure as Failure where rejection == nil && (failure.issue == .network || failure.issue == .timeout) {
                    p = try pull(w)
                }
                if submitted {
                    p = try settle(p, for: w)
                } else if p.state != "MERGED" {
                    guard p.state == "OPEN" else { throw Failure("PR closed. Reopen it on GitHub.") }
                    outcome = "Not merged"
                    if p.mergeable == "CONFLICTING" { throw Conflict() }
                    throw rejection ?? Failure("Merge pending. Check the PR on GitHub.")
                }
            }
            outcome = "Merged"
            let build = submitted || acceptedExisting
                ? try AppBuild.afterMerge(w, commit: p.mergeCommit?.oid, project: project) : nil
            if FileManager.default.fileExists(atPath:w.folder.path) {
                do {
                    try validate(w)
                    try clean(w)
                    _ = try run("git",["worktree","remove",w.folder.path],project)
                } catch {
                    throw Failure("Cleanup blocked. Check the task worktree.")
                }
            }
            return build
        } catch let conflict as Conflict {
            throw conflict
        } catch {
            throw Failure(outcome + " · " + ((error as? Failure)?.detail ?? Issue.unknown.rawValue))
        }
    }
}

/// One live owner request, scoped to a PR and the last addressed correction.
/// Neither the stale commit nor a saved workflow can submit a replacement.
struct ReworkMerge {
    let owner: AppMergeQueue.Entry
    let last: WorkerFollowup
    var turn: Int?
}

/// One main branch even when two project tabs have different checkouts.
/// Only owner clicks create entries. Nothing on disk can authorize a merge.
@Observable final class AppMergeQueue {
    static let shared = AppMergeQueue()

    final class Entry {
        weak var desk: TaskDesk?
        let task: BoardTask
        let report: Handoff?
        let checks: [WorkflowNode]
        let project: URL?
        let harnesses: Harnesses
        let reduced: Bool
        // A new main may introduce new conflicts, but never send identical
        // recovery work to the worker in a loop.
        var recoveryBases = Set<String>()
        var interrupted = false
        var reworked = false

        init(_ desk: TaskDesk, task: BoardTask, harnesses: Harnesses, reduced: Bool) {
            self.desk = desk
            self.task = task
            self.report = desk.handoffSnapshot(task).handoff
            self.checks = desk.nodes.filter { $0.role == .review && $0.checks(task.id) }
            self.project = desk.runs.folder
            self.harnesses = harnesses
            self.reduced = reduced
        }

        func valid(on desk: TaskDesk, merging: Bool = false) -> Bool {
            guard !interrupted, desk.runs.folder == project, !desk.live.publishing, desk.saveError == nil,
                  let latest = desk.task(task.id), latest.chat == task.chat, latest.workspace == task.workspace,
                  desk.handoffSnapshot(latest).handoff == report, !desk.queued(task.id),
                  !latest.hasDraft, !latest.answering, !desk.hasPendingEdits(task.id),
                  merging ? desk.merging(task.id) : desk.canAcceptHandoff(latest)
            else { return false }
            let linked = desk.nodes.filter { $0.role == .review && $0.checks(task.id) }
            return linked.count == checks.count && checks.allSatisfy { check in
                linked.contains { check.matchesAssessment($0) && check.results[task.id] == $0.results[task.id] }
            }
        }
    }

    private(set) var current: Entry?
    private(set) var waiting: [Entry] = []
    @ObservationIgnored var whenIdle: (() -> Void)?

    func owns(_ desk: TaskDesk, _ id: String) -> Bool {
        current?.desk === desk && current?.task.id == id
    }

    func submit(_ entry: Entry) {
        guard let desk = entry.desk, !owns(desk, entry.task.id), desk.waitingForMerge(entry.task.id) == nil else { return }
        waiting.append(entry)
        if current == nil { advance() }
        // An idle queue validates synchronously and can discard this very entry.
        guard current === entry || waiting.contains(where: { $0 === entry }) else { return }
        let id = entry.task.id
        desk.buildFocus = id
        if desk.handoffPages.contains(id) { desk.collapseHandoff(id) }
    }

    func withdraw(_ desk: TaskDesk) {
        waiting.removeAll { $0.desk === desk }
        // A Git write already in flight must settle even if its tab closes.
        if current?.desk === desk { current?.desk = nil }
    }

    func interrupt(_ desk: TaskDesk, _ id: String) {
        waiting.removeAll { $0.desk === desk && $0.task.id == id }
        guard owns(desk, id), let entry = current else { return }
        entry.interrupted = true
        desk.conflictReviews[id] = nil
        desk.conflictConsents[id] = nil
        // Let an active writer finish its verified conflict change. No second
        // writer is admitted until its Git and worker callbacks have settled.
        settled(entry)
    }

    private func advance() {
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard let desk = next.desk else { continue }
            guard next.valid(on: desk) else {
                if let latest = desk.task(next.task.id), latest.handoff != nil,
                   latest.workspace?.key == next.task.workspace?.key, !latest.answering {
                    desk.stopResolution(next.task.id, "Task changed while queued. Check the latest Handoff.")
                }
                continue
            }
            current = next
            desk.beginQueuedMerge(next)
            return
        }
        current = nil
        let resume = whenIdle
        whenIdle = nil
        resume?()
    }

    // Follow this attempt across Git → consent → worker → publication → review.
    // Read after each synchronous handover so a transient idle state cannot start
    // another PR. A continuation has its own Git completion callback.
    func settled(_ entry: Entry) {
        guard current === entry else { return }
        guard let desk = entry.desk else { advance(); return }
        let id = entry.task.id
        if desk.merging(id) { return }
        let revisit: @MainActor @Sendable () -> Void = { [weak self, weak entry] in
            if let entry { self?.settled(entry) }
        }
        let pending = withObservationTracking {
            desk.gitJobs[id] != nil || desk.conflictConsents[id] != nil ||
            desk.task(id)?.answering == true || desk.conflictReviews[id] != nil
        } onChange: {
            DispatchQueue.main.async(execute: revisit)
        }
        if !pending {
            advance()
            desk.resumeFollowups()
        }
    }
}

extension TaskDesk {
    func interruptMerge(_ id: String, for item: WorkerFollowup? = nil) {
        let entry = mergeQueue.owns(self, id) ? mergeQueue.current :
            mergeQueue.waiting.first { $0.desk === self && $0.task.id == id }
        if let item, let owner = entry ?? reworkMerges[id]?.owner,
           let current = task(id), owner.project == runs.folder,
           owner.task.workspace?.key == current.workspace?.key, owner.task.workspace?.number == current.workspace?.number,
           owner.task.workerExchange?.worker == item.choice, owner.task.workerPrompt == current.workerPrompt,
           current.allowEdits, !current.hasDraft {
            reworkMerges[id] = ReworkMerge(owner: owner, last: item)
        } else {
            reworkMerges[id] = nil
        }
        mergeQueue.interrupt(self, id)
        collapseHandoff(id)
    }

    // Called after publication and pre-Handoff checks. Only the exact delivered
    // turn (and its one automatic design correction) may finish an owner click.
    func continueReworkMerges() {
        for (id, intent) in reworkMerges {
            guard let index = intent.turn, let current = task(id), !current.answering,
                  gitJobs[id] == nil, !hasPendingEdits(id), !mergeQueue.owns(self, id),
                  current.workerExchange?.preparedHandoff == nil,
                  !checkingHandoff(id) else { continue }
            reworkMerges[id] = nil
            let owner = intent.owner
            let linked = nodes.filter { $0.role == .review && $0.checks(id) }
            guard permitted(intent.last), owner.desk === self, owner.project == runs.folder, workflowURL != nil, saveError == nil,
                  !live.publishing, current.allowEdits, current.workerPrompt == owner.task.workerPrompt,
                  current.workspace?.key == owner.task.workspace?.key,
                  current.workspace?.number == owner.task.workspace?.number,
                  current.workspace?.hasPR == true, current.gitFailure == nil,
                  current.workspace?.head != (owner.task.workspace?.head ?? owner.task.workspace?.conflict?.head),
                  current.chat.indices.contains(index), current.chat[index].assignment?.mode == .interrupt,
                  current.chat.count == index + 1 || (current.chat.count == index + 2 && current.chat.last?.designFeedback != nil),
                  let choice = current.workerExchange?.worker, choice == owner.task.workerExchange?.worker,
                  Self.workerChoice(id, owner.harnesses, owner.harnesses.store) == choice,
                  let report = current.handoff, report.questions?.isEmpty != false, canAcceptHandoff(current),
                  linked.count == owner.checks.count,
                  owner.checks.allSatisfy({ check in linked.contains { check.matchesAssessment($0) } })
            else { continue }
            let replacement = AppMergeQueue.Entry(self, task: current, harnesses: owner.harnesses, reduced: owner.reduced)
            replacement.reworked = true
            mergeQueue.submit(replacement)
        }
    }

    func workFolder(_ id: String) -> URL? { task(id)?.workspace?.folder ?? runs.folder }

    private func gitJob(_ id: String, status: String, startup: WorkerStartup = WorkerStartup(),
                        stage: WorkerStartup.Stage? = nil,
                        settled: (() -> Void)? = nil,
                        failed: ((Error) -> Void)? = nil,
                        operation: @escaping (TaskGit) throws -> TaskWorkspace,
                        done: @escaping (TaskWorkspace) -> Void) {
        guard let root = runs.folder, let i = tasks.firstIndex(where: { $0.id == id }), gitJobs[id] == nil else { return }
        let started = ContinuousClock.now
        gitJobs[id] = status
        if status != Self.mergingStatus { tasks[i].gitFailure = nil }
        tasks[i].activity = status
        flushWorkflow()
        let service = TaskGit(project: root, run: gitCommand)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try operation(service) }
            DispatchQueue.main.async { [weak self] in
                defer { settled?() }
                guard let self, self.gitJobs[id] != nil else { return }
                guard let i = self.tasks.firstIndex(where: { $0.id == id }) else {
                    self.gitJobs[id] = nil
                    return
                }
                if let stage { startup.record(stage, since: started) }
                defer { self.resumeHandoffTriggers(); self.resumeFollowups() }
                switch result {
                case let .success(workspace):
                    if stage == .publish && workspace.hasPR {
                        // Keep publication pending through invalidation. stopNode
                        // resumes triggers synchronously. An early dispatch would
                        // start the next review and immediately erase its result.
                        for node in self.nodes.indices where self.nodes[node].role == .review {
                            if let old = self.nodes[node].results[id], old.status == .running {
                                self.stopNode(old.id)
                            }
                            self.nodes[node].results[id] = nil
                        }
                    }
                    self.tasks[i].gitFailure = nil
                    self.tasks[i].workspace = workspace
                    self.gitJobs[id] = nil
                    self.tasks[i].change = workspace.hasPR ? workspace.change : nil
                    self.flushWorkflow()
                    done(workspace)
                case let .failure(error):
                    self.gitJobs[id] = nil
                    let reason = error.localizedDescription
                    self.tasks[i].gitFailure = reason
                    if self.tasks[i].pendingResolution, self.tasks[i].workspace?.conflict == nil {
                        self.tasks[i].workspace?.conflict = .init()
                    }
                    self.tasks[i].phase = .needsYou
                    self.tasks[i].activity = reason
                    if self.tasks[i].readyToStart, let last = self.tasks[i].chat.indices.last {
                        self.tasks[i].chat[last].flow = .incomplete
                        self.tasks[i].chat[last].answer = reason
                    }
                    failed?(error)
                    self.flushWorkflow()
                }
            }
        }
    }

    func prepareTask(_ id: String, choice: HarnessChoice, harnesses: Harnesses, store: UserDefaults, startup: WorkerStartup,
                     followup: WorkerFollowup? = nil) {
        guard let project = runs.folder else { return }
        let prior = task(id)
        let saved = prior?.workspace
        gitJob(id, status: "Preparing worktree…", startup: startup, stage: .worktree, failed: { [weak self] reason in
            if let followup { self?.failFollowup(followup, reason.localizedDescription) }
        }, operation: { git in
            var workspace = try git.prepare(saved, after: followup?.predecessorWorkspace)
            if followup?.mode == .interrupt, let prior, prior.pendingResolution {
                let title = String(prior.shownTitle.prefix(140)).components(separatedBy: .newlines)[0]
                workspace = try git.recover(workspace, title: title, reports: prior.resolutionReports, forRework: true) {
                    DispatchQueue.main.sync {
                        guard let item = followup, let current = self.task(id) else { return false }
                        return !self.live.publishing && self.workflowURL != nil && self.saveError == nil &&
                            self.followups.contains(item) && current.workspace == saved && current.chat == prior.chat &&
                            self.runs.folder == project && self.gitJobs[id] != nil && !self.mergeQueue.owns(self, id)
                    }
                }
                workspace.recoveredTurn = prior.chat.count
            }
            if let request = startup.conflict {
                if request.rechecking {
                    startup.resolution = try git.prepareRecheck(workspace, later: request.later)
                } else {
                    startup.resolution = try git.prepareResolution(workspace)
                    workspace.conflict = .init(head: workspace.head)
                }
            }
            if followup == nil { workspace.beginEditing() }
            return workspace
        }) { [weak self] workspace in
            guard let self, let binding = self.binding(id) else { return }
            startup.verifiedWorktree = { [weak self] folder in
                guard let self, self.managesWorktrees, self.runs.folder == project,
                      let task = self.task(id), !task.solo, task.allowEdits,
                      id != Self.orchestratorID, !self.nodes.contains(where: { $0.id == id }),
                      task.workspace?.key == workspace.key, folder == workspace.folder,
                      self.workFolder(id) == folder, project.resolvingSymlinksInPath().path != folder.path
                else { return false }
                return workspace.linkedCheckout
            }
            if saved == nil, self.workers[id]?.journal != nil { self.workers.removeValue(forKey: id)?.detach() }
            if let followup {
                binding.wrappedValue.activity = binding.wrappedValue.handoff == nil ? "Check task chat" : "Ready for acceptance"
                self.deliverFollowup(followup, prepared: startup)
                return
            }
            guard self.saveError == nil,
                  startup.conflict.map({ $0.validWorker(on: self) && workspace.linkedCheckout }) ?? true,
                  choice == Self.workerChoice(id, harnesses, store) else {
                binding.wrappedValue.activity = "Check model and board before starting"
                return
            }
            if let request = startup.conflict, let resolution = startup.resolution {
                // A failed fetch must leave the approved Handoff available for retry.
                guard binding.wrappedValue.chat == request.task.chat, !binding.wrappedValue.hasDraft else {
                    self.stopResolution(id, "Task changed. Check the latest Handoff.")
                    return
                }
                binding.wrappedValue.chat.append(.init(request: request.prompt(base: resolution.base),
                                                      resolvingConflict: true, conflictBase: request.later?.key ?? resolution.base))
                self.collapseHandoff(id)
            }
            self.sendWorker(id, harnesses: harnesses, store: store, startup: startup, prepared: true)
        }
    }

    func publishTask(_ id: String, startup: WorkerStartup = WorkerStartup()) {
        guard let task = task(id), let w = task.workspace, w.head == nil, let report = task.assessmentHandoff,
              !task.answering, !agentOccupied(id) else { return }
        // A failed post-commit check can leave no MERGE_HEAD. Ordinary Retry must
        // never publish that commit without this turn's verified scope.
        if startup.conflict == nil, task.pendingResolution || task.workerExchange?.resolvingConflict == true {
            stopResolution(id, "Continue with Merge & Build.")
            return
        }
        let title = task.title.isEmpty ? "whycode task " + String(w.key.uuidString.prefix(8)) : task.title
        let request = startup.conflict
        if let request {
            guard request.validWorker(on: self), let resolution = startup.resolution, let files = startup.conflictFiles,
                  task.chat.dropLast().elementsEqual(request.task.chat),
                  task.workerExchange?.resolvingConflict == true,
                  task.workerExchange?.conflictBase == (request.later?.key ?? resolution.base),
                  task.workerExchange?.worker == request.choice,
                  task.workerExchange?.request == request.prompt(base: resolution.base) else {
                stopResolution(id, "Worker or checks changed. Check the latest Handoff.")
                return
            }
            guard report.verifiesConflict(files) else {
                // Recover before staging anything. The queue reconstructs the conflict
                // and allows one recheck per base, with fresh consent for a paid turn.
                if !request.rechecking, report.checks.allSatisfy({ $0.result == "PASS" }),
                   let head = resolution.original.head, w.conflict?.head == head,
                   task.pendingResolution, canPublishQueuedChanges(task) {
                    publishQueuedChanges(task)
                    return
                }
                binding(id)?.wrappedValue.workspace?.conflict?.reviewBase = resolution.base
                let reason: String
                if report.checks.contains(where: { $0.result != "PASS" }) { reason = "Conflict review failed. Open Diff." }
                else if report.conflictFiles?.isEmpty != false { reason = "Ask the worker for missing file hashes." }
                else if !report.verifiedConflict { reason = "No conflict review. Message the worker." }
                else { reason = "Ask the worker to fix invalid hashes." }
                stopResolution(id, "Checks incomplete. " + reason)
                return
            }
            if request.rechecking {
                publishQueuedChanges(task, later: request.later)
                return
            }
        }
        gitJob(id, status: "Checking changes…", startup: startup, stage: .publish, operation: {
            try $0.publish(w, title: title, resolution: startup.resolution, verifiedFiles: report.conflictFiles)
        }) { [weak self] workspace in
            guard let self else { return }
            let checking = self.task(id)?.workerExchange?.preparedHandoff != nil
            self.binding(id)?.wrappedValue.activity = checking ? "Checking before Handoff…" : "Ready for acceptance"
            self.flushWorkflow()
            if let request, self.mergeQueue.current?.interrupted != true {
                guard let latest = self.task(id) else { return }
                self.conflictReviews[id] = ConflictReview(task: latest, report: report, request: request)
                DispatchQueue.main.async { self.resumeConflictReviews(id) }
            }
        }
    }

    func recoveryBlocker(_ task: BoardTask) -> String? {
        let id = task.id
        if !managesWorktrees || !task.allowEdits || task.solo { return "Enable worker edits to recover the PR." }
        if let saveError { return saveError }
        if live.publishing || workflowURL == nil || runs.folder == nil { return "Reopen the project to continue." }
        if task.hasDraft { return "Send or clear the feedback before recovery." }
        if task.handoff?.questions?.isEmpty == false { return "Answer the worker’s questions before recovery." }
        if task.answering || agentOccupied(id) || queued(id) ||
            hasPendingEdits(id) || nodes.contains(where: { $0.results[id]?.status == .running }) {
            return "Waiting for the worker or checks."
        }
        return nil
    }

    private func canPublishQueuedChanges(_ task: BoardTask) -> Bool {
        guard let owner = mergeQueue.current, !owner.interrupted, mergeQueue.owns(self, task.id),
              owner.project == runs.folder, task.handoff != nil, conflictConsents[task.id] == nil else { return false }
        return recoveryBlocker(task) == nil
    }

    // Both old interrupted merges and newly resolved follow-up conflicts
    // continue under the same queue entry. Never restore an approval from disk.
    private func publishQueuedChanges(_ task: BoardTask, later: TaskGit.LaterEdits? = nil) {
        let id = task.id
        guard canPublishQueuedChanges(task), let owner = mergeQueue.current,
              let w = task.workspace, w.head == nil, let report = task.handoff else { return }
        let checks = owner.checks
        let snapshot = handoffSnapshot(task)
        guard snapshot.handoff?.checks == report.checks, snapshot.handoff?.questions == report.questions else {
            stopResolution(id, "Review text changed. Restore it before publishing.")
            return
        }
        let reports = task.resolutionReports
        let title = String(task.shownTitle.prefix(140)).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Task"
        let project = runs.folder
        let queue = mergeQueue
        gitJob(id, status: "Checking changes…", stage: .publish, failed: { [weak self] error in
            guard let self, let needed = error as? TaskGit.ReviewNeeded, let binding = self.binding(id),
                  queue.current === owner, !owner.interrupted, owner.desk === self, binding.wrappedValue.workspace == w,
                  binding.wrappedValue.chat == task.chat, !binding.wrappedValue.hasDraft,
                  self.handoffSnapshot(binding.wrappedValue).handoff == snapshot.handoff else { return }
            guard owner.recoveryBases.insert(needed.later?.key ?? needed.base).inserted else {
                self.stopResolution(id, "Conflict check failed again. Open Diff or message the worker.")
                return
            }
            binding.wrappedValue.workspace?.conflict = .init(head: needed.head, reviewBase: needed.base)
            self.resolveConflict(binding.wrappedValue, checks: checks, harnesses: owner.harnesses, reduced: owner.reduced,
                                 later: needed.later)
        }, operation: { [weak self] git in
            func current() -> Bool {
                DispatchQueue.main.sync {
                    guard let self, queue.current === owner, !owner.interrupted, owner.desk === self,
                          self.gitJobs[id] != nil, self.runs.folder == project,
                          self.workflowURL != nil, self.saveError == nil, !self.live.publishing,
                          self.managesWorktrees, let latest = self.task(id), latest.allowEdits, !latest.solo,
                          !self.queued(id), !self.live.owns(id), latest.workerPrompt == task.workerPrompt,
                          latest.workspace == w, latest.chat == task.chat, !latest.answering, !latest.hasDraft,
                          self.handoffSnapshot(latest).handoff == snapshot.handoff,
                          !self.hasPendingEdits(id) else { return false }
                    let linked = self.nodes.filter { $0.role == .review && $0.checks(id) }
                    return linked.count == checks.count && checks.allSatisfy { check in
                        linked.contains { check.matchesAssessment($0) }
                    }
                }
            }
            // A failed ordinary follow-up has no merge to reconstruct. Retry its
            // existing publication only when the owner has queued this exact task.
            if !task.pendingResolution {
                return try git.publish(w, title: title, current: current)
            }
            var updated = try git.recover(w, title: title, reports: reports, later: later, current: current)
            updated.recoveredTurn = task.chat.count
            return updated
        }) { [weak self] _ in
            guard let self, queue.current === owner, owner.desk === self, let latest = self.task(id),
                  latest.chat == task.chat, self.handoffSnapshot(latest).handoff == snapshot.handoff,
                  let index = task.chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }) else { return }
            self.binding(id)?.wrappedValue.activity = "Ready for acceptance"
            self.conflictReviews[id] = ConflictReview(task: latest, report: report)
            self.didPrepareHandoff(id, index: index, harnesses: owner.harnesses, recovered: true)
            self.flushWorkflow()
            self.resumeConflictReviews(id)
        }
    }

    static let finishingResearchStatus = "Checking worktree…"

    func finishResearch(_ id: String, reduced: Bool, harnesses: Harnesses) {
        guard let task = task(id), canFinish(task), let w = task.workspace, w.research, let root = runs.folder else { return }
        let git = TaskGit(project: root, run: gitCommand)
        gitJob(id, status: Self.finishingResearchStatus, operation: { try $0.verifyResearch(w) }) { [weak self] _ in
            guard let self else { return }
            // Only the foreground board can move a queued request to a new
            // worker. Keep the Handoff intact if ownership changed mid-check.
            if self.live.publishing, self.followups.contains(where: { $0.target == id && $0.afterMerge == .nextTask }) {
                self.binding(id)?.wrappedValue.activity = "Ready for acceptance"
                return
            }
            self.finishAccepted(id, reduced: reduced, harnesses: harnesses)
            guard self.task(id) == nil, !task.chat.contains(where: { turn in
                if turn.files.contains(where: { $0.pathComponents.starts(with: w.folder.pathComponents) }) { return true }
                if case let .handoff(report) = turn.flow { return !report.artifacts.isEmpty }
                return false
            }) else { return }
            DispatchQueue.global(qos: .utility).async { try? git.removeEmptyResearch(w) }
        }
    }

    func mergeBlocker(_ task: BoardTask) -> String? {
        guard !canAcceptHandoff(task) else { return nil }
        let checks = nodes.filter { $0.checks(task.id) && !isDesignReview($0) }
        if let node = checks.first(where: { node in
            guard node.role == .review, let verdict = node.results[task.id] else { return false }
            return verdict.revision == task.chat.count && verdict.status == .changes
        }) {
            return (node.name.isEmpty ? "Review" : node.name) + " · Needs work. Send feedback to the worker."
        }
        if task.hasDraft { return "Send or clear the feedback before merging." }
        if let node = checks.first(where: { $0.results[task.id]?.status == .running }) {
            return "Waiting for " + (node.name.isEmpty ? node.role.rawValue : node.name)
        }
        if let node = checks.first(where: { $0.role == .review && !$0.approved(task) }) {
            return "Approval required · " + (node.name.isEmpty ? "Review" : node.name)
        }
        return "Waiting for the worker."
    }

    // Admission may start the required checks. Only canFinish permits completion.
    func canAcceptHandoff(_ task: BoardTask) -> Bool {
        guard task.buildHandoff else { return canFinish(task) }
        guard task.handoff != nil, !task.hasDraft, !task.answering, !task.readyToStart,
              !agentOccupied(task.id), !queued(task.id), !hasPendingEdits(task.id),
              !nodes.contains(where: { $0.results[task.id]?.status == .running }) else { return false }
        if task.workspace?.head == nil { return recoveryBlocker(task) == nil }
        guard task.workspace?.hasPR == true else { return false }
        return nodes.allSatisfy { node in
            guard node.role == .review, node.checks(task.id), !isDesignReview(node), !node.approved(task) else { return true }
            if let result = node.results[task.id], result.revision == task.chat.count, result.status == .changes { return false }
            return node.member != nil && !node.usesPaidModel
        }
    }

    fileprivate func beginQueuedMerge(_ entry: AppMergeQueue.Entry) {
        guard let task = task(entry.task.id), let report = task.handoff else { mergeQueue.settled(entry); return }
        if task.workspace?.head == nil {
            publishQueuedChanges(task)
        } else if entry.reworked || !canFinish(task) {
            // Automatic revisions can go straight to Done without opening the
            // envelope. Use the same durable board capture as conflict reviews
            // before Git removes the only checkout containing their files.
            for i in nodes.indices where nodes[i].role == .review && nodes[i].checks(task.id) {
                if let result = nodes[i].results[task.id], [.failed, .stopped, .timedOut].contains(result.status) {
                    nodes[i].results[task.id] = nil
                }
            }
            conflictReviews[task.id] = ConflictReview(task: task, report: report)
            resumeConflictReviews(task.id)
        } else {
            performMerge(task.id, reduced: entry.reduced, harnesses: entry.harnesses)
        }
        mergeQueue.settled(entry)
    }

    func mergeTask(_ id: String, reduced: Bool, harnesses: Harnesses = .shared) {
        guard let task = task(id), canAcceptHandoff(task), let w = task.workspace, w.hasPR || task.buildHandoff else { return }
        guard gitJobs[id] == nil, !live.owns(id), runs.folder != nil else { return }
        if w.buildsApp {
            mergeQueue.submit(.init(self, task: task, harnesses: harnesses, reduced: reduced))
        } else {
            performMerge(id, reduced: reduced, harnesses: harnesses)
        }
    }

    fileprivate func performMerge(_ id: String, reduced: Bool, harnesses: Harnesses, review: ConflictReview? = nil) {
        guard let task = task(id), let w = task.workspace else { return }
        // An ordinary Merge can also outlive Undo, even after GitHub has
        // accepted the request. Retain the approved board through cleanup.
        let board = review?.board ?? saveHandoff?(task)
        if saveHandoff != nil && board == nil {
            stopResolution(id, "Could not save the Handoff. Open it before merging.")
            return
        }
        let queue = mergeQueue
        let owner = w.buildsApp ? queue.current : nil
        let initial = owner?.task.workspace == w || (owner?.task.workspace?.head == nil &&
            owner?.task.pendingResolution == false && review?.request == nil)
        let request = w.buildsApp ? UUID() : nil
        if let request {
            beginRequest(request, from: id, to: Self.buildID, route: .creation(id, Self.buildID))
        }
        conflictReviews[id] = nil
        conflictConsents[id] = nil
        let checks = nodes.filter { $0.role == .review && $0.checks(id) }
        let enqueue = enqueueBuild
        let verification: TaskGit.Submission?
        if unconfirmedMerges[id] == w { verification = .sentHere }
        else if task.gitFailure?.hasPrefix("Merge unknown") == true { verification = .unknown }
        else if followups.contains(where: { lateInterrupt($0, for: id) }) { verification = .verifyOpen }
        else { verification = nil }
        let approval = owner ?? AppMergeQueue.Entry(self, task: task, harnesses: harnesses, reduced: reduced)
        func approvalCurrent(on desk: TaskDesk) -> Bool {
            guard desk.merging(id), desk.task(id)?.workspace == w, !desk.hasPendingEdits(id),
                  !desk.followups.contains(where: { desk.lateInterrupt($0, for: id) }),
                  owner == nil || (queue.current === owner && owner?.desk === desk) else { return false }
            if let review {
                guard review.board?.present() == true, review.current(on: desk) else { return false }
            } else if !approval.valid(on: desk, merging: true) { return false }
            return desk.nodes.filter { $0.checks(id) }.allSatisfy {
                $0.results[id]?.status != .running && ($0.role == .report || desk.isDesignReview($0) || $0.approved(task))
            }
        }
        gitJob(id, status: Self.mergingStatus, stage: .merge, settled: {
            if let owner { queue.settled(owner) }
        }, failed: { [weak self] error in
            if let request { self?.traffic.cancel(request) }
            guard let self else { return }
            self.mergeSent.remove(id)
            if error.localizedDescription.hasPrefix(TaskGit.unverifiedPR) {
                self.unconfirmedMerges[id] = nil
                if let number = w.number {
                    for i in self.followups.indices where self.followups[i].target == id &&
                        self.followups[i].mode == .interrupt && self.followups[i].afterMerge == nil {
                        self.followups[i].afterMerge = .pull(w.key, number)
                    }
                }
            } else if error is TaskGit.Conflict || error.localizedDescription.hasPrefix("Not merged · ") {
                self.unconfirmedMerges[id] = nil
                self.releaseLateInterrupts(id, harnesses: harnesses)
            }
            guard owner?.interrupted != true, !self.hasPendingEdits(id),
                  error is TaskGit.Conflict, w.buildsApp else { return }
            guard initial else {
                self.stopResolution(id, "Conflict persists. Check the latest PR.")
                return
            }
            self.resolveConflict(task, checks: checks, harnesses: harnesses, reduced: reduced)
        }, operation: { [weak self] git in
            let result = try git.merge(w, checkLatestMain: initial, verifySubmission: verification, continuation: {
                DispatchQueue.main.sync {
                    guard let self else { return false }
                    return approvalCurrent(on: self)
                }
            }) {
                DispatchQueue.main.sync {
                    // A reviewer can be added between the last read and this claim.
                    guard let self, approvalCurrent(on: self) else { return false }
                    self.mergeSent.insert(id)
                    self.unconfirmedMerges[id] = w
                    return true
                }
            }
            if let build = result {
                DispatchQueue.main.async { [build] in
                    var build = build
                    let source = self?.task(id) ?? task
                    build.taskTitle = source.shownTitle
                    build.caller = ExplorerCaller(id: id, name: source.shownTitle, mark: source.shownMark)
                    if let self, self.live.publishing {
                        self.live.mergeCaller = build.caller
                        self.live.nextMerge = build.merge
                        self.live.mergeTitle = build.taskTitle
                        self.live.mergeNumber = build.number
                    } else { enqueue(build) }
                }
            }
            return w
        }) { [weak self] _ in
            if let request { self?.traffic.reply(request) }
            guard let self else { return }
            self.mergeSent.remove(id)
            self.unconfirmedMerges[id] = nil
            // GitHub may have merged this same commit outside the app while
            // the initial read was in flight. Its worktree is no longer usable.
            if let number = w.number {
                for i in self.followups.indices where self.followups[i].target == id && self.followups[i].afterMerge == nil {
                    self.followups[i].afterMerge = .pull(w.key, number)
                }
            }
            self.reworkMerges[id] = nil
            self.finishAccepted(id, reduced: reduced, merged: w, harnesses: harnesses)
            if self.task(id) == nil { board?.archiveIfMissing() }
        }
    }
}

// Only GitHub's structured conflict verdict on the validated PR permits a worker turn.
// CLI diagnostics, model output and persisted tasks cannot create this permission.
extension TaskGit {
    struct Conflict: LocalizedError {
        var errorDescription: String? { "Not merged · " + Issue.conflict.rawValue }
    }

    // Keep every byte Git merged without help, including separate edits in a
    // conflicted file. Match whole lines, preserving blank lines and final LF.
    struct ConflictFile {
        private struct Region {
            let ours, theirs, following: [Data]
        }
        let mode: String
        private let prefix: [Data]
        private let regions: [Region]

        private static func lines(_ text: String) -> [Data]? {
            guard !text.contains("\0"), !text.contains("\u{fffd}") else { return nil }
            return text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        }

        private static func marker(_ line: Data) -> Bool {
            ["<<<<<<<", "=======", ">>>>>>>", "|||||||"].contains { line.starts(with: $0.utf8) }
        }

        init?(_ text: String, mode: String) {
            guard mode == "100644" || mode == "100755", let lines = Self.lines(text) else { return nil }
            self.mode = mode
            var input = lines[...]
            func section() -> [Data] {
                let body = input.prefix { !Self.marker($0) }
                input.removeFirst(body.count)
                return Array(body)
            }
            prefix = section()
            var parts = [Region]()
            while !input.isEmpty {
                guard input.removeFirst().starts(with: "<<<<<<< ".utf8) else { return nil }
                let ours = section()
                guard input.popFirst() == Data("=======".utf8) else { return nil }
                let theirs = section()
                guard input.popFirst()?.starts(with: ">>>>>>> ".utf8) == true else { return nil }
                parts.append(Region(ours: ours, theirs: theirs, following: section()))
            }
            guard !parts.isEmpty else { return nil }
            regions = parts
        }

        func accepts(_ resolved: String) -> Bool {
            guard let lines = Self.lines(resolved), !lines.contains(where: Self.marker),
                  lines.starts(with: prefix) else { return false }
            var rest = lines.dropFirst(prefix.count)
            for (index, region) in regions.enumerated() {
                let anchor = region.following
                let end: Int
                if index == regions.count - 1 {
                    guard rest.suffix(anchor.count).elementsEqual(anchor) else { return false }
                    end = rest.endIndex - anchor.count
                } else {
                    // A repeated or missing separator makes region boundaries uncertain.
                    guard !anchor.isEmpty else { return false }
                    let matches = rest.indices.lazy.filter { rest[$0...].starts(with: anchor) }.prefix(2)
                    guard matches.count == 1, let boundary = matches.first else { return false }
                    end = boundary
                }
                let replacement = rest[..<end]
                // A reviewed hunk may already be correct on either side. Require
                // intact surrounding lines, not a gratuitous rewrite of the hunk.
                guard !replacement.isEmpty || region.ours.isEmpty || region.theirs.isEmpty else { return false }
                rest = rest[(end + anchor.count)...]
            }
            return rest.isEmpty
        }
    }

    struct Resolution {
        let original: TaskWorkspace
        let base: String
        let conflicts: [String:ConflictFile]
        let unchangedIndex: Set<String>
    }

    private func index(_ w: TaskWorkspace, excluding files: Set<String>) throws -> Set<String> {
        let entries = try run("git", ["ls-files", "--stage", "-z"], w.folder)
        return Set(entries.components(separatedBy: "\0").filter { entry in
            guard let tab = entry.firstIndex(of: "\t") else { return !entry.isEmpty }
            return !files.contains(String(entry[entry.index(after: tab)...]))
        })
    }

    private func blob(_ tree: String, _ path: String, in dir: URL) throws -> (mode: String, hash: String) {
        let line = try run("git", ["--literal-pathspecs", "ls-tree", "-z", tree, "--", path], dir)
        let fields = line.prefix { $0 != "\t" }.split(separator: " ")
        guard fields.count == 3, fields[1] == "blob", line.hasSuffix("\t" + path + "\0") else {
            throw Failure("Missing conflict file. Check the task diff.")
        }
        return (String(fields[0]), String(fields[2]))
    }

    // A conflicting PR can keep reporting an older baseRefOid after main advances.
    // Pin the live branch for this resolution and recheck it before publishing and merging.
    private func mainTip() throws -> String {
        let line = try run("git", ["ls-remote", "--exit-code", "origin", "refs/heads/main"], project)
        guard line.range(of: "^[0-9a-f]{40}\trefs/heads/main$", options: .regularExpression) != nil else {
            throw Failure("Cannot verify main. Check the remote branch.")
        }
        return String(line.prefix(40))
    }

    private func fetchMain(in dir: URL) throws -> String {
        // Only retry reads, before touching the index or starting a worker.
        for _ in 0..<2 {
            _ = try run("git", ["fetch", "--no-tags", "--no-recurse-submodules", "origin", "refs/heads/main"], dir)
            let base = try mainTip()
            if try run("git", ["rev-parse","FETCH_HEAD"], dir) == base { return base }
        }
        throw Failure("Main keeps changing. Retry Merge & Build.")
    }

    func prepareResolution(_ w: TaskWorkspace) throws -> Resolution {
        guard w.buildsApp, w.hasPR else {
            throw Failure("Invalid merge base. Check the PR.")
        }
        try validate(w)
        try clean(w)
        let p = try pull(w)
        guard p.state == "OPEN", p.mergeable == "CONFLICTING" else {
            throw Failure("PR changed. Check the latest Handoff.")
        }
        let dir = w.folder
        let base = try fetchMain(in: dir)
        // Only a genuine unresolved index from this exact main is eligible.
        // Leave the merge uncommitted for the worker and disable cached resolution.
        try beginMerge(base, in: dir)
        let names = try run("git", ["diff","--name-only","--diff-filter=U","-z"], dir)
        let files = Set(names.components(separatedBy: "\0").filter { !$0.isEmpty })
        guard !files.isEmpty, !names.contains("\u{fffd}"),
              try run("git", ["rev-parse", "MERGE_HEAD"], dir) == base else {
            throw Failure("Unconfirmed conflict. Check the task worktree.")
        }
        // ort writes AUTO_MERGE before handing the worktree to the worker.
        return try scope(w, base: base, tree: "AUTO_MERGE", files: files)
    }

    private func beginMerge(_ base: String, in dir: URL) throws {
        do {
            _ = try run("git", ["-c","rerere.enabled=false","-c","merge.conflictStyle=merge",
                                "merge","--strategy=ort","--no-ff","--no-commit",
                                "--no-overwrite-ignore","--no-edit",base], dir)
        } catch let failure as Failure where failure.issue == .timeout { throw failure }
        catch { /* a conflicted merge exits nonzero */ }
    }

    private func scope(_ w: TaskWorkspace, base: String, tree: String, files: Set<String>) throws -> Resolution {
        var conflicts = [String:ConflictFile]()
        for path in files {
            let original = try blob(tree, path, in: w.folder)
            guard let content = try? run("git", ["cat-file", "blob", original.hash], w.folder),
                  let conflict = ConflictFile(content, mode: original.mode) else {
                throw Failure("Ambiguous conflict. Check the task worktree.")
            }
            conflicts[path] = conflict
        }
        return try Resolution(original: w, base: base, conflicts: conflicts, unchangedIndex: index(w, excluding: files))
    }

    private func verifyResolution(_ r: Resolution, workspace w: TaskWorkspace) throws {
        var expected = r.original
        expected.head = nil
        if w.conflict != nil { expected.conflict = .init(head: r.original.head) }
        guard expected == w, try run("git", ["rev-parse","HEAD"], w.folder) == r.original.head,
              try run("git", ["rev-parse","MERGE_HEAD"], w.folder) == r.base else {
            throw Failure("Merge inputs changed. Check the task worktree.")
        }
        let p = try pull(r.original)
        guard p.state == "OPEN", try mainTip() == r.base else {
            throw Failure("PR changed. Check the latest Handoff.")
        }
    }

    private func checkScope(_ r: Resolution, verifiedFiles: [String:String]?) throws -> String {
        let w = r.original
        let files = Set(r.conflicts.keys)
        let tree = try run("git", ["write-tree"], w.folder)
        guard try index(w, excluding: files) == r.unchangedIndex,
              try run("git", ["ls-files","-u","-z"], w.folder).isEmpty else {
            throw Failure("Unexpected edits. Check the conflict files.")
        }
        try checkFiles(r, tree: tree, verifiedFiles: verifiedFiles, diff: ["--cached"])
        guard try run("git", ["write-tree"], w.folder) == tree else {
            throw Failure("Index changed. Check the task diff.")
        }
        return tree
    }

    private func checkFiles(_ r: Resolution, tree: String, verifiedFiles: [String:String]?, diff: [String]) throws {
        let w = r.original
        let files = Set(r.conflicts.keys)
        guard let verifiedFiles, Set(verifiedFiles.keys) == files else {
            throw Failure("Missing file hashes. Ask the worker to review the resolution.")
        }
        for (path, conflict) in r.conflicts {
            let staged = try blob(tree, path, in: w.folder)
            guard conflict.mode == staged.mode, let verified = verifiedFiles[path],
                  verified.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
                  staged.hash == verified else {
                throw Failure("Files changed after review. Ask the worker to review the resolution again.")
            }
            guard let content = try? run("git", ["cat-file", "blob", staged.hash], w.folder),
                  conflict.accepts(content) else {
                throw Failure("Conflict edits changed or dropped other lines. Check the task diff.")
            }
        }
        do {
            _ = try run("git", ["--literal-pathspecs", "diff"] + diff + ["--check", "--"] + files.sorted(), w.folder)
        } catch { throw Failure("Conflict markers or whitespace remain. Check the task diff.") }
    }

    // Poll only read-only verification. Never repeat a GitHub mutation.
    private func checkedPull(_ w: TaskWorkspace, first: Pull? = nil, main: inout String?, current: () -> Bool) throws -> Pull {
        let until = ContinuousClock.now + .seconds(600)
        var initial = first
        while current() {
            let p = try initial ?? pull(w, checks: true)
            initial = nil
            guard p.state == "OPEN" else { throw Failure("PR changed. Check the latest diff.") }
            if w.buildsApp {
                let tip = try mainTip()
                guard main == nil || main == tip else { throw Failure("PR or main changed. Check the latest diff.") }
                main = tip
            }
            guard p.mergeable != "CONFLICTING" else { throw Conflict() }
            guard p.reviewDecision != "CHANGES_REQUESTED", p.reviewDecision != "REVIEW_REQUIRED" else {
                throw Failure(.rules)
            }
            guard let checks = p.statusCheckRollup else { throw Failure(.checks) }
            guard checks.allSatisfy({ $0.passed || $0.waiting }) else { throw Failure(.checks) }
            // After 'pr ready', a stale draft response cannot authorize a merge.
            if p.mergeable == "MERGEABLE", checks.allSatisfy(\.passed) {
                if p.isDraft, first?.isDraft == true, ["CLEAN", "HAS_HOOKS", "DRAFT"].contains(p.mergeStateStatus) { return p }
                if !p.isDraft, ["CLEAN", "HAS_HOOKS"].contains(p.mergeStateStatus) { return p }
            }
            if p.mergeStateStatus == "BLOCKED", checks.allSatisfy(\.passed) { throw Failure(.rules) }
            guard current() else { break }
            guard ContinuousClock.now < until else { throw Failure(.checks) }
            Thread.sleep(forTimeInterval: 5)
        }
        throw Failure("Task changed. Check the latest Handoff.")
    }
}

extension TaskGit {
    // A follow-up may have changed files on top of a verified conflict index.
    // Its receipt cannot replace the original three-way verification.
    struct LaterEdits: Equatable {
        let tree: String
        let files: Set<String>
        static func key(for tree: String) -> String { "edits:" + tree }
        var key: String { Self.key(for: tree) }
    }

    struct ReviewNeeded: LocalizedError {
        let head, base: String
        let reason: String
        var later: LaterEdits? = nil
        var errorDescription: String? { "Not merged · " + reason }
    }

    // Neither an already staged index nor a report supplied by a worker can
    // establish the original set of conflicts. Reproduce ort from the parents.
    private static let mergeTreeCommand = ["-c", "merge.conflictStyle=merge", "merge-tree",
                                           "--write-tree", "--name-only", "--no-messages", "-z"]
    private struct MergeTree {
        let tree: String
        let files: Set<String>
    }

    private func mergeTree(_ head: String, _ base: String, in dir: URL) throws -> MergeTree {
        let output = try run("git", Self.mergeTreeCommand + [head, base], dir)
        let fields = output.split(separator: "\0").map(String.init)
        guard let tree = fields.first, Self.oid(tree), !output.contains("\u{fffd}") else {
            throw Failure("Cannot reconstruct this merge. Check the task worktree.")
        }
        return MergeTree(tree: tree, files: Set(fields.dropFirst()))
    }

    fileprivate static func oid(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    }

    private func editedPaths(_ diff: [String], in dir: URL) throws -> Set<String> {
        let paths = try run("git", ["diff","--no-renames","--name-only","-z"] + diff, dir)
        guard !paths.contains("\u{fffd}") else { throw Failure("Unreadable file name. Check the task diff.") }
        return Set(paths.split(separator: "\0").map(String.init))
    }

    private func checkOutside(_ merge: MergeTree, diff: [String], in dir: URL) throws {
        guard try editedPaths(diff, in: dir).isSubset(of: merge.files) else {
            throw Failure("Edits outside the conflicts. Check the task diff before retrying.")
        }
    }

    private func recoveryPR(_ w: TaskWorkspace, current: () -> Bool = { true }) throws -> TaskWorkspace {
        guard w.buildsApp, w.head == nil, w.number != nil else { throw Failure("Check the task PR.") }
        try validate(w)
        var remote = w
        remote.head = try taskTip(w)
        if let old = w.conflict?.head, old != remote.head {
            guard try run("git", ["rev-parse","--revs-only","HEAD","MERGE_HEAD"], w.folder) == remote.head else {
                throw Failure("PR changed. Check the task branch.")
            }
        }
        guard try pull(remote, replacing: w.conflict?.head, current: current).state == "OPEN" else {
            throw Failure("PR changed. Check the task branch.")
        }
        return remote
    }

    // Called only for a conflict reconstructed inside the active merge queue.
    func prepareRecheck(_ w: TaskWorkspace, later: LaterEdits? = nil) throws -> Resolution {
        let remote = try recoveryPR(w)
        guard let base = w.conflict?.reviewBase, Self.oid(base), remote.head == w.conflict?.head,
              try run("git", ["rev-parse","MERGE_HEAD"], w.folder) == base else {
            throw Failure("PR changed. Check the latest Handoff.")
        }
        let main = try fetchMain(in: w.folder)
        _ = try run("git", ["merge-base","--is-ancestor",base,main], w.folder)
        let head = try run("git", ["rev-parse","HEAD"], w.folder)
        let merge = try mergeTree(head, base, in: w.folder)
        guard !merge.files.isEmpty else { throw Failure("No conflicts. Check the latest Handoff.") }
        if let later {
            guard try run("git", ["write-tree"], w.folder) == later.tree,
                  try editedPaths([], in: w.folder) == later.files else {
                throw Failure("Later edits changed. Check the latest diff.")
            }
        }
        return try scope(w, base: base, tree: merge.tree, files: merge.files)
    }

    // Only an active Merge & Build can publish a stranded resolution. No
    // reset/abort, force push, PR creation, ready transition or merge on GitHub.
    func recover(_ w: TaskWorkspace, title: String, reports: [String:[Handoff]], forRework: Bool = false,
                 later: LaterEdits? = nil,
                 current: () -> Bool) throws -> TaskWorkspace {
        let remote = try recoveryPR(w, current: current)
        let dir = w.folder
        let main = try fetchMain(in: dir)
        let original = try run("git", ["rev-parse","HEAD"], dir)
        let pending = try? run("git", ["rev-parse","--verify","MERGE_HEAD"], dir)
        guard let published = remote.head, Self.oid(original),
              w.conflict?.head == nil || w.conflict?.head == published || (pending == nil && published == original)
        else { throw Failure("PR changed. Check the task branch.") }

        func checkCurrent(_ head: String) throws {
            try validate(w)
            guard try run("git", ["rev-parse","HEAD"], dir) == head,
                  try pull(remote, replacing: w.conflict?.head, current: current).state == "OPEN",
                  try mainTip() == main, current() else {
                throw Failure("Task, PR or main changed. Check the latest diff.")
            }
        }
        func reviewed(_ base: String, _ files: Set<String>) -> [String:String]? {
            guard let report = reports[base]?.last, report.verifiesConflict(files) else { return nil }
            return report.conflictFiles
        }

        func checkEdits(_ edits: LaterEdits, tree: String) throws {
            guard !edits.files.isEmpty, let hashes = reviewed(edits.key, edits.files),
                  try editedPaths([edits.tree, tree], in: dir) == edits.files else {
                throw Failure("Later edits do not match the reviewed files.")
            }
            for path in edits.files {
                let before = try blob(edits.tree, path, in: dir)
                let after = try blob(tree, path, in: dir)
                guard ["100644","100755"].contains(before.mode), before.mode == after.mode,
                      after.hash == hashes[path] else {
                    throw Failure("Later edits changed after review. Check the task diff.")
                }
            }
            _ = try run("git", ["diff","--check",edits.tree,tree], dir)
        }

        func checkUnstaged(_ edits: LaterEdits) throws {
            guard let hashes = reviewed(edits.key, edits.files),
                  try editedPaths([], in: dir) == edits.files,
                  try run("git", ["diff","--summary"], dir).isEmpty else {
                throw Failure("The follow-up diff changed. Check the reviewed files.")
            }
            for path in edits.files {
                guard try run("git", ["hash-object","--",path], dir) == hashes[path] else {
                    throw Failure("Later edits changed after review. Check the task diff.")
                }
            }
        }

        func commitEdits(_ edits: LaterEdits, after parent: String) throws -> String {
            try checkPaths(edits.files.joined(separator: "\0"))
            try checkCurrent(parent)
            guard try run("git", ["rev-parse","--revs-only","HEAD","MERGE_HEAD"], dir) == parent,
                  try run("git", ["ls-files","--others","--exclude-standard","-z"], dir).isEmpty else {
                throw Failure("Worktree changed. Check the reviewed files.")
            }
            // Git add is atomic. Resume only from the untouched parent index
            // or the complete reviewed tree. Never overwrite a partial stage.
            if try run("git", ["write-tree"], dir) == edits.tree {
                try checkUnstaged(edits)
                guard try run("git", ["write-tree"], dir) == edits.tree else { throw Failure("Index changed after review.") }
                _ = try run("git", ["--literal-pathspecs","add","--"] + edits.files.sorted(), dir)
            }
            let nextTree = try run("git", ["write-tree"], dir)
            try checkEdits(edits, tree: nextTree)
            try checkCurrent(parent)
            guard try run("git", ["rev-parse","--revs-only","HEAD","MERGE_HEAD"], dir) == parent,
                  try run("git", ["write-tree"], dir) == nextTree,
                  try editedPaths([], in: dir).isEmpty else { throw Failure("Index changed after review.") }
            _ = try run("git", ["commit","-m",title], dir)
            let next = try run("git", ["rev-parse","HEAD"], dir)
            guard try run("git", ["show","-s","--format=%P",next], dir) == parent,
                  try run("git", ["rev-parse",next + "^{tree}"], dir) == nextTree else {
                throw Failure("Follow-up changed. Check the task diff.")
            }
            return next
        }

        // A crash can land after commit, after incorporating a newer main, or
        // after push. Prove every local merge back to the exact PR predecessor.
        var cursor = original
        let predecessor = w.conflict?.head ?? published
        guard Self.oid(predecessor) else { throw Failure("Invalid PR revision. Check the task branch.") }
        _ = try run("git", ["merge-base","--is-ancestor",predecessor,original], dir)
        var incorporated: String?
        var verified = false
        var interruptedEdits: LaterEdits?
        let legacyPush = w.conflict?.head == nil && pending == nil && original == published
        while cursor != predecessor || (legacyPush && !verified) {
            let parents = try run("git", ["show","-s","--format=%P",cursor], dir).split(separator: " ").map(String.init)
            // A newer main can require another worker turn. Revalidate the
            // intervening follow-up, then prove its parent is a verified merge.
            if parents.count == 1, let parent = parents.first, Self.oid(parent), parent != predecessor,
               try run("git", ["show","-s","--format=%P",parent], dir).split(separator: " ").count == 2 {
                let before = try run("git", ["rev-parse",parent + "^{tree}"], dir)
                let edited = try editedPaths([parent, cursor], in: dir)
                try checkEdits(LaterEdits(tree: before, files: edited), tree: cursor)
                cursor = parent
                continue
            }
            guard parents.count == 2, parents.allSatisfy(Self.oid) else {
                throw Failure("Missing verified merge. Check the task branch.")
            }
            let prior = parents[0], base = parents[1]
            _ = try run("git", ["merge-base","--is-ancestor",base,main], dir)
            let merge = try mergeTree(prior, base, in: dir)
            let tree = try run("git", ["rev-parse",cursor + "^{tree}"], dir)
            if merge.files.isEmpty {
                guard tree == merge.tree else { throw Failure("Unexpected merge edits. Check the task diff.") }
            } else {
                try checkOutside(merge, diff: [merge.tree, tree], in: dir)
                let r = try scope(w, base: base, tree: merge.tree, files: merge.files)
                try checkFiles(r, tree: tree, verifiedFiles: reviewed(base, merge.files), diff: [prior, cursor])
                verified = true
                // The merge commit clears MERGE_HEAD before its reviewed child
                // exists. Bind a retry to this exact verified parent and PR.
                if cursor == original, pending == nil, !forRework,
                   let report = reports[LaterEdits.key(for: tree)]?.last {
                    guard w.conflict?.head == published, w.conflict?.reviewBase == base,
                          original != published, report.verifiedConflict, let hashes = report.conflictFiles,
                          !Set(hashes.keys).isSubset(of: merge.files) else {
                        throw Failure("Follow-up verification changed. Check the task diff.")
                    }
                    interruptedEdits = LaterEdits(tree: tree, files: Set(hashes.keys))
                }
            }
            if incorporated == nil { incorporated = base }
            cursor = prior
            if legacyPush && verified { break }
        }

        func finishLocal(_ head: String, base: String) throws -> String {
            guard Self.oid(base), try run("git", ["rev-parse","MERGE_HEAD"], dir) == base else {
                throw Failure("Merge inputs changed. Check the worktree.")
            }
            _ = try run("git", ["merge-base","--is-ancestor",base,main], dir)
            let merge = try mergeTree(head, base, in: dir)
            try checkOutside(merge, diff: ["--cached",merge.tree], in: dir)
            let edits = try editedPaths([], in: dir)
            let outside = !edits.isSubset(of: merge.files)
            // A correction may arrive before Git has staged any resolution.
            // Keep the working files intact for the separate later-edits review.
            let sealedIndex = try (forRework || outside) && !merge.files.isEmpty &&
                run("git", ["ls-files","-u","-z"], dir).isEmpty
            let split = outside && !sealedIndex
            if split {
                guard !forRework, later == nil, !merge.files.isEmpty else {
                    throw Failure("Edits outside the conflicts. Check the task diff before retrying.")
                }
                try checkPaths(edits.joined(separator: "\0"))
            }
            guard try run("git", ["ls-files","--others","--exclude-standard","-z"], dir).isEmpty else {
                throw Failure("Untracked files. Check the task worktree before retrying.")
            }
            let tree: String
            if merge.files.isEmpty {
                guard verified, try run("git", ["write-tree"], dir) == merge.tree else {
                    throw Failure("Unverified merge. Check the task diff.")
                }
                tree = merge.tree
            } else {
                let r = try scope(w, base: base, tree: merge.tree, files: merge.files)
                func review(_ reason: String) -> ReviewNeeded {
                    ReviewNeeded(head: published, base: base, reason: reason)
                }
                guard let hashes = reviewed(base, merge.files) else {
                    if sealedIndex { throw Failure("Missing verification for the staged resolution.") }
                    throw review("The worker needs to verify these conflicts against both branches.")
                }
                let staged = try run("git", ["ls-files","--stage","-z"], dir)
                var unresolved = Set<String>()
                for entry in staged.split(separator: "\0") {
                    let parts = entry.split(separator: "\t", maxSplits: 1)
                    guard parts.count == 2 else { continue }
                    let path = String(parts[1])
                    guard let conflict = r.conflicts[path] else { continue }
                    let fields = parts[0].split(separator: " ")
                    guard fields.last == "0" else { unresolved.insert(path); continue }
                    // A previous attempt can have staged a reviewed version
                    // before a correction. Never overwrite unrelated staged work.
                    guard fields.count == 3, fields[0] == conflict.mode,
                          !split || String(fields[1]) == hashes[path],
                          reports[base]?.contains(where: {
                              $0.verifiedConflict && $0.conflictFiles?[path] == String(fields[1])
                          }) == true else {
                        throw Failure("Staged content differs from the review. Check the task diff.")
                    }
                }
                if split {
                    // The reviewed blob contains only marker replacements. Never
                    // copy a combined working file over this intermediate version.
                    guard w.conflict?.reviewBase == base else {
                        throw review("Verify the conflict regions separately from the other edits.")
                    }
                    var args = ["update-index"]
                    for path in unresolved.sorted() {
                        guard let conflict = r.conflicts[path], let hash = hashes[path], Self.oid(hash),
                              let content = try? run("git", ["cat-file","blob",hash], dir),
                              conflict.accepts(content) else {
                            throw review("Verify the conflict regions separately from the other edits.")
                        }
                        args += ["--cacheinfo", conflict.mode + "," + hash + "," + path]
                    }
                    try checkCurrent(head)
                    guard !unresolved.isEmpty, try run("git", ["rev-parse","MERGE_HEAD"], dir) == base,
                          try run("git", ["ls-files","--stage","-z"], dir) == staged else {
                        throw Failure("Merge inputs changed. Check the worktree.")
                    }
                    _ = try run("git", args, dir)
                } else if !sealedIndex {
                    for path in merge.files {
                        guard try run("git", ["hash-object","--",path], dir) == hashes[path] else {
                            throw review("Files changed since review. Ask the worker to verify them again.")
                        }
                    }
                    try checkCurrent(head)
                    guard try run("git", ["rev-parse","MERGE_HEAD"], dir) == base else {
                        throw Failure("Merge inputs changed. Check the worktree.")
                    }
                    _ = try run("git", ["--literal-pathspecs","add","--"] + merge.files.sorted(), dir)
                }
                do { tree = try checkScope(r, verifiedFiles: hashes) }
                catch let failure as Failure where failure.issue == nil && !sealedIndex { throw review(failure.detail) }
                try checkOutside(merge, diff: [merge.tree, tree], in: dir)
                verified = true
            }
            if outside && !forRework {
                // Unmerged paths also appeared in the original diff. Review
                // exactly what remains, including edits in a resolved file.
                let remaining = try editedPaths([], in: dir)
                guard remaining.subtracting(merge.files) == edits.subtracting(merge.files) else {
                    throw Failure("The follow-up diff changed. Check the reviewed files.")
                }
                let scope = LaterEdits(tree: tree, files: remaining)
                try checkPaths(remaining.joined(separator: "\0"))
                guard let later else {
                    try checkCurrent(head)
                    throw ReviewNeeded(head: published, base: base, reason: "Verify edits outside the conflicts.", later: scope)
                }
                guard later == scope else {
                    throw Failure("The follow-up diff changed. Check the reviewed files.")
                }
                try checkUnstaged(later)
            } else if later != nil && base == pending {
                throw Failure("The follow-up diff changed. Check the reviewed files.")
            }
            try checkPaths(run("git", ["diff","--cached","--name-only","-z",base], dir))
            try checkCurrent(head)
            guard try run("git", ["rev-parse","MERGE_HEAD"], dir) == base,
                  try run("git", ["write-tree"], dir) == tree else {
                throw Failure("Merge changed. Check the latest diff.")
            }
            _ = try run("git", ["commit","-m",title], dir)
            let commit = try run("git", ["rev-parse","HEAD"], dir)
            guard try run("git", ["show","-s","--format=%P",commit], dir) == head + " " + base,
                  try run("git", ["rev-parse",commit + "^{tree}"], dir) == tree else {
                throw Failure("Merge changed. Check the parents and task diff.")
            }
            guard outside, let later else { return commit }
            return try commitEdits(later, after: commit)
        }

        var head = original
        guard later == nil || (pending != nil && !forRework) else { throw Failure("Merge inputs changed during review.") }
        if let pending {
            head = try finishLocal(head, base: pending)
            incorporated = pending
        } else if let interruptedEdits {
            head = try commitEdits(interruptedEdits, after: head)
        }
        guard verified else { throw Failure("Missing conflict verification. Check the worker’s report.") }
        if forRework, let incorporated {
            try checkCurrent(head)
            return TaskWorkspace(key: w.key, repository: w.repository, target: w.target, base: incorporated,
                                 number: w.number, head: nil, previousPRHead: published)
        }
        if incorporated != main {
            // The previous resolution is now a verified local parent. A new
            // conflict keeps it intact and requires its own review and hashes.
            try checkCurrent(head)
            var saved = w
            saved.head = head
            try clean(saved)
            try beginMerge(main, in: dir)
            head = try finishLocal(head, base: main)
        }
        let paths = try run("git", ["diff","--name-only","-z",main,head], dir)
        guard !paths.isEmpty else { throw Failure("No changes remain. Check the PR against main.") }
        try checkPaths(paths)
        try checkCurrent(head)
        let updated = TaskWorkspace(key: w.key, repository: w.repository, target: w.target, base: main,
                                    number: w.number, head: head)
        return try publishHead(updated, title: title, previous: published, checkedPR: remote, current: current)
    }
}

// Each worker turn belongs to a verified conflict within the owner's queue entry.
// No permission survives cancellation, tab close, or process restoration.
final class ConflictRequest {
    let task: BoardTask
    let choice: HarnessChoice
    let checks: [WorkflowNode]
    let harnesses: Harnesses
    let reduced: Bool
    let later: TaskGit.LaterEdits?
    var rechecking: Bool { task.workspace?.conflict?.reviewBase != nil && task.workspace?.head == nil }
    var cost: String { "Resolve conflicts via OpenRouter?\n" + choice.model + "\n" + String(task.shownTitle.prefix(100)) }

    init(_ task: BoardTask, choice: HarnessChoice, checks: [WorkflowNode], harnesses: Harnesses, reduced: Bool,
         later: TaskGit.LaterEdits? = nil) {
        self.task = task
        self.choice = choice
        self.checks = checks
        self.harnesses = harnesses
        self.reduced = reduced
        self.later = later
    }

    func prompt(base: String) -> String {
        if let later {
            return """
            Review the later edits on top of the verified staged resolution of main at \(base).
            Preserve the index, commits, branches and existing work. Do not stage or publish anything.
            Review git diff against the index, including every unstaged file, for this task's requests.
            Only correct issues in those existing edits. Do not expand the scope or change the file list.
            If any changes are unrelated, missing, or uncertain, ask a question instead of approving them.
            Before and after the final review, run git hash-object -- <path> on every unstaged file.
            If a hash changes, review the new diff. Include a top-level "conflictFiles" object mapping
            every unstaged file's repo-relative path to its reviewed Git blob hash (\(later.files.count) files).
            Record "checks":[{"criterion":"Conflict verification","result":"PASS"},{"criterion":"describe the verified follow-up","result":"PASS"}].
            Report PASS only after confirming the approved task and both branches' changes are preserved.
            """
        }
        let recovery = rechecking ? """
        Keep the existing resolution wherever it is correct. Some files may already be staged.
        Compare HEAD and MERGE_HEAD with AUTO_MERGE to find all original conflicts, including staged files.
        """ : ""
        let splitReview = rechecking ? """
        If unmerged paths coexist with tracked edits in other files, preserve all later edits for
        separate review. Instead of hashing the combined files, review temporary copies in an
        ignored folder. Use AUTO_MERGE with only the resolved regions substituted for each unmerged
        path and the exact index copy for already staged resolutions. Run git hash-object -w -- <copy>
        before and after review. Report those hashes under the original paths. Never stage changes.
        """ : ""
        return """
        Resolve the merge conflict for this task in its dedicated worktree. whycode prepared an uncommitted
        merge of main at \(base). Edit only conflicted files. Preserve the intent of both changes.
        Change only the text inside conflict markers. Preserve all surrounding lines exactly.
        Resolve each region individually. Keep a side unchanged if it already preserves both intents.
        Do not replace whole files with ours or theirs. Do not stage, commit, push or change refs.
        \(recovery)
        Review the resolved diff against both sides. Do not run builds or tests.
        Before and after reading the diff, run git hash-object -- <path> on each conflicted file.
        If the hashes change, review the new diff. Add a top-level "conflictFiles" object mapping
        every exact repo-relative conflicted path to the Git blob hash of the reviewed content.
        \(splitReview)
        For this resolution only, include a top-level "checks" array recording the code review:
        [{"criterion":"Conflict verification","result":"PASS"},{"criterion":"describe the edits preserved from both sides","result":"PASS"}].
        Report PASS only for a successful source review. If unsure or blocked, ask a question.
        """
    }

    func validWorker(on desk: TaskDesk) -> Bool {
        guard !desk.live.publishing, desk.managesWorktrees, desk.saveError == nil,
              let current = desk.task(task.id), current.allowEdits, !current.solo,
              current.workspace?.key == task.workspace?.key, current.workspace?.number == task.workspace?.number,
              current.workerPrompt == task.workerPrompt, choice == TaskDesk.workerChoice(task.id, harnesses, harnesses.store)
        else { return false }
        let linked = desk.nodes.filter { $0.role == .review && $0.checks(task.id) }
        return checks.count == linked.count && checks.allSatisfy { check in
            linked.contains { check.matchesAssessment($0) }
        }
    }
}

extension BoardTask {
    var pendingMergeNotice: String? {
        guard let message = gitFailure else { return nil }
        // Legacy recovery wrapped this error in "Not merged". Current scope
        // checks surface it directly. Never suppress a fresh verification failure.
        if message == "Not merged · Conflict edits changed or dropped other lines. Check the task diff." ||
            message.contains("Recheck the resolution") { return nil }
        return message
    }

    // Older workflows have the exact base only in whycode's conflict request.
    // Never use text in a worker answer or an ordinary message to select a ref.
    private func resolutionBase(_ turn: Exchange) -> String? {
        guard turn.resolvingConflict == true, turn.supportReply != true, turn.to.isEmpty else { return nil }
        if let base = turn.conflictBase { return base }
        let prefix = "Resolve the merge conflict for this task in its dedicated worktree. whycode prepared an uncommitted\nmerge of main at "
        // Stored conflict messages predate the change in product capitalization.
        guard turn.request.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else { return nil }
        return String(turn.request.dropFirst(prefix.count).prefix(40))
    }

    var pendingResolution: Bool {
        guard let w = workspace, w.buildsApp, w.number != nil, w.head == nil else { return false }
        if w.conflict != nil || workerExchange?.resolvingConflict == true ||
            gitFailure?.contains("Interrupted merge") == true || gitFailure?.contains("Checks incomplete") == true { return true }
        guard let index = chat.lastIndex(where: { $0.resolvingConflict == true }),
              index >= (w.recoveredTurn ?? 0), let base = resolutionBase(chat[index]) else { return false }
        return base != w.base
    }

    var resolutionReports: [String:[Handoff]] {
        var reports = [String:[Handoff]]()
        var active: String?
        var worker: HarnessChoice?
        for turn in chat.dropFirst(max(0, workspace?.recoveredTurn ?? 0)) {
            guard turn.supportReply != true, turn.to.isEmpty else { continue }
            if turn.resolvingConflict == true {
                active = resolutionBase(turn)
                worker = turn.worker
            }
            guard let active else { continue }
            guard case .handoff(let report) = turn.flow else {
                if turn.resolvingConflict == true { reports[active] = nil }
                continue
            }
            // A normal follow-up can carry the rechecked hashes. Plain prose
            // leaves the receipt intact, a later failed verification revokes it.
            guard turn.resolvingConflict == true || report.conflictFiles != nil ||
                    report.checks.contains(where: { $0.criterion == "Conflict verification" }) else { continue }
            if turn.worker == worker && report.valid {
                reports[active, default: []].append(report)
            } else { reports[active] = nil }
        }
        return reports
    }
}

extension Handoff {
    func verifiesConflict(_ files: Set<String>) -> Bool {
        guard verifiedConflict, let conflictFiles else { return false }
        return Set(conflictFiles.keys) == files && conflictFiles.values.allSatisfy(TaskGit.oid)
    }

    var verifiedConflict: Bool {
        questions?.isEmpty != false && conflictFiles?.isEmpty == false &&
        checks.filter { $0.criterion == "Conflict verification" }.count == 1 &&
        checks.count > 1 && checks.allSatisfy { $0.result == "PASS" }
    }
}

// Keep the verified board alive until the exact PR has been accepted.
struct ConflictBoard {
    let present: () -> Bool
    let archiveIfMissing: () -> Void
}

struct ConflictReview {
    var board: ConflictBoard?

    let task: BoardTask
    let report: Handoff
    var request: ConflictRequest?

    func current(on desk: TaskDesk) -> Bool {
        let id = task.id
        guard let owner = desk.mergeQueue.current, !owner.interrupted, desk.mergeQueue.owns(desk, id),
              desk.runs.folder == owner.project, desk.saveError == nil, !desk.live.publishing,
              let latest = desk.task(id), latest.workspace == task.workspace,
              latest.workerPrompt == owner.task.workerPrompt, latest.allowEdits == owner.task.allowEdits,
              latest.assessmentHandoff == report, desk.handoffSnapshot(latest).assessmentHandoff == report,
              !latest.hasDraft, !latest.answering, !desk.queued(id), !desk.live.owns(id),
              !desk.hasPendingEdits(id) else { return false }
        let linked = desk.nodes.filter { $0.role == .review && $0.checks(id) }
        guard linked.count == owner.checks.count, owner.checks.allSatisfy({ check in
            linked.contains { check.matchesAssessment($0) }
        }) else { return false }
        guard let request else { return latest.chat == task.chat }
        guard let workspace = task.workspace else { return false }
        return request.validWorker(on: desk) && latest.chat.dropLast().elementsEqual(request.task.chat) &&
            latest.chat.last?.worker == request.choice && latest.chat.last?.resolvingConflict == true &&
            latest.chat.last?.request == request.prompt(base: workspace.base) && latest.chat.last?.files.isEmpty == true
    }
}

extension TaskDesk {
    func stopResolution(_ id: String, _ reason: String) {
        conflictConsents[id] = nil
        conflictReviews[id] = nil
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].gitFailure = "Not merged · " + reason
        tasks[i].activity = reason
        flushWorkflow()
    }

    private func resolveConflict(_ task: BoardTask, checks: [WorkflowNode],
                                 harnesses: Harnesses, reduced: Bool, later: TaskGit.LaterEdits? = nil) {
        guard let choice = task.workerExchange?.worker,
              choice == Self.workerChoice(task.id, harnesses, harnesses.store) else {
            stopResolution(task.id, "Conflict. Restore the original worker model.")
            return
        }
        let request = ConflictRequest(task, choice: choice, checks: checks, harnesses: harnesses, reduced: reduced, later: later)
        conflictConsents[task.id] = request
        if choice.usesAPI {
            binding(task.id)?.wrappedValue.gitFailure = "Not merged · Conflict. Confirm the worker API request."
        } else { startResolution(request) }
    }

    func declineConflict(_ request: ConflictRequest) {
        guard conflictConsents[request.task.id] === request else { return }
        stopResolution(request.task.id, "API request declined. Retry from Handoff.")
    }

    func startResolution(_ request: ConflictRequest) {
        let id = request.task.id
        guard conflictConsents[id] === request else { return }
        conflictConsents[id] = nil
        guard request.validWorker(on: self), let task = task(id), task.chat == request.task.chat,
              task.workspace == request.task.workspace, !queued(id),
              request.rechecking ? task.pendingResolution && recoveryBlocker(task) == nil : canFinish(task) else {
            stopResolution(id, "Conflict. Check worker permissions and review.")
            return
        }
        let startup = WorkerStartup()
        startup.conflict = request
        prepareTask(id, choice: request.choice, harnesses: request.harnesses, store: request.harnesses.store, startup: startup)
    }

    func resumeConflictReviews(_ id: String) {
        guard var review = conflictReviews[id], let task = task(id), task.handoff != nil else { return }
        guard let owner = mergeQueue.current, review.current(on: self) else {
            stopResolution(id, "Task changed. Check the latest Handoff.")
            return
        }
        for node in nodes where node.checks(id) && node.role == .review && !isDesignReview(node) && !node.approved(task) {
            if let result = node.results[id], result.revision == task.chat.count {
                if result.status == .running { continue }
                conflictReviews[id] = nil
                return
            }
            // A bound Review belongs to its trigger, even when paused, declined
            // or skipped by scope. Never replace that decision with a plain run.
            if triggers.bindings.contains(where: {
                $0.to == node.id && ($0.from == id || $0.from == Self.tasksPortID)
            }) { continue }
            // Paid checks keep the normal Review confirmation and gate.
            if !node.usesPaidModel && canRunCheck(node.id, task: id, harnesses: owner.harnesses) {
                runNode(node.id, task: id, harnesses: owner.harnesses)
            }
        }
        guard !triggers.events.contains(where: { $0.from == id && triggers.approvals[$0.id] != nil }) else { return }
        guard canFinish(task) else {
            // A paused, skipped or unavailable check needs a new owner decision.
            if !nodes.contains(where: { $0.results[id]?.status == .running }) {
                stopResolution(id, "A required check could not run. Check the linked node.")
            }
            return
        }
        guard let board = saveConflictHandoff?(task) else {
            stopResolution(id, "Could not save the revised Handoff. Open it before merging.")
            return
        }
        review.board = board
        performMerge(id, reduced: owner.reduced, harnesses: owner.harnesses, review: review)
    }
}
