import AppKit
import Observation

/// Only the app's own GitHub repository can trigger a local application update.
struct AppBuild: Codable, Equatable {
    let project: URL
    let merge: String
    var taskTitle: String? = nil
    var number: Int? = nil
    var caller: ExplorerCaller?
    static let repository = "AbsoluteMode/whycode"
    static let installed = URL(fileURLWithPath: "/Applications/whycode.app")
    static let markerKey = "whycodeBuild"

    // Reuse the existing journals on case-sensitive volumes.
    static let supportDirectory: URL = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = root.appendingPathComponent("whycode", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) { return folder }
        let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        return entries?.first {
            $0.lastPathComponent.caseInsensitiveCompare("whycode") == .orderedSame &&
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        } ?? folder
    }()

    static let identifier = "com.rootwise.whycode.next"
    static func afterMerge(_ workspace: TaskWorkspace, commit: String?, project: URL) throws -> Self? {
        guard workspace.buildsApp else { return nil }
        guard let commit, valid(commit) else { throw TaskGit.Failure("Commit unavailable. Recheck the PR on GitHub.") }
        return Self(project: project, merge: commit, number: workspace.number)
    }

    private static func valid(_ sha: String) -> Bool {
        sha.utf8.count == 40 && sha.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Build a clean export. Never run make in a user's checkout or in a worker's tree.
    /// Two merges may finish in reverse order. Always pick a main containing the merge.
    func export(to source: URL, after installedRevision: String? = nil, git: TaskGit.Command = TaskGit.execute) throws -> String {
        guard Self.valid(merge) else { throw TaskGit.Failure("Invalid merge commit.") }
        let remote = try git("git", ["remote","get-url","origin"], project)
        guard GitDiff.web(remote: remote)?.absoluteString.lowercased() == "https://github.com/" + Self.repository.lowercased()
        else { throw TaskGit.Failure("whycode origin changed.") }
        let ref = "refs/remotes/origin/main"
        _ = try git("git", ["fetch","--no-tags","--no-recurse-submodules","origin","refs/heads/main:" + ref], project)
        let tip = try git("git", ["rev-parse","--verify",ref + "^{commit}"],project)
        guard Self.valid(tip) else { throw TaskGit.Failure("Invalid main commit.") }
        _ = try git("git", ["merge-base","--is-ancestor",merge,tip],project)
        if let installedRevision, installedRevision != merge {
            guard Self.valid(installedRevision) else { throw TaskGit.Failure("Invalid installed revision.") }
            _ = try git("git", ["merge-base","--is-ancestor",installedRevision,tip],project)
        }
        let archive = source.deletingLastPathComponent().appendingPathComponent("source.tar")
        _ = try git("git", ["archive","--format=tar","--output=" + archive.path,tip],project)
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:false)
        try Self.run("/usr/bin/tar", ["-xf", archive.path], in: source)
        return tip
    }

    static func run(_ path: String, _ args: [String], in directory: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath:path)
        p.arguments = args
        p.currentDirectoryURL = directory
        p.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":NSHomeDirectory(),
                         "TMPDIR":NSTemporaryDirectory(),"LANG":"en_US.UTF-8"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+600,execute:timeout)
        defer { timeout.cancel() }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw TaskGit.Failure("Build tool failed.")
        }
    }

    static func verify(_ app: URL, marker: String? = nil) throws {
        let contents = app.appendingPathComponent("Contents")
        // A signed rollback bundle can still have the old executable casing.
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let name = info["CFBundleExecutable"] as? String,
              name == "whycode" || (marker == nil && name.caseInsensitiveCompare("whycode") == .orderedSame)
        else { throw TaskGit.Failure("Unexpected whycode application bundle.") }
        let executable = contents.appendingPathComponent("MacOS").appendingPathComponent(name)
        guard [app, contents, executable.deletingLastPathComponent(), executable].allSatisfy({
                  (try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false
              }),
              marker == nil || info[markerKey] as? String == marker,
              info["CFBundleIdentifier"] as? String == identifier,
              FileManager.default.isExecutableFile(atPath:executable.path) else {
            throw TaskGit.Failure("Unexpected whycode application bundle.")
        }
        try run("/usr/bin/codesign", ["--verify","--strict",app.path], in: app.deletingLastPathComponent())
    }

    typealias Candidate = (app: URL, marker: String)

    func stage(after installedRevision: String?, installing: () throws -> Void) throws -> Candidate {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:scratch) }
        let source = scratch.appendingPathComponent("src")
        let revision = try export(to: source, after: installedRevision)
        // The build signs this marker. Keep project paths and task titles out of the bundle.
        let marker = revision + "-" + UUID().uuidString
        try Self.run("/usr/bin/plutil", ["-insert", Self.markerKey, "-string", marker, "Info.plist"], in:source)
        try Self.run("/usr/bin/make", ["build"], in:source)
        let app = source.appendingPathComponent(".build/whycode.app")
        try Self.verify(app)
        try installing()
        let stage = Self.installed.deletingLastPathComponent().appendingPathComponent(".whycode-" + UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let candidate = stage.appendingPathComponent("whycode.app")
            try fm.copyItem(at:app,to:candidate)
            try Self.verify(candidate, marker: marker)
            return (candidate, marker)
        } catch { try? fm.removeItem(at:stage); throw error }
    }

    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path,b.path,UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
    }
}

