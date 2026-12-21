import AVFoundation
import ImageIO
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Files in a chat: how they get in, and what kind they are.
enum ChatFiles {
    /// The most files one message carries.
    static let limit = 12

    static func readable(_ files: [URL]) -> Bool {
        files.allSatisfy { $0.isFileURL && FileManager.default.isReadableFile(atPath: $0.path) &&
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    /// What a paste would attach: copied files, or a copied picture (a screenshot) saved as a file.
    /// Copied text is not an attachment; it goes into the field as usual.
    static func pasted(from board: NSPasteboard, into folder: URL = pasteFolder) -> [URL] {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return files }
        guard board.string(forType: .string) == nil,
              let data = board.data(forType: .png) ?? board.data(forType: .tiff),
              let file = savePicture(data, into: folder) else { return [] }
        return [file]
    }

    static func savePicture(_ data: Data, into folder: URL = pasteFolder) -> URL? {
        guard let picture = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        let file = folder.appendingPathComponent("Pasted \(UUID().uuidString.prefix(8)).png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try picture.write(to: file)
            return file
        } catch {
            return nil
        }
    }

    static var pasteFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("whycode pasted", isDirectory: true) }

    enum Kind: Equatable { case sound, video, other }

    /// What a click on the file does: a sound plays right on its tile, a video opens in the
    /// player, anything else opens the system preview.
    static func kind(_ file: URL) -> Kind {
        guard let type = UTType(filenameExtension: file.pathExtension) else { return .other }
        return type.conforms(to: .audio) ? .sound : type.conforms(to: .movie) ? .video : .other
    }

    struct Screenshot: Identifiable {
        let id: URL
    }

    static func isScreenshot(_ file: URL) -> Bool {
        ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased())
    }

    // Quick Look can return a generic document icon even for a readable screenshot.
    static func thumbnail(_ file: URL, pixels: Int) async -> CGImage? {
        guard isScreenshot(file),
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let type = CGImageSourceGetType(source), ["public.png", "public.jpeg"].contains(type as String) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: pixels,
                                       kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The files an image line of an answer points at: `![](path)`, a file link or a plain path,
    /// relative to the project's folder. Web pictures are not loaded.
    static func file(_ target: String, in folder: URL?) -> URL? {
        let target = target.trimmingCharacters(in: .whitespaces)
        if target.isEmpty || target.hasPrefix("http://") || target.hasPrefix("https://") { return nil }
        if target.hasPrefix("file://") { return URL(string: target).flatMap { $0.isFileURL ? $0 : nil } }
        let path = target.removingPercentEncoding ?? target
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.hasPrefix("~/") { return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(path.dropFirst(2))) }
        return folder?.appendingPathComponent(path)
    }
}

/// Files shown as previews only. Handoff can open screenshots in its own sheet.
struct FileStrip: View {
    let files: [URL]
    let ink: CardInk
    var height: CGFloat = 84
    var showNames = false
    var screenshot: Binding<ChatFiles.Screenshot?>?
    var keyboardRemoval = false
    /// Set where a file can still be taken off: the draft.
    var remove: ((URL) -> Void)?
    @State private var previewed: URL?
    @State private var sound = ChatSound.shared

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(files, id: \.self) { file in
                    FileTile(file: file, ink: ink, height: height, showName: showNames, sound: sound,
                             screenshot: screenshot != nil && ChatFiles.isScreenshot(file),
                             keyboardRemoval: keyboardRemoval,
                             remove: remove.map { remove in { remove(file) } }) {
                        guard FileManager.default.fileExists(atPath: file.path) else { return }
                        switch ChatFiles.kind(file) {
                        case .sound: sound.toggle(file)
                        case .video: NSWorkspace.shared.open(file)
                        case .other:
                            if let screenshot, ChatFiles.isScreenshot(file) {
                                screenshot.wrappedValue = .init(id: file)
                            } else { previewed = file }
                        }
                    }
                }
            }
        }
        .scrollIndicators(.never)
        .quickLookPreview($previewed, in: files.filter { FileManager.default.fileExists(atPath: $0.path) })
    }
}

private struct FileTile: View {
    let file: URL
    let ink: CardInk
    let height: CGFloat
    let showName: Bool
    let sound: ChatSound
    let screenshot: Bool
    let keyboardRemoval: Bool
    let remove: (() -> Void)?
    let open: () -> Void
    @State private var preview: NSImage?
    @State private var hovered = false
    private enum Part { case preview, remove }
    @FocusState private var focus: Part?
    @Environment(\.isEnabled) private var enabled

