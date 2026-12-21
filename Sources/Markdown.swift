import SwiftUI

/// One block of an agent's answer. Agents write Markdown out of habit; the chat shows it as
/// formatted text instead of raw marks.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, String)
    /// `marker` is nil for a bullet, the number as written for a numbered item. `done` is set for a task item.
    case item(depth: Int, marker: String?, done: Bool?, String)
    case code(language: String?, String)
    case quote(String)
    case rule
    case table(header: [String], rows: [[String]])

    /// Splits an answer into blocks. Never fails: marks it does not know stay as text, and an
    /// answer cut off mid-way (a code block still open) shows what has arrived.
    static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MarkdownBlock] = [], paragraph: [String] = [], index = 0
        var indents: [Int] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        while index < lines.count {
            let line = lines[index], trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = fence(trimmed) {
                flush()
                // A block fenced inside a list item is indented with it; that indent is not code.
                let indent = line.prefix { $0 == " " }.count
                var body: [String] = [], closed = false
                index += 1
                while index < lines.count {
                    let inner = lines[index].trimmingCharacters(in: .whitespaces)
                    index += 1
                    // A longer fence can hold a shorter one: only a run at least as long closes it.
                    if inner.count >= fence.run, inner.allSatisfy({ $0 == fence.mark }) { closed = true; break }
                    var code = Substring(lines[index - 1])
                    var cut = indent
                    while cut > 0, code.hasPrefix(" ") { code = code.dropFirst(); cut -= 1 }
                    body.append(String(code))
                }
                if !closed, body.last?.isEmpty == true { body.removeLast() }
                blocks.append(.code(language: fence.language, body.joined(separator: "\n")))
            } else if let html = html(trimmed) {
                flush()
                if let html { blocks.append(html) }
                index += 1
            } else if trimmed.isEmpty {
                flush()
                index += 1
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                index += 1
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                index += 1
            } else if trimmed.hasPrefix(">") {
                flush()
                var body: [String] = []
                while index < lines.count, case let quoted = lines[index].trimmingCharacters(in: .whitespaces), quoted.hasPrefix(">") {
                    let rest = quoted.dropFirst()
                    body.append(String(rest.hasPrefix(" ") ? rest.dropFirst() : rest))
                    index += 1
                }
                blocks.append(.quote(body.joined(separator: "\n")))
            } else if trimmed.contains("|"), index + 1 < lines.count, isTableDivider(lines[index + 1], columns: cells(trimmed).count) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count, case let row = lines[index].trimmingCharacters(in: .whitespaces), !row.isEmpty, row.contains("|") {
                    // Every row is as wide as the header: a short row is padded, a long one cut.
                    let found = cells(row)
                    rows.append((0..<header.count).map { $0 < found.count ? found[$0] : "" })
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
            } else if case .item(let indent, let marker, let done, let body)? = item(line) {
                flush()
                // Depth comes from the items above, not from counting spaces: agents indent by 2, 3 or 4.
                if case .item? = blocks.last {} else { indents = [] }
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last.map({ $0 < indent }) ?? true { indents.append(indent) }
                blocks.append(.item(depth: min(indents.count - 1, 4), marker: marker, done: done, body))
                index += 1
            } else if paragraph.isEmpty, case .item(let depth, let marker, let done, let body)? = blocks.last,
                      line.hasPrefix(" ") || line.hasPrefix("\t"), index > 0, !lines[index - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                // An indented line right under a list item continues that item.
                blocks[blocks.count - 1] = .item(depth: depth, marker: marker, done: done, body + " " + trimmed)
                index += 1
            } else {
                paragraph.append(trimmed)
                index += 1
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).hasPrefix(" ") else { return nil }
        var body = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
        // A closing run of # is decoration, but only when it stands apart: "C#" keeps its sign.
        let bare = String(body.reversed().drop { $0 == "#" }.reversed())
        if bare.count < body.count, bare.isEmpty || bare.hasSuffix(" ") { body = bare.trimmingCharacters(in: .whitespaces) }
        return body.isEmpty ? nil : .heading(level: level, body)
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        return marks.count >= 3 && ["-", "*", "_"].contains { mark in marks.allSatisfy { $0 == mark } }
    }

    private static func fence(_ line: String) -> (mark: Character, run: Int, language: String?)? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let run = line.prefix { $0 == mark }.count
        let info = line.dropFirst(run).trimmingCharacters(in: .whitespaces)
        guard run >= 3, !(mark == "`" && info.contains("`")) else { return nil }
        return (mark, run, info.split(separator: " ").first.map(String.init))
    }

    /// HTML that agents drop into answers. Returns nil for a line that is not such HTML, `.some(nil)`
    /// for one to hide (a comment, a details wrapper), or the block to show in its place.
    private static func html(_ line: String) -> MarkdownBlock?? {
        let low = line.lowercased()
        if low.hasPrefix("<!--"), low.hasSuffix("-->") { return .some(nil) }
        if low == "</details>" || low == "<details>" || low == "<details open>" { return .some(nil) }
        if low.hasPrefix("<summary>"), low.hasSuffix("</summary>") {
            let title = line.dropFirst(9).dropLast(10).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? .some(nil) : .paragraph("**\(title)**")
        }
        return nil
    }

    private static func isTableDivider(_ line: String, columns: Int) -> Bool {
        let parts = cells(line.trimmingCharacters(in: .whitespaces))
        return line.contains("-") && parts.count == columns && parts.allSatisfy { part in
            let dashes = part.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
        }
    }

    /// Splits a table row. A pipe inside `code` or written as \| belongs to its cell.
    private static func cells(_ line: String) -> [String] {
        var found: [String] = [], cell = "", code = false, escaped = false
        for character in line {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|", !code {
                found.append(cell)
                cell = ""
            } else {
                if character == "`" { code.toggle() }
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        found.append(cell)
        found = found.map { $0.trimmingCharacters(in: .whitespaces) }
        if found.count > 1, found.first == "" { found.removeFirst() }
        if found.count > 1, found.last == "" { found.removeLast() }
        return found
    }

    private static func item(_ line: String) -> MarkdownBlock? {
        var indent = 0
        var rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" {
            indent += first == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        // The raw indent; parse turns it into a depth.
        let depth = indent
        if let mark = rest.first, "-*+".contains(mark), rest.dropFirst().hasPrefix(" ") {
            var body = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { return nil }
            var done: Bool?
            for (box, state) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where body.hasPrefix(box) {
                done = state
                body = String(body.dropFirst(4))
            }
            return .item(depth: depth, marker: nil, done: done, body)
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        let after = rest.dropFirst(digits.count)
        if (1...9).contains(digits.count), let close = after.first, close == "." || close == ")", after.dropFirst().hasPrefix(" ") {
            let body = after.dropFirst(2).trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? nil : .item(depth: depth, marker: String(digits), done: nil, body)
        }
        return nil
    }
}

/// An agent's answer, shown as formatted text on a card's ground.
struct MarkdownText: View {
    let text: String
    let ink: CardInk
    /// Names this answer among the board's command runs; nil shows commands without a Run button.
    var runKey: String?
    /// A narrow discussion lane can wrap cells before falling back to horizontal scrolling.
    var tableWidth: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { index, block in
                view(block, index).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: MarkdownBlock, _ index: Int) -> some View {
        switch block {
        case .paragraph(let body):
            Text(inline(body)).font(.system(size: 14)).foregroundStyle(ink.title).lineSpacing(3)
                .textSelection(.enabled)
        case .heading(let level, let body):
            Text(inline(body))
                .font(.system(size: level == 1 ? 17 : level == 2 ? 15.5 : level == 3 ? 14 : 13, weight: .semibold))
                .foregroundStyle(level > 3 ? ink.body : ink.title)
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .item(let depth, let marker, let done, let body):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Group {
                    if let done {
                        Image(systemName: done ? "checkmark.square.fill" : "square").font(.system(size: 12))
                    } else {
                        Text(marker.map { $0 + "." } ?? "•").font(.system(size: 14).monospacedDigit())
                    }
                }
                .foregroundStyle(ink.quiet)
                .frame(minWidth: 14, alignment: .trailing)
                Text(inline(body)).font(.system(size: 14)).foregroundStyle(ink.title).lineSpacing(3)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(depth) * 16)
            .padding(.top, -3)
        case .code(let language, let body):
            CodeBlock(language: language, code: body, ink: ink, runKey: runKey.map { "\($0) \(index)" })
        case .quote(let body):
            // A quote holds blocks of its own: lists, code, another quote.
            MarkdownText(text: Self.alert(body), ink: ink, tableWidth: tableWidth.map { $0 - 11 })
                .opacity(0.86)
                .padding(.leading, 11)
                .overlay(alignment: .leading) { Capsule().fill(ink.text(0.34)).frame(width: 2) }
        case .rule:
            Rectangle().fill(ink.plateEdge).frame(height: 1).padding(.vertical, 2)
        case .table(let header, let rows):
            // A table that fits stays put; a wide one scrolls sideways and fades where it goes on.
            ViewThatFits(in: .horizontal) {
                table(header, rows)
                ScrollView(.horizontal) { table(header, rows).padding(.trailing, 28) }
                    .scrollIndicators(.never)
                    .mask(Self.fade)
            }
            .padding(.vertical, 2)
        }
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        // Each column is as wide as its longest cell, up to 220 pt; longer cells wrap.
        var widths = Self.columns(header, rows)
        if let tableWidth {
            // Let short labels keep their natural size and share the remaining
            // space among the longer cells. Very wide tables still scroll.
            var space = tableWidth - 16 * CGFloat(widths.count - 1)
            let order = widths.indices.sorted { widths[$0] < widths[$1] }
            for (index, column) in order.enumerated() {
                let share = floor(space / CGFloat(widths.count - index))
                widths[column] = min(widths[column], max(100, share))
                space -= widths[column]
            }
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
                    Text(inline(cell)).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink.title)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: widths[column], alignment: .leading)
                }
            }
            Rectangle().fill(ink.plateEdge).frame(height: 1)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        Text(inline(cell)).font(.system(size: 13)).foregroundStyle(ink.title)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: widths[column], alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    /// Column widths for a table: the longest cell's width, between 28 and 220 pt.
    static func columns(_ header: [String], _ rows: [[String]]) -> [CGFloat] {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        return header.indices.map { column in
            let cells = [header[column]] + rows.map { column < $0.count ? $0[column] : "" }
            let widest = cells.map { cell in
                String(inline(cell).characters).split(separator: "\n").map { ceil((String($0) as NSString).size(withAttributes: [.font: font]).width) + 6 }.max() ?? 0
            }.max() ?? 0
            return min(max(widest, 28), 220)
        }
    }

    /// Fades the right edge of content that scrolls sideways: the sign that there is more.
    static let fade = LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing)

    /// GitHub's alert marks ([!NOTE], [!WARNING]) become a bold word.
    static func alert(_ body: String) -> String {
        guard body.hasPrefix("[!"), let close = body.firstIndex(of: "]") else { return body }
        let word = body[body.index(body.startIndex, offsetBy: 2)..<close]
        guard !word.isEmpty, word.allSatisfy(\.isLetter) else { return body }
        return "**\(word.capitalized)**" + body[body.index(after: close)...]
    }

    /// Opens Terminal in a folder (home if it is gone), for running a copied command by hand.
    @discardableResult
    static func openTerminal(in folder: URL?) -> Bool {
        var isFolder: ObjCBool = false
        let place = folder.flatMap { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return false }
        NSWorkspace.shared.open([place], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Puts text on the clipboard as plain text. Returns false if the system refused.
    @discardableResult
    static func copy(_ text: String, to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        return board.setString(text, forType: .string)
    }

    /// Bold, italic, strikethrough, `code` and links inside a block.
    private func inline(_ body: String) -> AttributedString {
        Self.inline(body, code: ink.text(0.1), link: ink.surface == .dark ? Color(red: 0.6, green: 0.76, blue: 1) : Color(red: 0.1, green: 0.34, blue: 0.8))
    }

    /// Inline HTML turned into what it means: a line break, code, or nothing.
    static func plain(_ body: String) -> String {
        guard body.contains("<") else { return body }
        var text = body
        for (pattern, with) in [("<!--.*?-->", ""), ("<br\\s*/?>", "\n"), ("</?(code|kbd)>", "`"), ("</?(sup|sub|details|summary|span|u)( [^>]*)?>", "")] {
            text = text.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        return text
    }

    static func inline(_ body: String, code: Color = .clear, link: Color = .accentColor) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard var styled = try? AttributedString(markdown: plain(body), options: options) else { return AttributedString(body) }
        for run in styled.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                styled[run.range].font = .system(size: 12.5, design: .monospaced)
                styled[run.range].backgroundColor = code
            }
            if run.link != nil {
                styled[run.range].foregroundColor = link
                styled[run.range].underlineStyle = .single
            }
        }
        return styled
    }
}

