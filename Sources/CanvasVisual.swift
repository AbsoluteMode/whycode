import SwiftUI

// The editable Markdown is the single source of truth. If an edit breaks the
// table or list, show the original note instead of dropping a cell or a line.
struct DiscussionVisual {
    enum Layout: String { case groups, steps, table }
    let layout: Layout
    var headings: [String] = []
    let rows: [[String]]

    init?(_ text: String, layout: String?) {
        guard let layout, let style = Layout(rawValue: layout) else { return nil }
        self.layout = style
        let parsed = MarkdownBlock.parse(text)
        if style == .steps {
            let items = parsed.compactMap { block -> [String]? in
                guard case .item(0, _, nil, let label) = block else { return nil }
                return [label]
            }
            guard (2...8).contains(items.count), items.count == parsed.count else { return nil }
            rows = items
        } else {
            guard parsed.count == 1, case .table(let header, let values) = parsed[0],
                  (2...4).contains(header.count), !values.isEmpty, values.count <= 8,
                  values.allSatisfy({ $0.count == header.count }) else { return nil }
            if style == .groups {
                guard values.count <= 4, header.count <= 3 else { return nil }
            }
            headings = header
            rows = values
        }
    }

    var width: CGFloat {
        switch layout {
        case .groups: min(810, max(510, CGFloat(rows.count) * 212))
        case .steps: 510
        case .table: max(540, CGFloat(headings.count) * 172)
        }
    }

    static func members(_ row: [String]) -> [String] {
        guard row.count > 2 else { return [] }
        return row[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var height: CGFloat {
        switch layout {
        case .groups: 126 + 32 * CGFloat(rows.map { Self.members($0).count }.max() ?? 0)
        case .table: 54 + 46 * CGFloat(rows.count)
        case .steps: 28 + 46 * CGFloat(rows.count)
        }
    }
}

struct DiscussionDiagram: View {
    let visual: DiscussionVisual
    let desk: TaskDesk
    let selectedRow: Int?
    let select: (Int?) -> Void
    let edit: () -> Void

    private func target(_ row: Int?, @ViewBuilder label: () -> some View) -> some View {
        DiagramTarget(picked: row != nil && selectedRow == row, select: { select(row) },
                      edit: edit, label: label())
    }

    private func name(_ value: String) -> some View {
        let label = value.trimmingCharacters(in: CharacterSet(charactersIn: "*\u{60}"))
        return HStack(spacing: 7) {
            if let node = desk.nodes.first(where: { $0.name == label }) {
                AgentMarkView(number: node.mark, size: 23)
            }
            Text(verbatim: label).font(.system(size: 14, weight: .medium))
        }
    }

    private var groups: some View {
        VStack(spacing: 10) {
            // Short branches stay entirely in the gutter above the labels.
            Canvas { context, size in
                var path = Path()
                let columns = CGFloat(visual.rows.count)
                for i in visual.rows.indices {
                    let x = size.width * (CGFloat(i) + 0.5) / columns
                    path.move(to: CGPoint(x: size.width / 2, y: 0))
                    path.addCurve(to: CGPoint(x: x, y: size.height),
                                  control1: CGPoint(x: size.width / 2, y: size.height * 0.9),
                                  control2: CGPoint(x: x, y: size.height * 0.1))
                }
                context.stroke(path, with: .color(.accentColor.opacity(0.55)), lineWidth: 1.5)
            }.frame(height: 32)
            HStack(alignment: .top, spacing: 0) {
                ForEach(visual.rows.indices, id: \.self) { i in
                    let row = visual.rows[i]
                    VStack(spacing: 6) {
                        Text(verbatim: row[0]).font(.system(size: 18, weight: .semibold))
                        Text(verbatim: row[1]).foregroundStyle(.secondary).font(.system(size: 14))
                        let members = DiscussionVisual.members(row)
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(members.indices, id: \.self) { j in name(members[j]) }
                        }.padding(.top, 8)
                    }
                    .multilineTextAlignment(.center).padding(.horizontal, 6).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func tableRow(_ cells: [String], heading: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ForEach(cells.indices, id: \.self) { i in
                Group {
                    if i == 0 && !heading { name(cells[i]) }
                    else { Text(verbatim: cells[i]).font(.system(size: heading ? 12 : 14, weight: heading ? .medium : .regular)) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(heading ? Color.secondary : Color.primary)
        .frame(minHeight: heading ? 30 : 39)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                switch visual.layout {
                case .groups:
                    target(nil) { groups }
                case .table:
                    target(nil) { tableRow(visual.headings, heading: true) }
                    ForEach(visual.rows.indices, id: \.self) { i in
                        Divider()
                        target(i + 1) { tableRow(visual.rows[i], heading: false) }
                    }
                case .steps:
                    ForEach(visual.rows.indices, id: \.self) { i in
                        target(i + 1) {
                            HStack(spacing: 12) {
                                Text(String(i + 1)).font(.system(size: 13, weight: .semibold).monospacedDigit())
                                    .frame(width: 26, height: 26).background(.tint.opacity(0.11), in: Circle())
                                Text(verbatim: visual.rows[i][0]).font(.system(size: 15))
                            }.frame(minHeight: 40)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// A row and its whitespace are a single target. Keep the original double-click editor.
private struct DiagramTarget<Label: View>: View {
    let picked: Bool
    let select: () -> Void
    let edit: () -> Void
    let label: Label
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @GestureState private var pressing = false
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let strength = !enabled ? 0.0 : pressing ? 0.24 : hovered ? 0.12 : 0
        label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .pointerStyle(enabled ? .link : .default)
            .background(Color.accentColor.opacity(picked ? 0.14 : 0), in: shape)
            .background(Color.primary.opacity(strength), in: shape)
            .overlay {
                if enabled && (focused || picked) {
                    shape.strokeBorder(Color.focusTint, lineWidth: focused ? 2 : 1).allowsHitTesting(false)
                }
            }
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressing) { _, down, _ in down = true })
            .onTapGesture(count: 2, perform: edit)
            .onTapGesture(perform: select)
            .focusable(enabled).focused($focused).focusEffectDisabled()
            .onKeyPress(.return) { select(); return .handled }
            .onKeyPress(.space) { select(); return .handled }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(picked ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { select() }
            .accessibilityAction(named: "Edit") { edit() }
    }
}
