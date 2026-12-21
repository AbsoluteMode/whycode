import SwiftUI
import UniformTypeIdentifiers

/// The SwiftUI reply area and its native text view share one drop policy.
struct ImageDrop: DropDelegate {
    @Binding var targeted: Bool
    let enabled: Bool
    let attached: [URL]
    let attach: ([URL]) -> Bool
    var canAttach: Bool { enabled && attached.count < ChatFiles.limit }

    static let types: [NSPasteboard.PasteboardType] = [.fileURL] +
        NSImage.imageTypes.filter { UTType($0)?.conforms(to: .image) == true }.map { .init($0) } +
        [.init(UTType.image.identifier)]

    static func isImage(_ url: URL) -> Bool {
        url.isFileURL && UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    // Inspect file URLs first. Finder can also advertise an image representation
    // for a file. Only request and encode pixels when the owner actually drops.
    private func candidates(_ board: NSPasteboard) -> [() -> URL?] {
        guard canAttach else { return [] }
        var seen = Set(attached)
        var items: [() -> URL?] = []
        for item in board.pasteboardItems ?? [] {
            if item.types.contains(.fileURL) {
                guard let path = item.string(forType: .fileURL), let url = URL(string: path)?.standardizedFileURL,
                      Self.isImage(url), seen.insert(url).inserted, ChatFiles.readable([url]) else { continue }
                items.append { url }
            } else if let type = item.availableType(from: Self.types) {
                items.append { item.data(forType: type).flatMap { ChatFiles.savePicture($0) } }
            }
            if attached.count + items.count == ChatFiles.limit { break }
        }
        return items
    }

    func target(_ board: NSPasteboard) -> Bool {
        let valid = !candidates(board).isEmpty
        if targeted != valid { targeted = valid }
        return valid
    }

    func receive(_ board: NSPasteboard) -> Bool {
        targeted = false
        let files = candidates(board).compactMap { $0() }
        return !files.isEmpty && attach(files)
    }

    // Keep rejected drops here so they cannot create a block on the parent canvas.
    func dropEntered(info: DropInfo) { _ = target(NSPasteboard(name: .drag)) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: canAttach && targeted ? .copy : .forbidden)
    }
    func performDrop(info: DropInfo) -> Bool { receive(NSPasteboard(name: .drag)) }
}

/// A plain-text editor shared by chat and node prompts. Only chat owns a send action.
struct MessageEditor: NSViewRepresentable {
    static let replyLineHeight: CGFloat = 20

    /// An inset field owns its whole hit area, including the space around the text.
    struct Field {
        let placeholder: String
        let minHeight, maxHeight: CGFloat
    }

