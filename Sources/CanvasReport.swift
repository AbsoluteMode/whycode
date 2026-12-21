import SwiftUI

/// The short view reads the same blocks as the editor. It never writes a layout
/// or copies an image, and a deleted block stays deleted.
struct ReportSummary {
    let id: UUID
    let problem: String
    let result: String
    let questions: String
    let pictures: [CanvasBlock]
    let checks: String
    let previewIssue: String
    let unavailable: [String]

    static func size(for space: CanvasSpace, width: CGFloat) -> CGSize {
        let photo = space.blocks.contains(where: \.isImage)
        let tests = space.blocks.contains { ($0.source == .checks || $0.worker?.key == "checks") && !$0.text.isEmpty }
        let width = min(max(width, 1), photo || tests ? 1000 : 760)
        let height: CGFloat = photo ? 416 : tests ? 288 : 182
        return CGSize(width: width, height: height + (width < 660 && (photo || tests) ? 128 : 0))
    }

    init(_ space: CanvasSpace, transcript: [BoardTask.Exchange]) {
        id = space.id
        var report: Handoff?
        var output: HandoffOutput?
        if let key = space.handoff, transcript.indices.contains(key.turn),
           case .handoff(let item) = transcript[key.turn].flow {
            report = item
            output = transcript[key.turn].handoffOutput
        }
        func section(_ source: Handoff.Board.Source) -> String? {
            space.blocks.first { $0.source == source }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func prose(_ text: String) -> String {
            text.split(separator: "\n").map { line in
                String(line.hasPrefix("- ") ? line.dropFirst(2) : line)
            }.joined(separator: " ")
        }
        let goal = section(.goal) ?? (space.importedSources?.contains(.goal) == true ? "" : report?.goal ?? "")
        let done = section(.done) ?? (space.importedSources?.contains(.done) == true ? "" : report?.done.joined(separator: " ") ?? "")
        result = prose(done)
        problem = goal == result || goal == space.title ? "" : goal
        questions = prose(section(.questions) ?? "")
        let note = space.blocks.first { $0.worker?.key == "checks" && !$0.isImage }
        checks = section(.checks) ?? note?.text ?? ""
        // Raising a tile in the editor changes its z-order. Prefer the order
        // supplied by the worker, then append owner pictures in board order.
        let paths = report?.artifacts ?? []
        let ordered = (report?.board?.rows ?? []).joined().compactMap { item -> String? in
            guard let index = item.image, paths.indices.contains(index) else { return nil }
            return paths[index]
        } + paths
        let images = space.blocks.filter(\.isImage)
        var rank = [String:Int]()
        let missing = Set(space.unavailable ?? [])
        for (i, path) in ordered.enumerated() where rank[path] == nil {
            if let output, path.hasPrefix(HandoffOutput.prefix), !path.hasPrefix(output.name + "/") { continue }
            if !missing.contains((path as NSString).lastPathComponent) { rank[path] = i }
        }
        let currentImage = images.contains { block in block.artifact.map { rank[$0] != nil } ?? false }
        let reason = report?.previewIssue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if currentImage { previewIssue = "" }
        else if !reason.isEmpty { previewIssue = reason }
        else { previewIssue = report?.uiChanged == true && output != nil ? "No screenshot of this version." : "" }
        let missingImages = space.blocks.compactMap { block -> String? in
            guard !block.isImage, let path = block.artifact, rank[path] != nil else { return nil }
            return (path as NSString).lastPathComponent
        }
        unavailable = (space.unavailable ?? []) + missingImages
        pictures = images.sorted { (rank[$0.artifact ?? ""] ?? .max) < (rank[$1.artifact ?? ""] ?? .max) }
            .map { block in
                // A patch may keep images from earlier turns. Never present
                // them as proof that the newest revision was verified.
                guard let path = block.artifact, rank[path] == nil else { return block }
                var previous = block
                previous.title = "Previous version · " + block.title
                return previous
            }
    }
}

struct CanvasReport: View {
    let store: CanvasStore
    let summary: ReportSummary

    var body: some View {
        GeometryReader { area in
            let stacked = area.size.width < 660
            let evidence = !summary.pictures.isEmpty || !summary.checks.isEmpty
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 28))
            layout {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !summary.problem.isEmpty {
                            Text(verbatim: summary.problem).font(.system(size: 18, weight: .semibold)).lineSpacing(3)
                        }
                        if !summary.result.isEmpty {
                            Text(verbatim: summary.result).font(.system(size: 15)).lineSpacing(5)
                        }
                        if !summary.questions.isEmpty {
                            Text(verbatim: summary.questions).font(.system(size: 14, weight: .medium))
                        }
                        if !summary.previewIssue.isEmpty {
                            Label(summary.previewIssue, systemImage: "photo")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if !summary.unavailable.isEmpty {
                            Text(verbatim: "Unavailable · " + summary.unavailable.joined(separator: ", "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if !summary.pictures.isEmpty && !summary.checks.isEmpty {
                            Text(verbatim: summary.checks.replacingOccurrences(of: "**", with: ""))
                                .font(.system(size: 14)).lineSpacing(3).foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: !stacked && evidence ? floor(area.size.width * 0.37) : nil,
                       height: stacked && evidence ? 144 : nil)
                if !summary.pictures.isEmpty {
                    ReportGallery(store: store, board: summary.id, pictures: summary.pictures)
                } else if !summary.checks.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            let rows = summary.checks.components(separatedBy: "\n\n")
                            ForEach(rows.indices, id: \.self) { i in
                                let parts = rows[i].split(separator: "\n", maxSplits: 1)
                                if let label = parts.first {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: label.trimmingCharacters(in: CharacterSet(charactersIn: "* ")))
                                            .font(.system(size: 14, weight: .semibold))
                                        if parts.count > 1 { Text(verbatim: String(parts[1])).lineSpacing(2) }
                                    }
                                }
                            }
                        }
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .background(Color.paper(1), in: .rect(cornerRadius: 12))
                }
            }
        }
    }
}