/// SwiftUI's single Window can request termination as the replacement opens.
/// The outgoing process still owns the live harnesses until its final publication.
@MainActor final class UpdateLifecycle: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppUpdates.shared.holdingForTransfer ? .terminateCancel : .terminateNow
    }
}

struct BuildStatus: Equatable {
    enum Phase { case idle, building, installing, restarting, installed, failed }
    enum Step: String, Codable {
        case building, installing, restarting
        var failure: String {
            switch self {
            case .building: "Build failed"
            case .installing: "Install failed"
            case .restarting: "Restart failed"
            }
        }
        var advice: String {
            switch self {
            case .building: "Check the main build, then retry."
            case .installing: "Check write access to Applications."
            case .restarting: "Reopen whycode from Applications."
            }
        }
    }
    var phase: Phase
    var title: String?
    var number: Int?
    var revision: String?
    var error: String?
    var failedStep: Step?
    var caller: ExplorerCaller?
    var activeCaller: ExplorerCaller? {
        switch phase {
        case .building, .installing, .restarting: caller
        default: nil
        }
    }
}

@Observable final class AppUpdates {
    static let shared: AppUpdates = {
        guard Bundle.main.bundleURL.standardizedFileURL.path == AppBuild.installed.path,
              Bundle.main.bundleIdentifier == AppBuild.identifier else {
            return AppUpdates(file: nil, marker: nil)
        }
        return AppUpdates(file: AppBuild.supportDirectory.appendingPathComponent("build.json"),
                              marker: Bundle.main.infoDictionary?[AppBuild.markerKey] as? String)
    }()

    private struct Receipt: Codable {
        let build: AppBuild
        var marker: String?
        var error: String?
        var step: BuildStatus.Step?
        var resumed: Bool?
        var current: BuildStatus.Step { step ?? (marker == nil ? .building : .restarting) }
        var revision: String? { marker.map { String($0.prefix(40)) } }
    }
    private struct Journal: Codable {
        var installed: Receipt?
        var pending: Receipt?
    }

    private let file: URL?
    typealias Stage = (AppBuild, String?, () throws -> Void) throws -> AppBuild.Candidate
    private let stage: Stage
    private var journal = Journal()
    private var waitingForMerges = false
    @ObservationIgnored var mergeQueue = AppMergeQueue.shared
    var retiring = false
    private(set) var holdingForTransfer = false
    @ObservationIgnored var activate: ((URL) throws -> Void)?
    @ObservationIgnored private var running = false

