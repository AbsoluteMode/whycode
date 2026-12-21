import SwiftUI

/// What a project's branch has changed, read from git itself: the changed files and, for each,
/// its lines with the changes marked.
enum GitDiff {
    struct File: Identifiable, Equatable {
        enum Status: Equatable { case added, deleted, renamed, modified }
        var path: String
        var status: Status = .modified
        var binary = false
        var lines: [Line] = []
        var id: String { path }
        var added: Int { lines.count { $0.kind == .added } }
        var removed: Int { lines.count { $0.kind == .removed } }
        var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
        var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    struct Line: Equatable {
        enum Kind: Equatable { case context, added, removed, hunk }
        var kind: Kind
        /// Its number in the old and in the new file, where it has one.
        var old: Int?
        var new: Int?
        var text: String
        /// The part of the line that differs from the line it replaced, to be marked stronger.
        var changed: Range<Int>?
    }

    struct Loaded: Equatable {
        var branch = ""
        /// What the branch is compared with, such as "main". Empty: with its last commit.
        var base = ""
        var files: [File] = []
        /// Set when there is nothing to show: why.
        var problem: String?
    }

    /// Reads `git diff` output into files and lines.
    static func parse(_ text: String) -> [File] {
        var files: [File] = [], old = 0, new = 0, inHunk = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git ") {
                // "diff --git a/path b/path": the new path is the second half.
                let rest = line.dropFirst(11)
                let path = rest.range(of: " b/").map { String(rest[$0.upperBound...]) } ?? String(rest)
                files.append(File(path: path))
                inHunk = false
                continue
            }
            guard !files.isEmpty else { continue }
            let at = files.count - 1
            if !inHunk {
                if line.hasPrefix("new file") { files[at].status = .added }
                else if line.hasPrefix("deleted file") { files[at].status = .deleted }
                else if line.hasPrefix("rename to ") { files[at].status = .renamed; files[at].path = String(line.dropFirst(10)) }
                else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") { files[at].binary = true }
                else if line.hasPrefix("+++ b/") { files[at].path = String(line.dropFirst(6)) }
            }
            if line.hasPrefix("@@") {
                // "@@ -12,7 +12,9 @@ context": where the hunk starts in each file.
                let numbers = line.split(separator: " ")
                old = numbers.count > 1 ? Int(numbers[1].dropFirst().split(separator: ",").first ?? "") ?? 0 : 0
                new = numbers.count > 2 ? Int(numbers[2].dropFirst().split(separator: ",").first ?? "") ?? 0 : 0
                inHunk = true
                let words = line.range(of: "@@", range: line.index(line.startIndex, offsetBy: 2)..<line.endIndex).map { String(line[$0.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
                files[at].lines.append(Line(kind: .hunk, text: words))
            } else if inHunk {
                if line.hasPrefix("+") { files[at].lines.append(Line(kind: .added, new: new, text: String(line.dropFirst()))); new += 1 }
                else if line.hasPrefix("-") { files[at].lines.append(Line(kind: .removed, old: old, text: String(line.dropFirst()))); old += 1 }
                else if line.hasPrefix(" ") || line.isEmpty && raw.startIndex != text.endIndex {
                    guard !(line.isEmpty && raw.endIndex == text.endIndex) else { continue }
                    files[at].lines.append(Line(kind: .context, old: old, new: new, text: String(line.dropFirst()))); old += 1; new += 1
                }
            }
        }
        return files.map(marked)
    }

    /// Where a run of removed lines is followed by as many added ones, each pair is one changed
    /// line: mark the part between what they share at the start and at the end.
    static func marked(_ file: File) -> File {
        var file = file, index = 0
        while index < file.lines.count {
            guard file.lines[index].kind == .removed else { index += 1; continue }
            var gone = index
            while gone < file.lines.count, file.lines[gone].kind == .removed { gone += 1 }
            var come = gone
            while come < file.lines.count, file.lines[come].kind == .added { come += 1 }
            if gone - index == come - gone {
                for pair in 0..<(gone - index) {
                    let (first, second) = changed(file.lines[index + pair].text, file.lines[gone + pair].text)
                    file.lines[index + pair].changed = first
                    file.lines[gone + pair].changed = second
                }
            }
            index = come
        }
        return file
    }

    /// The differing middles of two lines, as character offsets; nil where a line is all new, all
    /// gone, or the two share too little for a mark to help.
    static func changed(_ old: String, _ new: String) -> (Range<Int>?, Range<Int>?) {
        let a = Array(old), b = Array(new)
        var head = 0
        while head < a.count, head < b.count, a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        guard head + tail >= 3, head + tail >= min(a.count, b.count) / 3 else { return (nil, nil) }
        let first = head..<(a.count - tail), second = head..<(b.count - tail)
        return (first.isEmpty ? nil : first, second.isEmpty ? nil : second)
    }

    /// "https://github.com/owner/name" from a remote's address, in either spelling git uses.
    static func web(remote: String) -> URL? {
        var address = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasSuffix(".git") { address.removeLast(4) }
        if address.hasPrefix("git@"), let colon = address.firstIndex(of: ":") {
            address = "https://" + address[address.index(address.startIndex, offsetBy: 4)..<colon] + "/" + address[address.index(after: colon)...]
        } else if address.hasPrefix("ssh://git@") {
            address = "https://" + address.dropFirst(10)
        }
        guard address.hasPrefix("https://"), let url = URL(string: address), let host = url.host, !host.isEmpty, url.pathComponents.count >= 3 else { return nil }
        // No name or password ever goes into a link that is opened.
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = url.path
        return parts.url
    }

    static func pullRequest(_ number: Int, remote: String) -> URL? {
        // GitLab calls it a merge request and keeps it at another address.
        guard number > 0, let web = web(remote: remote) else { return nil }
        return web.appendingPathComponent(web.host?.contains("gitlab") == true ? "-/merge_requests/\(number)" : "pull/\(number)")
    }

    /// Runs git in a folder and returns what it printed, or nil if it failed.
    static func git(_ arguments: [String], in folder: URL) -> String? {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.standardOutput = out
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    static func remote(in folder: URL) -> String? {
        git(["remote", "get-url", "origin"], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything the branch in this folder has changed since it left the main line, work not
    /// yet committed and new files included.
    static func load(_ folder: URL?, base: String? = nil, resolving: Bool = false) -> Loaded {
        guard let folder else { return Loaded(problem: "Open a project to see its changes.") }
        guard git(["rev-parse", "--is-inside-work-tree"], in: folder) != nil else { return Loaded(problem: "This folder is not a git repository.") }
        var loaded = Loaded(branch: git(["branch", "--show-current"], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        if loaded.branch.isEmpty { loaded.branch = "detached" }
        var from = base ?? "HEAD"
        if let base { loaded.base = String(base.prefix(8)) }
        if resolving, let revision = git(["rev-parse", "--verify", "MERGE_HEAD"], in: folder) {
            from = revision.trimmingCharacters(in: .newlines)
            loaded.base = String(from.prefix(8))
        }
        for line in ["origin/main", "main", "origin/master", "master"] where base == nil && line != loaded.branch {
            if let point = git(["merge-base", "HEAD", line], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines), !point.isEmpty {
                from = point
                loaded.base = line.replacingOccurrences(of: "origin/", with: "")
                break
            }
        }
        guard let text = git(["diff", "--no-color", "--no-ext-diff", "-M", from], in: folder) else { return Loaded(branch: loaded.branch, problem: "Git could not compare this branch.") }
        loaded.files = parse(text)
        // Files git does not know yet are changes too: each whole, as added.
        for path in (git(["ls-files", "--others", "--exclude-standard"], in: folder) ?? "").split(separator: "\n").prefix(200).map(String.init) {
            var file = File(path: path, status: .added)
            let url = folder.appendingPathComponent(path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size <= 400_000, let data = try? Data(contentsOf: url), let words = String(data: data, encoding: .utf8) {
                var lines = words.components(separatedBy: "\n")
                if lines.last == "" { lines.removeLast() }
                file.lines = lines.enumerated().map { Line(kind: .added, new: $0.offset + 1, text: $0.element) }
            } else { file.binary = true }
            loaded.files.append(file)
        }
        loaded.files.sort { ($0.folder, $0.name) < ($1.folder, $1.name) }
        if loaded.files.isEmpty { loaded.problem = loaded.base.isEmpty ? "Nothing has changed since the last commit." : "Nothing has changed since \(loaded.base)." }
        return loaded
    }
}

/// GitHub's mark, drawn in the ink around it.
struct GitHubMark: View {
    var size: CGFloat = 14

    static let image: NSImage? = {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>"#
        let image = NSImage(data: Data(svg.utf8))
        image?.isTemplate = true
        return image
    }()

    var body: some View {
        Group {
            if let image = Self.image { Image(nsImage: image).resizable().renderingMode(.template) }
            else { Image(systemName: "arrow.triangle.branch").resizable().scaledToFit() }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The window that shows a branch's changes: the branch and what it is compared with, the
/// changed files by folder on the left, the chosen file's lines on the right.
struct DiffWindow: View {
    let folder: URL?
    /// The task's pull request, if it has one: the header then leads to it.
    var base: String?
    var pullRequest: Int?
    var resolving = false
    /// Shown instead of reading git, for a still picture and for tests.
    var showing: GitDiff.Loaded?
    let close: () -> Void
    @State private var loaded: GitDiff.Loaded?
    @State private var chosen: String?
    @State private var remote: String?

    static let ground = Color(white: 0.105)
    static let added = Color(red: 0.3, green: 0.82, blue: 0.48), removed = Color(red: 1, green: 0.45, blue: 0.45)

    var body: some View {
        let state = showing ?? loaded
        VStack(spacing: 0) {
            header(state)
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
            if let state {
                if let problem = state.problem {
                    Text(problem).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        files(state.files).frame(width: 248)
                        Rectangle().fill(.white.opacity(0.1)).frame(width: 1)
                        if let file = state.files.first(where: { $0.id == chosen }) ?? state.files.first { lines(file).id(file.id) }
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Self.ground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.14)) }
        .environment(\.colorScheme, .dark)
        .task {
            guard showing == nil else { return }
            let folder = folder
            let result = await Task.detached { (GitDiff.load(folder, base: base, resolving: resolving), folder.flatMap(GitDiff.remote)) }.value
            loaded = result.0
            remote = result.1
        }
        .onExitCommand(perform: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changes")
    }

    private func header(_ state: GitDiff.Loaded?) -> some View {
        let added = state?.files.reduce(0) { $0 + $1.added } ?? 0, removed = state?.files.reduce(0) { $0 + $1.removed } ?? 0
        return HStack(spacing: 10) {
            GitHubMark(size: 18).foregroundStyle(.white.opacity(0.92))
            if let state, !state.branch.isEmpty {
                Text(state.branch).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.95)).lineLimit(1)
                if !state.base.isEmpty {
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.4))
                    Text(state.base).font(.system(size: 13, design: .monospaced)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            } else {
                Text("Changes").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
            }
            Spacer(minLength: 8)
            if let state, state.problem == nil {
                HStack(spacing: 8) {
                    Text("+\(added)").foregroundStyle(Self.added)
                    Text("−\(removed)").foregroundStyle(Self.removed)
                    Text(state.files.count == 1 ? "1 file" : "\(state.files.count) files").foregroundStyle(.white.opacity(0.6))
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            if let pullRequest, let url = remote.flatMap({ GitDiff.pullRequest(pullRequest, remote: $0) }) {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text("PR \(pullRequest)").font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 26)
                        .background(.white.opacity(0.1), in: .rect(cornerRadius: 8, style: .continuous))
                }
                .controlStyle(ChoiceStyle(ink: .white)).pointerStyle(.link).help("Open the pull request in the browser")
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 24, height: 24).background(.white.opacity(0.1), in: Circle()).contentShape(Circle())
            }
            .controlStyle(ChoiceStyle(ink: .white, radius: 12), radius: 12).pointerStyle(.link).help("Close").accessibilityLabel("Close")
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    /// The changed files, under the folder each is in.
    private func files(_ files: [GitDiff.File]) -> some View {
        let folders = files.reduce(into: [String]()) { if $0.last != $1.folder { $0.append($1.folder) } }
        let current = chosen ?? files.first?.id
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(folders, id: \.self) { folder in
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.system(size: 10))
                        Text(folder.isEmpty ? "/" : folder).lineLimit(1).truncationMode(.head)
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 3)
                    ForEach(files.filter { $0.folder == folder }) { file in
                        FileRow(file: file, on: file.id == current) { chosen = file.id }
                    }
                }
            }
            .padding(8)
        }
        .scrollIndicators(.never)
    }

    private struct FileRow: View {
        let file: GitDiff.File
        let on: Bool
        let pick: () -> Void

        var body: some View {
            Button(action: pick) {
                HStack(spacing: 7) {
                    Circle().fill(file.status == .added ? DiffWindow.added : file.status == .deleted ? DiffWindow.removed : Color(red: 0.95, green: 0.75, blue: 0.35))
                        .frame(width: 6, height: 6)
                    Text(file.name).font(.system(size: 12.5, weight: on ? .medium : .regular)).foregroundStyle(.white.opacity(file.status == .deleted ? 0.6 : 0.94))
                        .strikethrough(file.status == .deleted).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    if file.added > 0 { Text("+\(file.added)").foregroundStyle(DiffWindow.added) }
                    if file.removed > 0 { Text("−\(file.removed)").foregroundStyle(DiffWindow.removed) }
                }
                .font(.system(size: 11).monospacedDigit())
                .padding(.horizontal, 8).frame(height: 26)
                .background(.white.opacity(on ? 0.13 : 0), in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .controlStyle(ChoiceStyle(ink: .white, radius: 7), radius: 7)
            .accessibilityLabel("\(file.path), \(file.added) added, \(file.removed) removed")
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    static let limit = 3000

    /// One file's lines: numbers on the left, a green or red ground under what was added or
    /// removed, and a stronger mark on the part of a line that changed.
    private func lines(_ file: GitDiff.File) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(file.path).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.9)).lineLimit(1).truncationMode(.head)
                    Text(file.status == .added ? "new" : file.status == .deleted ? "deleted" : file.status == .renamed ? "renamed" : "")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                }
                .padding(.horizontal, 14).frame(height: 36)
                if file.binary || file.lines.isEmpty {
                    Text(file.binary ? "Not text: nothing to show line by line." : "No lines changed.").font(.system(size: 13)).foregroundStyle(.white.opacity(0.55)).padding(14)
                }
                ForEach(Array(file.lines.prefix(Self.limit).enumerated()), id: \.offset) { _, line in row(line) }
                if file.lines.count > Self.limit {
                    Text("\(file.lines.count - Self.limit) more lines are not shown.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).padding(14)
                }
            }
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder private func row(_ line: GitDiff.Line) -> some View {
        if line.kind == .hunk {
            HStack(spacing: 8) {
                Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold))
                Text(line.text).lineLimit(1)
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color(red: 0.6, green: 0.72, blue: 1).opacity(0.85))
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(Color(red: 0.35, green: 0.5, blue: 1).opacity(0.1))
            .padding(.vertical, 4)
        } else {
            let tint = line.kind == .added ? Self.added : Self.removed
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(line.old.map(String.init) ?? "").frame(width: 40, alignment: .trailing)
                Text(line.new.map(String.init) ?? "").frame(width: 40, alignment: .trailing)
                Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : "").frame(width: 22)
                    .foregroundStyle(tint)
                Self.words(line, tint: tint).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.white.opacity(0.34))
            .padding(.vertical, 1.5).padding(.trailing, 12)
            .background(line.kind == .context ? Color.clear : tint.opacity(0.13))
            .overlay(alignment: .leading) { if line.kind != .context { Rectangle().fill(tint.opacity(0.9)).frame(width: 2) } }
        }
    }

    /// The line's text, the changed part of it on a stronger ground.
    static func words(_ line: GitDiff.Line, tint: Color) -> Text {
        var text = AttributedString(line.text.isEmpty ? " " : line.text)
        text.foregroundColor = Color.white.opacity(line.kind == .context ? 0.72 : 0.96)
        if let changed = line.changed, changed.upperBound <= line.text.count {
            let from = text.index(text.startIndex, offsetByCharacters: changed.lowerBound), to = text.index(text.startIndex, offsetByCharacters: changed.upperBound)
            text[from..<to].backgroundColor = tint.opacity(0.38)
        }
        return Text(text)
    }
}

/// The changes window over the board, with the board dimmed behind it. A click past it, its
/// cross or Escape closes it.
struct DiffLayer: View {
    @Bindable var desk: TaskDesk
    let folder: URL?
    let area: CGSize

    var body: some View {
        let width = max(min(980, area.width - 48), 0), height = max(min(640, area.height - 48), 0)
        ZStack {
            if let id = desk.changes, width > 200, height > 160 {
                Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture { desk.showChanges(nil) }.transition(.opacity).accessibilityHidden(true)
                let task = desk.task(id)
                DiffWindow(folder: task?.workspace?.folder ?? folder, base: task?.workspace?.base,
                           pullRequest: task?.workspace?.number ?? task?.change?.pullRequest,
                           resolving: task?.pendingResolution == true) { desk.showChanges(nil) }
                    .onTapGesture {}
                    .frame(width: width, height: height)
                    .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .id(id)
            }
        }
        .frame(width: area.width, height: area.height)
        .allowsHitTesting(desk.changes != nil)
    }
}
