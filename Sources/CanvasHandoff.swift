import AppKit
import ImageIO

/// Identity belongs to the worker turn. Later Support replies don't change it.
struct HandoffBoardID: Codable, Hashable {
    let task: String
    let turn: Int

    init?(_ id: String, _ chat: [BoardTask.Exchange]) {
        guard let index = chat.lastIndex(where: { $0.supportReply != true && $0.to.isEmpty }),
              case .handoff = chat[index].flow else { return nil }
        task = id
        turn = index
    }
}

/// A row uses the whole width. Notes use the native Markdown metrics, images their
/// decoded aspect ratio. Only the worker or an explicit Arrange command chooses the rows.
@MainActor private struct HandoffRows {
    struct Cell {
        let span: Int
        let text: String
        let ratio: CGFloat?
    }

    static func frames(_ rows: [[Cell]], at start: CGPoint, width: CGFloat? = nil) -> [CGRect] {
        let gap: CGFloat = 16
        let columns = rows.map { $0.reduce(0) { $0 + $1.span } }.max() ?? 1
        let width = max(width ?? 0, 880, CGFloat(columns) * 324 - gap)
        var y = start.y
        var result = [CGRect]()
        for row in rows where !row.isEmpty {
            let unit = (width + gap) / CGFloat(row.reduce(0) { $0 + $1.span })
            let widths = row.map { unit * CGFloat($0.span) - gap }
            let heights = zip(row, widths).map { cell, w -> CGFloat in
                if let ratio = cell.ratio { return min(620, ceil(w * ratio) + 38) }
                return min(540, CanvasNote.readingHeight(cell.text, width: w) + 48)
            }
            let height = max(120, heights.max() ?? 0)
            var x = start.x
            for w in widths {
                result.append(CGRect(x: x, y: y, width: w, height: height))
                x += w + gap
            }
            y += height + gap
        }
        return result
    }
}

extension CanvasSpace {
    var canArrangeHandoff: Bool {
        handoff != nil && !collapsed && blocks.count > 1 && !blocks.contains(where: \.collapsed)
            && (marks ?? []).allSatisfy { $0.start != nil && $0.end != nil }
    }
}

extension CanvasStore {
    // The incoming process can finish a transfer before the first window
    // appears. Compare the same editable report in both processes.
    func bindHandoff(to desk: TaskDesk, workflow: CGRect = .zero) {
        desk.saveHandoff = { [weak self, weak desk] task in
            self?.preserveHandoff(task, root: task.workspace?.folder ?? desk?.runs.folder, workflow: workflow)
        }
        desk.saveConflictHandoff = desk.saveHandoff
        desk.handoffSnapshot = { [weak self] task in
            self?.handoffSpace(task)?.snapshot(task) ?? task
        }
    }

    /// Keep existing reading order and every block ID. Freehand marks without
    /// two anchors cannot follow a reflow, so leave those boards untouched.
    func arrangeHandoff(_ id: UUID) {
        guard let board = spaces.first(where: { $0.id == id }), board.canArrangeHandoff else { return }
        var rows = [[CanvasBlock]]()
        for block in board.blocks.sorted(by: { $0.frame.minY < $1.frame.minY }) {
            if let row = rows.last, let first = row.first, block.frame.minY - first.frame.minY < 24, row.count < 4 {
                rows[rows.count - 1].append(block)
            } else { rows.append([block]) }
        }
        rows = rows.map { $0.sorted { $0.frame.minX < $1.frame.minX } }
        let cells = rows.map { row in row.map { block in
            let size = block.isImage ? image(block)?.size : nil
            return HandoffRows.Cell(span: 1, text: block.text, ratio: size.map { $0.height / max(1, $0.width) })
        } }
        let frames = HandoffRows.frames(cells, at: board.content.origin)
        let byID = Dictionary(uniqueKeysWithValues: zip(rows.joined().map(\.id), frames))
        change(id) { value in
            for i in value.blocks.indices {
                if let frame = byID[value.blocks[i].id] { value.blocks[i].frame = frame }
            }
        }
    }

