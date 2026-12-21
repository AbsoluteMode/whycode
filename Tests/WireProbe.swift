import SwiftUI

private class ProbeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

// SwiftUI starts tracking movement only after entry into the host's own tracking area.
private final class ProbeEntry: NSEvent {
    var area: NSTrackingArea?
    override var type: NSEvent.EventType { .mouseEntered }
    override var trackingArea: NSTrackingArea? { area }
}

extension BoardTests {
    @MainActor static func probeGroupChecks(prefs: UserDefaults, quiet: Harnesses,
                                           send: (NSEvent.EventType, CGFloat, CGFloat, NSWindow) -> Void) {
        try! probeSenders()
        let graph = TaskDesk(tasks: [])
        let review = NodeTemplate.review.make(graph, member: nil)
        let report = NodeTemplate.report.make(graph, member: nil)
        graph.nodes = [review, report]
        let frame = CGRect(x: 0, y: 0, width: 680, height: 360)
        let window = ProbeWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        defer { window.orderOut(nil) }
        let tasks = CGRect(x: 40, y: 40, width: 230, height: 280)
        let check = CGRect(x: 480, y: 50, width: 160, height: 100)
        for node in [review, report] {
            var frames: [RouteAnchors.Item:CGRect] = [.node(review.id): check, .node(report.id): check.offsetBy(dx: 0, dy: 160)]
            if node.role == .report {
                graph.tasks = [TaskSamples.samples[0]]
                frames[.node(graph.tasks[0].id)] = tasks.insetBy(dx: 30, dy: 40)
            }
            let board = NodeWiresView(desk: graph, harnesses: quiet, frames: frames, obstacles: [], tasks: tasks,
                                      camera: CanvasCamera(pan: .zero, zoom: 1), size: frame.size,
                                      selection: .constant(nil), pan: { _ in })
            window.contentView = NSHostingView(rootView: board.coordinateSpace(name: TaskDesk.space).defaultAppStorage(prefs))
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let panel = CGPoint(x: tasks.maxX, y: tasks.midY)
            let port = CGPoint(x: check.minX, y: frames[.node(node.id)]!.midY)
            for (start, end) in [(port, panel), (panel, port)] {
                send(.leftMouseDown, start.x, start.y, window)
                send(.leftMouseDragged, end.x, end.y, window)
                send(.leftMouseUp, end.x, end.y, window)
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                let wire = NodeWire(from: TaskDesk.tasksPortID, to: node.id, both: false, fromSide: .right, toSide: .left)
                precondition(graph.wires == [wire])
                graph.removeWire(wire)
            }
        }
        print("Tasks → checks passed: drag from either end, empty and populated panel")
    }