    @Binding var text: String
    @Binding var focused: Bool
    @Binding var height: CGFloat
    let label: String
    var color: NSColor = .labelColor
    var field: Field?
    var replyLimit: CGFloat?
    var send: (() -> Void)?
    var attach: (([URL]) -> Bool)?
    var imageDrop: ImageDrop?
    var close: (() -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let reply = replyLimit != nil
        if let field {
            let clip = GrowingClipView()
            clip.limit = field.maxHeight
            scroll.contentView = clip
            scroll.automaticallyAdjustsContentInsets = false
        } else if let replyLimit {
            let clip = ReplyClipView()
            clip.limit = replyLimit
            scroll.contentView = clip
            scroll.automaticallyAdjustsContentInsets = false
            scroll.verticalLineScroll = Self.replyLineHeight
            NotificationCenter.default.addObserver(clip, selector: #selector(ReplyClipView.finishScrolling(_:)),
                                                   name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = field == nil && !reply
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.focusRingType = .none
        let view = Editor()
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.drawsBackground = false
        view.focusRingType = .none
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        let font = NSFont.systemFont(ofSize: 14)
        view.font = font
        if let field, let layout = view.layoutManager {
            let inset = floor((field.minHeight - layout.defaultLineHeight(for: font)) / 2)
            view.textContainerInset = NSSize(width: 8, height: inset)
            view.setAccessibilityPlaceholderValue(field.placeholder)
        } else {
            // TaskChat supplies the padding outside the viewport. An inset in
            // the document would expose the previous line when scrolled down.
            view.textContainerInset = NSSize(width: 0, height: reply ? 0 : 2)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = Self.replyLineHeight
            if reply {
                // Inset the lines, keeping the full editor clickable. The overlay
                // can appear without changing the wrap width or covering text.
                let width = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
                style.tailIndent = -(width + 5)
            }
            view.defaultParagraphStyle = style
            view.typingAttributes[.paragraphStyle] = style
        }
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? Editor else { return }
        let dropChanged = (view.input?.imageDrop == nil) != (imageDrop == nil)
        view.input = self
        if dropChanged { view.updateDragTypeRegistration() }
        if let clip = scroll.contentView as? GrowingClipView, let limit = field?.maxHeight ?? replyLimit {
            clip.limit = limit
            let overflow = height > limit
            if scroll.hasVerticalScroller != overflow {
                scroll.hasVerticalScroller = overflow
                if overflow, replyLimit != nil { scroll.verticalScroller?.controlSize = .small }
            }
            scroll.verticalScrollElasticity = overflow ? .automatic : .none
        }
        if view.isEditable != context.environment.isEnabled {
            view.isEditable = context.environment.isEnabled
            view.isSelectable = context.environment.isEnabled
        }
        if view.textColor != color {
            view.textColor = color
            view.insertionPointColor = color
        }
        // Replacing the storage on every render destroys the selection and IME composition.
        if !view.hasMarkedText(), view.string != text {
            view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: view.typingAttributes))
            view.setSelectedRange(NSRange(location: send == nil && field == nil ? 0 : text.utf16.count, length: 0))
            view.measure()
        }
        if focused, view.window?.firstResponder !== view { view.requestFocus() }
    }

