import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// A snapshot of the editable note. Opening a preview never writes a file or
/// resolves a path from the agent. Save exports the exact bytes being viewed.
struct DiscussionDocument: Identifiable {
    let id = UUID()
    let name: String
    let source: String
    let data: Data
    let preview: PDFDocument

    @MainActor init?(title: String, text: String) {
        guard let data = Self.pdf(title: title, text: text),
              let preview = PDFDocument(data: data), preview.pageCount > 0 else { return nil }
        name = Self.filename(title: title)
        source = text
        self.data = data
        self.preview = preview
    }

    static func filename(title: String) -> String {
        var stem = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.lowercased().hasSuffix(".pdf") { stem.removeLast(4) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let words = stem.components(separatedBy: allowed.inverted).filter { !$0.isEmpty }
        var name = ""
        for character in words.joined(separator: " ") {
            guard name.utf8.count + character.utf8.count <= 180 else { break }
            name.append(character)
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? "Discussion" : name) + ".pdf"
    }

    @MainActor static func pdf(title: String, text: String) -> Data? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let body = CanvasNote.readingText(text)
        let content = NSMutableAttributedString(attributedString: body)
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !heading.isEmpty {
            if body.string.prefix(while: { !$0.isNewline }) == heading {
                content.deleteCharacters(in: (body.string as NSString).lineRange(for: NSRange(location: 0, length: 0)))
            }
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 16
            content.insert(NSAttributedString(string: heading + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 24, weight: .semibold), .paragraphStyle: style
            ]), at: 0)
        }
        // The editor's dynamic label colors may be white in dark mode.
        content.addAttribute(.foregroundColor, value: NSColor(white: 0.12, alpha: 1),
                             range: NSRange(location: 0, length: content.length))

        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let sink = CGDataConsumer(data: bytes),
              let context = CGContext(consumer: sink, mediaBox: &page, nil) else { return nil }
        let area = page.insetBy(dx: 52, dy: 56)
        let path = CGPath(rect: area, transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(content)
        var start = 0, number = 1
        while start < content.length {
            // Core Text returns UTF-16 offsets, including when a single paragraph
            // crosses multiple pages. Never export a partial document on failure.
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { context.closePDF(); return nil }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            let folio = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.gray
            ]))
            context.textPosition = CGPoint(x: area.maxX - CTLineGetTypographicBounds(folio, nil, nil, nil), y: 28)
            CTLineDraw(folio, context)
            context.endPDFPage()
            start += visible.length
            number += 1
        }
        context.closePDF()
        return bytes as Data
    }
}

struct DiscussionDocumentView: View {
    let title: String
    let text: String
    @State private var document: DiscussionDocument?
    @State private var failed = false

    var body: some View {
        let name = DiscussionDocument.filename(title: title)
        Button {
            document = DiscussionDocument(title: title, text: text)
            failed = document == nil
        } label: {
            Label { Text(verbatim: name).lineLimit(1).truncationMode(.middle) } icon: {
                Image(systemName: "doc.richtext")
            }
        }
        .controlStyle(SupportStyle())
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Preview and save PDF")
        .accessibilityLabel("Preview \(name)")
        .sheet(item: $document) { DocumentSheet(document: $0) }
        .alert("Couldn’t create the PDF", isPresented: $failed) {}
    }
}

private struct DocumentSheet: View {
    let document: DiscussionDocument
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false
    @State private var copied = false

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = document.name
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try document.data.write(to: url, options: .atomic) }
            catch { failed = true }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: document.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(copied ? "Copied" : "Copy Markdown") {
                    copied = MarkdownText.copy(document.source)
                    if !copied { NSSound.beep() }
                }
                .controlStyle(SupportStyle())
                .task(id: copied) {
                    if copied { do { try await Task.sleep(for: .seconds(1.4)); copied = false } catch {} }
                }
                Button("Save PDF…", action: save)
                    .controlStyle(SupportStyle(strong: true)).keyboardShortcut("s")
                Button("Done") { dismiss() }
                    .controlStyle(SupportStyle()).keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            DocumentReader(document: document.preview)
        }
        .frame(minWidth: 450, idealWidth: 680, minHeight: 320, idealHeight: 700)
        .alert("Couldn’t save the PDF", isPresented: $failed) {}
    }
}

struct DocumentReader: NSViewRepresentable {
    let document: PDFDocument
    var page: Int = 1

    // Both exported notes and existing attachments are previews. Keep local
    // selection, scrolling and zoom, but never perform an embedded PDF action.
    final class Coordinator: NSObject, PDFViewDelegate {
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private final class Reader: PDFView {
        var initialPage: PDFPage?

        override func layout() {
            super.layout()
            if let target = initialPage, !bounds.isEmpty {
                initialPage = nil
                go(to: target)
            }
        }

        override func perform(_ action: PDFAction) {}
    }

    func makeNSView(context: Context) -> PDFView {
        let view = Reader()
        view.delegate = context.coordinator
        view.displayMode = .singlePageContinuous
        view.document = document
        view.autoScales = true
        if page > 1, page <= document.pageCount { view.initialPage = document.page(at: page - 1) }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}