/// A fenced block from an answer: its language, the code, a button that copies exactly the code,
/// and, for a shell command, a button that runs it here with its output and a place to answer it.
private struct CodeBlock: View {
    let language: String?
    let code: String
    let ink: CardInk
    /// Names this block among the board's runs; nil where commands cannot be run.
    let runKey: String?
    @Environment(ShellRuns.self) private var runs: ShellRuns?
    /// After Copy the same button offers Terminal: paste it to someone, or run it yourself.
    @State private var copy = Copy.ready
    private enum Copy { case ready, copied, terminal }

    var body: some View {
        let run = runKey.flatMap { key in ShellRuns.runnable(language) ? runs?.run(for: key) : nil }

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(language ?? "").font(.system(size: 11, weight: .medium)).foregroundStyle(ink.quiet)
                Spacer(minLength: 0)
                if let run {
                    if run.state == .running {
                        small("Stop", "stop.fill", help: "Stop the command") { run.stop() }
                    } else {
                        small(run.state == .idle ? "Run" : "Run again", "play.fill", help: "Run in the project's folder") {
                            run.start(code, in: runs?.folder)
                        }
                    }
                }
                switch copy {
                case .ready:
                    small("Copy", "doc.on.doc", help: "Copy the code") {
                        guard MarkdownText.copy(code) else { return }
                        copy = .copied
                        Task {
                            try? await Task.sleep(for: .seconds(0.9))
                            copy = .terminal
                            try? await Task.sleep(for: .seconds(20))
                            copy = .ready
                        }
                    }
                case .copied:
                    small("Copied", "checkmark", help: "Copied") {}
                case .terminal:
                    small("Terminal", "terminal", help: "Copied. Open Terminal in the project's folder to paste it") {
                        MarkdownText.openTerminal(in: runs?.folder)
                    }
                }
            }
            .animation(.easeOut(duration: 0.14), value: copy)
            // Code that fits stays put; longer lines scroll sideways and fade where they go on.
            ViewThatFits(in: .horizontal) {
                text
                ScrollView(.horizontal) { text.padding(.trailing, 28) }
                    .scrollIndicators(.never)
                    .mask(MarkdownText.fade)
            }
            if let run, run.state != .idle {
                ShellOutput(run: run, ink: ink)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.top, 7)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ink.text(ink.surface == .dark ? 0.07 : 0.045), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ink.plateEdge) }
    }

    private var text: some View {
        Text(code.isEmpty ? " " : code)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(ink.title)
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: true)
    }

    private func small(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 7)
            .frame(height: 20)
            .contentTransition(.opacity)
        }
        .controlStyle(CardButtonStyle(ink: ink))
        .help(help)
        .accessibilityLabel(title)
    }
}

