import SwiftUI
import UniformTypeIdentifiers

extension CanvasStore {
    /// The empty editor only exists in the presentation copy. Cancelling it
    /// leaves the saved board, conversation and both undo stacks untouched.
    func beginBoardText(on id: UUID, at point: CGPoint? = nil) {
        guard !readOnly, let board = space(id), let thread = board.discussion,
              thread.hiddenFromCanvas != true, !board.collapsed else { return }
        var rect = CGRect(x: 0, y: 0, width: 300, height: 40)
        if let point {
            // TextKit's 14 pt left inset and the centre of its first line.
            rect.origin = CGPoint(x: point.x - board.origin.x - 14, y: point.y - board.origin.y - 18)
            let right = board.blocks.map(\.visibleFrame).filter {
                $0.minX > rect.minX + 14 && $0.maxY > rect.minY && $0.minY < rect.maxY
            }.map(\.minX).min() ?? board.content.maxX
            rect.size.width = min(rect.width, max(160, right - rect.minX))
        } else {
            rect.origin = board.nextDiscussionBlock(size: rect.size)
        }
        let block = CanvasBlock(title: "", frame: rect, discussionEdited: true)
        active = id
        collaboration.activeChat = id
        collaboration.focusChat = nil
        editing = block.id
        pendingText = (id, block)
        if point == nil { reveal = board.world(rect) }
    }

    func commitPendingText(_ text: String, space id: UUID, block: UUID) -> Bool {
        guard let draft = pendingText, draft.board == id, draft.block.id == block else { return false }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pendingText?.block.text = text
            return true
        }
        var note = draft.block
        note.text = text
        pendingText = nil
        change(id) { board in
            if board.discussionFrame == nil { board.discussionFrame = board.content }
            board.blocks.append(note)
            board.fitWriting(at: board.blocks.count - 1, editing: true)
        }
        return true
    }

    func addBoardAnimation(on id: UUID) {
        let example = DiscussionAnimation.example
        let block = CanvasBlock(title: example.title, frame: CGRect(origin: .zero, size: example.size),
                                text: example.text, discussionLayout: example.layout, discussionEdited: true)
        addToDiscussion([(block, nil)], on: id, at: nil)
    }

    static let discussionAttachmentTypes = attachmentTypes.union([
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "m4v",
        "rtf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers",
        "html", "css", "js", "ts", "swift", "py", "yaml", "yml", "xml", "sql"
    ])

    func discussionAssets(_ board: CanvasSpace) -> [UUID: URL] {
        var assets = board.discussion?.assetURLs ?? [:]
        for file in board.attachments ?? [] {
            if let url = attachmentURL(file) { assets[file.id] = url }
        }
        return assets
    }

    private func pin(_ reference: String, title: String) -> CanvasBlock {
        let size = CGSize(width: 360, height: 26 + DiscussionMedia.footerHeight(for: reference))
        return CanvasBlock(title: title, frame: CGRect(origin: .zero, size: size),
                           discussionFile: reference, discussionEdited: true)
    }

    func pinDiscussionLink(_ text: String, on id: UUID, at point: CGPoint? = nil) {
        let reference = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = DiscussionMedia.webURL(reference), let host = url.host else {
            error = "Copy a public http or https link first."
            return
        }
        addToDiscussion([(pin(reference, title: host), nil)], on: id, at: point)
    }

    private func discussionFile(_ url: URL) -> CanvasFile? {
        guard url.isFileURL, (url.host ?? "").isEmpty,
              Self.discussionAttachmentTypes.contains(url.pathExtension.lowercased()),
              url.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil,
              Consilium.Snapshot.safe(url.lastPathComponent) else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return CanvasFile(name: url.lastPathComponent, data: data)
    }

    private func pinDiscussionFiles(_ files: [CanvasFile], on id: UUID, at point: CGPoint?, expected: Int) {
        let pins = files.map { file in
            // The on-board caption keeps the real name. Only a safe alias
            // travels through the model's file reference field.
            let alias = DiscussionMedia.assetName(URL(filePath: file.name, directoryHint: .notDirectory))
            let reference = "@asset/\(file.id.uuidString)/\(alias)"
            return (pin(reference, title: file.name), Optional(file))
        }
        addToDiscussion(pins, on: id, at: point)
        if files.count < expected { error = "Some files couldn’t be read or aren’t supported." }
    }

    func pinDiscussionFiles(_ urls: [URL], on id: UUID, at point: CGPoint? = nil) {
        pinDiscussionFiles(urls.compactMap { discussionFile($0) }, on: id, at: point, expected: urls.count)
    }

    /// Reserve each new position before laying out the next file in a drop.
    /// One gesture is also one undo step, including the attachment references.
    private func addToDiscussion(_ items: [(CanvasBlock, CanvasFile?)], on id: UUID, at point: CGPoint?) {
        guard !readOnly, !items.isEmpty, let board = space(id), let thread = board.discussion,
              thread.hiddenFromCanvas != true, !board.collapsed else { return }
        editing = nil
        drawing = nil
        collaboration.select([], on: nil)
        adjustBoard(id) { board in
            if board.discussionFrame == nil { board.discussionFrame = board.content }
            var previous: CGRect?
            for (var block, file) in items {
                let size = block.frame.size
                if let point, previous == nil {
                    let local = CGPoint(x: point.x - board.origin.x, y: point.y - board.origin.y)
                    block.frame.origin = CGPoint(x: local.x - size.width / 2, y: local.y - size.height / 2)
                    let occupied = board.blocks.map(\.visibleFrame) + (board.marks ?? []).map(\.extent)
                    if let hit = occupied.first(where: { $0.insetBy(dx: -16, dy: -16).intersects(block.frame) }) {
                        block.frame.origin = board.nextDiscussionBlock(size: size, near: hit)
                    }
                } else {
                    block.frame.origin = board.nextDiscussionBlock(size: size, near: previous)
                }
                if let file {
                    if board.attachments == nil { board.attachments = [] }
                    board.attachments?.append(file)
                }
                board.blocks.append(block)
                previous = block.frame
            }
        }
    }

    func chooseDiscussionFiles(on id: UUID, images: Bool) {
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        let types = Self.discussionAttachmentTypes.compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = images ? types.filter { $0.conforms(to: .image) } : types
        panel.prompt = "Attach"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK { self?.pinDiscussionFiles(panel.urls, on: id) }
        }
    }

    func dropDiscussionFiles(_ providers: [NSItemProvider], on id: UUID, at point: CGPoint) {
        Task { [weak self] in
            var files: [CanvasFile] = []
            for provider in providers {
                let file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                let type: UTType = file ? .fileURL : .image
                let bytes: Data? = await withCheckedContinuation { result in
                    provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                        result.resume(returning: data)
                    }
                }
                guard let bytes else { continue }
                if file, let url = URL(dataRepresentation: bytes, relativeTo: nil), let item = self?.discussionFile(url) {
                    files.append(item)
                } else if !file, let image = NSBitmapImageRep(data: bytes),
                          let png = image.representation(using: .png, properties: [:]) {
                    files.append(CanvasFile(name: "Image.png", data: png))
                }
            }
            self?.pinDiscussionFiles(files, on: id, at: point, expected: providers.count)
        }
    }
}