    func handoffSpace(_ task: BoardTask) -> CanvasSpace? {
        guard let key = HandoffBoardID(task.id, task.chat) else { return nil }
        return spaces.first { $0.handoff == key }
    }

    /// A conflict turn can go straight to Done without opening the new board.
    /// Copy the evidence now, while the verified task checkout is still present.
    func preserveHandoff(_ task: BoardTask, root: URL?, workflow: CGRect) -> ConflictBoard? {
        guard !readOnly, let root, let key = HandoffBoardID(task.id, task.chat) else { return nil }
        if handoffSpace(task) == nil {
            guard !hasHandoffHistory(key) else { return nil }
            _ = openHandoff(task, root: root, workflow: workflow, pages: [], preservingHistory: true)
        } else { flush() }
        guard error == nil, let saved = handoffSpace(task) else { return nil }
        let id = saved.id
        return ConflictBoard(present: {
            !self.readOnly && self.error == nil && self.spaces.contains { $0.handoff == key && $0.id == id }
        }, archiveIfMissing: { self.archiveIfMissing(saved) })
    }

    /// Legacy Done records may predate the canvas. Build their view in memory only,
    /// without touching the live workspace or resolving paths in a removed worktree.
    func completedBoards(_ record: SupportRecord) -> [CanvasSpace] {
        var result = archived.filter { $0.handoff?.task == record.id }
        guard let chat = record.transcript else { return result }
        for i in chat.indices {
            guard chat[i].supportReply != true, chat[i].to.isEmpty, case .handoff(let report) = chat[i].flow,
                  report.valid else { continue }
            if let index = result.firstIndex(where: { $0.handoff?.turn == i }) {
                if result[index].importedSources == nil, let layout = report.board, layout.valid(for: report.artifacts) {
                    result[index].complete(report, layout: layout, root: nil, legacy: true)
                }
            } else {
                let task = BoardTask(id: record.id, title: record.title, activity: "", agent: "", phase: .needsYou,
                                     chat: Array(chat.prefix(i + 1)))
                if let board = CanvasStore().openHandoff(task, root: nil, workflow: .zero, pages: []) {
                    result.append(board)
                }
            }
        }
        return result.sorted { ($0.handoff?.turn ?? 0) > ($1.handoff?.turn ?? 0) }
    }