    // AppKit can try to scroll to the caret one layout pass before SwiftUI grows the field.
    private class GrowingClipView: NSClipView {
        var limit: CGFloat = 0

        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var result = super.constrainBoundsRect(proposedBounds)
            if documentRect.height <= limit { result.origin.y = 0 }
            return result
        }
    }

    // Keep the end of a draft in view through a resize or attachment reflow.
    // Leave the scroll position alone if the owner went back to read earlier lines.
    private final class ReplyClipView: GrowingClipView {
        // Keep trackpad movement continuous. Once it stops, align the first
        // line using TextKit's actual fragments, including wrapped text.
        @objc func finishScrolling(_ notification: Notification) {
            guard bounds.minY > 0, bounds.maxY < documentRect.maxY,
                  let editor = documentView as? Editor, !editor.hasMarkedText(),
                  let layout = editor.layoutManager, let container = editor.textContainer else { return }
            let point = NSPoint(x: 0, y: bounds.minY + MessageEditor.replyLineHeight / 2)
            let glyph = layout.glyphIndex(for: point, in: container)
            guard glyph < layout.numberOfGlyphs else { return }
            let top = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            scroll(to: NSPoint(x: bounds.minX, y: top))
            enclosingScrollView?.reflectScrolledClipView(self)
        }

        override func setFrameSize(_ newSize: NSSize) {
            let reflow = frame.width != newSize.width
            let follow = frame.size != newSize && bounds.maxY >= documentRect.maxY - 4
            super.setFrameSize(newSize)
            if follow, reflow || documentRect.height > limit {
                (documentView as? Editor)?.measure(followEnd: true)
            }
        }
    }

    final class Editor: NSTextView {
        var input: MessageEditor?
        private var measuring = false
        private var shouldFollowEnd = false

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, let placeholder = input?.field?.placeholder else { return }
            var attributes = typingAttributes
            attributes[.foregroundColor] = NSColor.placeholderTextColor
            (placeholder as NSString).draw(at: textContainerOrigin, withAttributes: attributes)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            measure()
            requestFocus()
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, isEditable, let window, input?.focused == true, window.firstResponder !== self else { return }
                window.makeFirstResponder(self)
                scrollRangeToVisible(selectedRange())
            }
        }

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { input?.focused = true }
            return ok
        }

        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { input?.focused = false }
            return ok
        }

        override func keyDown(with event: NSEvent) {
            if !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 {
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if flags.isEmpty, let send = input?.send {
                    if !event.isARepeat { send() }
                    return
                }
                if flags == .shift || flags == .option || flags.isEmpty {
                    insertNewline(nil)
                    return
                }
            }
            super.keyDown(with: event)
        }

        override func cancelOperation(_ sender: Any?) {
            if let close = input?.close { close() } else { super.cancelOperation(sender) }
        }

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            if input?.imageDrop != nil { return ImageDrop.types + super.readablePasteboardTypes }
            return input?.attach == nil ? super.readablePasteboardTypes : [.fileURL, .png, .tiff] + super.readablePasteboardTypes
        }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            input?.imageDrop == nil ? super.acceptableDragTypes : ImageDrop.types + super.acceptableDragTypes
        }

        override func updateDragTypeRegistration() {
            super.updateDragTypeRegistration()
            // Plain NSTextView can leave its drag registration empty.
            if input?.imageDrop != nil, isEditable { registerForDraggedTypes(registeredDraggedTypes + ImageDrop.types) }
        }

        override func dragOperation(for dragInfo: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
            let board = dragInfo.draggingPasteboard
            guard let drop = input?.imageDrop, board.availableType(from: ImageDrop.types) != nil else {
                return super.dragOperation(for: dragInfo, type: type)
            }
            return drop.canAttach && (drop.targeted || drop.target(board)) ? .copy : []
        }

        override func cleanUpAfterDragOperation() {
            input?.imageDrop?.targeted = false
            super.cleanUpAfterDragOperation()
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let board = sender.draggingPasteboard
            guard let drop = input?.imageDrop, board.availableType(from: ImageDrop.types) != nil else {
                return super.performDragOperation(sender)
            }
            defer { cleanUpAfterDragOperation() }
            return drop.receive(board)
        }

        override func paste(_ sender: Any?) {
            if let drop = input?.imageDrop {
                let board = NSPasteboard.general
                if board.availableType(from: [.fileURL, .string]) == .string || board.availableType(from: ImageDrop.types) == nil {
                    super.paste(sender)
                } else {
                    _ = drop.receive(board)
                }
                return
            }
            if input?.attach?(ChatFiles.pasted(from: .general)) != true { super.paste(sender) }
        }

        override func didChangeText() {
            super.didChangeText()
            input?.text = string
            measure(followEnd: input?.replyLimit != nil)
        }

        override func setFrameSize(_ size: NSSize) {
            let reflow = size.width != frame.width
            super.setFrameSize(size)
            if reflow { measure() }
        }

        func measure(followEnd: Bool = false) {
            shouldFollowEnd = shouldFollowEnd || followEnd
            guard !measuring else { return }
            measuring = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                defer {
                    measuring = false
                    shouldFollowEnd = false
                }
                guard let window, bounds.width > 0, let layoutManager, let textContainer else { return }
                layoutManager.ensureLayout(for: textContainer)
                let h = ceil(max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
                             + 2 * textContainerInset.height)
                if input?.height != h { input?.height = h }

                // A resize can change both wrapping and the viewport. Reveal the
                // tail once, using the same layout that supplied the height.
                guard shouldFollowEnd, let limit = input?.replyLimit, h > limit, visibleRect.maxY < h,
                      window.firstResponder === self, !hasMarkedText(),
                      selectedRange() == NSRange(location: string.utf16.count, length: 0) else { return }
                scrollRangeToVisible(selectedRange())
            }
        }
    }
}
