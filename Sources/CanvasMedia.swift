import AVKit
import ImageIO
import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A locator is separate from the filename. A bad locator must never silently show
/// another page or play a clip from the beginning.
struct DiscussionMedia {
    enum Kind { case image, video, pdf, document }
    let path: String
    let kind: Kind
    private(set) var assetID: UUID?
    private(set) var seconds: Double?
    private(set) var page: Int?
    private(set) var rect: CGRect?
    var name: String { (path as NSString).lastPathComponent }
    var footerHeight: CGFloat { kind == .document ? 54 : 238 }
    private static let attachedImages: [String: UTType] = [
        "gif": .gif, "webp": .webP, "heic": .heic, "tiff": .tiff, "tif": .tiff
    ]

    fileprivate var symbol: String {
        switch kind {
        case .image: "photo"
        case .video: "film"
        case .pdf: "doc.richtext"
        case .document: "doc.text"
        }
    }

    static func assetName(_ url: URL) -> String {
        String(url.lastPathComponent.map { c -> Character in
            c.isLetter || c.isNumber || "-_.".contains(c) ? c : "_"
        })
    }

    init?(_ reference: String) {
        guard reference.utf8.count <= 512, !reference.contains(":"),
              reference.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let parts = reference.components(separatedBy: "#")
        guard parts.count <= 2, Consilium.Snapshot.safe(parts[0]) else { return nil }
        path = parts[0]
        if path.hasPrefix("@asset/") {
            let components = path.components(separatedBy: "/")
            guard components.count == 3, let id = UUID(uuidString: components[1]) else { return nil }
            assetID = id
        }
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg": kind = .image
        case "mov", "mp4", "m4v": kind = .video
        case "pdf": kind = .pdf
        default: kind = assetID != nil && Self.attachedImages[ext] != nil ? .image : .document
        }
        guard parts.count == 2 else { return }
        let marker = parts[1].components(separatedBy: "=")
        guard marker.count == 2 else { return nil }
        let value = marker[1]
        switch (kind, marker[0]) {
        case (.video, "t"):
            guard let t = Double(value), t.isFinite, t >= 0, t < Double(Int32.max) else { return nil }
            seconds = t
        case (.pdf, "page"):
            guard let number = Int(value), number > 0 else { return nil }
            page = number
        case (.image, "rect"):
            let fields = value.components(separatedBy: ",")
            let v = fields.compactMap { Double($0) }
            guard fields.count == 4, v.count == 4, v.allSatisfy({ (0...1).contains($0) }),
                  v[2] > 0, v[3] > 0, v[0] + v[2] <= 1, v[1] + v[3] <= 1 else { return nil }
            rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
        default: return nil
        }
    }

    fileprivate var marker: String? {
        if let page { return "p. \(page)" }
        if let seconds {
            let milliseconds = Int((seconds * 1000).rounded())
            let whole = milliseconds / 1000
            let fraction = milliseconds % 1000
            let time = String(format: "%d:%02d", whole / 60, whole % 60)
            return fraction == 0 ? time : time + String(format: ".%03d", fraction)
        }
        return nil
    }

    fileprivate var start: CMTime { CMTime(seconds: seconds ?? 0, preferredTimescale: 600) }

    fileprivate func movie(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
    }

    fileprivate func image(_ url: URL, pixels: Int) async -> CGImage? {
        guard assetID != nil, let expected = Self.attachedImages[url.pathExtension.lowercased()] else {
            return await ChatFiles.thumbnail(url, pixels: pixels)
        }
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source), type as String == expected.identifier else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: pixels,
                                       kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func thumbnail(_ url: URL) async -> CGImage? {
        let size = CGSize(width: 720, height: 360)
        switch kind {
        case .image: return await image(url, pixels: 720)
        case .pdf:
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, (page ?? 1) <= pdf.pageCount,
                  let target = pdf.page(at: (page ?? 1) - 1) else { return nil }
            return target.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        case .video:
            let asset = movie(url)
            guard let duration = try? await asset.load(.duration), duration.isNumeric, start < duration else { return nil }
            let frames = AVAssetImageGenerator(asset: asset)
            frames.maximumSize = size
            frames.appliesPreferredTrackTransform = true
            frames.requestedTimeToleranceBefore = .zero
            frames.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
            return try? await frames.image(at: start).image
        case .document: return nil
        }
    }
}

/// A project source or an explicitly supplied attachment from this conversation.
/// The model never gets to supply the attachment URL or interpolate into it.
struct DiscussionSource: View {
    let path: String
    let project: URL?
    var assets: [UUID: URL] = [:]
    var caption: String? = nil
    @State private var preview: URL?
    @State private var detail: URL?
    @State private var thumbnail: CGImage?
    @State private var missing = false

    static func resolve(_ reference: String, in project: URL?, assets: [UUID: URL] = [:]) -> URL? {
        guard let media = DiscussionMedia(reference) else { return nil }
        let base: URL
        let relative: String
        if let id = media.assetID {
            guard let file = assets[id], file.isFileURL, (file.host ?? "").isEmpty,
                  DiscussionMedia.assetName(file) == media.name else { return nil }
            base = file.deletingLastPathComponent()
            relative = file.lastPathComponent
        } else {
            guard let project, project.isFileURL, (project.host ?? "").isEmpty else { return nil }
            base = project
            relative = media.path
        }
        // Allow macOS aliases in the user-selected root (e.g. /tmp), never
        // symlinks in model-supplied path components below that root.
        guard !relative.contains("\0"), !relative.hasPrefix("/") else { return nil }
        let directory = Darwin.open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        let fd = openat(directory, relative, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return nil }
        return base.appendingPathComponent(relative)
    }

