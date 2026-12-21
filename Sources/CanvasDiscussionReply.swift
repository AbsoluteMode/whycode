import Foundation

/// Keep long and structured answers readable in chat without creating board content.
enum DiscussionReply {
    static func brief(_ text: String) -> Bool {
        guard text.count <= 450, text.split(whereSeparator: \.isWhitespace).count <= 75,
              text.filter(\.isNewline).count <= 3 else { return false }
        return MarkdownBlock.parse(text).allSatisfy {
            if case .paragraph = $0 { return true }
            return false
        }
    }

    static func summary(_ text: String, titles: [String] = [], onBoard: Bool = false) -> String {
        if !text.isEmpty && brief(text) && (!onBoard || text.count <= 160) { return text }
        // Prefer a complete conclusion or a final question. Never cut a sentence.
        let lines = text.split(whereSeparator: \.isNewline)
        if let last = lines.last, last.last == "?", brief(String(last)) { return String(last) }
        if let end = text.range(of: #"[.!?。！？](?=\s|$)"#, options: .regularExpression) {
            let sentence = String(text[..<end.upperBound])
            if sentence.count > 8, brief(sentence) { return sentence }
        }
        if onBoard && brief(text) { return text }
        for count in [3, 2, 1] {
            let topics = titles.prefix(count).joined(separator: " · ")
            if !topics.isEmpty && brief(topics) { return topics }
        }
        return text.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil
            ? "See details" : "Подробнее"
    }
}

extension CanvasPatch.Note {
    func layoutValue(on block: CanvasBlock?) -> String? {
        guard let layout else { return block?.discussionLayout }
        if layout == "document" || layout == "demo" || layout == "animation" { return layout }
        return DiscussionVisual.Layout(rawValue: layout)?.rawValue
    }

    func fileValue(on block: CanvasBlock?) -> String? {
        guard let file else { return block?.discussionFile }
        return file.isEmpty ? nil : file
    }
}

extension CanvasPatch {
    // Resolve a quoted edit against the exact turn snapshot, before touching the board.
    // The full-block concurrency guard in CanvasRevision still runs at application time.
    mutating func expandReplacements(on board: CanvasSpace) -> Bool {
        var expanded: [Note] = []
        let deleted = Set(remove ?? [])
        for note in changes ?? [] {
            let block = board.blocks.first { $0.id.uuidString == note.id }
            if let block, deleted.contains(block.id) { return false }
            guard let quote = note.replacing else { expanded.append(note); continue }
            guard let block, !block.isImage, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let match = block.text.range(of: quote, options: .literal),
                  block.text.range(of: quote, options: .literal, range: match.upperBound..<block.text.endIndex) == nil
            else { return false }
            let newText = block.text.replacingCharacters(in: match, with: note.text)
            guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, newText.count <= 16000
            else { return false }
            expanded.append(Note(id: note.id, title: block.title, text: newText, layout: note.layout,
                                 file: note.file, replacing: quote))
        }
        changes = expanded
        return true
    }

    // A heading, a long paragraph or a selection is never sufficient reason to
    // manufacture more notes or connections. Only an explicit edge draws a line.
    mutating func organize(on board: CanvasSpace) {
        var notes = changes ?? []
        let reply = answer ?? ""
        var endpoints: [String:String] = [:]
        notes.removeAll { note in
            guard UUID(uuidString: note.id) == nil,
                  let same = board.blocks.first(where: { !$0.isImage && $0.title == note.title && $0.text == note.text &&
                      note.layoutValue(on: $0) == $0.discussionLayout &&
                      note.fileValue(on: $0) == $0.discussionFile }) else { return false }
            endpoints[note.id] = same.id.uuidString
            return true
        }
        changes = notes
        arrows = (arrows ?? []).map { Arrow(from: endpoints[$0.from] ?? $0.from, to: endpoints[$0.to] ?? $0.to) }
        let source = notes.map { "## " + $0.title + "\n\n" + $0.text }.joined(separator: "\n\n")
        if !DiscussionReply.brief(reply) || !source.isEmpty {
            original = [reply, source].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        if notes.count == 1, let note = notes.first, UUID(uuidString: note.id) == nil,
           note.layout == nil || note.layout == "text", note.file == nil, arrows?.isEmpty != false,
           let parts = Self.sections(note.text) {
            changes = parts.enumerated().map { index, part in
                Note(id: index == 0 ? note.id : "\(note.id)-\(index)", title: part.title, text: part.text)
            }
        }
        if !DiscussionReply.brief(reply) || (reply.isEmpty && !notes.isEmpty) {
            answer = DiscussionReply.summary(reply, titles: notes.map(\.title))
        }
    }
}