    @MainActor static func probeTriggers(in folder: URL, appearance: NSAppearance.Name, prefs: UserDefaults,
                                        quiet: Harnesses, send: (NSEvent.EventType, CGFloat, CGFloat, NSWindow) -> Void) throws {
        let graph = TaskDesk()
        let file = folder.appendingPathComponent("triggers/workflow.json")
        let theme = appearance == .aqua ? "light" : "dark"
        func panel(_ desk: TaskDesk) -> some View {
            TriggerPanel(desk: desk, harnesses: quiet, wire: nil)
                .background(Color(nsColor: .windowBackgroundColor)).defaultAppStorage(prefs)
        }
        let closed = TaskDesk()
        let host = NSHostingView(rootView: panel(closed))
        let window = ProbeWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                                 backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
            // Use each page’s intrinsic height, just as the canvas popover does.
            if host.bounds.size != host.fittingSize {
                window.setContentSize(host.fittingSize)
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            }
            host.layoutSubtreeIfNeeded()
        }
        flush()
        func enter() {
            let entry = ProbeEntry()
            entry.area = host.trackingAreas.first { $0.owner === host && $0.options.contains(.mouseMoved) }
            host.mouseEntered(with: entry)
        }
        let outside = CGPoint(x: 170, y: 30)
        func hover(_ point: CGPoint) {
            for x in [point.x - 1, point.x] {
                host.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: host.convert(CGPoint(x: x, y: point.y), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            flush()
        }
        @discardableResult func capture(_ state: String) throws -> NSBitmapImageRep {
            let frame = host.bounds
            let image = host.bitmapImageRepForCachingDisplay(in: frame)!
            host.cacheDisplay(in: frame, to: image)
            if BoardTests.setting("whycode_link_png") == "1" {
                let url = URL(fileURLWithPath: ".build/triggers-\(theme)-\(state).png")
                try image.representation(using: .png, properties: [:])!.write(to: url)
            }
            return image
        }
        func click(_ x: CGFloat, _ y: CGFloat) {
            hover(CGPoint(x: x, y: y))
            send(.leftMouseDown, x, y, window)
            flush()
            send(.leftMouseUp, x, y, window)
            hover(outside)
        }
        func focus(_ point: CGPoint, _ name: String) throws {
            for _ in 0..<10 {
                window.selectNextKeyView(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
                if let view = window.firstResponder as? NSView, view.convert(view.bounds, to: host).contains(point) {
                    try capture(name + "-focus")
                    return
                }
            }
            fatalError("Tab did not reach " + name)
        }
        func space() {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
            }
            flush()
        }
        func checkButton(_ state: String, _ point: CGPoint, enabled: Bool = true) throws {
            // Compare the fill away from the glyph, with the pointer just inside the hit area.
            func fill(_ suffix: String) throws -> CGFloat {
                let image = try capture(state + "-" + suffix)
                let scale = CGFloat(image.pixelsWide) / host.bounds.width
                return image.colorAt(x: Int(point.x * scale), y: Int((point.y - 9) * scale))!
                    .usingColorSpace(.sRGB)!.redComponent
            }
            hover(outside)
            let idle = try fill("idle")
            let edge = CGPoint(x: point.x + 12, y: point.y)
            hover(edge)
            let lit = try fill("hover")
            send(.leftMouseDown, edge.x, edge.y, window)
            flush()
            let pressed = try fill("pressed")
            send(.leftMouseUp, edge.x, edge.y, window)
            hover(outside)
            let diffs = [abs(lit - idle), abs(pressed - lit)]
            precondition(diffs.allSatisfy { enabled ? $0 > 0.02 : $0 < 0.01 },
                         "Trigger \(theme) \(state): \(idle), \(lit), \(pressed)")
        }

        let plus = CGPoint(x: 334, y: 26)
        enter()
        try checkButton("disabled", plus, enabled: false)
        precondition(closed.support.panel == nil)
        graph.openWorkflow(file)
        host.rootView = panel(graph)
        flush()
        enter()
        let empty = host.bounds.height
        precondition((48...56).contains(empty), "Empty panel must fit the title and plus")
        try capture("empty")
        try checkButton("plus", plus)
        precondition(graph.support.panel == .compose(.triggerCreator))
        graph.support.panel = nil
        // The create action dismisses the host. Reopen to review the proposed rule.
        window.orderBack(nil)
        flush()
        enter()
        hover(outside)
        let rule = WireTrigger(id: UUID(), name: "Дизайн-ревью визуальных изменений", event: .handoff,
                               assignment: "Проверь, как изменения интерфейса выглядят в светлой и тёмной темах. Сообщи о замечаниях и приложи снимки экрана.")
        let second = WireTrigger(id: UUID(), name: "Проверка фактов", event: .answer,
                                 assignment: "Проверь источники и отметь спорные утверждения в ответе.")
        graph.triggers.proposals = [rule]
        flush()
        let single = host.bounds.height
        precondition(single > empty && single < empty + 50)
        click(65, 64)
        try capture("proposal")
        click(65, host.bounds.maxY - 26)
        precondition(graph.triggers.proposals.isEmpty && graph.triggers.library == [rule], "Add to library")
        click(26, 26)
        precondition(host.bounds.height == single)
        graph.triggers.library.append(second)
        flush()
        let list = host.bounds.height
        precondition(list > single && list < single + 40, "Only the names belong in the list")
        try capture("list")
        try focus(plus, "plus")
        try focus(CGPoint(x: 55, y: 96), "row")
        space()
        let answer = host.bounds.height
        precondition(answer > list && graph.triggers.library == [rule, second])
        try capture("answer")
        try checkButton("back", CGPoint(x: 26, y: 26))
        precondition(host.bounds.height == list)
        // The name ends well before the right edge. The whole row responds.
        try checkButton("row", CGPoint(x: 332, y: 63))
        let detail = host.bounds.height
        precondition(detail > answer && graph.triggers.library == [rule, second])
        try capture("detail")
        try focus(CGPoint(x: 334, y: 26), "remove")
        try checkButton("timing", CGPoint(x: 75, y: detail - 26))
        precondition(graph.triggers.library[0].beforeHandoff, "Before Handoff")
        try capture("before-handoff")
        let restored = TaskDesk()
        restored.openWorkflow(file)
        precondition(restored.triggers.library == graph.triggers.library)
        try focus(CGPoint(x: 180, y: detail - 26), "after")
        space()
        precondition(graph.triggers.library[0].timing == .after, "After Handoff")
        let review = NodeTemplate.review.make(graph, member: nil)
        graph.saveNode(review)
        let tasks = TaskDesk.tasksPortID
        precondition(graph.setWire(from: tasks, to: review.id, both: false))
        precondition(graph.attachTrigger(rule.id, wire: graph.wires[0], from: tasks))
        flush()
        try capture("bound")
        click(334, 26)
        precondition(graph.triggers.bindings.count == 1 && graph.triggers.library.count == 2)
        click(64, host.bounds.maxY - 26)
        precondition(graph.triggers.bindings.first?.enabled == false, "Disable")
        click(130, host.bounds.maxY - 26)
        precondition(graph.triggers.bindings.isEmpty && graph.triggers.library.count == 2, "Detach")
        // The trigger library now requires a destructive confirmation. Only
        // activate the button on the test host’s own attached sheet.
        func confirmDeletion() {
            func deleteButton(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == "Delete" { return button }
                return view.subviews.lazy.compactMap(deleteButton).first
            }
            guard let alert = window.attachedSheet?.contentView, let button = deleteButton(alert) else {
                fatalError("Missing Delete confirmation on trigger test window")
            }
            button.performClick(nil)
            flush()
            flush()
        }
        try checkButton("remove", CGPoint(x: 334, y: 26))
        precondition(graph.triggers.library.count == 2)
        confirmDeletion()
        let reopened = TaskDesk()
        reopened.openWorkflow(file)
        precondition(graph.triggers.library == [second] && reopened.triggers.library == [second])
        try capture("removed")
        precondition(host.bounds.height == single)
        click(70, 63)
        precondition(host.bounds.height == answer)
        click(334, 26)
        precondition(graph.triggers.library == [second])
        confirmDeletion()
        precondition(graph.triggers.library.isEmpty && host.bounds.height == empty)
        graph.triggers.library = (1...24).map {
            WireTrigger(id: UUID(), name: "Trigger \($0)", event: .answer, assignment: "Check facts.")
        }
        flush()
        precondition(host.bounds.height <= 430 && host.bounds.height > list)
        func scroller(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scroller).first
        }
        let scroll = scroller(host)!
        let bottom = scroll.documentView!.bounds.height - scroll.contentView.bounds.height
        precondition(bottom > 0)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        flush()
        try capture("long")
        click(65, host.bounds.maxY - 26)
        precondition(host.bounds.height > list && host.bounds.height < detail)
        try capture("last-detail")
        click(26, 26)
        try capture("long-back")
        precondition(abs((scroller(host)?.contentView.bounds.minY ?? 0) - bottom) < 2,
                     "Back should return to the last trigger")
        print("Trigger heights: empty \(empty), single \(single), list \(list), Handoff \(detail), answer \(answer), long list \(host.bounds.height)")
        print("Trigger panel passed (\(theme)): disabled, create, confirm, Tab, Space, timing, bound rule, disable, detach, removal, persistence, hover and press")
    }

