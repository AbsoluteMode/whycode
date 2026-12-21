import QuickLookThumbnailing
import SwiftUI

struct BoardDraft {
    static let placeholder = "Ask about this board…"

    var text = ""
    var member: SupportMember?
    var attachments: [Attachment] = []

    struct Attachment: Identifiable {
        let id = UUID()
        let file: URL?
        let image: NSImage?
    }

    mutating func attach(_ urls: [URL]) {
        for url in urls where url.isFileURL && !url.hasDirectoryPath {
            guard !attachments.contains(where: { $0.file == url }) else { continue }
            attachments.append(Attachment(file: url, image: nil))
        }
    }
}

struct BoardInput: View {
    @Binding var draft: BoardDraft
    let point: CGPoint
    let area: CGRect
    let harnesses: Harnesses
    let submit: (SupportMember?) -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentHeight = DiscussionLayout.draftLine
    @State private var focused = false

    private func attach(_ urls: [URL]) -> Bool {
        draft.attach(urls)
        return urls.contains(where: { $0.isFileURL && !$0.hasDirectoryPath })
    }

    var body: some View {
        let maxTextHeight = max(DiscussionLayout.draftLine, area.height - DiscussionLayout.draftChrome)
        let textHeight = min(max(DiscussionLayout.draftLine, contentHeight), maxTextHeight)
        let height = textHeight + DiscussionLayout.draftChrome
        let y = min(max(area.minY, point.y - DiscussionLayout.draftCaret.y), area.maxY - height)
        let motion: Animation? = reduceMotion ? nil : .smooth(duration: 0.18)
        let member = CanvasStore.discussionMember(harnesses, selected: draft.member)
        let ready = member != nil && (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty)

        VStack(alignment: .trailing, spacing: 12) {
            CanvasPageClose(label: "Close discussion", action: dismiss)
                .frame(width: 30)
                .padding(.trailing, 10)
            DiscussionInput(harnesses: harnesses, selected: draft.member, member: member, focused: focused,
                            pick: { draft.member = $0 }, attach: attach) {
                HStack(alignment: .top, spacing: 10) {
                    if !draft.attachments.isEmpty {
                        previews
                            .frame(width: min(area.width * 0.4, CGFloat(draft.attachments.count) * 36 - 6), height: 30)
                            .padding(.top, 2)
                            .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                    }
                    DraftField(draft: $draft, contentHeight: $contentHeight, focused: $focused,
                               maxTextHeight: maxTextHeight, submit: {
                                   if member?.paid == false { submit(nil) }
                               }, dismiss: dismiss)
                        .frame(height: textHeight)
                        .padding(.vertical, 6)
                }
                .padding(.horizontal, 8)
            } action: {
                DiscussionSend(paid: member?.paid == true, ready: ready) { submit(member) }
            }
        }
        .onExitCommand(perform: dismiss)
        .frame(width: area.width, height: height, alignment: .topTrailing)
        .offset(x: area.minX, y: y)
        .animation(motion, value: height)
        .animation(motion, value: draft.attachments.count)
        .animation(motion, value: focused)
    }

    private var previews: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(draft.attachments) { item in
                    AttachmentPreview(item: item)
                        .contextMenu {
                            Button("Remove") { draft.attachments.removeAll { $0.id == item.id } }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing)
    }
}

private struct AttachmentPreview: View {
    let item: BoardDraft.Attachment
    @State private var thumbnail: NSImage?
    @State private var hovered = false
    @Environment(\.displayScale) private var scale
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        Image(nsImage: thumbnail ?? item.image ?? NSImage())
            .resizable()
            .scaledToFit()
            .frame(width: 30, height: 30)
            .clipShape(shape)
            .background(Color.primary.opacity(0.04), in: shape)
            .overlay { shape.fill(Color.focusTint.opacity(enabled && hovered ? 0.18 : 0)).allowsHitTesting(false) }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .accessibilityLabel("Attachment")
            .task(id: item.id) {
                guard let url = item.file else { return }
                thumbnail = NSWorkspace.shared.icon(forFile: url.path)
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 60, height: 60),
                                                          scale: scale, representationTypes: .thumbnail)
                if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    thumbnail = result.nsImage
                }
            }
    }
}

