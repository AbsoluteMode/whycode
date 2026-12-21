import SwiftUI

/// Run with python3 Tests/RestartProcesses.py. Only linked into the isolated test app.
@MainActor enum RestartProbe {
    static let root = AppBuild.installed.deletingLastPathComponent()
    static let folder = root.appendingPathComponent("project", isDirectory: true)
    static var started = false

    static func projects() -> Projects {
        let info = HarnessInfo(kind: .codex, path: "/fake", models: [HarnessModel(id:"test",name:"Test")])
        UserDefaults.standard.register(defaults: ["projectFolders": [folder.path], "harnesses.v3": try! JSONEncoder().encode([info])])
        return Projects()
    }

    static func log(_ name: String) {
        try! Data(String(getpid()).utf8).write(to: root.appendingPathComponent(name), options: .atomic)
    }

    static func start(_ desk: TaskDesk) {
        guard !started else { return }
        started = true
        DispatchQueue.main.asyncAfter(deadline: .now()+30) { exit(1) }
        let updates = AppUpdates.shared
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { log("exited-" + String(getpid())) }
        }
        precondition(desk.runs.folder?.path == folder.path && desk.workflowURL != nil)
        if Bundle.main.infoDictionary?[AppBuild.markerKey] != nil {
            precondition(updates.status(for: folder).phase == .installed)
            guard let id = desk.chat, desk.agentOccupied(id), desk.task(id)?.answering == true else {
                log("lost"); NSApp.terminate(nil); return
            }
            log("connected")
            Task { @MainActor in
                while desk.agentOccupied(id) || desk.task(id)?.handoff?.goal != "Delivered once" {
                    try await Task.sleep(for: .milliseconds(100))
                }
                precondition(desk.tasks.count == 1 && desk.task(id)?.chat.count == 1)
                log("received")
                try await Task.sleep(for: .milliseconds(500))
                NSApp.terminate(nil)
            }
            return
        }
        log("original")
        desk.managesWorktrees = false
        desk.explorer.board = nil
        let id = desk.draft(agent: "worker")
        precondition(desk.binding(id)!.wrappedValue.ask("Test the restart"))
        desk.startWorker(id, harnesses: .shared)
        precondition(desk.task(id)?.answering == true)
        desk.chat = id
        updates.enqueue(AppBuild(project: folder, merge: String(repeating: "a", count: 40)))
        Task { @MainActor in
            while !updates.retiring {
                if let failure = updates.failure {
                    try Data((failure + " " + Bundle.main.bundleURL.path).utf8).write(to: root.appendingPathComponent("failure"))
                    NSApp.terminate(nil)
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            NSApp.terminate(nil)
            log("quit-vetoed")
        }
    }
}
