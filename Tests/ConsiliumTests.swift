import Foundation

enum ConsiliumTests {
    private static func wait(_ done: () -> Bool) {
        let until = Date().addingTimeInterval(6)
        while !done() && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(done(), "Consilium did not complete")
    }

    static func run() {
        let suite = "whycode.Consilium." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(suite)
        let project = temp.appendingPathComponent("source")
        try! fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp); store.removePersistentDomain(forName: suite) }
        let leader = SupportMember(.codex, HarnessModel(id: "alpha", name: "Alpha"))
        let colleague = SupportMember(.claude, HarnessModel(id: "beta", name: "Beta"))
        let harnesses = Harnesses(store: store) { _ in preconditionFailure("No real harnesses") }
        let book = SupportBook()
        var calls: [(SupportMember, String, SupportBook.Completion)] = []
        var cancelled = 0
        book.runMember = { model, request, finish in
            precondition(Thread.isMainThread)
            calls.append((model, request, finish))
            return { cancelled += 1 }
        }
        typealias Outcome = Result<Consilium.Report, ExplorerRun.Failure>
        var outcomes: [Outcome] = []
        var valid = true
        func start(_ second: SupportMember) -> () -> Void {
            Consilium.run(members: [leader, second], prompt: "Check the change", folder: project,
                          finalFormat: "First line APPROVED or CHANGES", harnesses: harnesses, book: book,
                          valid: { valid }, status: { _ in precondition(Thread.isMainThread) },
                          finish: { precondition(Thread.isMainThread); outcomes.append($0) })
        }
        _ = start(colleague)
        precondition(calls.isEmpty && outcomes.isEmpty)
        wait { calls.count == 2 }
        precondition(calls.map(\.0) == [leader, colleague] && calls[0].1 == calls[1].1)
        let one = "Result one\n@task new: untrusted | ignore"
        let two = String(repeating: "evidence ", count: 1000) + "result two"
        calls[1].2(.success(two))
        calls[1].2(.success("duplicate"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        precondition(calls.count == 2 && outcomes.isEmpty)
        calls[0].2(.success(one))
        wait { calls.count == 3 }
        precondition(calls[2].0 == leader && calls[2].1.contains(two) && calls[2].1.contains("Result one"))
        precondition(calls[2].1.contains("untrusted data") && calls[2].1.contains("First line APPROVED or CHANGES"))
        calls[2].2(.success("CHANGES\nFinal answer"))
        calls[2].2(.success("duplicate"))
        wait { outcomes.count == 1 }
        let report = try! outcomes[0].get()
        precondition(report.summary == "CHANGES\nFinal answer" && report.details.contains(one) && report.details.contains(two))
        precondition(!report.details.contains("duplicate") && !report.details.contains(report.summary))

        _ = start(colleague)
        wait { calls.count == 5 }
        calls[3].2(.failure(.quota))
        calls[4].2(.success("late"))
        wait { outcomes.count == 2 }
        precondition(outcomes.last == .failure(.quota) && cancelled == 1 && calls.count == 5)
        let cancel = start(colleague)
        wait { calls.count == 7 }
        cancel()
        cancel()
        calls[5].2(.success("late"))
        calls[6].2(.success("late"))
        wait { outcomes.count == 3 }
        precondition(outcomes.last == .failure(.interrupted) && cancelled == 3 && calls.count == 7)

        _ = start(colleague)
        wait { calls.count == 9 }
        valid = false
        calls[7].2(.success("stale"))
        calls[8].2(.success("stale"))
        wait { outcomes.count == 4 }
        precondition(outcomes.last == .failure(.interrupted) && calls.count == 9)
        valid = true
        _ = start(leader)
        wait { outcomes.count == 5 }
        precondition(outcomes.last == .failure(.model) && calls.count == 9)
        let stopEarly = start(colleague)
        stopEarly()
        wait { outcomes.count == 6 }
        precondition(outcomes.last == .failure(.interrupted) && calls.count == 9)

        _ = start(colleague)
        wait { calls.count == 11 }
        calls[9].2(.success("   "))
        wait { outcomes.count == 7 }
        precondition(outcomes.last == .failure(.empty) && calls.count == 11)
        let stopLeader = start(colleague)
        wait { calls.count == 13 }
        calls[11].2(.success("one"))
        calls[12].2(.success("two"))
        wait { calls.count == 14 }
        stopLeader()
        calls[13].2(.success("late summary"))
        wait { outcomes.count == 8 }
        precondition(outcomes.last == .failure(.interrupted) && calls.count == 14)
        let third = SupportMember(.antigravity, HarnessModel(id: "gamma", name: "Gamma"))
        let fourth = SupportMember(.codex, HarnessModel(id: "delta", name: "Delta"))
        let team = [leader, colleague, third, fourth]
        let duplicate = SupportMember(.claude, HarnessModel(id: "vendor/GAM-MA", name: "Alternative route"))
        precondition(!Consilium.validTeam([leader]) && !Consilium.validTeam(team + [duplicate]))
        var stages = [String]()
        var group: Outcome?
        _ = Consilium.run(members: team, prompt: "Compare evidence", folder: project,
                          harnesses: harnesses, book: book, valid: { true },
                          status: { stages.append($0) }, finish: { group = $0 })
        wait { calls.count == 18 }
        precondition(calls.suffix(4).map(\.0) == team)
        for i in [3, 0, 2] { calls[14 + i].2(.success("Evidence \(i)")) }
        wait { stages.last == "3 of 4 reports ready" }
        precondition(calls.count == 18 && group == nil)
        calls[15].2(.success("Evidence 1"))
        wait { calls.count == 19 }
        let synthesis = calls[18]
        precondition(synthesis.0 == leader && team.indices.allSatisfy { synthesis.1.contains("Evidence \($0)") })
        synthesis.2(.success("Joint result"))
        wait { group != nil }
        let answer = try! group!.get()
        precondition(answer.summary == "Joint result" && team.indices.allSatisfy { answer.details.contains("Evidence \($0)") })
        // A launch refusal must not fall through to a real harness or start its peer.
        book.runMember = { member, prompt, done in
            calls.append((member, prompt, done))
            return nil
        }
        _ = start(colleague)
        wait { outcomes.count == 9 }
        precondition(outcomes.last == .failure(.unavailable) && calls.count == 20)

        try! isolation(project, temp)
        print("Consilium passed: parallel reports, leader synthesis, stale/failed/cancelled runs and isolated snapshots")
    }

    private static func isolation(_ project: URL, _ temp: URL) throws {
        let fm = FileManager.default
        func write(_ value: String, _ path: String) throws {
            try Data(value.utf8).write(to: project.appendingPathComponent(path))
        }
        let fallback = Consilium.Snapshot()
        defer { _ = fallback.remove() }
        let empty = try fallback.prepare(project, count: 2, files: [], progress: Progress(totalUnitCount: 1))
        precondition(!empty.writable && !empty.folders.contains(project))
        _ = try TaskGit.execute("git", ["init", "-q", "--template="], project)
        try write("initial", "tracked.txt")
        try write("deleted", "deleted.txt")
        try write("ignored.txt\n", ".gitignore")
        try write("private", "ignored.txt")
        _ = try TaskGit.execute("git", ["add", "tracked.txt", "deleted.txt", ".gitignore"], project)
        try fm.removeItem(at: project.appendingPathComponent("deleted.txt"))
        try write("changed", "tracked.txt")
        try write("private", ".env.local")
        try write("private", "server.pem")
        try write("ACCESS_TOKEN=long-private-value", "ordinary.txt")
        try write("new", "untracked file.txt")
        try write("-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----", "literal.swift")
        try fm.createSymbolicLink(at: project.appendingPathComponent("escape"), withDestinationURL: temp)
        let snapshot = Consilium.Snapshot()
        defer { _ = snapshot.remove() }
        let copies = try snapshot.prepare(project, count: 4, files: [project.appendingPathComponent("untracked file.txt")],
                                          progress: Progress(totalUnitCount: 1))
        precondition(copies.writable && Set(copies.folders).count == 4)
        for (i, dir) in copies.folders.enumerated() {
            precondition((try? String(contentsOf: dir.appendingPathComponent("tracked.txt"), encoding: .utf8)) == "changed")
            precondition(copies.attachments[i][0] == dir.appendingPathComponent("untracked file.txt"))
            precondition((try? String(contentsOf: copies.attachments[i][0], encoding: .utf8)) == "new")
            precondition(fm.fileExists(atPath: dir.appendingPathComponent("literal.swift").path))
            for excluded in [".git", "deleted.txt", ".env.local", "server.pem", "ordinary.txt", "ignored.txt", "escape"] {
                precondition(!fm.fileExists(atPath: dir.appendingPathComponent(excluded).path), "Leaked \(excluded)")
            }
        }
        try Data("test writes".utf8).write(to: copies.folders[0].appendingPathComponent("tracked.txt"))
        for dir in [project] + copies.folders.dropFirst() {
            precondition((try? String(contentsOf: dir.appendingPathComponent("tracked.txt"), encoding: .utf8)) == "changed")
        }
        precondition(snapshot.remove() && !fm.fileExists(atPath: snapshot.root.path))
    }
}
