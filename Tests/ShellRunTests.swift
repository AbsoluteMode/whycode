import SwiftUI

@main
struct ShellRunTests {
    /// Lets the run's updates land on the main queue until `done`, or gives up.
    static func wait(_ what: String, seconds: Double = 15, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            precondition(Date() < deadline, "Timed out waiting for \(what)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    static func finished(_ run: ShellRun) -> Int32? {
        if case .ended(let code) = run.state { return code }
        return nil
    }

    static func main() {
        // Plain run: both streams are shown, the exit code is reported.
        let plain = ShellRun()
        plain.start("echo hello; echo problem >&2", in: nil)
        precondition(plain.state == .running)
        wait("a plain command") { finished(plain) != nil }
        precondition(finished(plain) == 0 && plain.output.text.contains("hello") && plain.output.text.contains("problem"), plain.output.text)

        // A failing command and a command that does not exist say so.
        let failing = ShellRun()
        failing.start("exit 3", in: nil)
        wait("exit 3") { finished(failing) != nil }
        precondition(finished(failing) == 3)
        failing.start("whycode_no_such_command_xyz", in: nil)
        wait("a missing command") { finished(failing) != nil }
        precondition(finished(failing) == 127, "A missing command must fail, got \(String(describing: finished(failing)))")

        // It runs in the project's folder; a folder that is gone falls back to home instead of failing.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("whycode-run-\(getpid())")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let located = ShellRun()
        located.start("pwd -P", in: folder)
        wait("pwd") { finished(located) != nil }
        precondition(located.output.text.contains(folder.resolvingSymlinksInPath().lastPathComponent), located.output.text)
        located.start("pwd -P", in: folder.appendingPathComponent("gone"))
        wait("pwd in a missing folder") { finished(located) != nil }
        precondition(finished(located) == 0 && located.output.text.contains(NSUserName()), located.output.text)

        // Run + input: the command asks, the owner answers, the command goes on.
        let asking = ShellRun()
        asking.start("printf 'Name: '; read name; echo \"got $name\"", in: nil)
        wait("the prompt") { asking.output.text.contains("Name:") }
        precondition(asking.state == .running && !asking.hidesInput, "A plain question shows what is typed")
        asking.send("Tester")
        wait("the answer") { finished(asking) != nil }
        precondition(finished(asking) == 0 && asking.output.text.contains("got Tester"), asking.output.text)

        // A password: the command switches echo off, the field must hide typing, and the secret never shows.
        let secret = ShellRun()
        secret.start("printf 'Password: '; stty -echo; read word; stty echo; echo; echo \"length ${#word}\"", in: nil)
        wait("the password prompt") { secret.hidesInput }
        precondition(secret.output.text.contains("Password:"))
        secret.send("hunter2")
        wait("the password taken") { finished(secret) != nil }
        precondition(secret.output.text.contains("length 7") && !secret.output.text.contains("hunter2"), "The password leaked: \(secret.output.text)")
        precondition(!secret.hidesInput, "After the run the field is plain again")

        // It has a real terminal of its own, which is what sudo and ssh look for.
        let terminal = ShellRun()
        terminal.start("test -t 0 && test -t 1 && (: < /dev/tty) && echo has-terminal", in: nil)
        wait("the terminal check") { finished(terminal) != nil }
        precondition(terminal.output.text.contains("has-terminal"), terminal.output.text)

        // Stop ends the command and what it started; a second start while running is ignored.
        let long = ShellRun()
        long.start("echo started; sleep 300 & wait", in: nil)
        wait("the long command") { long.output.text.contains("started") }
        long.start("echo second", in: nil)
        precondition(!long.output.text.contains("second") && long.state == .running)
        long.stop()
        wait("stop", seconds: 5) { finished(long) != nil }
        precondition(finished(long) != 0)
        // Sending to a command that has ended, or stopping it again, does nothing.
        long.send("ignored")
        long.stop()
        // It can be run again afterwards, from a clean output.
        long.start("echo again", in: nil)
        wait("run again") { finished(long) != nil }
        precondition(long.output.text.contains("again") && !long.output.text.contains("started"))

        // A lot of output does not grow without bound, and its end is what is kept.
        let flood = ShellRun()
        flood.start("yes 0123456789012345678901234567890123456789 | head -20000; echo THE-END", in: nil)
        wait("the flood", seconds: 30) { finished(flood) != nil }
        precondition(flood.output.text.count <= TerminalText.limit && flood.output.text.contains("THE-END"))

        // Terminal text: colors dropped, a progress line stays one line, a split sequence waits for its end.
        var text = TerminalText()
        text.feed("\u{1B}[32mgreen\u{1B}[0m plain\r\n")
        precondition(text.text == "green plain\n", text.text)
        text.feed("10%\r50%\r100%\ndone")
        precondition(text.text == "green plain\n100%\ndone", text.text)
        text.feed(" \u{1B}[1")
        text.feed(";31mred\u{1B}")
        text.feed("[0m\u{1B}]0;title\u{07}!")
        precondition(text.text == "green plain\n100%\ndone red!", text.text)
        text.feed("ab\u{08}c\u{07}\u{00}")
        precondition(text.text.hasSuffix("red!ac"), text.text)
        text.feed("x\r")
        text.feed("\ny")
        precondition(text.text.hasSuffix("acx\ny"), text.text)
        var empty = TerminalText()
        empty.feed("")
        empty.feed("\u{08}\r\u{1B}")
        precondition(empty.text.isEmpty)
        var cyrillic = TerminalText()
        cyrillic.feed("Пароль: ")
        precondition(cyrillic.text == "Пароль: ")

        // Only command blocks get a Run button.
        precondition(ShellRuns.runnable("bash") && ShellRuns.runnable("ZSH") && ShellRuns.runnable("sh"))
        precondition(!ShellRuns.runnable("swift") && !ShellRuns.runnable(nil) && !ShellRuns.runnable("") && !ShellRuns.runnable("diff"))
        // A block keeps its run while the view comes and goes.
        let runs = ShellRuns()
        precondition(runs.run(for: "task-1 0 2") === runs.run(for: "task-1 0 2") && runs.run(for: "a") !== runs.run(for: "b"))

        print("Shell run passed: output and exit code, project folder, input, hidden password, own terminal, stop, rerun, flood, terminal text")
    }
}