    private var fileSymbol: String {
        switch ChatFiles.kind(file) {
        case .sound: return sound.playing == file ? "pause.fill" : "play.fill"
        case .video: return "play.rectangle"
        case .other:
            switch file.pathExtension.lowercased() {
            case "csv", "tsv": return "tablecells"
            case "json", "jsonl": return "curlybraces"
            default: return "doc.text"
            }
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let missing = !FileManager.default.fileExists(atPath: file.path)
        let aspect = (preview?.size.width ?? 1) / max(1, preview?.size.height ?? 1)
        let width = screenshot ? height * min(2.2, max(0.7, aspect)) : nil

        let thumbnail =
            Group {
                if let preview {
                    Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: missing ? "questionmark.square.dashed" : "doc")
                        .font(.system(size: height * 0.3))
                        .foregroundStyle(ink.quiet)
                        .frame(width: height)
                }
            }
            .frame(width: width)
            .frame(minWidth: max(height * 0.7, remove == nil ? 0 : 30), maxWidth: height * 2.2, minHeight: height, maxHeight: height)
            .fixedSize()
            .contentShape(shape)
            .background(ink.plate(hovered: enabled && hovered), in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(ink.plateEdge).allowsHitTesting(false) }
            .overlay {
                if ChatFiles.kind(file) != .other {
                    Image(systemName: sound.playing == file ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }
        let button = Button(action: open) {
            if showName {
                HStack(spacing: 7) {
                    Image(systemName: missing ? "questionmark.square.dashed" : fileSymbol)
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(ink.body)
                    Text(verbatim: file.lastPathComponent).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 168, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 12).frame(height: height)
                .background(ink.plate(hovered: enabled && !missing && hovered, active: true), in: shape)
                .contentShape(shape)
            } else { thumbnail }
        }
        Group {
            if showName || keyboardRemoval {
                button.focusable(enabled && (!missing || keyboardRemoval))
                    .onKeyPress(keys: [.space, .return]) { _ in
                        guard enabled, !missing else { return .ignored }
                        open()
                        return .handled
                    }
            } else { button }
        }
        .buttonStyle(ChoiceStyle(ink: showName ? .primary : .gray, radius: 10))
        .focused($focus, equals: .preview)
        .focusFill(enabled && focus == .preview && !(showName && missing), radius: 10)
        .disabled(showName && missing)
        .overlay(alignment: .topTrailing) {
            if let remove, enabled && (hovered || focus != nil) {
                let removeButton = Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(.black.opacity(0.7), in: Circle())
                }
                Group {
                    if keyboardRemoval {
                        removeButton.focusable(enabled).onKeyPress(.space, phases: .down) { key in
                            guard enabled, key.modifiers.isEmpty else { return .ignored }
                            remove()
                            return .handled
                        }
                    } else { removeButton }
                }
                .buttonStyle(ChoiceStyle(ink: .white, radius: 9))
                .focused($focus, equals: .remove)
                .focusFill(enabled && focus == .remove, radius: 9)
                .padding(4)
                .accessibilityLabel("Remove \(file.lastPathComponent)")
                .help("Remove \(file.lastPathComponent)")
            }
        }
        .onHover { hovered = $0 }
        .help(missing ? "\(file.lastPathComponent) is gone" : file.lastPathComponent)
        .accessibilityLabel(missing ? "Missing file \(file.lastPathComponent)" : ChatFiles.kind(file) == .sound ? (sound.playing == file ? "Pause" : "Play") + " \(file.lastPathComponent)" : "Open \(file.lastPathComponent)")
        .task(id: file) {
            guard !showName else { return }
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            if screenshot, let image = await ChatFiles.thumbnail(file, pixels: Int(height * 2.2 * scale)) {
                preview = NSImage(cgImage: image, size: .zero)
                return
            }
            let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: height * 2.2, height: height),
                                                       scale: scale, representationTypes: .all)
            preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }
}

/// The one sound playing from a chat. Starting another stops it; a click on the playing one pauses.
@Observable final class ChatSound: NSObject, AVAudioPlayerDelegate {
    static let shared = ChatSound()
    private(set) var playing: URL?
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ file: URL) {
        if playing == file {
            player?.pause()
            playing = nil
        } else if let player, player.url == file, playing == nil {
            // Paused: go on from where it stopped.
            playing = player.play() ? file : nil
        } else {
            player?.stop()
            player = try? AVAudioPlayer(contentsOf: file)
            player?.delegate = self
            playing = player?.play() == true ? file : nil
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playing = nil
        self.player = nil
    }
}