    /// The envelope is the only import path. Never repopulate existing, possibly edited blocks.
    func openHandoff(_ task: BoardTask, root: URL?, workflow: CGRect, pages: [CGRect],
                     preservingHistory: Bool = false) -> CanvasSpace? {
        guard !readOnly, let key = HandoffBoardID(task.id, task.chat),
              let report = task.handoff, report.valid else { return nil }
        let board = report.board ?? Handoff.Board(rows: report.highlights.map { [.init(title: $0.title, source: $0.id)] })
        guard board.valid(for: report.artifacts) else { return nil }
        if handoffSpace(task) == nil { recoverHandoff(key) }
        if let existing = handoffSpace(task) {
            // Migrate only the system-generated legacy label. Keep owner renames.
            let legacy = existing.title == "Handoff · " + task.shownTitle.prefix(90)
            if legacy || existing.collapsed || existing.importedSources == nil || existing.attachments == nil {
                change(existing.id) {
                    if legacy { $0.title = task.shownTitle }
                    $0.collapsed = false
                    if $0.importedSources == nil || $0.attachments == nil {
                        $0.complete(report, layout: board, root: root, legacy: $0.importedSources == nil)
                    }
                }
            }
            placeOpenedBoard(existing.id, workflow: workflow, pages: pages)
            active = existing.id
            return handoffSpace(task)
        }
        guard !workflow.isNull, !workflow.isInfinite else { return nil }
        var space = CanvasSpace(title: task.shownTitle, handoff: key)
        if board.keyed {
            let prior = task.previousBoard(before: key.turn)
            var previousKeys = Set<String>()
            // A stale patch is viewable on its own. Never apply it to a different revision.
            if let base = board.base, prior?.turn == base {
                // The envelope can stay closed across several replies. Follow only the
                // declared chain to the last board the owner actually opened.
                var cursor = prior
                while let ancestor = cursor {
                    if let previous = spaces.first(where: {
                        $0.handoff?.task == task.id && $0.handoff?.turn == ancestor.turn
                    }) {
                        space.inherit(previous)
                        let first = task.chat[(ancestor.turn + 1)...key.turn].first {
                            $0.supportReply != true && $0.to.isEmpty
                        }
                        let draft = first?.reportBase ?? task.reportDraft(at: ancestor.turn)
                        space.refreshSections(report, basedOn: draft)
                        previousKeys = ancestor.keys
                        break
                    }
                    guard case .handoff(let older) = task.chat[ancestor.turn].flow,
                          let parent = older.board?.base, parent < ancestor.turn,
                          let earlier = task.previousBoard(before: ancestor.turn), earlier.turn == parent else { break }
                    cursor = earlier
                }
            }
            guard compose(board, report: report, root: root, into: &space, prior: previousKeys) else { return nil }
        } else {
            var y: CGFloat = 0
            for row in board.rows {
                let width: CGFloat = row.count == 1 ? 760 : 372
                var cells = [CanvasBlock]()
                for (column, item) in row.enumerated() {
                    let frame = CGRect(x: CGFloat(column) * (width + 16), y: y, width: width, height: 156)
                    var cell = CanvasBlock(title: item.title, frame: frame)
                    cell.source = item.source
                    if let index = item.image {
                        let path = report.artifacts[index]
                        cell.artifact = path
                        if let root, let image = Self.handoffImage(path, in: root) {
                            cell.imageData = image.data
                            cell.frame.size.height = min(480, max(180, 38 + width * image.ratio))
                        } else { cell.text = "Image unavailable · " + path }
                    } else {
                        cell.text = item.note(report)
                        let lines = cell.text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) {
                            $0 + 1 + $1.count / Int((width - 32) / 8)
                        }
                        cell.frame.size.height = min(380, max(156, 80 + CGFloat(lines) * 23))
                    }
                    cells.append(cell)
                }
                let height = cells.map(\.frame.height).max() ?? 156
                for i in cells.indices { cells[i].frame.size.height = height }
                space.blocks += cells
                y += height + 16
            }
        }
        space.complete(report, layout: board, root: root)
        space.origin = CGPoint(x: workflow.maxX + 88 - space.content.minX, y: workflow.minY + space.headerHeight - space.content.minY)
        placeForOpening(&space, workflow: workflow, pages: pages)
        add(space, preservingHistory: preservingHistory)
        return handoffSpace(task)
    }

    /// A patch is applied to a copy. Owner changes win, and a competing proposal
    /// stays visible beside the board. A missing prior key is a deletion.
    private func compose(_ board: Handoff.Board, report: Handoff, root: URL?,
                         into space: inout CanvasSpace, prior: Set<String>) -> Bool {
        var frames = [String:CGRect]()
        var ids = [String:UUID]()
        var suggestions = [CanvasBlock]()
        var images = [Int: Data]()
        // A renamed result key still addresses the same section. In particular,
        // a previously auto-added result must not acquire a second copy.
        func existing(_ item: Handoff.Board.Block) -> Int? {
            if let i = space.blocks.firstIndex(where: { $0.worker?.key == item.key }) { return i }
            guard let source = item.source else { return nil }
            return space.blocks.firstIndex { $0.source == source }
        }
        if !board.free {
            // New content goes after the inherited board. Patches to known keys
            // keep their original frames so owner moves and omitted blocks survive.
            var keys = [String]()
            var rows = [[HandoffRows.Cell]]()
            for row in board.rows {
                var cells = [HandoffRows.Cell]()
                for item in row {
                    guard let key = item.key else { return false }
                    if let i = existing(item) {
                        frames[key] = space.blocks[i].worker?.frame ?? space.blocks[i].frame
                        continue
                    }
                    guard !prior.contains(key) else { continue }
                    var ratio: CGFloat?
                    if let root, let i = item.image, let image = Self.handoffImage(report.artifacts[i], in: root) {
                        ratio = image.ratio
                        images[i] = image.data
                    }
                    cells.append(.init(span: item.span ?? 1, text: item.note(report), ratio: ratio))
                    keys.append(key)
                }
                rows.append(cells)
            }
            let bounds = space.content
            let start = space.blocks.isEmpty ? CGPoint.zero : CGPoint(x: bounds.minX, y: bounds.maxY + 16)
            let sizes = HandoffRows.frames(rows, at: start, width: space.blocks.isEmpty ? nil : bounds.width)
            for (key, frame) in zip(keys, sizes) { frames[key] = frame }
        }
        for item in board.rows.joined() {
            guard let key = item.key else { return false }
            if let f = item.frame {
                var frame = CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
                if let ref = item.rightOf, let left = frames[ref] { frame = frame.offsetBy(dx: left.maxX, dy: left.minY) }
                frames[key] = frame
            }
            guard let frame = frames[key] else { continue }
            let index = existing(item)
            if index == nil && prior.contains(key) { continue }
            var next = CanvasBlock(title: item.title, frame: frame)
            next.source = item.source
            if let i = item.image {
                let path = report.artifacts[i]
                next.artifact = path
                if board.free || index != nil {
                    if let root { next.imageData = Self.handoffImage(path, in: root)?.data }
                } else { next.imageData = images.removeValue(forKey: i) }
                if next.imageData == nil { next.text = "Image unavailable · " + path }
                var marks = (item.captions ?? []).map {
                    CanvasMark(tool: .text, ink: .black, width: 0.005, points: [$0.at], text: $0.text)
                }
                for arrow in board.arrows ?? [] where arrow.from == key && arrow.to == key {
                    marks.append(CanvasMark(tool: .arrow, ink: .black, width: 0.005, points: [arrow.start, arrow.end]))
                }
                next.marks = marks
            } else { next.text = item.note(report) }
            next.worker = .init(key: key, title: next.title, text: next.text, frame: frame, group: item.group, marks: next.marks)
            if let index, let original = space.blocks[index].worker {
                let mine = space.blocks[index]
                func conflict<T: Equatable>(_ a: T, _ b: T, _ c: T) -> Bool { a != b && b != c && a != c }
                // Only reconcile annotation IDs when replacing the original.
                // A competing proposal must retain fresh, independent mark IDs.
                let clashes = mine.isImage != next.isImage || conflict(original.title, mine.title, next.title)
                    || conflict(original.text, mine.text, next.text) || conflict(original.frame, mine.frame, frame)
                if clashes || (mine.isImage && next.reconcileMarks(with: mine)) {
                    next.worker = nil
                    next.source = nil
                    suggestions.append(next)
                } else {
                    next.collapsed = mine.collapsed
                    if mine.title != original.title { next.title = mine.title }
                    if mine.text != original.text { next.text = mine.text }
                    if mine.frame != original.frame { next.frame = mine.frame }
                    // Allocate a fresh image file, while keeping existing arrow references.
                    next.id = mine.id
                    space.blocks[index] = next
                }
            } else if let index {
                next.id = space.blocks[index].id
                next.collapsed = space.blocks[index].collapsed
                next.title = space.blocks[index].title
                space.blocks[index] = next
            } else { space.blocks.append(next) }
            ids[key] = next.id
        }
        let x = space.content.maxX + 32
        var y = space.content.minY
        for var proposal in suggestions {
            proposal.frame.origin = CGPoint(x: x, y: y)
            y += proposal.frame.height + 16
            space.blocks.append(proposal)
        }
        var counts = [String:Int]()
        for arrow in board.arrows ?? [] {
            guard let from = ids[arrow.from], let to = ids[arrow.to] else { continue }
            if from == to, space.blocks.contains(where: { $0.id == from && $0.isImage }) { continue }
            let pair = arrow.from + ":" + arrow.to
            counts[pair, default: 0] += 1
            let key = pair + ":\(counts[pair]!)"
            var mark = CanvasMark(tool: .arrow, ink: .black, width: 2.5, points: [.zero, .zero],
                                  start: .init(block: from, point: arrow.start), end: .init(block: to, point: arrow.end))
            if let original = space.workerLinks?[key] {
                guard let i = space.marks?.firstIndex(where: { $0.id == original.id }),
                      space.marks?[i] == original else { continue }
                mark.id = original.id
                space.marks?[i] = mark
            } else {
                if space.marks == nil { space.marks = [] }
                space.marks?.append(mark)
            }
            if space.workerLinks == nil { space.workerLinks = [:] }
            space.workerLinks?[key] = mark
        }
        return true
    }

    /// One descriptor-based read for every declared artifact, including non-image
    /// attachments. Reject hard links, special files, credentials and path traversal.
    private static func artifactBytes(_ path: String, in root: URL) -> Data? {
        let parts = path.split(separator: "/").map(String.init)
        guard root.isFileURL, let name = parts.last, !path.utf8.contains(0),
              Consilium.Snapshot.safe(path) else { return nil }
        var dir = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        defer { Darwin.close(dir) }
        for part in parts.dropLast() {
            let next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            Darwin.close(dir)
            dir = next
        }
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var meta = stat()
        let limit = 16 * 1024 * 1024
        guard fstat(fd, &meta) == 0, meta.st_mode & S_IFMT == S_IFREG, meta.st_nlink == 1,
              meta.st_size > 0, meta.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count == meta.st_size else { return nil }
        return data
    }

    static let attachmentTypes = HandoffOutput.attachmentTypes

    fileprivate static func attachment(_ path: String, in root: URL) -> CanvasFile? {
        let ext = (path as NSString).pathExtension.lowercased()
        guard attachmentTypes.contains(ext), let data = artifactBytes(path, in: root) else { return nil }
        switch ext {
        case "pdf":
            guard data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData),
                  let pdf = CGPDFDocument(provider), !pdf.isEncrypted, pdf.numberOfPages > 0 else { return nil }
        case "wav":
            guard data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WAVE".utf8) else { return nil }
        case "mp3":
            guard data.starts(with: "ID3".utf8) || (data.count >= 2 && data[0] == 255 && data[1] & 224 == 224) else { return nil }
        case "mp4", "m4a", "mov":
            guard data.dropFirst(4).starts(with: "ftyp".utf8) else { return nil }
        default:
            guard !data.contains(0), let text = String(data: data, encoding: .utf8),
                  Consilium.Snapshot.credentials.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil,
                  text.range(of: #"(?i)\b(?:bearer|authorization|cookie)[:\s]+\S+"#, options: .regularExpression) == nil else { return nil }
        }
        return CanvasFile(name: (path as NSString).lastPathComponent, data: data)
    }

    fileprivate static func handoffImage(_ path: String, in root: URL) -> (data: Data, ratio: CGFloat)? {
        guard ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()),
              let data = artifactBytes(path, in: root),
              data.starts(with: [137,80,78,71,13,10,26,10]) || data.starts(with: [255,216,255]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), ["public.png", "public.jpeg"].contains(type as String),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 40_000_000 / h else { return nil }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceThumbnailMaxPixelSize: 2048,
                                      kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        return (bytes, CGFloat(image.height) / CGFloat(image.width))
    }
}

