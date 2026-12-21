import SwiftUI

/// Renders a Markdown file the way the task chat shows an agent's answer, as a PNG, and prints
/// the blocks it was split into. For checking by eye how real answers come out:
/// `make markdown-preview FILE=answer.md OUT=answer.png [SURFACE=light]`.
@main
struct MarkdownPreview {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3, let text = try? String(contentsOfFile: args[1], encoding: .utf8) else {
            print("usage: MarkdownPreview <file.md> <out.png> [light]")
            exit(2)
        }
        let ink = CardInk(surface: args.count > 3 && args[3] == "light" ? .light : .dark)
        for (index, block) in MarkdownBlock.parse(text).enumerated() { print(index, block) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        // The chat's own measure: 560 pt wide minus its padding and rail.
        let view = MarkdownText(text: text, ink: ink, runKey: "preview")
            .environment(ShellRuns())
            .frame(width: 490)
            .padding(16)
            .background(ink.surface.ground)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
        print("saved \(args[2]) \(Int(host.bounds.width))x\(Int(host.bounds.height)) pt")
    }
}
