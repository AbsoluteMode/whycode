import SwiftUI

/// One canvas command in the menu at the window's top-right corner.
enum BoardMenuItem: String, CaseIterable, Identifiable {
    case node, tools, done, triggers, boards, actualSize, center, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .node: "Node"
        case .tools: "Tools & Skills"
        case .done: "Done"
        case .triggers: "Triggers"
        case .boards: "Boards"
        case .actualSize: "Actual Size"
        case .center: "Center Canvas"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .node: "square.grid.2x2"
        case .tools: "wrench.and.screwdriver"
        case .done: "checkmark.circle"
        case .triggers: "switch.2"
        case .boards: "rectangle.3.group"
        case .actualSize: "1.magnifyingglass"
        case .center: "scope"
        case .settings: "gearshape"
        }
    }

    var shortcut: String? {
        switch self {
        case .actualSize: "⇧⌘0"
        case .center: "⌘0"
        case .settings: "⌘,"
        default: nil
        }
    }

    var help: String {
        switch self {
        case .node: "Create or edit a node"
        case .tools: "Tools and skills"
        case .done: "Completed tasks"
        case .triggers: "Review trigger proposals and linked actions"
        case .boards: "Boards"
        case .actualSize: "Actual size (⇧⌘0)"
        case .center: "Center canvas (⌘0)"
        case .settings: "Settings (⌘,)"
        }
    }

    /// The shelf panel the row opens on the board; the row reads as selected while it is open.
    var panel: SupportBook.Panel? {
        switch self {
        case .node: .builder(nil)
        case .tools: .library
        case .done: .done
        default: nil
        }
    }

    func isOpen(_ open: SupportBook.Panel?) -> Bool {
        guard let open, let panel else { return false }
        if open == .worker { return self == .node }
        if case .record = open { return self == .done }
        return open == panel
    }
}

/// What the menu shows, kept apart from the view so the rules can be checked without a window.
struct BoardMenuState: Equatable {
    var hasProject: Bool
    /// A task chat or the changes window is over the board.
    var covered = false
    var zoom: Double = 1
    var done = 0
    /// Trigger proposals and runs waiting for the owner.
    var pending = 0

    var percent: Int { ProjectBoard.zoomRange.contains(zoom) ? Int((zoom * 100).rounded()) : 100 }

    /// Make, then review and arrange, then the view, then the app.
    var sections: [[BoardMenuItem]] {
        let view: [[BoardMenuItem]] = [[.actualSize, .center], [.settings]]
        return hasProject ? [[.node, .tools], [.done, .triggers, .boards]] + view : view
    }

    func enabled(_ item: BoardMenuItem) -> Bool {
        switch item {
        case .node, .tools, .done, .triggers, .boards: hasProject && !covered
        case .actualSize: !covered && percent != 100
        case .center, .settings: true
        }
    }

    func count(_ item: BoardMenuItem) -> Int? {
        switch item {
        case .done: done > 0 ? done : nil
        case .triggers: pending > 0 ? pending : nil
        default: nil
        }
    }

    func value(_ item: BoardMenuItem) -> String? {
        item == .actualSize ? "\(percent)%" : nil
    }
}

/// The single entry in the window header. Its popover holds every canvas command;
/// Triggers and Settings take the same place when chosen, so only one surface is ever open.
struct BoardMenu: View {
    let desk: TaskDesk
    let canvas: CanvasStore
    let hasProject: Bool
    let center: () -> Void
    let actualSize: () -> Void
    var harnesses: Harnesses = .shared
    @AppStorage private var zoom: Double
    @State private var page: Page?
    @State private var closed = Date.distantPast

    enum Page: String, Identifiable {
        case menu, triggers, settings
        var id: String { rawValue }
    }

    init(project: URL?, desk: TaskDesk, canvas: CanvasStore, center: @escaping () -> Void, actualSize: @escaping () -> Void) {
        self.desk = desk
        self.canvas = canvas
        self.hasProject = project != nil
        self.center = center
        self.actualSize = actualSize
        _zoom = AppStorage(wrappedValue: 1, ProjectBoard.zoomKey(project))
    }

    private var book: SupportBook { desk.support }
    private var state: BoardMenuState {
        BoardMenuState(hasProject: hasProject, covered: desk.chat != nil || desk.changes != nil, zoom: zoom,
                       done: book.done.count, pending: desk.triggers.proposals.count + desk.triggers.approvals.count)
    }