    init(file: URL?, marker: String?,
         stage: @escaping Stage = { try $0.stage(after: $1, installing: $2) }) {
        self.file = file
        self.stage = stage
        guard let file, let data = try? Data(contentsOf: file),
              var saved = try? JSONDecoder().decode(Journal.self, from: data) else { return }
        // Only the replacement can acknowledge the swap, even for a rebuild of the same SHA.
        if let marker, marker == saved.pending?.marker {
            journal.installed = saved.pending
            try? save()
        } else {
            if saved.installed?.marker != marker { saved.installed = nil }
            journal = saved
            guard let pending = saved.pending else { return }
            // Only replay a verified, interrupted build once. Never replay a merge,
            // swap, launch, explicit failure, or an older receipt with no step.
            if pending.error == nil, pending.step == .building, pending.marker == nil,
               pending.resumed != true, pending.build.caller != nil {
                retry(resuming: true)
            } else {
                journal.pending?.step = pending.current
                // Older receipts may contain tool output. Never expose it.
                fail(persist: false)
            }
        }
    }

    private func save() throws {
        guard let file else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(journal).write(to: file, options: .atomic)
    }

    var failure: String? { journal.pending?.error }
    var progress: String? {
        guard !waitingForMerges, let pending = journal.pending, pending.error == nil else { return nil }
        switch pending.current {
        case .building: return "Building whycode…"
        case .installing: return "Installing whycode…"
        case .restarting: return "Restarting whycode…"
        }
    }

    func status(for project: URL) -> BuildStatus {
        let path = project.standardizedFileURL.path
        let installed = journal.installed.flatMap { $0.build.project.standardizedFileURL.path == path ? $0 : nil }
        if !waitingForMerges, let pending = journal.pending, pending.build.project.standardizedFileURL.path == path {
            let phase: BuildStatus.Phase = switch pending.current {
            case .building: .building
            case .installing: .installing
            case .restarting: .restarting
            }
            let revision = pending.revision ?? installed?.revision
            return BuildStatus(phase: pending.error == nil ? phase : .failed, title: pending.build.taskTitle,
                               number: pending.build.number, revision: revision.map { String($0.prefix(7)) },
                               error: pending.error, failedStep: pending.error == nil ? nil : pending.current,
                               caller: pending.build.caller)
        }
        guard let installed else { return BuildStatus(phase: .idle) }
        return BuildStatus(phase: .installed, title: installed.build.taskTitle, number: installed.build.number,
                           revision: installed.revision.map { String($0.prefix(7)) })
    }

    func enqueue(_ build: AppBuild) {
        journal.pending = Receipt(build: build)
        if running { try? save() } else { retry() }
    }

    private func fail(rollback: URL? = nil, persist: Bool = true) {
        guard let step = journal.pending?.current else { return }
        journal.pending?.marker = nil
        let action = rollback.map { "Rollback failed. Restore the previous app at " + $0.path } ?? step.advice
        journal.pending?.error = "PR merged. " + step.failure + ". " + action
        if persist { try? save() }
    }

    func retry() { retry(resuming: false) }

    private func retry(resuming: Bool) {
        guard let build = journal.pending?.build, !running, !retiring else { return }
        journal.pending = Receipt(build: build, step: .building, resumed: resuming)
        do { try save() } catch { fail(); return }
        // Keep a durable receipt for the latest merged commit. Installing the
        // first one now would discard the remaining in-memory approvals.
        waitingForMerges = mergeQueue.current != nil
        if waitingForMerges {
            mergeQueue.whenIdle = { [weak self] in self?.retry() }
            return
        }
        running = true
        let timing = WorkerStartup()
        let previous = journal.installed?.revision
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                try self.stage(build, previous) {
                    try DispatchQueue.main.sync {
                        guard self.journal.pending?.build == build else { throw CancellationError() }
                        self.journal.pending?.step = .installing
                        try self.save()
                    }
                }
            }
            DispatchQueue.main.async {
                var restartAfterMerges = false
                defer {
                    timing.record(.release)
                    self.running = false
                    if restartAfterMerges || self.journal.pending?.build != build { self.retry() }
                }
                do {
                    let candidate = try result.get()
                    var launched = false
                    defer {
                        if !launched { try? FileManager.default.removeItem(at:candidate.app.deletingLastPathComponent()) }
                    }
                    guard self.journal.pending?.build == build else { return }
                    // More clicks can arrive while make is running.
                    if self.mergeQueue.current != nil { restartAfterMerges = true; return }
                    self.journal.pending?.step = .installing
                    guard let activate = self.activate else { throw TaskGit.Failure("Open whycode to apply the update.") }
                    self.journal.pending?.marker = candidate.marker
                    try self.save()
                    try activate(candidate.app)
                    launched = true
                    self.journal.pending?.step = .restarting
                    try? self.save()
                } catch {
                    if self.journal.pending?.build == build { self.fail() }
                }
            }
        }
    }
}