/// What a running command printed, where to answer it, and how it ended.
private struct ShellOutput: View {
    let run: ShellRun
    let ink: CardInk
    @State private var reply = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(ink.plateEdge).frame(height: 1)
            if !run.output.text.isEmpty {
                ScrollView {
                    Text(run.output.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(ink.body)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .scrollIndicators(.never)
                .frame(maxHeight: 150)
            }
            switch run.state {
            case .running:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    // A command that has switched echo off is reading a password: the field hides it too.
                    Group {
                        if run.hidesInput {
                            SecureField("Password", text: $reply, prompt: Text("Password").foregroundStyle(ink.quiet))
                        } else {
                            TextField("Input", text: $reply, prompt: Text("Type here if it asks").foregroundStyle(ink.quiet))
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ink.title)
                    .focused($typing)
                    .onSubmit {
                        run.send(reply)
                        reply = ""
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .fieldBorder(focused: typing, radius: 6, ink: ink.title, edge: ink.plateEdge)
                    .background(ink.plate(), in: .rect(cornerRadius: 6, style: .continuous))
                }
                .onChange(of: run.hidesInput) { _, hidden in
                    // It is asking for a password: put the cursor where it goes.
                    if hidden { typing = true }
                }
            case .ended(let code):
                HStack(spacing: 5) {
                    Image(systemName: code == 0 ? "checkmark" : "xmark").font(.system(size: 9.5, weight: .bold))
                    Text(code == 0 ? "Done" : "Failed, exit \(code)").font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(code == 0 ? ink.added : ink.removed)
            case .idle:
                EmptyView()
            }
        }
        .environment(\.colorScheme, ink.surface == .dark ? .dark : .light)
        .onChange(of: run.state) { reply = "" }
    }
}