    var body: some View {
        let state = state
        Button(action: toggle) {
            HStack(spacing: 5) {
                Image(systemName: "line.3.horizontal").font(.system(size: 13, weight: .medium)).frame(width: 16)
                if hasProject, state.pending > 0 {
                    Text(String(state.pending)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 32, minHeight: 28)
            .contentShape(Rectangle())
        }
        .controlStyle(EntryStyle(open: page != nil))
        .fixedSize()
        .accessibilityLabel("Canvas menu")
        .accessibilityValue(hasProject && state.pending > 0 ? "\(state.pending) triggers to review" : "")
        .help("Canvas")
        .popover(item: $page, arrowEdge: .bottom) { page in
            switch page {
            case .menu:
                BoardMenuPanel(state: state, open: book.panel, canvas: canvas, perform: perform) { self.page = nil }
            case .triggers:
                TriggerPanel(desk: desk, harnesses: harnesses, wire: nil)
            case .settings:
                SettingsPanel().presentationBackground(Color(white: 0.13)).environment(\.colorScheme, .dark)
            }
        }
        .onChange(of: page) { _, now in if now == nil { closed = .now } }
        // The shortcuts work while the menu is closed.
        .background {
            Group {
                Button("Actual Size", action: actualSize)
                    .keyboardShortcut("0", modifiers: [.command, .shift]).disabled(!state.enabled(.actualSize))
                Button("Center Canvas", action: center).keyboardShortcut("0")
                Button("Settings") { page = page == .settings ? nil : .settings }.keyboardShortcut(",")
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func toggle() {
        // A click on the entry first closes an open popover; don't reopen it on the same click.
        guard page == nil else { page = nil; return }
        guard Date.now.timeIntervalSince(closed) > 0.3 else { return }
        page = .menu
    }

    private func perform(_ item: BoardMenuItem) {
        switch item {
        case .node, .tools, .done:
            page = nil
            if let panel = item.panel { book.panel = item.isOpen(book.panel) ? nil : panel }
        case .triggers: page = .triggers
        case .settings: page = .settings
        case .actualSize: page = nil; actualSize()
        case .center: page = nil; center()
        case .boards: break // A menu of its own.
        }
    }
}

private struct BoardMenuPanel: View {
    let state: BoardMenuState
    let open: SupportBook.Panel?
    let canvas: CanvasStore
    let perform: (BoardMenuItem) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(state.sections.enumerated()), id: \.offset) { index, section in
                if index > 0 {
                    Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .accessibilityHidden(true)
                }
                ForEach(section) { item in row(item) }
            }
        }
        .padding(6)
        .frame(width: 240)
    }

    @ViewBuilder private func row(_ item: BoardMenuItem) -> some View {
        let label = BoardMenuRow(item: item, value: state.value(item), count: state.count(item))
        let style = RowStyle(selected: item.isOpen(open))
        switch item {
        case .boards:
            CanvasMenu(store: canvas, picked: close) { label }
                .controlStyle(style, radius: 6)
                .frame(maxWidth: .infinity)
                .disabled(!state.enabled(item))
                .accessibilityLabel(item.title)
                .help(item.help)
        default:
            Button { perform(item) } label: { label }
                .controlStyle(style, radius: 6)
                .disabled(!state.enabled(item))
                .accessibilityValue(state.count(item).map(String.init) ?? state.value(item) ?? "")
                .help(item.help)
        }
    }
}

private struct BoardMenuRow: View {
    let item: BoardMenuItem
    let value: String?
    let count: Int?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: item.symbol)
                .font(.system(size: 13))
                .foregroundStyle(.primary.opacity(0.72))
                .frame(width: 18)
            Text(item.title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var trailing: some View {
        if let count, item == .triggers {
            // Waiting for the owner: a quiet plate, not a color.
            Text(String(count))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 18)
                .background(Color.primary.opacity(0.1), in: Capsule())
        } else if let count {
            Text(String(count)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
        } else if let value {
            Text(value).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
        } else if let shortcut = item.shortcut {
            Text(shortcut).font(.system(size: 12)).foregroundStyle(.tertiary)
        } else if item == .boards {
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
        }
    }
}

/// The whole row answers the pointer; a neutral fill marks the panel that is open on the board.
private struct RowStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let lit = enabled && hovered
        configuration.label
            .foregroundStyle(.primary)
            .background(Color.primary.opacity(pressed ? 0.20 : lit ? 0.12 : selected && enabled ? 0.06 : 0),
                        in: .rect(cornerRadius: 6, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.11), value: lit)
            .animation(reduced ? nil : .easeOut(duration: 0.09), value: pressed)
    }
}

/// Matches the header's project controls; stays lit while its popover is open.
private struct EntryStyle: ButtonStyle {
    var open = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.paper(0.2))
            .background(Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.22 : hovered ? 0.15 : open ? 0.10 : 0.04),
                        in: .rect(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
    }
}
