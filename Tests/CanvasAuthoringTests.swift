import Foundation

extension BoardTests {
    @MainActor static func testAuthoring(in folder: URL) throws {
        let project = folder.appendingPathComponent("authoring")
        let store = CanvasStore()
        store.open(project)
        let board = CanvasSpace(title: "Canvas", origin: CGPoint(x: -98, y: 460), discussion: CanvasDiscussion())
        let id = board.id
        store.add(board, preservingHistory: true)
        let camera = CanvasCamera(pan: CGSize(width: 177, height: -42), zoom: 0.5)
        let cursor = CGPoint(x: 183, y: 242)
        let point = camera.world(cursor)
        store.beginBoardText(on: id, at: point)
        let pending = store.visibleSpaces.first!.blocks.first!
        let box = board.world(pending.frame)
        precondition(camera.screen(CGPoint(x: box.minX + 14, y: box.minY + 18)) == cursor)
        precondition(store.visibleSpaces.first!.content.minX == board.content.minX)
        precondition(store.space(id)!.blocks.isEmpty && !store.canUndo)
        store.updateText("  ", space: id, block: pending.id)
        store.editing = nil
        precondition(store.pendingText == nil && store.visibleSpaces.first!.blocks.isEmpty && !store.canUndo)

        store.beginBoardText(on: id, at: point)
        let note = store.editing!
        let paragraph = String(repeating: "Проверка многострочной вставки.\n", count: 6)
        store.updateText(paragraph, space: id, block: note)
        let typed = store.space(id)!.blocks.first!
        precondition(typed.title.isEmpty && typed.discussionEdited == true && typed.frame.height > 40)
        precondition(typed.frame.origin == pending.frame.origin && store.space(id)!.discussionFrame == board.content)
        store.updateText("One note", space: id, block: note)
        store.editing = nil
        store.undo()
        precondition(store.space(id)!.blocks.isEmpty && !store.canUndo && store.canRedo)
        store.beginBoardText(on: id)
        store.editing = nil
        precondition(store.canRedo)
        store.undo(redo: true)
        precondition(store.space(id)!.blocks.first?.text == "One note")

        store.pinDiscussionLink("file:///private/unsupported", on: id)
        precondition(store.space(id)!.blocks.count == 1 && store.error != nil)
        let link = "https://example.org/guide"
        store.pinDiscussionLink(" \(link)\n", on: id)
        let urlPin = store.space(id)!.blocks.last!
        precondition(urlPin.isPin && urlPin.discussionFile == link && urlPin.frame.height == 80)

        let source = folder.appendingPathComponent("private-path", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let doc = source.appendingPathComponent("Case 1.md")
        let image = source.appendingPathComponent("Example.png")
        let contents = Data("private attachment body".utf8)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try contents.write(to: doc)
        try png.write(to: image)
        store.pinDiscussionFiles([doc, image], on: id, at: point)
        let pinned = store.space(id)!
        precondition(store.error == nil && pinned.blocks.count == 4 && pinned.attachments?.count == 2)
        precondition(pinned.blocks.last?.frame.height == 264)
        for (index, item) in pinned.blocks.enumerated() {
            precondition(!pinned.blocks.prefix(index).contains { $0.frame.intersects(item.frame) })
        }
        let alias = pinned.blocks[2].discussionFile!
        precondition(pinned.blocks[2].title == doc.lastPathComponent)
        precondition(alias.hasPrefix("@asset/") && alias.hasSuffix("/Case_1.md"))
        let shared = store.context(for: [pinned]).context
        precondition(!shared.contains("@asset/") && !shared.contains(source.path))
        store.undo()
        precondition(store.space(id)!.attachments == nil && store.space(id)!.blocks.count == 2)
        store.undo(redo: true)
        store.addBoardAnimation(on: id)
        let animation = store.space(id)!.blocks.last!
        precondition(animation.discussionEdited == true && animation.discussionLayout == "animation")
        precondition(DiscussionAnimation(animation.text, layout: animation.discussionLayout) != nil)

        // A saved copy must survive changes to the original, without leaking
        // the private path or the file contents into canvas.json.
        try Data("changed".utf8).write(to: doc)
        let json = try String(contentsOf: project.appendingPathComponent("canvas.json"), encoding: .utf8)
        precondition(!json.contains("private-path") && !json.contains("private attachment body"))
        let reopened = CanvasStore()
        reopened.open(project)
        let restored = reopened.space(id)!
        precondition(restored.blocks.map(\.id) == store.space(id)!.blocks.map(\.id))
        let assets = reopened.discussionAssets(restored)
        let local = DiscussionSource.resolve(alias, in: nil, assets: assets)!
        let saved = try Data(contentsOf: local)
        precondition(saved == contents && local != doc && assets.count == 2)
    }
}