struct GallerySwipe {
    private var distance: CGFloat = 0
    private var handled = false
    private var last: TimeInterval = -.infinity

    mutating func step(x: CGFloat, y: CGFloat, time: TimeInterval, began: Bool, momentum: Bool) -> Int {
        guard !momentum else { return 0 }
        if began || time - last > 0.24 { distance = 0; handled = false }
        last = time
        guard !handled, abs(x) > abs(y) else { return 0 }
        distance += x
        guard abs(distance) >= 30 else { return 0 }
        handled = true
        return distance < 0 ? 1 : -1
    }
}

/// Keep a trackpad gesture local to the gallery, including its momentum.
struct GalleryInput: NSViewRepresentable {
    let move: (Int) -> Void
    final class Surface: NSView {
        var move: ((Int) -> Void)?
        var swipe = GallerySwipe()
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }
        override func scrollWheel(with event: NSEvent) {
            let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 32
            let step = swipe.step(x: event.scrollingDeltaX * unit, y: event.scrollingDeltaY * unit,
                                  time: event.timestamp, began: event.phase.contains(.began),
                                  momentum: !event.momentumPhase.isEmpty)
            if step != 0 { move?(step) }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.move = move }
}

private struct ReportGallery: View {
    let store: CanvasStore
    let board: UUID
    let pictures: [CanvasBlock]
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focused: Bool
    @State private var hover = false
    @GestureState private var dragging = false

    private var index: Int { pictures.firstIndex { $0.id == store.gallerySelection[board] } ?? 0 }
    private func move(_ step: Int) {
        let target = index + step
        guard enabled, pictures.indices.contains(target) else { return }
        withAnimation(reduced ? nil : .easeOut(duration: 0.14)) { store.gallerySelection[board] = pictures[target].id }
    }

    private func arrow(_ step: Int, _ label: String) -> some View {
        Button { move(step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold)).frame(width: 30, height: 30)
        }
        .controlStyle(ChoiceStyle()).help(label).accessibilityLabel(label)
        .disabled(!pictures.indices.contains(index + step))
    }

    var body: some View {
        let block = pictures[index]
        let multiple = pictures.count > 1
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 8) {
            Group {
                if let image = store.image(block), image.size.width > 0, image.size.height > 0 {
                    Image(nsImage: image).resizable().scaledToFit()
                        .overlay {
                            Canvas { context, size in
                                context.withCGContext { cg in
                                    for mark in block.marks ?? [] {
                                        mark.mapped(to: CGRect(origin: .zero, size: size)).draw(cg)
                                    }
                                }
                            }.allowsHitTesting(false)
                        }
                } else {
                    Label("Image unavailable", systemImage: "photo").foregroundStyle(.secondary)
                }
            }
            .id(block.id).transition(.opacity)
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper(1), in: shape)
            .overlay {
                shape.strokeBorder(.primary.opacity(!enabled || !multiple ? 0.08 : focused ? 0.8 : dragging ? 0.6 : hover ? 0.34 : 0.08),
                                   lineWidth: focused || dragging ? 2 : 1)
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .focusable(multiple).focused($focused).focusEffectDisabled()
            .onMoveCommand { command in
                if command == .right { move(1) }
                if command == .left { move(-1) }
            }
            .gesture(DragGesture(minimumDistance: 8)
                .updating($dragging) { _, flag, _ in flag = true }
                .onEnded { value in
                    let d = value.translation
                    if abs(d.width) > max(28, abs(d.height)) { move(d.width < 0 ? 1 : -1) }
                }, isEnabled: enabled && multiple)
            .accessibilityLabel(block.title)
            .accessibilityValue("\(index + 1) / \(pictures.count)")
            .contextMenu { Button("Copy with Markup") { store.copyImage(block) } }

            HStack(spacing: 6) {
                Text(verbatim: block.title).font(.system(size: 13, weight: .medium)).lineLimit(3).help(block.title)
                Spacer(minLength: 0)
                if multiple {
                    arrow(-1, "Previous screenshot")
                    Text(verbatim: "\(index + 1) / \(pictures.count)").monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize()
                    arrow(1, "Next screenshot")
                }
            }.padding(.leading, 5).frame(minHeight: 32)
        }
        .overlay { if multiple && enabled { GalleryInput(move: move) } }
    }
}
