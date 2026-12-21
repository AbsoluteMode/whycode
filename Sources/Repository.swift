import SwiftUI

/// A project is a git repository, not a plain folder: tasks work in worktrees of it. This is
/// how one is found for a chosen folder, and how a new private one is made.
enum Repository {
    /// Runs a tool in a folder; returns whether it succeeded and what it printed.
    typealias Run = (_ tool: String, _ arguments: [String], _ folder: URL) -> (ok: Bool, out: String)

    enum Made: Equatable {
        /// On this Mac and on GitHub, private.
        case published(URL)
        /// On this Mac only; why it did not reach GitHub.
        case local(URL, String)
        case failed(String)
    }

    /// The repository a folder belongs to: its top folder. Nil when it is in none.
    static func root(of folder: URL, run: Run = tool) -> URL? {
        let found = run("git", ["rev-parse", "--show-toplevel"], folder)
        let path = found.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return found.ok && !path.isEmpty ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    /// A name GitHub takes for a repository, and safe as a folder's name.
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100 && name != "." && name != ".." && !name.hasSuffix(".git")
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    /// Makes a folder with this name, a git repository in it with a first commit, and a private
    /// repository of the same name on GitHub. If GitHub cannot be reached, the local one stays.
    static func create(_ name: String, in parent: URL, run: Run = tool) -> Made {
        guard valid(name) else { return .failed("Use letters, digits, hyphens, underscores and dots for the name.") }
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else { return .failed("\(folder.path) already exists.") }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "# \(name)\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        } catch { return .failed("Could not create \(folder.path).") }
        guard run("git", ["init", "-q", "-b", "main"], folder).ok else { return .failed("Git could not start a repository in \(folder.path).") }
        _ = run("git", ["add", "README.md"], folder)
        // With no name set for commits there is no first commit; the repository is still made.
        let committed = run("git", ["commit", "-q", "-m", "Start \(name)"], folder).ok
        let pushed = run("gh", ["repo", "create", name, "--private", "--source", folder.path, "--remote", "origin"] + (committed ? ["--push"] : []), folder)
        if pushed.ok { return .published(folder) }
        let reason = pushed.out.split(separator: "\n").last.map(String.init) ?? "the gh command line tool is not set up"
        return .local(folder, reason)
    }

    /// git and gh as the user's own shell finds them: an app started from the Dock does not have
    /// the shell's PATH.
    static let tool: Run = { tool, arguments, folder in
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "exec \"$@\" 2>&1", tool, tool] + arguments
        process.currentDirectoryURL = folder
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (false, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }
}

/// What the plus in the project bar opens: choose a repository that is on this Mac, or make a
/// new private one.
struct AddProject: View {
    /// Where a new repository's folder is made unless another place is chosen.
    let home: URL
    let choose: () -> Void
    let opened: (URL) -> Void
    @State private var naming = false
    @State private var name = ""
    @State private var parent: URL?
    @State private var working = false
    @State private var note: String?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PickRow(on: false, action: choose) {
                row("folder", "Choose a repository…", "A git repository on this Mac")
            }
            PickRow(on: false, action: { withAnimation(.easeOut(duration: 0.16)) { naming.toggle() }; typing = true }) {
                row("lock", "New private repository…", "Made here and on GitHub, private")
            }
            if naming {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: $name, prompt: Text("repository-name").foregroundStyle(.white.opacity(0.35)))
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).foregroundStyle(.white.opacity(0.96))
                        .padding(.horizontal, 9).frame(height: 30)
                        .focused($typing)
                        .fieldBorder(focused: typing, radius: 8, ink: .white)
                        .background(.white.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
                        .onSubmit(make)
                        .disabled(working)
                    HStack(spacing: 6) {
                        Text("in " + ((parent ?? home).path as NSString).abbreviatingWithTildeInPath).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1).truncationMode(.head)
                        Button("Change…", action: place).controlStyle(ChoiceStyle(ink: .white)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85)).pointerStyle(.link).disabled(working)
                        Spacer(minLength: 6)
                        if working { ProgressView().controlSize(.small) }
                        Button(action: make) {
                            Text("Create").font(.system(size: 12, weight: .semibold)).foregroundStyle(Repository.valid(name) ? Color(white: 0.1) : .white.opacity(0.4))
                                .padding(.horizontal, 11).frame(height: 26)
                                .background(Repository.valid(name) ? Color.white.opacity(0.94) : .white.opacity(0.1), in: .rect(cornerRadius: 8, style: .continuous))
                        }
                        .controlStyle(ChoiceStyle(ink: .black)).disabled(!Repository.valid(name) || working)
                    }
                    if let note { Text(note).font(.system(size: 11)).foregroundStyle(Color(red: 1, green: 0.72, blue: 0.5)).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .padding(6)
        .frame(width: 300)
    }

    private func row(_ symbol: String, _ title: String, _ words: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.white.opacity(0.85)).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.96))
                Text(words).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func place() {
        let panel = NSOpenPanel()
        panel.title = "Where to make the repository"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { parent = url }
    }

    private func make() {
        guard Repository.valid(name), !working else { return }
        let name = name, parent = parent ?? home
        working = true
        note = nil
        Task {
            let made = await Task.detached { Repository.create(name, in: parent) }.value
            working = false
            switch made {
            case .published(let folder): opened(folder)
            case .local(let folder, let reason):
                // The project opens; the owner is told it is not on GitHub yet.
                note = "Made on this Mac only. GitHub: \(reason)"
                opened(folder)
            case .failed(let reason): note = reason
            }
        }
    }
}
