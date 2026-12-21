import SwiftUI

/// What a command has printed, as plain text: color codes dropped, a carriage return rewinds the
/// line (so a progress bar stays one line), a backspace erases.
struct TerminalText: Equatable {
    private(set) var text = ""
    /// The start of an escape sequence that the next chunk will finish.
    private var held = ""
    static let limit = 200_000

    mutating func feed(_ chunk: String) {
        var scalars = Array((held + chunk).unicodeScalars)[...]
        held = ""
        while let scalar = scalars.first {
            scalars = scalars.dropFirst()
            switch scalar {
            case "\u{1B}":
                guard let kind = scalars.first else { held = "\u{1B}"; return }
                if kind == "[" {
                    // CSI: parameters, then one final byte.
                    guard let end = scalars.dropFirst().firstIndex(where: { (0x40...0x7E).contains($0.value) }) else {
                        held = "\u{1B}" + String(String.UnicodeScalarView(scalars))
                        return
                    }
                    scalars = scalars[(end + 1)...]
                } else if kind == "]" {
                    // OSC: up to a bell or ESC \.
                    guard let end = scalars.firstIndex(where: { $0 == "\u{07}" || $0 == "\u{1B}" }) else {
                        held = "\u{1B}" + String(String.UnicodeScalarView(scalars))
                        return
                    }
                    scalars = scalars[(end + 1)...]
                    if scalars.first == "\\" { scalars = scalars.dropFirst() }
                } else {
                    scalars = scalars.dropFirst()
                }
            case "\r":
                if scalars.isEmpty { held = "\r"; return }
                if scalars.first == "\n" { continue }
                if let line = text.lastIndex(of: "\n") { text.removeSubrange(text.index(after: line)...) } else { text = "" }
            case "\u{08}":
                if let last = text.last, last != "\n" { text.removeLast() }
            case "\n", "\t":
                text.unicodeScalars.append(scalar)
            default:
                if scalar.value >= 0x20, scalar.value != 0x7F { text.unicodeScalars.append(scalar) }
            }
        }
        if text.count > Self.limit { text = String(text.suffix(Self.limit)) }
    }
}

/// One command from an agent's answer, run at the owner's click in a terminal of its own, so it
/// can ask for input — a password included — and get it right here.
@Observable final class ShellRun {
    enum State: Equatable {
        case idle, running
        /// The exit code; 128 + the signal number if the command was killed.
        case ended(Int32)
    }

    private(set) var state = State.idle
    private(set) var output = TerminalText()
    /// The command has switched echo off: it is reading a password, so what is typed must not show.
    private(set) var hidesInput = false
    @ObservationIgnored private var master: Int32 = -1
    @ObservationIgnored private var child: pid_t = 0
    @ObservationIgnored private var watch: Timer?

    deinit { stop() }

    /// Runs `command` in the owner's login shell, in `folder` (their home if it is gone).
    func start(_ command: String, in folder: URL?) {
        guard state != .running else { return }
        output = TerminalText()
        hidesInput = false
        var primary: Int32 = -1, secondary: Int32 = -1
        guard openpty(&primary, &secondary, nil, nil, nil) == 0, let name = ttyname(secondary) else {
            output.feed("Could not open a terminal.\n")
            state = .ended(126)
            return
        }
        let terminal = String(cString: name)
        close(secondary)
        var size = winsize(ws_row: 40, ws_col: 100, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(primary, TIOCSWINSZ, &size)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        // The child leads a new session, so the terminal it opens first becomes its own:
        // sudo and ssh then find a terminal to ask on.
        posix_spawn_file_actions_addopen(&actions, 0, terminal, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        posix_spawn_file_actions_addclose(&actions, primary)
        var isFolder: ObjCBool = false
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = folder.map(\.path).flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil } ?? home
        posix_spawn_file_actions_addchdir_np(&actions, path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "dumb"
        environment["PWD"] = path
        // File actions run before the child leads its session, so the terminal opened above is not
        // yet its own. A first shell opens it again, now as the session's leader, which makes it the
        // controlling terminal; then the owner's login shell takes over.
        let arguments = ["/bin/sh", "-c", "exec <\"$0\" >\"$0\" 2>&1; exec /bin/zsh -lc \"$1\"", terminal, command]
        var argv = arguments.map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, &envp) == 0 else {
            close(primary)
            output.feed("Could not start the shell.\n")
            state = .ended(126)
            return
        }
        master = primary
        child = pid
        state = .running

        // A command may print its prompt and only then switch echo off, so keep looking.
        watch = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in self?.readEcho() }
        Thread.detachNewThread { [weak self] in
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = read(primary, &buffer, buffer.count)
                if count <= 0 { break }
                pending.append(contentsOf: buffer[..<count])
                // Hold back a character cut in half by the chunk's end.
                var cut = pending.count
                while cut > 0, pending.count - cut < 4, String(data: pending[..<cut], encoding: .utf8) == nil { cut -= 1 }
                let text = cut > 0 ? String(decoding: pending[..<cut], as: UTF8.self) : String(decoding: pending, as: UTF8.self)
                pending = cut > 0 ? Data(pending[cut...]) : Data()
                DispatchQueue.main.async {
                    self?.output.feed(text)
                    self?.readEcho()
                }
            }
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1, errno == EINTR {}
            let code = status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
            DispatchQueue.main.async {
                guard let self, self.child == pid else { return }
                self.finish(code)
            }
        }
    }

    /// Types a line into the command, as the owner would, and presses Return.
    func send(_ line: String) {
        guard state == .running, master >= 0 else { return }
        let bytes = Array((line + "\n").utf8)
        _ = bytes.withUnsafeBufferPointer { write(master, $0.baseAddress, $0.count) }
    }

    /// Ends the command and everything it started.
    func stop() {
        guard state == .running, child > 0 else { return }
        kill(-child, SIGHUP)
        kill(-child, SIGTERM)
        let pid = child
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { kill(-pid, SIGKILL) }
    }

    private func readEcho() {
        guard state == .running, master >= 0 else { return }
        var settings = termios()
        guard tcgetattr(master, &settings) == 0 else { return }
        let hidden = settings.c_lflag & tcflag_t(ECHO) == 0
        if hidden != hidesInput { hidesInput = hidden }
    }

    private func finish(_ code: Int32) {
        watch?.invalidate()
        watch = nil
        if master >= 0 { close(master) }
        master = -1
        child = 0
        hidesInput = false
        state = .ended(code)
    }
}

/// The runs of one board's chats, kept apart from the views: scrolling a command out of sight, or
/// closing the chat, does not end it or lose what it printed.
@Observable final class ShellRuns {
    /// Where commands run: the project's folder.
    @ObservationIgnored var folder: URL?
    @ObservationIgnored private var runs: [String: ShellRun] = [:]

    var hasActiveCommands: Bool { runs.values.contains { $0.state == .running } }

    func run(for key: String) -> ShellRun {
        if let run = runs[key] { return run }
        let run = ShellRun()
        runs[key] = run
        return run
    }

    /// Languages an agent uses for commands meant for the terminal.
    static func runnable(_ language: String?) -> Bool {
        ["bash", "sh", "zsh", "shell", "console", "terminal"].contains(language?.lowercased() ?? "")
    }
}