    private func open(_ media: DiscussionMedia) {
        guard let url = Self.resolve(path, in: project, assets: assets) else { missing = true; return }
        if media.kind == .document { preview = url } else { detail = url }
    }

    var body: some View {
        if let url = DiscussionMedia.webURL(path) {
            DiscussionLink(url: url, caption: caption)
        } else if let media = DiscussionMedia(path) {
            let name = media.assetID.flatMap { assets[$0]?.lastPathComponent } ?? media.name
            Button { open(media) } label: {
                VStack(spacing: 4) {
                    if media.kind != .document && !missing {
                        ZStack {
                            if let thumbnail {
                                MarkedImage(image: thumbnail, rect: media.rect)
                                    .clipShape(.rect(cornerRadius: 7))
                                if media.kind == .video {
                                    Image(systemName: "play.fill").font(.title3).foregroundStyle(.white)
                                        .frame(width: 38, height: 38).background(.black.opacity(0.65), in: Circle())
                                }
                            } else { ProgressView().controlSize(.small) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    DiscussionPinLabel(icon: media.symbol, caption: missing ? "File unavailable" : caption,
                                       destination: name, marker: media.marker, unavailable: missing)
                }
                .frame(maxWidth: .infinity, maxHeight: media.footerHeight - 8)
            }
            .controlStyle(ChoiceStyle())
            .disabled(missing || (media.kind != .document && thumbnail == nil))
            .help(media.assetID == nil ? path : name)
            .accessibilityHint("Open preview")
            .quickLookPreview($preview)
            .sheet(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
                if let detail { MediaDetail(media: media, url: detail) }
            }
            .task(id: media.assetID.flatMap { assets[$0] } ?? project) {
                thumbnail = nil
                missing = false
                guard let url = Self.resolve(path, in: project, assets: assets) else { missing = true; return }
                if media.kind != .document {
                    let result = await media.thumbnail(url)
                    guard !Task.isCancelled else { return }
                    thumbnail = result
                    missing = result == nil
                }
            }
        } else {
            Label("File unavailable", systemImage: "doc.badge.ellipsis").foregroundStyle(.secondary)
        }
    }
}

/// The overlay lives inside the aspect-fitted image so coordinates stay correct
/// in portrait screenshots, in the enlarged view, and at every canvas zoom.
private struct MarkedImage: View {
    let image: CGImage
    let rect: CGRect?

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                if let rect {
                    GeometryReader { proxy in
                        let size = proxy.size
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(.blue, lineWidth: 2)
                            .background(.blue.opacity(0.10), in: .rect(cornerRadius: 4))
                            .overlay { RoundedRectangle(cornerRadius: 4).stroke(.white, lineWidth: 1) }
                            .frame(width: size.width * rect.width, height: size.height * rect.height)
                            .position(x: size.width * rect.midX, y: size.height * rect.midY)
                    }
                }
            }
    }
}

private struct MediaDetail: View {
    let media: DiscussionMedia
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var document: PDFDocument?
    @State private var image: CGImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1

    private func load() async {
        switch media.kind {
        case .image:
            image = await media.image(url, pixels: 3840)
            failed = image == nil
        case .video:
            let asset = media.movie(url)
            guard let duration = try? await asset.load(.duration), media.start < duration,
                  (try? await asset.load(.isPlayable)) == true else { failed = true; return }
            let movie = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            guard await movie.seek(to: media.start, toleranceBefore: .zero, toleranceAfter: .zero)
            else { failed = true; return }
            guard !Task.isCancelled else { return }
            player = movie
            movie.play()
        case .pdf:
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, (media.page ?? 1) <= pdf.pageCount,
                  pdf.page(at: (media.page ?? 1) - 1) != nil else { failed = true; return }
            document = pdf
        case .document: break
        }
    }

    private func button(_ icon: String, _ description: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 30, height: 30)
        }
        .controlStyle(ChoiceStyle()).help(description).accessibilityLabel(description)
    }

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1100, height: 800)
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(verbatim: media.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                if let marker = media.marker { Text(verbatim: marker).foregroundStyle(.secondary) }
                Spacer()
                if image != nil {
                    button("minus.magnifyingglass", "Zoom out") { zoom /= 2 }.disabled(zoom == 1)
                    button("plus.magnifyingglass", "Zoom in") { zoom *= 2 }.disabled(zoom >= 4)
                }
                button("xmark", "Close preview") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Group {
                if failed { Label("Preview unavailable", systemImage: "doc.badge.ellipsis") }
                else if let player { VideoPlayer(player: player) }
                else if let document { DocumentReader(document: document, page: media.page ?? 1) }
                else if let image {
                    GeometryReader { proxy in
                        ScrollView([.horizontal, .vertical]) {
                            MarkedImage(image: image, rect: media.rect)
                                .frame(width: proxy.size.width * zoom, height: proxy.size.height * zoom)
                        }.defaultScrollAnchor(.center)
                    }
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .frame(width: min(1040, screen.width * 0.84), height: min(820, screen.height * 0.82))
        .task { await load() }
        .onDisappear { player?.pause() }
    }
}