extension CanvasSpace {
    var text: String {
        blocks.map { block in
            ([block.title, block.text] + (block.marks ?? []).compactMap(\.text))
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Keep the workflow and Done wire format consumed by Session Recall. Project only
    /// structured sections, never private scratch notes, image bytes or attachment paths.
    func snapshot(_ task: BoardTask) -> BoardTask {
        guard let key = handoff, key == HandoffBoardID(task.id, task.chat), var report = task.handoff else { return task }
        var result = task
        var cleared = report.clearedSections ?? []
        func clear(_ source: Handoff.Board.Source) {
            switch source {
            case .done: report.done = []
            case .goal: report.goal = ""
            case .scenario: report.scenario = []
            case .questions: report.questions = nil
            case .checks: report.checks = []
            }
            cleared.insert(source)
        }
        // Removing a result block is also a deliberate edit. A scenario can
        // be transcript-only, so absence alone does not clear other sections.
        for source in [Handoff.Board.Source.done, .goal] where importedSources?.contains(source) == true &&
            !blocks.contains(where: { $0.source == source }) { clear(source) }
        for block in blocks {
            guard let source = block.source else { continue }
            let value = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value != Handoff.Board.Block(title: block.title, source: source).note(report) else { continue }
            guard !value.isEmpty else { clear(source); continue }
            let items = block.reportItems
            guard !items.isEmpty else { clear(source); continue }
            cleared.remove(source)
            switch source {
            case .done: report.done = items
            case .scenario: report.scenario = items
            case .goal: report.goal = value
            case .questions: report.questions = items
            case .checks:
                report.checks = value.components(separatedBy: "\n\n").compactMap { pair in
                    let lines = pair.split(separator: "\n", maxSplits: 1).map(String.init)
                    guard let first = lines.first else { return nil }
                    let name = first.trimmingCharacters(in: CharacterSet(charactersIn: "* "))
                    return .init(criterion: lines.count == 2 && !name.isEmpty ? name : block.title,
                                 result: lines.count == 2 ? lines[1] : first)
                }
            }
        }
        report.clearedSections = cleared.isEmpty ? nil : cleared
        if report.valid { result.chat[key.turn].flow = .handoff(report) }
        result.chat[key.turn].answer = result.chat[key.turn].answerForAgent
        return result
    }

    /// Enrich the board once. Existing user blocks and missing/deleted layout entries
    /// are authoritative. Only fields omitted by the worker need another tile.
    @MainActor fileprivate mutating func complete(_ report: Handoff, layout: Handoff.Board, root: URL?, legacy: Bool = false) {
        let placed = Set(layout.rows.joined().compactMap(\.source))
        if legacy {
            for item in layout.rows.joined() {
                if let i = blocks.firstIndex(where: { item.key != nil ? $0.worker?.key == item.key : $0.title == item.title }) {
                    blocks[i].source = item.source
                    if let index = item.image { blocks[i].artifact = report.artifacts[index] }
                }
            }
        }
        var imported = (importedSources ?? []).union(placed)
        let bounds = content
        let width = min(760, max(320, bounds.width))
        var y = bounds.maxY + 16
        for section in report.unplaced where imported.insert(section.id).inserted {
            // New reports keep any verification step in the transcript. Do
            // not append a separate checklist to the editable board.
            if section.id == .scenario && layout.keyed { continue }
            let cell = Handoff.Board.Block(title: section.title, source: section.id)
            let note = cell.note(report, items: section.items)
            let height = min(380, max(156, 80 + CGFloat(note.components(separatedBy: "\n").count) * 23))
            var block = CanvasBlock(title: section.title, frame: CGRect(x: bounds.minX, y: y, width: width, height: height))
            block.source = section.id
            block.text = note
            blocks.append(block)
            y += height + 16
        }
        importedSources = imported
        let priorFiles = importedFiles ?? []
        var pictures = report.placedFiles
        var processed = pictures
        attachments = []
        unavailable = []
        for path in report.artifacts where processed.insert(path).inserted {
            if priorFiles.contains(path) {
                pictures.insert(path)
                // A worker can overwrite an unplaced screenshot at the same path.
                // Refresh the inherited copy only. Never undo an owner deletion.
                if !legacy, let root, let i = blocks.firstIndex(where: { $0.artifact == path && $0.isImage }) {
                    if let image = CanvasStore.handoffImage(path, in: root) {
                        blocks[i].imageData = image.data
                        blocks[i].imageID = nil
                    } else {
                        unavailable?.append((path as NSString).lastPathComponent)
                    }
                }
                continue
            }
            if let root, let file = CanvasStore.attachment(path, in: root) {
                attachments?.append(file)
                continue
            }
            guard let root, let image = CanvasStore.handoffImage(path, in: root) else {
                unavailable?.append((path as NSString).lastPathComponent)
                continue
            }
            let height = min(480, max(180, 38 + width * image.ratio))
            let frame = CGRect(x: bounds.minX, y: y, width: width, height: height)
            var tile = CanvasBlock(title: (path as NSString).lastPathComponent, frame: frame)
            tile.imageData = image.data
            tile.artifact = path
            pictures.insert(path)
            blocks.append(tile)
            y += height + 16
        }
        importedFiles = pictures
    }

    /// The report text is already materialized from the worker's edits. A board
    /// patch can omit a tile or just rearrange it without freezing its old text.
    fileprivate mutating func refreshSections(_ report: Handoff, basedOn draft: Handoff.Draft?) {
        for i in blocks.indices {
            guard let source = blocks[i].source else { continue }
            let block = blocks[i]
            if let original = block.worker, original.text != block.text {
                // An owner edit included in the worker's base is already part of
                // the new text. Preserve the normal conflict path for later edits.
                guard source == .done, block.reportItems == draft?.done else { continue }
            }
            let text = Handoff.Board.Block(title: block.title, source: source).note(report)
            blocks[i].text = text
            blocks[i].worker?.text = text
        }
    }

    fileprivate mutating func inherit(_ previous: CanvasSpace) {
        title = previous.title
        importedSources = previous.importedSources
        importedFiles = previous.importedFiles
        var ids = [UUID:UUID]()
        var markIDs = [UUID:UUID]()
        func copy(_ marks: [CanvasMark]?) -> [CanvasMark]? {
            marks?.compactMap { item in
                var mark = item
                mark.id = markIDs[item.id] ?? UUID()
                markIDs[item.id] = mark.id
                if let ref = mark.start {
                    guard let id = ids[ref.block] else { return nil }
                    mark.start?.block = id
                }
                if let ref = mark.end {
                    guard let id = ids[ref.block] else { return nil }
                    mark.end?.block = id
                }
                return mark
            }
        }
        blocks = previous.blocks.map { old in
            var block = old
            block.id = UUID()
            ids[old.id] = block.id
            block.marks = copy(old.marks)
            block.worker?.marks = copy(old.worker?.marks)
            return block
        }
        marks = copy(previous.marks)
        workerLinks = previous.workerLinks?.compactMapValues { copy([$0])?.first }
    }
}

private extension Handoff.Board.Block {
    func note(_ report: Handoff, items: [String]? = nil) -> String {
        guard let source else { return markdown ?? "" }
        if source == .goal { return report.goal }
        let points = items ?? report.highlights.first(where: { $0.id == source })?.items ?? []
        if source == .checks {
            var remaining = Set(points)
            return report.checks.compactMap { check in
                let label = check.criterion == check.result ? check.result : check.criterion + " — " + check.result
                guard remaining.remove(label.trimmingCharacters(in: .whitespacesAndNewlines)) != nil else { return nil }
                return check.criterion == check.result ? check.result : "**" + check.criterion + "**\n" + check.result
            }.joined(separator: "\n\n")
        }
        let prefix = source == .scenario ? "- [ ] " : "- "
        return points.map { prefix + $0 }.joined(separator: "\n")
    }
}

private extension CanvasBlock {
    var reportItems: [String] {
        text.components(separatedBy: "\n").compactMap { line -> String? in
            let prefix = ["- [ ] ", "- [x] ", "- "].first(where: line.hasPrefix) ?? ""
            let item = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return item.isEmpty ? nil : item
        }
    }

    // Match agent annotations by kind and ordinal, never by a model-provided UUID.
    // The original IDs survive deletion in the baseline, so later patches cannot
    // recreate an erased mark. Notes and strokes added by the owner pass through.
    mutating func reconcileMarks(with mine: CanvasBlock) -> Bool {
        let baseline = mine.worker?.marks ?? []
        var current = mine.marks ?? []
        var updated = baseline
        var clashes = false
        for kind in [CanvasTool.text, .arrow] {
            let old = baseline.filter { $0.tool == kind }
            for (i, var incoming) in (marks ?? []).filter({ $0.tool == kind }).enumerated() {
                if !old.indices.contains(i) {
                    current.append(incoming)
                    updated.append(incoming)
                    continue
                }
                let original = old[i]
                guard let j = current.firstIndex(where: { $0.id == original.id }) else { continue }
                incoming.id = original.id
                if current[j] == original || current[j] == incoming {
                    current[j] = incoming
                    if let k = updated.firstIndex(where: { $0.id == original.id }) { updated[k] = incoming }
                } else if original != incoming { clashes = true }
            }
        }
        if !clashes { marks = current; worker?.marks = updated }
        return clashes
    }
}
