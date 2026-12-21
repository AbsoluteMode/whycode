import SwiftUI

/// A local comparison. Both the labels and the examples come from a single
/// editable note. If a section is incomplete the whole note stays visible.
struct DiscussionDemo {
    struct Variant {
        let title: String
        let text: String
    }

    let variants: [Variant]
    let width: CGFloat = 480
    @MainActor var height: CGFloat {
        let longest = variants.map { CanvasNote.readingHeight($0.text, width: width) }.max() ?? 0
        return 36 + min(360, longest)
    }

    init?(_ text: String, layout: String?) {
        guard layout == "demo" else { return nil }
        var sections: [Variant] = []
        var fence = NoteLists.Fence()
        var title: String?
        var lines: [Substring] = []

        func finishSection() -> Bool {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let title else { return body.isEmpty }
            guard !body.isEmpty else { return false }
            sections.append(Variant(title: title, text: body))
            return true
        }

        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if !fence.consume(String(line)), !fence.open, line.hasPrefix("## ") {
                let name = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                guard finishSection(), sections.count < 5, (1...32).contains(name.count),
                      !sections.contains(where: { $0.title == name }) else { return nil }
                title = name
                lines.removeAll(keepingCapacity: true)
            } else {
                lines.append(line)
            }
        }
        guard !fence.open, finishSection(), sections.count >= 2 else { return nil }
        variants = sections
    }
}

struct DiscussionDemoView: View {
    let demo: DiscussionDemo
    var selectedRow: Int? = nil
    let select: (Int?) -> Void
    let edit: () -> Void
    @State private var choice: String?
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @GestureState private var pressing = false
    @State private var hovered = false

    private var index: Int {
        if let selectedRow, (1...demo.variants.count).contains(selectedRow) { return selectedRow - 1 }
        return demo.variants.firstIndex { $0.title == choice } ?? 0
    }

    private func show(_ title: String) {
        choice = title
        if selectedRow != nil, let next = demo.variants.firstIndex(where: { $0.title == title }) {
            select(next + 1)
        }
    }

    var body: some View {
        let variant = demo.variants[index]
        let row = index + 1
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    ForEach(demo.variants, id: \.title) { option in
                        let active = option.title == variant.title
                        Button { show(option.title) } label: { Text(verbatim: option.title) }
                            .controlStyle(SupportStyle(strong: active))
                            .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }.fixedSize()
                Menu {
                    Picker("Example", selection: Binding(get: { variant.title }, set: show)) {
                        ForEach(demo.variants, id: \.title) { Text(verbatim: $0.title).tag($0.title) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: variant.title).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden).controlStyle(SupportStyle()).help(variant.title)
            }
            .padding(.horizontal, 14)

            // Show the same native Markdown as an ordinary note. The body is a
            // read-only excerpt; double-click edits the complete source instead.
            CanvasNote(text: .constant(variant.text), editing: .constant(false), readOnly: true) { _ in
                if NSApp.currentEvent?.clickCount == 2 { edit() } else { select(row) }
            }
            .contentShape(Rectangle())
            .background(Color.accentColor.opacity(!enabled ? 0 : pressing ? 0.14 : hovered ? 0.06 : 0), in: .rect(cornerRadius: 9))
            .onHover { hovered = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressing) { _, down, _ in down = true })
            .focusable(enabled).focused($focused).focusEffectDisabled()
            .overlay {
                if enabled && (focused || selectedRow == row) {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Color.focusTint, lineWidth: focused ? 2 : 1)
                        .allowsHitTesting(false)
                }
            }
            .onKeyPress(.return) { select(row); return .handled }
            .onKeyPress(.space) { select(row); return .handled }
            .accessibilityHint("Select this example. Double-click to edit all examples.")
            .accessibilityAction { select(row) }
            .accessibilityAction(named: "Edit") { edit() }
        }
    }
}