    /// Synthetic events go to an offscreen host. Never make the window frontmost,
    /// post global key events or change the user's keyboard navigation settings.
    @MainActor static func probeUnlink(in folder: URL, appearance: NSAppearance.Name, prefs: UserDefaults, quiet: Harnesses,
                                      send: (NSEvent.EventType, CGFloat, CGFloat, NSWindow) -> Void,
                                      keyboard: (NSEvent, NSWindow) -> Void) throws {
        let graph = TaskDesk()
        graph.openWorkflow(folder.appendingPathComponent("workflow.json"))
        var lead = NodeTemplate.orchestrator.make(graph, member: nil)
        var peer = NodeTemplate.explorer.make(graph, member: nil)
        lead.mark = 15
        peer.mark = 5
        graph.nodes = [lead, peer]
        precondition(graph.setWire(from: lead.id, to: peer.id, both: false, fromSide: .right, toSide: .left))
        let wire = graph.wires[0]
        let frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        let a = CGRect(x: 0, y: 0, width: 60, height: 40)
        let board = NodeWiresView(desk: graph, harnesses: quiet,
            frames: [.node(lead.id): a, .node(peer.id): a.offsetBy(dx: 260, dy: 0)],
            obstacles: [], tasks: .zero, camera: CanvasCamera(pan: .zero, zoom: 1),
            size: frame.size, selection: .constant(.edit(wire.id)), pan: { _ in })
        let host = NSHostingView(rootView: board.defaultAppStorage(prefs))
        let window = ProbeWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func flush(_ delay: TimeInterval = 0.08) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ point: CGPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                send(type, point.x, point.y, window)
                flush(0.035)
            }
        }
        func key(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: text, charactersIgnoringModifiers: text,
                    isARepeat: false, keyCode: code)!
                keyboard(event, window)
            }
            flush()
        }
        flush(0.35)
        let panel = WireGeometry.editor(at: CGPoint(x: 160, y: 20), in: frame.size)
        let unlink = CGPoint(x: panel.maxX - 23, y: panel.midY)
        let trigger = CGPoint(x: unlink.x - 32, y: panel.midY)
        let theme = appearance == .aqua ? "light" : "dark"
        let start = ProcessInfo.processInfo.systemUptime
        let save = BoardTests.setting("whycode_link_png") == "1"
        var restingFill: CGFloat?
        func capture(_ state: String, hint: CGPoint? = nil, checkHover: Bool = false, in source: NSView? = nil) throws {
            let view = source ?? host
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            if save {
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                print("Wire frame \(theme) \(ms) \(state)")
                let url = URL(fileURLWithPath: ".build/unlink-\(theme)-\(state).png")
                try image.representation(using: .png, properties: [:])!.write(to: url)
            }
            guard source == nil else { return }
            func pixel(_ x: CGFloat, _ y: CGFloat) -> NSColor {
                let column = Int(x * CGFloat(image.pixelsWide) / host.bounds.width)
                let row = Int(y * CGFloat(image.pixelsHigh) / host.bounds.height)
                return image.colorAt(x: column, y: row)!
            }
            func visible(_ x: CGFloat, _ y: CGFloat) -> Bool {
                pixel(x, y).alphaComponent > 0.5
            }
            // The two labels have distinct outer ends on the transparent board.
            let y = panel.maxY + 19
            precondition(visible(trigger.x - 62, y) == (hint == trigger) &&
                         visible(unlink.x, y) == (hint == unlink), "Unexpected link hint in \(theme) \(state)")
            if checkHover {
                // Sample the flat part of each button above its glyph, in the same frame as the hint.
                for button in [trigger, unlink] {
                    let fill = pixel(button.x, button.y - 10).usingColorSpace(.sRGB)!.redComponent
                    if restingFill == nil { restingFill = fill }
                    let contrast = appearance == .aqua ? restingFill! - fill : fill - restingFill!
                    precondition(hint == button ? contrast > 0.025 : abs(contrast) < 0.01,
                                 "Wrong highlight in \(theme) \(state) at \(button.x), contrast \(contrast)")
                }
            }
            let shown = !graph.wires.isEmpty
            precondition(visible(panel.midX, panel.minY + 1) == shown && visible(panel.midX, panel.maxY - 1) == shown &&
                         visible(panel.minX + 1, panel.midY) == shown && visible(panel.maxX - 1, panel.midY) == shown,
                         "Panel moved in \(state)")
        }
        let entry = ProbeEntry()
        entry.area = host.trackingAreas.first { $0.owner === host && $0.options.contains(.mouseMoved) }
        host.mouseEntered(with: entry)
        func hover(_ point: CGPoint, delay: TimeInterval = 0.15) {
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            host.mouseMoved(with: event)
            flush(delay)
        }
        func checkTriggerPanel(_ state: String) throws {
            flush(0.16)
            let visible = window.childWindows?.filter(\.isVisible) ?? []
            guard visible.count == 1, let popover = visible.first, let content = popover.contentView else {
                fatalError("Expected one link triggers popover")
            }
            try capture(state + "-open")
            try capture(state + "-panel", in: content)
            click(trigger)
            flush(0.16)
            precondition(!popover.isVisible, "Trigger did not close")
            precondition(graph.wires == [wire])
            try capture(state + "-closed", hint: trigger)
        }
        try capture("before", checkHover: true)
        // Cross each 28 pt target one point inside both edges, including the 4 pt gap on the way back.
        let sweep: [CGFloat] = [-13, 0, 13, 19, 32, 45, 47, 45, 32, 19, 16, 13, 0, -13, -15]
        for (index, dx) in sweep.enumerated() {
            let point = CGPoint(x: trigger.x + dx, y: trigger.y)
            hover(point, delay: 0.02)
            let hint = [trigger, unlink].first { abs($0.x - point.x) < 14 }
            try capture("sweep-\(index)", hint: hint, checkHover: true)
            precondition(graph.wires == [wire] && window.childWindows?.contains(where: \.isVisible) != true)
        }
        hover(CGPoint(x: trigger.x, y: trigger.y - 13))
        try capture("trigger-hover", hint: trigger, checkHover: true)
        hover(CGPoint(x: unlink.x, y: unlink.y + 13))
        try capture("unlink-hover", hint: unlink, checkHover: true)
        hover(.zero)
        try capture("exit", checkHover: true)
        // The number of stops before the editor depends on the system keyboard preferences.
        func focused(_ point: CGPoint) -> Bool {
            guard let view = window.firstResponder as? NSView else { return false }
            let rect = view.convert(view.bounds, to: host)
            return abs(rect.midX - point.x) < 12 && abs(rect.midY - point.y) < 12
        }
        for _ in 0..<20 {
            window.selectNextKeyView(nil)
            flush()
            if focused(trigger) { break }
        }
        precondition(focused(trigger), "Tab should reach the trigger")
        try capture("trigger-focus", hint: trigger)
        window.selectNextKeyView(nil)
        flush()
        precondition(focused(unlink), "Tab should go directly to unlink")
        try capture("tab", hint: unlink)
        window.selectPreviousKeyView(nil)
        flush()
        precondition(focused(trigger), "Shift-Tab should return to the trigger")
        try capture("back", hint: trigger)
        hover(unlink)
        try capture("mixed", hint: unlink)
        hover(.zero)
        try capture("restored", hint: trigger)
        key(" ", code: 49)
        try checkTriggerPanel("space")
        precondition(focused(trigger), "Lost focus after closing triggers")
        window.selectNextKeyView(nil)
        flush()
        precondition(focused(unlink))
        try capture("focus", hint: unlink)
        key(" ", code: 49)
        try capture("after")
        precondition(graph.wires.isEmpty, "Tab traversal then Space should disconnect")
        // Focus returns to the indigo port. Sample the outer 2 pt of its 26 pt target.
        let rim = CGRect(x: a.maxX + 11, y: a.midY - 1, width: 2, height: 2)
        let image = host.bitmapImageRepForCachingDisplay(in: rim)!
        host.cacheDisplay(in: rim, to: image)
        let tint = image.colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!
        precondition(tint.alphaComponent > 0 && tint.blueComponent > tint.redComponent + 0.2,
                     "Port focus should use the port tint without a neutral outline")
        precondition(graph.setWire(from: lead.id, to: peer.id, both: false, fromSide: .right, toSide: .left))
        graph.nodes[1].results[lead.id] = .init(id: UUID(), revision: 1, status: .running)
        flush(0.25)
        precondition(!graph.canRemoveWire(wire))
        func unlinkPixels() -> Data {
            let rect = CGRect(x: unlink.x - 14, y: unlink.y - 14, width: 28, height: 28)
            let bitmap = host.bitmapImageRepForCachingDisplay(in: rect)!
            host.cacheDisplay(in: rect, to: bitmap)
            return bitmap.representation(using: .png, properties: [:])!
        }
        let idle = unlinkPixels()
        try capture("disabled-idle")
        hover(unlink)
        precondition(unlinkPixels() == idle, "Disabled unlink lit up on hover")
        try capture("disabled-hover")
        send(.leftMouseDown, unlink.x, unlink.y, window)
        flush()
        precondition(unlinkPixels() == idle, "Disabled unlink reacted to press")
        try capture("disabled-pressed")
        send(.leftMouseUp, unlink.x, unlink.y, window)
        flush()
        precondition(graph.wires == [wire])
        try capture("disabled")
        graph.nodes[1].results[lead.id] = nil
        flush()
        for (point, name) in [(trigger, "trigger"), (unlink, "unlink")] {
            hover(point)
            send(.leftMouseDown, point.x, point.y, window)
            flush()
            try capture(name + "-pressed", hint: point)
            send(.leftMouseUp, point.x, point.y, window)
            flush()
            if point == trigger {
                try checkTriggerPanel("click")
                click(trigger)
                try checkTriggerPanel("repeat")
                hover(.zero)
                try capture("repeat-exit", hint: trigger)
                key("\t", code: 48)
                try capture("repeat-tab", hint: unlink)
                key("\t", code: 48, modifiers: .shift)
                try capture("repeat-back", hint: trigger)
                key("\t", code: 48)
                try capture("repeat-forward", hint: unlink)
                key("\t", code: 48)
                try capture("leave")
                guard let next = window.firstResponder as? NSView,
                      !next.convert(next.bounds, to: host).intersects(panel) else {
                    fatalError("Last Tab should move focus outside the editor")
                }
                precondition(graph.wires == [wire] && window.childWindows?.contains(where: \.isVisible) != true,
                             "Tab should never activate either button")
            }
        }
        precondition(graph.wires.isEmpty)
        try capture("removed")
        print("Wire actions passed (\(theme)): rapid hover, focus, Tab, Space, click, disabled unlink and port tint")
    }

    /// Real launch paths with a suspended local fake. No project, model or account access.
    @MainActor static func probeSenders() throws {
        let suite = "whycode.Senders." + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let file = folder.appendingPathComponent("workflow.json")
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = HarnessModel(id: "dummy", name: "Test model")
        let other = HarnessModel(id: "other", name: "Second model")
        let infos = HarnessKind.allCases.map { HarnessInfo(kind: $0, path: "/fake", models: [model, other]) }
        store.set(try JSONEncoder().encode(infos), forKey: "harnesses.v3")
        let h = Harnesses(store: store)
        let member = SupportMember(.codex, model)
        let board = TaskDesk()
        board.openWorkflow(file)
        board.runs.folder = folder
        func worker(_ id: String, _ mark: Int) -> BoardTask {
            BoardTask(id: id, title: id, activity: "", agent: "", phase: .reviewing, mark: mark,
                      chat: [.init(request: "Test", answer: "Ready")])
        }
        let red = worker("Trigger icon", 32), blue = worker("Link editor", 4)
        board.tasks = [red, blue]
        var review = NodeTemplate.review.make(board, member: member)
        review.name = "Design Review"
        review.mark = 22
        board.saveNode(review)
        let group = TaskDesk.tasksPortID
        let card = CGRect(origin: .init(x: 532, y: 180), size: review.cardSize)
        func rows(_ zoom: CGFloat = 1) -> [SenderRow] {
            SenderRow.layout(board, frames: [.node(review.id): card], walls: [card], zoom: zoom)
        }
        var replies = [SupportBook.Completion]()
        board.support.runMember = { _, _, done in replies.append(done); return {} }
        func flush(_ delay: TimeInterval = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
        func run(_ task: BoardTask, port: String) -> UUID {
            board.runNode(review.id, task: task.id, harnesses: h)
            let id = board.nodes[0].results[task.id]!.id
            let work = board.activeWork().first { $0.id == id }!
            precondition(work.target == review.id && work.sender.id == task.id && work.sender.mark == task.shownMark)
            precondition(board.traffic.trips.last?.route == .workflow(review.id, port))
            precondition(board.traffic.trips.last?.senderID == task.id)
            flush()
            return id
        }
        precondition(board.setWire(from: red.id, to: review.id, both: false))
        precondition(rows().isEmpty)
        let quick = run(red, port: red.id)
        let direct = rows()[0]
        let arrival = direct.items[0].arrival
        precondition(direct.visible(on: board, at: arrival - 0.1, reduced: false).isEmpty)
        precondition(direct.visible(on: board, at: arrival - 0.1, reduced: true).first?.mark == red.mark)
        precondition(direct.visible(on: board, at: arrival + 3600, reduced: false).first?.mark == red.mark)
        replies.last!(.success("APPROVED"))
        flush()
        precondition(rows().isEmpty && board.traffic.trips.first { $0.id == quick }?.replied != nil)
        board.removeWire(board.wires[0])
        precondition(board.setWire(from: group, to: review.id, both: false))
        let first = run(red, port: group)
        let second = run(blue, port: group)
        precondition(!board.canRemoveWire(board.wires[0]))
        flush(BoardLink.travel + 0.05)
        for zoom: CGFloat in [0.25, 0.5, 1, 1.5] {
            let row = rows(zoom)[0]
            precondition(row.items.map(\.sender.id) == [red.id, blue.id])
            precondition(row.frame.maxY < card.minY && row.frame.height * zoom >= 10)
            precondition(!row.slot(red.id)!.intersects(row.slot(blue.id)!))
        }
        precondition(board.setAgentMark(11, for: red.id))
        precondition(board.activeCallers(for: review).map(\.mark) == [11, blue.mark])
        precondition(board.setAgentMark(red.mark, for: red.id))
        try board.live.transfer(board)
        let next = TaskDesk()
        next.openWorkflow(file)
        next.live.sync(next)
        precondition(next.activeCallers(for: review).map(\.id) == [red.id, blue.id])
        board.stopNode(first)
        _ = try board.live.publish(board)
        next.live.sync(next)
        precondition(next.activeCallers(for: review).map(\.id) == [blue.id])
        next.live.disconnect()
        board.live.rollback(board)
        precondition(rows()[0].items.map(\.id) == [second])
        replies.last!(.failure(.timeout))
        flush()
        precondition(rows().isEmpty && board.nodes[0].results[red.id]?.status == .stopped)
        precondition(board.nodes[0].results[blue.id]?.text.localizedCaseInsensitiveContains("timed out") == true)
        precondition(!board.traffic.trips.contains { $0.id == first || $0.id == second })
        let failure = run(red, port: group)
        replies.last!(.failure(.unavailable))
        flush()
        precondition(rows().isEmpty && board.nodes[0].results[red.id]?.status == .failed)
        precondition(!board.traffic.trips.contains { $0.id == failure })
        for (kind, team) in [(NodeTemplate.report, false), (.explorer, false), (.custom, true),
                             (.triggerCreator, false), (.custom, false)] {
            var node = kind.make(board, member: member)
            node.tools = []
            if kind == .custom { node.policy?.link = .reply }
            if team { node.colleague = SupportMember(.antigravity, other) }
            board.saveNode(node)
            precondition(board.setWire(from: group, to: node.id, both: false))
            if kind == .report {
                board.runNode(node.id, task: red.id, harnesses: h)
                precondition(board.activeCallers(for: node).map(\.id) == [red.id])
                board.stopNode(board.activeWork().first!.id!)
                continue
            }
            if kind == .explorer {
                board.tasks = (1...100).map { worker("Task \($0)", $0) }
            }
            for task in board.tasks {
                let stop = board.routeWorker(task.id, request: node.id + " Test", harnesses: h) { _ in }
                let sender = board.activeCallers(for: node)
                precondition(sender.count == 1 && sender[0].id == task.id && sender[0].mark == task.shownMark)
                stop?()
                precondition(board.activeWork().isEmpty)
            }
            board.tasks = [red, blue]
        }
        let x = UUID(), y = UUID()
        for request in [x, y] { board.beginRequest(request, from: red.id, to: review.id) }
        precondition(rows()[0].items.count == 1)
        board.traffic.reply(x)
        precondition(rows()[0].items.count == 1)
        board.traffic.cancel(y)
        precondition(rows().isEmpty)
        board.tasks = (1...6).map { worker("Task \($0)", $0) }
        for task in board.tasks { board.beginRequest(UUID(), from: task.id, to: review.id) }
        let overflow = rows(0.25)[0]
        precondition(overflow.items.count == 6 && overflow.slot("Task 4") == overflow.slot("Task 6"))
        precondition(overflow.slot("Task 3")!.maxX < overflow.slot("Task 4")!.minX)
        let build = ExplorerCaller(id: "archived", name: "Archived", mark: red.mark)
        let service = SenderRow.layout(board, frames: [.node(TaskDesk.buildID): card], walls: [card],
                                       zoom: 1, buildCaller: build)
        precondition(service.count == 1 && service[0].visible(on: board, at: 0, reduced: false) == [build])
        print("Senders passed: direct, group, parallel checks, update, completion, stop, timeout, failure, 100 Explorer calls, Consilium, Trigger Creator, Report and custom")
    }
}
