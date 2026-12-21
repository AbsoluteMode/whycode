import AppKit

enum CanvasTool: String, Codable, CaseIterable {
    case select = "Select", text = "Text", pen = "Pen", rectangle = "Rectangle", oval = "Oval", arrow = "Arrow"

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .text: "textformat"
        case .pen: "pencil.tip"
        case .rectangle: "rectangle"
        case .oval: "circle"
        case .arrow: "arrow.up.right"
        }
    }
}

enum CanvasInk: String, CaseIterable, Codable {
    case red, blue, green, black, white

    var color: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 0.94, green: 0.18, blue: 0.22, alpha: 1)
        case .blue: NSColor(srgbRed: 0.13, green: 0.41, blue: 0.99, alpha: 1)
        case .green: NSColor(srgbRed: 0, green: 0.62, blue: 0.32, alpha: 1)
        case .black: .black
        case .white: .white
        }
    }
}

/// Board marks use local points. Image marks use fractions of the fitted picture,
/// with line widths relative to its width, so the exact same paths can be exported.
struct CanvasMark: Identifiable, Codable, Equatable {
    var id = UUID()
    var tool: CanvasTool
    var ink: CanvasInk
    var width: CGFloat
    var points: [CGPoint]

    var text: String?
    struct Anchor: Codable, Equatable {
        var block: UUID
        let point: CGPoint
    }
    // A cross-block arrow belongs to the board. Resolve ends independently on each layout.
    var start, end: Anchor?
    var discussionLink: Bool?
    var linked: Bool { start != nil || end != nil }

    var valid: Bool {
        tool != .select && !points.isEmpty && (tool == .pen || (tool == .text ? points.count == 1 && text?.isEmpty == false : points.count == 2))
            && (!linked || tool == .arrow)
            && width > 0 && width.isFinite && points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
    }

    var extent: CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    func mapped(to frame: CGRect) -> Self {
        var mark = self
        mark.points = points.map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
        mark.width *= frame.width
        return mark
    }

    func relative(to frame: CGRect) -> Self {
        mapped(to: CGRect(x: -frame.minX / frame.width, y: -frame.minY / frame.height,
                          width: 1 / frame.width, height: 1 / frame.height))
    }

    var path: CGPath {
        let path = CGMutablePath()
        guard let a = points.first, let b = points.last else { return path }
        switch tool {
        case .pen:
            path.move(to: a)
            if points.count == 1 { path.addLine(to: CGPoint(x: a.x + width * 0.01, y: a.y)) }
            else {
                for (p, q) in zip(points.dropFirst(), points.dropFirst(2)) {
                    path.addQuadCurve(to: CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2), control: p)
                }
                path.addLine(to: b)
            }
        case .rectangle: path.addRect(extent)
        case .oval: path.addEllipse(in: extent)
        case .arrow:
            path.move(to: a)
            path.addLine(to: b)
            let angle = atan2(b.y-a.y, b.x-a.x)
            let length = min(width * 5, hypot(b.y-a.y, b.x-a.x) * 0.45)
            for theta in [angle - 0.5, angle + 0.5] {
                path.move(to: b)
                path.addLine(to: CGPoint(x: b.x - length*cos(theta), y: b.y - length*sin(theta)))
            }
        case .select, .text: break
        }
        return path
    }

    private var caption: NSAttributedString {
        let font = NSFont.systemFont(ofSize: max(1, width * 5), weight: .semibold)
        return NSAttributedString(string: text ?? "", attributes: [
            .font: font, .foregroundColor: ink == .white ? NSColor.black : NSColor.white
        ])
    }

    var labelFrame: CGRect {
        let size = caption.size()
        return CGRect(x: points[0].x - size.width/2 - width*3, y: points[0].y - size.height/2 - width*1.5,
                      width: size.width + width*6, height: size.height + width*3)
    }

    func hit(_ p: CGPoint, padding: CGFloat) -> Bool {
        if tool == .text { return labelFrame.insetBy(dx: -padding, dy: -padding).contains(p) }
        return path.copy(strokingWithWidth: width + 2 * padding, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p)
    }

    func draw(_ context: CGContext) {
        if tool == .text {
            let frame = labelFrame
            context.setFillColor(ink.color.cgColor)
            context.addPath(CGPath(roundedRect: frame, cornerWidth: width*2, cornerHeight: width*2, transform: nil))
            context.fillPath()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            caption.draw(at: CGPoint(x: frame.minX + width*3, y: frame.minY + width*1.5))
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let stroke = path
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor((ink == .white ? NSColor.black : NSColor.white).withAlphaComponent(0.68).cgColor)
        context.setLineWidth(width * 1.55)
        context.addPath(stroke)
        context.strokePath()
        context.setStrokeColor(ink.color.cgColor)
        context.setLineWidth(width)
        context.addPath(stroke)
        context.strokePath()
    }
}

extension CanvasBlock {
    func pictureFrame(size: CGSize) -> CGRect {
        let slot = CGRect(x: frame.minX, y: frame.minY + 38, width: frame.width, height: frame.height - 38)
        guard size.width > 0, size.height > 0, slot.height > 0 else { return .zero }
        let scale = min(slot.width / size.width, slot.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: slot.midX - w/2, y: slot.midY - h/2, width: w, height: h)
    }

    @MainActor func png(_ image: NSImage) -> Data? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        context.draw(source, in: rect)
        context.translateBy(x: 0, y: rect.height)
        context.scaleBy(x: 1, y: -1)
        for mark in marks ?? [] { mark.mapped(to: rect).draw(context) }
        guard let result = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    }
}


extension CanvasSpace {
    @MainActor func anchorRect(_ block: CanvasBlock, store: CanvasStore) -> CGRect {
        if block.isImage, let image = store.image(block) { return block.pictureFrame(size: image.size) }
        return block.frame
    }

    @MainActor func anchor(at point: CGPoint, store: CanvasStore) -> CanvasMark.Anchor? {
        guard let block = blocks.last(where: { $0.visibleFrame.contains(point) }), !block.collapsed else { return nil }
        let rect = anchorRect(block, store: store)
        guard rect.contains(point) else { return nil }
        return .init(block: block.id, point: CGPoint(x: (point.x - rect.minX)/rect.width,
                                                     y: (point.y - rect.minY)/rect.height))
    }

    @MainActor func resolved(_ item: CanvasMark, store: CanvasStore, expanded: Bool = false) -> CanvasMark? {
        var mark = item
        for (i, ref) in [item.start, item.end].enumerated() {
            guard let ref else { continue }
            guard let block = blocks.first(where: { $0.id == ref.block }), expanded || !block.collapsed else { return nil }
            let rect = anchorRect(block, store: store)
            mark.points[i] = CGPoint(x: rect.minX + ref.point.x * rect.width, y: rect.minY + ref.point.y * rect.height)
        }
        return mark
    }
}