extension AppUpdates {
    /// Start the replacement immediately. The outgoing process retains its
    /// existing harnesses, pipes, worktrees and callbacks until their final event.
    @MainActor func restart(_ candidate: URL, desks: OpenTaskDesks) throws {
        let destination = AppBuild.installed
        guard !retiring, Bundle.main.bundleURL.standardizedFileURL.path == destination.path else {
            throw TaskGit.Failure("Apply updates from /Applications/whycode.app.")
        }
        try AppBuild.verify(destination)
        guard let marker = journal.pending?.marker else { throw TaskGit.Failure("Missing build receipt.") }
        try AppBuild.verify(candidate, marker: marker)
        let boards = Array(desks.open.values)
        let rollback = {
            for board in boards { board.live.rollback(board) }
            self.holdingForTransfer = false
            self.retiring = false
        }
        do {
            for board in boards { try board.live.transfer(board) }
            // transfer() may synchronously deliver a newer merge from an older process.
            guard journal.pending?.marker == marker else { throw TaskGit.Failure("A newer build is queued.") }
            holdingForTransfer = true
            retiring = true
            try AppBuild.swap(destination,candidate)
        } catch { rollback(); throw error }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = NSApp.isActive
        // Ordering out the last Window can terminate this process before openApplication
        // has even returned. Fade it out of the way without closing the scene.
        let windows = NSApp.windows.filter { $0.isVisible }.map { ($0, $0.alphaValue, $0.ignoresMouseEvents) }
        for (window, _, _) in windows {
            window.ignoresMouseEvents = true
            window.alphaValue = 0
        }
        let activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.suddenTerminationDisabled],
                                                             reason:"Finish active whycode tasks")
        Task { @MainActor in
            do {
                let app = try await NSWorkspace.shared.openApplication(at:destination,configuration:configuration)
                guard app.processIdentifier != getpid(), app.bundleIdentifier == AppBuild.identifier else {
                    throw TaskGit.Failure("The replacement app did not launch.")
                }
            } catch {
                var backup: URL?
                do {
                    try AppBuild.swap(destination,candidate)
                    try? FileManager.default.removeItem(at:candidate.deletingLastPathComponent())
                } catch { backup = candidate }
                rollback()
                ProcessInfo.processInfo.endActivity(activity)
                for (window, alpha, ignored) in windows {
                    window.alphaValue = alpha
                    window.ignoresMouseEvents = ignored
                    window.orderFront(nil)
                }
                self.fail(rollback: backup)
                return
            }
            NSApp.setActivationPolicy(.accessory)
            self.drain(boards,activity:activity,candidate:candidate)
        }
    }

    @MainActor private func drain(_ boards: [TaskDesk], activity: NSObjectProtocol, candidate: URL) {
        var finished = true
        for desk in boards {
            do {
                if try !desk.live.publish(desk) || desk.runs.hasActiveCommands { finished = false }
            } catch { finished = false }
        }
        guard finished else {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.3) {
                self.drain(boards,activity:activity,candidate:candidate)
            }
            return
        }
        ProcessInfo.processInfo.endActivity(activity)
        // Keep a single verified rollback bundle, even after repeated updates.
        let fm = FileManager.default
        let backup = AppBuild.installed.deletingLastPathComponent().appendingPathComponent(".whycode-previous.app")
        if fm.fileExists(atPath:backup.path) {
            if (try? AppBuild.verify(backup)) != nil, (try? AppBuild.swap(backup,candidate)) != nil {
                try? fm.removeItem(at:candidate)
            }
        } else { try? fm.moveItem(at:candidate,to:backup) }
        _ = rmdir(candidate.deletingLastPathComponent().path)
        holdingForTransfer = false
        NSApp.terminate(nil)
    }
}
