import SwiftUI

/// The binding always holds Markdown. A single native text view owns both selection
/// and scrolling, including while switching between the page and its source.
struct CanvasNote: NSViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    var readOnly = false
    var pick: ((NSEvent.ModifierFlags) -> Void)?
    var onCanvas = false

    static func readingText(_ text: String, onCanvas: Bool = false, editing: Bool = false) -> NSAttributedString {
        NoteMarkdown(text, editing: editing, onCanvas: onCanvas).output
    }

    static func readingHeight(_ text: String, width: CGFloat, onCanvas: Bool = false, editing: Bool = false) -> CGFloat {
        let inset = NoteMarkdown.inset(onCanvas)
        // SwiftUI can round the actual TextKit viewport down at fractional zoom.
        let size = CGSize(width: max(1, (onCanvas ? floor(width) : width) - 2 * inset.width),
                          height: .greatestFiniteMagnitude)
        let bounds = readingText(text, onCanvas: onCanvas, editing: editing).boundingRect(
            with: size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(onCanvas ? NoteMarkdown.lineHeight : 0, ceil(bounds.height)) + 2 * inset.height
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Viewport()
        scroll.drawsBackground = false
        // A legacy or manually constrained note can still overflow.
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.focusRingType = .none
        scroll.automaticallyAdjustsContentInsets = false
        let view = Editor(usingTextLayoutManager: true)
        view.isRichText = false
        view.isEditable = false
        view.isSelectable = true
        view.allowsUndo = true
        view.observeHistory()
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.drawsBackground = false
        view.focusRingType = .none
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = NoteMarkdown.inset(onCanvas)
        view.insertionPointColor = .labelColor
        view.typingAttributes = NoteMarkdown.base(onCanvas)
        view.setAccessibilityLabel("Note")
        view.setAccessibilityHelp(readOnly ? "Archived note" : "Double-click or press Return to edit. Escape or Command-Return finishes editing. Tab selects a checkbox and Space toggles it.")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? Editor)?.update(self, enabled: context.environment.isEnabled)
    }

    private final class Viewport: NSScrollView {
        override func tile() {
            super.tile()
            guard let editor = documentView as? Editor, editor.minSize.height != contentSize.height else { return }
            editor.minSize = NSSize(width: 0, height: contentSize.height)
            editor.sizeToFit()
        }
    }

    private final class Editor: NSTextView {
        private var note: CanvasNote?
        private var source: String?
        private var preview: NoteMarkdown?
        private let history = UndoManager()
        override var undoManager: UndoManager? { history }

        func update(_ input: CanvasNote, enabled: Bool) {
            let restyle = note != nil && input.onCanvas != note?.onCanvas
            note = input
            if restyle {
                textContainerInset = NoteMarkdown.inset(input.onCanvas)
                enclosingScrollView?.hasVerticalScroller = !input.onCanvas
            }
            let edit = enabled && input.editing
            if isSelectable != enabled {
                highlight(nil)
                isSelectable = enabled
                alphaValue = enabled ? 1 : 0.5
            }
            guard !hasMarkedText(), restyle || source != input.text || edit != (preview == nil) else { return }
            let replaced = !edit && input.pick != nil && source != nil && source != input.text
            let cursor = preview?.sourceIndex(selectedRange().location) ?? selectedRange().location
            show(input.text, editing: edit, cursor: cursor)
            if replaced { scrollRangeToVisible(NSRange(location: 0, length: 0)) }
        }

        private func show(_ text: String, editing: Bool, cursor: Int) {
            hover = nil
            pressed = nil
            source = text
            history.removeAllActions()
            let onCanvas = note?.onCanvas == true
            let page = NoteMarkdown(text, editing: editing, onCanvas: onCanvas)
            preview = editing ? nil : page
            isEditable = editing
            textStorage?.setAttributedString(page.output)
            if !editing {
                setSelectedRange(NSRange(location: 0, length: 0))
            } else {
                typingAttributes = NoteMarkdown.base(onCanvas)
                setSelectedRange(NSRange(location: min(cursor, page.output.length), length: 0))
                requestFocus()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if isEditable { requestFocus() }
        }

        private func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, isEditable, let window else { return }
                if note?.onCanvas == true, note?.editing != true { return }
                window.makeFirstResponder(self)
                scrollRangeToVisible(selectedRange())
            }
        }

        // Native undo can update TextKit storage without delivering didChangeText.
        func observeHistory() {
            for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(synchronize), name: name, object: history)
            }
        }

        override func didChangeText() {
            super.didChangeText()
            synchronize()
        }

        override func unmarkText() {
            super.unmarkText()
            synchronize()
        }

        @objc private func synchronize() {
            guard isEditable, !hasMarkedText(), source != string, let storage = textStorage else { return }
            let text = string
            source = text
            // Attribute-only edits leave the native caret, selection and undo grouping intact.
            let onCanvas = note?.onCanvas == true
            let page = NoteMarkdown(text, editing: true, onCanvas: onCanvas)
            storage.beginEditing()
            page.output.enumerateAttributes(in: NSRange(location: 0, length: page.output.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
            if text.isEmpty { typingAttributes = NoteMarkdown.base(onCanvas) }
            note?.text = text
        }

        private func begin(at index: Int) {
            guard note?.readOnly == false, isSelectable, let source, let preview else { return }
            show(source, editing: true, cursor: preview.sourceIndex(index))
            note?.editing = true
        }

        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted && isEditable {
                if source != string { note?.text = string }
                note?.editing = false
            }
            return accepted
        }

        override func cancelOperation(_ sender: Any?) {
            if isEditable { window?.makeFirstResponder(nil) }
            else { super.cancelOperation(sender) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, isEditable, !hasMarkedText(),
               event.modifierFlags.contains(.command), [36, 76].contains(event.keyCode) {
                cancelOperation(nil)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if note?.onCanvas == true, isEditable, event.keyCode == 53, !hasMarkedText() {
                cancelOperation(nil)
                return
            }
            if note?.readOnly == false, !isEditable, isSelectable, let checks = preview?.checks, !checks.isEmpty,
               event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                let selection = selectedRange()
                if event.keyCode == 49, checks[selection.location] != nil {
                    toggle(selection.location)
                    setSelectedRange(selection)
                    return
                }
                if event.keyCode == 48 {
                    let backwards = event.modifierFlags.contains(.shift)
                    let next = backwards ? checks.keys.filter { $0 < selection.location }.max()
                                         : checks.keys.filter { $0 >= NSMaxRange(selection) }.min()
                    if let next {
                        setSelectedRange(NSRange(location: next, length: 1))
                        scrollRangeToVisible(selectedRange())
                        return
                    }
                }
            }
            if isEditable, !hasMarkedText(), event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                let shift = event.modifierFlags.contains(.shift)
                let command: NoteLists.Command?
                switch event.keyCode {
                case 36, 76: command = shift ? nil : .enter
                case 48: command = shift ? .outdent : .indent
                case 51: command = .backspace
                default: command = nil
                }
                if let command, let edit = NoteLists.edit(string, selection: selectedRange(), command: command) {
                    breakUndoCoalescing()
                    insertText(edit.text, replacementRange: edit.range)
                    setSelectedRange(edit.selection)
                    scrollRangeToVisible(edit.selection)
                    breakUndoCoalescing()
                    return
                }
            }
            if !hasMarkedText(), [36, 76].contains(event.keyCode) {
                if !isEditable { begin(at: selectedRange().location) }
                else if event.modifierFlags.contains(.command) { cancelOperation(nil) }
                else { insertNewline(nil) }
                return
            }
            super.keyDown(with: event)
        }

        private var tracking: NSTrackingArea?
        private var hover: Int?
        private var pressed: Int?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        private func checkbox(_ event: NSEvent) -> Int? {
            guard note?.readOnly == false, isSelectable, let preview, !preview.checks.isEmpty, let window else { return nil }
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            for i in [index, index - 1] where preview.checks[i] != nil {
                let box = firstRect(forCharacterRange: NSRange(location: i, length: 1), actualRange: nil)
                if box.insetBy(dx: -2, dy: 0).contains(window.convertPoint(toScreen: event.locationInWindow)) { return i }
            }
            return nil
        }

        private func highlight(_ index: Int?) {
            if let hover, preview?.checks[hover] != nil {
                textStorage?.removeAttribute(.backgroundColor, range: NSRange(location: hover, length: 1))
            }
            hover = index
            if let index {
                let color = NSColor.controlAccentColor.withAlphaComponent(pressed == index ? 0.34 : 0.17)
                textStorage?.addAttribute(.backgroundColor, value: color, range: NSRange(location: index, length: 1))
            }
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            let index = checkbox(event)
            if hover != index {
                highlight(index)
                (index != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
            }
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            highlight(nil)
        }

        override func mouseDown(with event: NSEvent) {
            if let index = checkbox(event) {
                pressed = index
                highlight(index)
            } else if event.clickCount == 2, !isEditable, isSelectable, note?.readOnly == false {
                begin(at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
            } else {
                if !isEditable, isSelectable, let pick = note?.pick {
                    window?.makeFirstResponder(self)
                    pick(event.modifierFlags)
                } else { super.mouseDown(with: event) }
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard let index = pressed else { super.mouseUp(with: event); return }
            pressed = nil
            highlight(nil)
            guard checkbox(event) == index else { return }
            toggle(index)
            highlight(index)
        }

        private func toggle(_ index: Int) {
            guard let offset = preview?.checks[index], let source else { return }
            let raw = source as NSString
            let text = raw.replacingCharacters(in: NSRange(location: offset, length: 1),
                                               with: raw.character(at: offset) == 32 ? "x" : " ")
            show(text, editing: false, cursor: 0)
            note?.text = text
        }
    }
}

/// Reading and editing use the same formatter. Unmatched delimiters remain literal.
/// Offsets are UTF-16 to match TextKit even after composed emoji and non-Latin text.
@MainActor private struct NoteMarkdown {
    typealias Attributes = [NSAttributedString.Key: Any]
    static let lineHeight: CGFloat = 24

    static func inset(_ onCanvas: Bool) -> NSSize {
        NSSize(width: 14, height: onCanvas ? 6 : 10)
    }

    static func base(_ onCanvas: Bool) -> Attributes {
        var attributes: Attributes = [.font: NSFont.systemFont(ofSize: onCanvas ? 16.5 : 14),
                                      .foregroundColor: NSColor.labelColor]
        if onCanvas {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = lineHeight
            attributes[.paragraphStyle] = style
        }
        return attributes
    }

    private static let inline = try! NSRegularExpression(
        pattern: #"(?<!`)(`+)([^`]+)\1|(?<!\w)(\*\*|__|~~|\*|_)(\S(?:.*?\S)?)\3(?!\w)"#)

    let output = NSMutableAttributedString()
    private(set) var checks: [Int: Int] = [:]
    private var offsets: [(start: Int, delta: Int)] = []

    func sourceIndex(_ index: Int) -> Int {
        index + (offsets.last(where: { $0.start <= index })?.delta ?? 0)
    }

    init(_ text: String, editing: Bool, onCanvas: Bool) {
        let raw = text as NSString
        let base = Self.base(onCanvas)
        let code: Attributes = [.font: NSFont.monospacedSystemFont(ofSize: onCanvas ? 14.5 : 12.5, weight: .regular),
                                .backgroundColor: NSColor.labelColor.withAlphaComponent(0.07)]
        let flowing = onCanvas && !editing
        var paragraphBreak = false
        var afterHeading = false
        var fence = NoteLists.Fence()
        var position = 0
        while position < raw.length {
            var end = 0, contentEnd = 0
            raw.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: position, length: 0))
            defer { position = end }
            let line = NSRange(location: position, length: contentEnd - position)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = onCanvas ? Self.lineHeight : 20
            style.paragraphSpacing = onCanvas ? 0 : 2
            var attributes = base
            attributes[.paragraphStyle] = style
            func append(_ range: NSRange, _ overrides: Attributes = [:], replacing: String? = nil) {
                guard range.length > 0 else { return }
                let value = replacing ?? raw.substring(with: range)
                output.append(NSAttributedString(string: value, attributes: attributes.merging(overrides) { _, rhs in rhs }))
                if replacing != nil {
                    offsets.append((output.length, NSMaxRange(range) - output.length))
                }
            }
            func marker(_ range: NSRange, reading: String = "") {
                append(range, [.foregroundColor: NSColor.secondaryLabelColor], replacing: editing ? nil : reading)
            }
            let newline = NSRange(location: contentEnd, length: end - contentEnd)
            let value = raw.substring(with: line)
            if fence.consume(value) {
                marker(NSRange(location: position, length: end - position))
                continue
            }
            // A Markdown blank separates paragraphs. Give it one deliberate gap
            // in preview, but keep every source character in the native editor.
            if flowing {
                if !fence.open, value.allSatisfy(\.isWhitespace) {
                    marker(NSRange(location: position, length: end - position))
                    paragraphBreak = output.length > 0
                    continue
                }
                style.paragraphSpacingBefore = afterHeading ? 4 : paragraphBreak ? 10 : 0
                paragraphBreak = false
                afterHeading = false
            }
            if fence.open {
                append(line, code)
                append(newline)
                continue
            }

            var start = position
            if let match = NoteLists.prefix.firstMatch(in: text, options: .anchored, range: line) {
                let indent = match.range(at: 1)
                let level = match.range(at: 2).length
                let check = match.range(at: 4)
                start = NSMaxRange(match.range)
                if level > 0 {
                    let size: CGFloat = onCanvas
                        ? (level == 1 ? 22 : level == 2 ? 19 : 17.5)
                        : (level == 1 ? 20 : level == 2 ? 17 : 15)
                    attributes[.font] = NSFont.systemFont(ofSize: size, weight: .semibold)
                    style.minimumLineHeight = size + (level == 1 ? 8 : 7)
                    if flowing {
                        style.paragraphSpacingBefore = output.length > 0 ? 16 : 0
                        afterHeading = true
                    }
                    marker(match.range)
                } else if match.range(at: 6).length > 0 {
                    attributes[.foregroundColor] = NSColor.secondaryLabelColor
                    if onCanvas {
                        attributes[.font] = NSFont.systemFont(ofSize: 14.5)
                        attributes[.foregroundColor] = NSColor.labelColor.withAlphaComponent(0.66)
                        style.minimumLineHeight = 21
                        if flowing { style.paragraphSpacingBefore = max(6, style.paragraphSpacingBefore) }
                    } else { style.headIndent = 15 }
                    marker(match.range, reading: onCanvas ? "" : "┃ ")
                } else {
                    let token = NSRange(location: NSMaxRange(indent), length: start - NSMaxRange(indent))
                    let bullet = match.range(at: 3).length > 0
                    let tokenWidth = (raw.substring(with: token) as NSString).size(withAttributes: base).width
                    style.headIndent = (raw.substring(with: indent) as NSString).size(withAttributes: base).width
                    if flowing || (bullet && !editing) {
                        if flowing {
                            style.paragraphSpacingBefore = max(3, style.paragraphSpacingBefore)
                            style.headIndent += bullet ? (check.length > 0 ? 25 : 18) : max(25, ceil(tokenWidth))
                        } else { style.headIndent += check.length > 0 ? 21 : 15 }
                        style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
                    } else {
                        style.headIndent += tokenWidth
                    }
                    append(indent)
                    if check.length > 0 && !editing {
                        let done = raw.character(at: check.location) != 32
                        checks[output.length] = check.location
                        append(token, [.font: NSFont.systemFont(ofSize: onCanvas ? 19 : 16),
                                       .foregroundColor: done ? NSColor.controlAccentColor : NSColor.secondaryLabelColor],
                               replacing: done ? "☑\t" : "☐\t")
                        if done { attributes[.foregroundColor] = NSColor.secondaryLabelColor }
                    } else if bullet {
                        marker(token, reading: "•\t")
                    } else if flowing {
                        let number = raw.substring(with: token).trimmingCharacters(in: .whitespaces)
                        append(token, [.font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium),
                                       .foregroundColor: NSColor.labelColor.withAlphaComponent(0.66)], replacing: number + "\t")
                    } else {
                        append(token, [.foregroundColor: NSColor.secondaryLabelColor])
                    }
                }
            }
            let body = NSRange(location: start, length: contentEnd - start)
            for match in Self.inline.matches(in: text, range: body) {
                append(NSRange(location: start, length: match.range.location - start))
                let isCode = match.range(at: 1).length > 0
                let delimiter = match.range(at: isCode ? 1 : 3)
                let inner = match.range(at: isCode ? 2 : 4)
                let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 14)
                let emphasis: Attributes
                if isCode { emphasis = code }
                else if raw.substring(with: delimiter) == "~~" { emphasis = [.strikethroughStyle: NSUnderlineStyle.single.rawValue] }
                else if delimiter.length == 2 { emphasis = [.font: NSFont.boldSystemFont(ofSize: font.pointSize)] }
                else { emphasis = [.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)] }
                marker(delimiter)
                append(inner, emphasis)
                marker(NSRange(location: NSMaxRange(inner), length: delimiter.length))
                start = NSMaxRange(match.range)
            }
            append(NSRange(location: start, length: contentEnd - start))
            append(newline)
        }
        if flowing, let last = output.string.last, last.isNewline {
            let count = last.utf16.count
            output.deleteCharacters(in: NSRange(location: output.length - count, length: count))
        }
    }
}
