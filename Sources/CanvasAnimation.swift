import SwiftUI

/// One Markdown table. Columns identify the same objects throughout the scene.
/// Cells name their destinations, and an em dash hides an object for that frame.
struct DiscussionAnimation: Equatable {
    struct Frame: Equatable {
        let caption: String
        let positions: [String?]
    }

    let objects: [String]
    let frames: [Frame]
    fileprivate let columns: [[String]]
    fileprivate let capacities: [String: Int]
    let width: CGFloat = 540
    let height: CGFloat

    static let example = (
        title: "Один вопрос, два ответа",
        text: """
        | Шаг | Копия А | Копия Б | Ответ А | Ответ Б |
        | --- | --- | --- | --- | --- |
        | Задаю один вопрос двум моделям | Я | Я | — | — |
        | Обе модели получают один и тот же вопрос | Модель А | Модель Б | — | — |
        | Каждая модель готовит свой ответ | — | — | Модель А | Модель Б |
        | Сверяю ответы и выбираю решение | — | — | Решение | Решение |
        """,
        layout: "animation",
        size: CGSize(width: 540, height: 312)
    )

    init?(_ text: String, layout: String?) {
        guard layout == "animation", text.utf8.count <= 8192 else { return nil }
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard (4...10).contains(lines.count) else { return nil }
        // Unlike a reading table, an animation must never pad or truncate a row.
        let rows = lines.map { line in
            var cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if cells.first == "" { cells.removeFirst() }
            if cells.last == "" { cells.removeLast() }
            return cells
        }
        guard (2...5).contains(rows[0].count),
              rows.allSatisfy({ $0.count == rows[0].count && !$0.contains("") }),
              rows[1].allSatisfy({ $0.wholeMatch(of: #/:?-{3,}:?/#) != nil }) else { return nil }
        let names = Array(rows[0].dropFirst())
        guard Set(names).count == names.count else { return nil }

        var waves: [[String]] = []
        var places: [String] = []
        var frames: [Frame] = []
        for row in rows.dropFirst(2) {
            let positions = row.dropFirst().map { $0 == "—" || $0 == "-" ? nil : $0 }
            var arrivals: [String] = []
            for name in positions.compactMap({ $0 }) where !places.contains(name) {
                places.append(name)
                arrivals.append(name)
            }
            if !arrivals.isEmpty { waves.append(arrivals) }
            frames.append(Frame(caption: row[0], positions: positions))
        }
        guard (2...6).contains(places.count),
              frames.contains(where: { $0.positions != frames[0].positions }) else { return nil }
        // Keep parallel destinations in one column. Fold long sequences onto
        // a second row, turning back so consecutive places stay close together.
        if (2...3).contains(waves.count), waves.allSatisfy({ $0.count <= 2 }) {
            columns = waves
        } else {
            let count = min(3, places.count)
            columns = (0..<count).map { i in
                let back = 2 * count - 1 - i
                return back < places.count ? [places[i], places[back]] : [places[i]]
            }
        }
        objects = names
        self.frames = frames
        let levels = columns.map(\.count).max() ?? 1
        capacities = Dictionary(uniqueKeysWithValues: places.map { name in
            (name, frames.map { $0.positions.filter { $0 == name }.count }.max() ?? 0)
        })
        let stack = capacities.values.max() ?? 1
        height = max(264, CGFloat(levels * (32 + stack * 27) + 92))
    }

    fileprivate func description(_ index: Int) -> String {
        let frame = frames[index]
        let items = zip(objects, frame.positions).compactMap { object, place in
            place.map { object + " → " + $0 }
        }
        return ([frame.caption] + items).joined(separator: "\n")
    }
}

/// Station labels stay in the same columns across frames. The individual
/// objects, including their names, travel between their places in each stack.
private struct AnimationStage: View {
    let animation: DiscussionAnimation
    let start: DiscussionAnimation.Frame
    let end: DiscussionAnimation.Frame
    let progress: CGFloat
    let size: CGSize
    @Environment(\.colorScheme) private var scheme
    private static let colors: [Color] = [.blue, .purple, .orange, .teal]
    private static let symbols = ["circle", "diamond", "square", "triangle"]

    // Narrow notes read top to bottom so even Cyrillic labels fit as words.
    private var vertical: Bool {
        size.width < CGFloat(animation.columns.count) * 92 && size.height >= CGFloat(animation.columns.count) * 52
    }
    private var width: CGFloat {
        let count = vertical ? (animation.columns.map(\.count).max() ?? 1) : animation.columns.count
        return size.width / CGFloat(count)
    }
    private var compact: Bool { vertical || width < 100 || size.height < animation.height - 110 }
    private var tiny: Bool { size.height < 84 }

    private func center(_ place: String) -> CGPoint {
        let i = animation.columns.firstIndex { $0.contains(place) } ?? 0
        let column = animation.columns[i]
        let row = column.firstIndex(of: place) ?? 0
        let across = (CGFloat(i) + 0.5) / CGFloat(animation.columns.count)
        let down = (CGFloat(row) + 0.5) / CGFloat(column.count)
        return CGPoint(x: size.width * (vertical ? down : across),
                       y: size.height * (vertical ? across : down))
    }

    private func slot(_ index: Int, in frame: DiscussionAnimation.Frame) -> CGPoint? {
        guard let place = frame.positions[index] else { return nil }
        let peers = frame.positions.indices.filter { frame.positions[$0] == place }
        let rank = CGFloat(peers.firstIndex(of: index) ?? 0) - CGFloat(peers.count - 1) / 2
        let point = center(place)
        let spacing = min(14, width / CGFloat(peers.count))
        return CGPoint(x: point.x + (compact ? rank * spacing : 0),
                       y: point.y + (compact ? (tiny ? 7 : 10) : 11 + rank * 27))
    }

    private var stationFont: Font { .system(size: tiny ? 11 : width < 80 ? 12 : 14, weight: .semibold) }

    private func labelPosition(_ place: String) -> CGPoint {
        let point = center(place)
        let shift = compact ? (tiny ? 3.5 : 12) : CGFloat(animation.capacities[place] ?? 1) * 13.5
        return CGPoint(x: point.x, y: point.y - shift)
    }

    private func station(_ place: String) -> some View {
        let a: CGFloat = start.positions.contains(place) ? 1 : 0
        let b: CGFloat = end.positions.contains(place) ? 1 : 0
        let active = a + (b - a) * progress
        let resting = scheme == .dark ? 0.9 : 0.8
        return Text(verbatim: place)
            .font(stationFont)
            .multilineTextAlignment(.center)
            .lineLimit(compact && !tiny ? 2 : 1).minimumScaleFactor(0.82).truncationMode(.middle)
            .foregroundStyle(Color.primary.opacity(resting + (1 - resting) * active))
            .frame(width: max(1, width - 8))
            .position(labelPosition(place))
    }

    // Preview only the next move and leave a clear gap around every label.
    private var guides: some View {
        Canvas { context, _ in
            var labels = Path()
            for name in animation.columns.joined() {
                let center = labelPosition(name)
                let text = context.resolve(Text(verbatim: name).font(stationFont))
                let bounds = text.measure(in: CGSize(width: max(1, width - 8), height: compact ? 36 : 20))
                let rect = CGRect(x: center.x - bounds.width / 2, y: center.y - bounds.height / 2,
                                  width: bounds.width, height: bounds.height)
                labels.addRect(rect.insetBy(dx: -4, dy: -2))
            }
            context.clip(to: labels, options: .inverse)
            for i in animation.objects.indices {
                guard let a = slot(i, in: start), let b = slot(i, in: end),
                      start.positions[i] != end.positions[i] else { continue }
                let color = Self.colors[i]
                let control = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + abs(b.y - a.y) * 0.44)
                var path = Path()
                path.move(to: a)
                path.addQuadCurve(to: b, control: control)
                let cutoff = 1 - 7 / max(8, hypot(b.x - a.x, b.y - a.y))
                context.stroke(path.trimmedPath(from: 0, to: cutoff), with: .color(color.opacity(0.62)),
                               style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [1, 4]))
                var landing = context.resolve(Image(systemName: Self.symbols[i]))
                landing.shading = .color(color.opacity(0.9))
                context.draw(landing, in: CGRect(x: b.x - 5, y: b.y - 5, width: 10, height: 10))
            }
        }
        .opacity(1 - progress)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func object(_ i: Int) -> some View {
        let from = slot(i, in: start)
        let to = slot(i, in: end)
        if let a = from ?? to, let b = to ?? from {
            let x = a.x + (b.x - a.x) * progress
            let y = a.y + (b.y - a.y) * progress
            // Same quadratic path as the preview, bowed away from the label.
            let bend = abs(b.y - a.y) * 0.88 * progress * (1 - progress)
            let color = Self.colors[i]
            HStack(spacing: 5) {
                Image(systemName: Self.symbols[i] + ".fill")
                    .font(.system(size: tiny ? 7 : 10)).foregroundStyle(color)
                if !compact {
                    Text(verbatim: animation.objects[i]).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                }
            }
            .padding(.horizontal, compact ? 0 : 9)
            .frame(minHeight: compact ? 0 : 23)
            .background {
                if !compact {
                    Capsule().fill(.background)
                    Capsule().fill(color.opacity(0.12))
                }
            }
            .frame(maxWidth: max(1, width - 12))
            .opacity(from == nil ? max(0, progress * 2 - 1) : to == nil ? max(0, 1 - progress * 2) : 1)
            .position(x: x, y: y + bend)
        }
    }

    var body: some View {
        ZStack {
            if !tiny && progress < 1 { guides }
            ForEach(animation.columns.flatMap { $0 }, id: \.self) { station($0) }
            ForEach(animation.objects.indices, id: \.self) { object($0) }
        }
    }
}

struct DiscussionAnimationView: View {
    let animation: DiscussionAnimation
    var selectedRow: Int? = nil
    let select: (Int?) -> Void
    let edit: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var started: TimeInterval?
    @State private var offset: Double = 0

    private var last: Int { animation.frames.count - 1 }
    private var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var time: Double {
        min(Double(last), offset + (started.map { (clock - $0) / 2.6 } ?? 0))
    }

    private func pause() {
        offset = time
        started = nil
    }

    private func toggle() {
        if started != nil { pause(); return }
        if selectedRow != nil { select(nil) }
        if offset >= Double(last) { offset = 0 }
        started = clock
    }

    private func seek(_ index: Int, pick: Bool = false) {
        guard animation.frames.indices.contains(index) else { return }
        started = nil
        offset = Double(index)
        if pick || selectedRow != nil { select(index + 1) }
    }

    private func scene(_ index: Int, from: Int, progress: Double, size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        let picked = selectedRow == index + 1
        let description = animation.description(index)
        let lines = size.height < 145 ? 1 : size.width < 228 && size.height >= 210 ? 3 : 2
        return Button {
            if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 {
                edit()
            } else {
                seek(index, pick: true)
            }
        } label: {
            VStack(spacing: 2) {
                GeometryReader { proxy in
                    AnimationStage(animation: animation, start: animation.frames[from],
                                   end: animation.frames[min(from + 1, last)], progress: progress, size: proxy.size)
                }
                Text(verbatim: animation.frames[index].caption)
                    .font(.system(size: lines == 1 ? 12 : 14, weight: .medium))
                    .multilineTextAlignment(.center).lineLimit(lines).minimumScaleFactor(0.88)
                    .frame(height: CGFloat(lines) * 18)
                    .padding(.horizontal, 4)
            }
            .overlay { if picked && enabled { shape.strokeBorder(Color.focusTint) } }
        }
        .controlStyle(ChoiceStyle(ink: .accentColor, radius: 9), radius: 9)
        .pointerStyle(enabled ? .link : .default)
        .focusable(enabled)
        .onKeyPress(.return) { seek(index, pick: true); return .handled }
        .onKeyPress(.space) { toggle(); return .handled }
        .accessibilityLabel(description)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityAction(named: "Edit") { edit() }
        .help(description)
    }

    private func controls(_ index: Int, narrow: Bool) -> some View {
        let playing = started != nil
        let replay = !playing && offset >= Double(last)
        let action = playing ? "Pause" : replay ? "Replay" : "Play"
        let symbol = playing ? "pause.fill" : replay ? "arrow.counterclockwise" : "play.fill"
        return HStack(spacing: 4) {
            Button(action: toggle) { Image(systemName: symbol).frame(width: 16) }
                .controlStyle(SupportStyle(strong: true)).accessibilityLabel(action).help(action)
            if !narrow {
                Button("Previous frame", systemImage: "backward.end.fill") { seek(index - 1) }
                    .labelStyle(.iconOnly).controlStyle(SupportStyle()).disabled(index == 0).help("Previous frame")
                Button("Next frame", systemImage: "forward.end.fill") { seek(index + 1) }
                    .labelStyle(.iconOnly).controlStyle(SupportStyle()).disabled(index == last).help("Next frame")
            }
            Color.clear.frame(width: 8, height: 1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(animation.frames.indices, id: \.self) { i in
                        Button { seek(i) } label: { Text(String(i + 1)).monospacedDigit().frame(width: 12) }
                            .controlStyle(SupportStyle(strong: i == index, bare: true))
                            .accessibilityLabel(animation.frames[i].caption)
                            .accessibilityAddTraits(i == index ? .isSelected : [])
                            .help(animation.frames[i].caption)
                    }
                }.fixedSize()
                Menu {
                    ForEach(animation.frames.indices, id: \.self) { i in
                        Button("\(i + 1) · \(animation.frames[i].caption)") { seek(i) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(index + 1) / \(last + 1)").monospacedDigit()
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                    }
                }.menuStyle(.button).menuIndicator(.hidden).controlStyle(SupportStyle()).help("Choose frame")
            }
        }.padding(.horizontal, 16).frame(maxWidth: .infinity)
    }

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: reduced ? 0.1 : 1 / 60, paused: started == nil)) { _ in
                let position = time
                let from = Int(position)
                // Travel for half the interval and hold still to read each caption.
                let part = min(1, (position - Double(from)) * 2)
                let progress = reduced ? floor(part) : part * part * (3 - 2 * part)
                let index = min(last, from + (progress >= 0.5 ? 1 : 0))
                VStack(spacing: 4) {
                    scene(index, from: from, progress: progress, size: proxy.size)
                    controls(index, narrow: proxy.size.width < 214)
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard enabled, key.modifiers.isEmpty else { return .ignored }
                    seek(index + (key.key == .rightArrow ? 1 : -1))
                    return .handled
                }
                .onChange(of: index == last && (progress == 1 || from == last)) { _, finished in
                    if finished { started = nil; offset = Double(last) }
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .onChange(of: enabled) { if !enabled { pause() } }
        .onChange(of: selectedRow, initial: true) {
            if let selectedRow, (1...animation.frames.count).contains(selectedRow) {
                started = nil
                offset = Double(selectedRow - 1)
            }
        }
        // Keep a revised frame in view when the assistant edits its caption.
        .onChange(of: animation) { offset = time.rounded(); started = nil }
        .onDisappear { pause() }
    }
}