// Let the native editor wrap and measure the same text it draws. The scroll
// view takes over once the draft reaches the board's available height.
private struct DraftField: NSViewRepresentable {
    @Binding var draft: BoardDraft
    @Binding var contentHeight: CGFloat
    @Binding var focused: Bool
    let maxTextHeight: CGFloat
    let submit: (() -> Void)?
    let dismiss: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.focusRingType = .none
        scroll.contentView = DraftClipView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        let editor = Editor(frame: .zero)
        editor.focusRingType = .none
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        let font = NSFont.systemFont(ofSize: 14)
        editor.font = font
        editor.textColor = Paper.color(0.14)
        editor.insertionPointColor = .controlAccentColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = DiscussionLayout.draftLine
        editor.defaultParagraphStyle = paragraph
        editor.typingAttributes[.paragraphStyle] = paragraph
        // AppKit puts the extra line height above the baseline. Lift just the
        // glyphs so the caret stays centered and lines keep their 22 pt spacing.
        if let layout = editor.layoutManager {
            editor.typingAttributes[.baselineOffset] = max(0, paragraph.minimumLineHeight - layout.defaultLineHeight(for: font))
        }
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Board input")
        editor.setAccessibilityPlaceholderValue(BoardDraft.placeholder)
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        (scroll.contentView as? DraftClipView)?.maxTextHeight = maxTextHeight
        editor.input = self
        if editor.isEditable != context.environment.isEnabled {
            editor.isEditable = context.environment.isEnabled
            editor.isSelectable = context.environment.isEnabled
        }
        if editor.string != draft.text && !editor.hasMarkedText() {
            editor.textStorage?.setAttributedString(NSAttributedString(string: draft.text, attributes: editor.typingAttributes))
            editor.scheduleMeasurement()
        }
    }

    // AppKit would otherwise scroll to the new line before the field has
    // expanded, then slide the previous line back into view on every Return.
    final class DraftClipView: NSClipView {
        var maxTextHeight: CGFloat = 0

        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var result = super.constrainBoundsRect(proposedBounds)
            if documentRect.height <= maxTextHeight + 1 { result.origin.y = 0 }
            return result
        }
    }

    final class Editor: NSTextView {
        var input: DraftField?
        private var pendingMeasurement = false
        private var needsInitialFocus = true
        private var closing = false

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, let font, let layoutManager else { return }
            // Center the placeholder like MessageEditor, independently of
            // the extra baseline offset in the draft's taller line fragments.
            let inset = floor((DiscussionLayout.draftLine - layoutManager.defaultLineHeight(for: font)) / 2)
            (BoardDraft.placeholder as NSString).draw(at: CGPoint(x: 0, y: inset),
                withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
        }

        override var acceptsFirstResponder: Bool {
            !closing && super.acceptsFirstResponder
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                // SwiftUI can reattach the outgoing view during its fade.
                // Only the first appearance should request the keyboard.
                guard let self, self.needsInitialFocus, !self.closing, self.isEditable,
                      let window = self.window else { return }
                self.needsInitialFocus = false
                window.makeFirstResponder(self)
                self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
                self.scrollRangeToVisible(self.selectedRange())
                self.scheduleMeasurement()
            }
        }

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { input?.focused = true }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { input?.focused = false }
            return resigned
        }

        override func didChangeText() {
            super.didChangeText()
            input?.draft.text = string
            scheduleMeasurement()
        }

        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged = newSize.width != frame.width
            super.setFrameSize(newSize)
            if widthChanged { scheduleMeasurement() }
        }

        func scheduleMeasurement() {
            guard !pendingMeasurement else { return }
            pendingMeasurement = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingMeasurement = false
                guard self.window != nil, self.bounds.width > 0,
                      let layout = self.layoutManager, let container = self.textContainer else { return }
                layout.ensureLayout(for: container)
                // The empty line following a final Return has no glyphs.
                let height = ceil(max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY))
                if self.input?.contentHeight != height { self.input?.contentHeight = height }
            }
        }

        override func insertNewline(_ sender: Any?) {
            guard let submit = input?.submit, !hasMarkedText(),
                  NSApp.currentEvent?.modifierFlags.contains(.shift) != true else {
                super.insertNewline(sender)
                return
            }
            submit()
        }

        override func cancelOperation(_ sender: Any?) {
            // The outgoing view can stay in the window during its fade.
            closing = true
            window?.makeFirstResponder(nil)
            input?.dismiss()
        }

        override func deleteBackward(_ sender: Any?) {
            if string.isEmpty, input?.draft.attachments.isEmpty == false {
                input?.draft.attachments.removeLast()
            } else {
                super.deleteBackward(sender)
            }
        }

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            [.fileURL, .png, .tiff] + super.readablePasteboardTypes
        }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            [.fileURL] + super.acceptableDragTypes
        }

        override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                input?.draft.attach(urls)
                return true
            }
            if (type == .png || type == .tiff), let image = NSImage(pasteboard: board) {
                input?.draft.attachments.append(.init(file: nil, image: image))
                return true
            }
            return super.readSelection(from: board, type: type)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            let item = NSMenuItem(title: "Attach Files…", action: #selector(chooseFiles), keyEquivalent: "")
            item.target = self
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(item, at: 0)
            return menu
        }

        @objc private func chooseFiles() {
            guard let window else { return }
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.prompt = "Attach"
            panel.beginSheetModal(for: window) { [weak self] result in
                guard result == .OK else { return }
                self?.input?.draft.attach(panel.urls)
            }
        }
    }
}
