import AppKit

extension CanvasBlock {
    var isPin: Bool { discussionFile != nil && text.isEmpty && !isImage }

    var writingHeader: CGFloat {
        if isPin { return 26 }
        if title.isEmpty { return 0 }
        return Self.discussionHeader(title, width: frame.width - (introduction == nil ? 0 : 28))
    }

    // Only collapse at a paragraph boundary. The source remains intact for
    // editing, delivery, Undo and requests about a passage below the fold.
    var introduction: String? {
        guard discussionGenerated == true, discussionLayout == nil, !title.isEmpty,
              text.count > 260, let end = text.range(of: "\n\n") else { return nil }
        let lead = String(text[..<end.lowerBound])
        guard !lead.isEmpty, lead.count <= 210, !lead.contains("\n"),
              !lead.contains("[ ]"), !lead.lowercased().contains("[x]"), !lead.hasPrefix("`") else { return nil }
        return lead
    }

    var readingCopy: String {
        if discussionFolded == true, let introduction { return introduction }
        return text
    }

    @MainActor func writingHeight(editing: Bool = false) -> CGFloat {
        let header = writingHeader
        let footer = discussionFile.map { DiscussionMedia.footerHeight(for: $0) } ?? 0
        if !editing && isPin { return header + footer }
        let layout = editing ? nil : discussionLayout
        let body = DiscussionAnimation(text, layout: layout)?.height
            ?? DiscussionDemo(text, layout: layout)?.height
            ?? DiscussionVisual(text, layout: layout)?.height
            ?? CanvasNote.readingHeight(editing ? text : readingCopy, width: frame.width,
                                        onCanvas: true, editing: editing)
        return max(40, header + body + (layout == "document" ? 36 : 0) + (editing ? 0 : footer) + 4)
    }
}

extension CanvasSpace {
    /// Let text grow in the same column. A note in another column stays put.
    @MainActor mutating func fitWriting(at index: Int, editing: Bool = false, growOnly: Bool = false) {
        guard discussion != nil, !blocks[index].isImage else { return }
        let old = blocks[index].frame
        let height = blocks[index].writingHeight(editing: editing)
        guard height > old.height || (!growOnly && height < old.height) else { return }
        guard height > old.height else { blocks[index].frame.size.height = height; return }
        var frames = blocks.map(\.frame)
        frames[index].size.height = height
        let ink = (marks ?? []).filter { !$0.linked }.map { $0.extent.insetBy(dx: -$0.width, dy: -$0.width) }
        if ink.contains(where: { !$0.intersects(old) && $0.intersects(frames[index]) }) { return }
        var expanded = [index]
        for j in blocks.indices.sorted(by: { blocks[$0].frame.minY < blocks[$1].frame.minY })
            where j != index && blocks[j].frame.minY >= old.maxY {
            let frame = blocks[j].frame
            let limit = expanded.map { frames[$0] }.filter {
                $0.insetBy(dx: 0, dy: -10).intersects(frame)
            }.map(\.maxY).max()
            if let limit {
                // Keep pinned media, handwriting and user notes anchored.
                // A constrained editor can scroll instead of covering them.
                guard blocks[j].discussionGenerated == true, blocks[j].discussionEdited != true,
                      !blocks[j].isImage, blocks[j].discussionFile == nil,
                      !ink.contains(where: { $0.intersects(frame) }) else { return }
                frames[j].origin.y = limit + 16
                guard !ink.contains(where: { $0.intersects(frames[j]) }) else { return }
                expanded.append(j)
            }
        }
        for i in expanded { blocks[i].frame = frames[i] }
    }

    /// Older discussions sometimes contain a single long generated response.
    /// Only expand explicit, peer Markdown sections with a retained transcript.
    /// Never reinterpret a user layout, an annotated note, or a delivered board.
    @MainActor mutating func prepareWriting() {
        guard let discussion, discussion.versions.isEmpty, blocks.count == 1, let note = blocks.first,
              !note.collapsed, !note.isImage, note.discussionGenerated == true, note.discussionEdited != true,
              note.discussionFile == nil, note.discussionLayout == nil, note.marks?.isEmpty != false,
              marks?.isEmpty != false, note.frame.origin == .zero,
              discussion.originals?.values.contains(where: { $0.contains(note.text) }) == true,
              let parts = CanvasPatch.sections(note.text) else { return }
        let origin = note.frame.origin
        blocks = parts.enumerated().map { index, part in
            var piece = CanvasBlock(title: part.title, frame: CGRect(origin: origin, size: CGSize(width: 344, height: 40)),
                                    text: part.text, discussionGenerated: true)
            if index == 0 { piece.id = note.id }
            if piece.introduction != nil { piece.discussionFolded = true }
            piece.frame.size.height = piece.writingHeight()
            return piece
        }
        let count = blocks.count
        var y = origin.y
        for i in stride(from: 0, to: count, by: 2) {
            blocks[i].frame.origin.y = y
            var row = blocks[i].frame.height
            if i + 1 < count {
                blocks[i+1].frame.origin = CGPoint(x: origin.x + 376, y: y)
                row = max(row, blocks[i+1].frame.height)
            }
            y += row + 24
        }
    }
}

extension CanvasPatch {
    // A guide, table, code sample or an unstructured paragraph is indivisible.
    static func sections(_ text: String) -> [(title: String, text: String)]? {
        guard text.count > 420, !text.contains("```"), !text.contains("~~~"),
              let prefix = ["## ", "### "].first(where: { text.hasPrefix($0) }) else { return nil }
        let sections = String(text.dropFirst(prefix.count)).components(separatedBy: "\n" + prefix)
        guard (2...6).contains(sections.count) else { return nil }
        var parts: [(title: String, text: String)] = []
        for section in sections {
            guard let end = section.firstIndex(of: "\n") else { return nil }
            let title = section[..<end].trimmingCharacters(in: .whitespaces)
            let body = section[end...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 80, !body.isEmpty else { return nil }
            parts.append((title, body))
        }
        return parts
    }
}

extension CanvasStore {
    func toggleWriting(_ block: UUID, on id: UUID) {
        guard !readOnly, let board = space(id), let j = board.blocks.firstIndex(where: { $0.id == block }),
              board.blocks[j].introduction != nil else { return }
        change(id) { page in
            page.blocks[j].discussionFolded = page.blocks[j].discussionFolded != true
            page.fitWriting(at: j)
        }
    }
}
