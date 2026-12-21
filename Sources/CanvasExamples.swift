import AppKit

enum CanvasExamples {
    static let names = ["Разбор задачи", "Приёмка"]

    @MainActor static func space(index: Int) -> CanvasSpace {
        if index == 1 {
            return CanvasSpace(title: names[1], blocks: [
                CanvasBlock(title: "Handoff рядом с задачей · макет",
                            frame: CGRect(x: 0, y: 0, width: 592, height: 606),
                            imageData: comparison),
                CanvasBlock(title: "Как проверить",
                            frame: CGRect(x: 616, y: 0, width: 392, height: 291), text: """
                    Нужна задача с **конвертом** на карточке.

                    1. Нажми на конверт. Найди отчёт справа от Workflow.
                    2. Перетащи отчёт за заголовок чуть ниже.
                    3. Сверни его кнопкой «−» и снова нажми на конверт.

                    Повтори в узком окне.
                    """),
                CanvasBlock(title: "Что должно получиться",
                            frame: CGRect(x: 616, y: 315, width: 392, height: 291), text: """
                    - [ ] Отчёт не перекрывает карточку. Цветок и название совпадают.
                    - [ ] При перетаскивании отчёта карточка задачи остаётся на месте.
                    - [ ] Повторный клик по конверту открывает отчёт на новом месте.
                    - [ ] В узком окне видны заголовок отчёта и кнопки внизу.
                    """)
            ])
        }

        return CanvasSpace(title: names[0], blocks: [
            CanvasBlock(title: "Второе мнение по запросу · пример обсуждения",
                        frame: CGRect(x: 0, y: 0, width: 1008, height: 288),
                        imageData: consultation),
            CanvasBlock(title: "Задача",
                        frame: CGRect(x: 0, y: 312, width: 320, height: 294), text: """
                ## Спросить прямо из задачи

                Сейчас мне приходится копировать переписку в два чата и сравнивать ответы вручную.

                Хочу выбрать пресет в **Consilium**, задать один вопрос и получить разбор здесь же.
                """),
            CanvasBlock(title: "Открытые вопросы",
                        frame: CGRect(x: 344, y: 312, width: 320, height: 294), text: """
                - Кто выбирает, какую часть переписки увидят советники?

                - Как показать, в чём именно они разошлись?

                - Если один советник молчит, когда стоит показать первый ответ?
                """),
            CanvasBlock(title: "Критерии готовности",
                        frame: CGRect(x: 688, y: 312, width: 320, height: 294), text: """
                - [ ] До отправки видно, кто ответит и за что придётся платить.

                - [ ] Запрос уходит только после моего подтверждения.

                - [ ] В задаче один разбор со ссылками на оба исходных ответа.
                """)
        ])
    }

    // Only the artwork is shared. Each insertion creates fresh, independently editable blocks.
    @MainActor private static let consultation = Illustration.png(1008, 250) { art in
        art.flow()
    }
    @MainActor private static let comparison = Illustration.png(592, 568) { art in
        art.handoff()
    }
}

@MainActor private struct Illustration {
    let context: CGContext
    let bounds: CGRect

    static func png(_ width: Int, _ height: Int, draw: (Illustration) -> Void) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2,
            pixelsHigh: height * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        let context = graphics.cgContext
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.translateBy(x: 0, y: CGFloat(height * 2))
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(Illustration(context: context, bounds: CGRect(x: 0, y: 0, width: width, height: height)))
        return bitmap.representation(using: .png, properties: [:])
    }

    let blue = NSColor(srgbRed: 0.48, green: 0.62, blue: 1, alpha: 1)
    let ink = NSColor(white: 0.09, alpha: 1)

    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 15,
              weight: NSFont.Weight = .regular, color: NSColor = .white, centered: Bool = false) {
        let line = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
        ])
        line.draw(at: CGPoint(x: centered ? x - line.size().width / 2 : x, y: y))
    }

    func dots(_ rect: CGRect, step: CGFloat, color: NSColor) {
        context.setFillColor(color.cgColor)
        for x in stride(from: rect.minX + step / 2, to: rect.maxX, by: step) {
            for y in stride(from: rect.minY + step / 2, to: rect.maxY, by: step) {
                context.fillEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6))
            }
        }
    }

    func flower(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, petals: Int, color: NSColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: x, y: y)
        context.scaleBy(x: radius, y: radius)
        let petal = CGMutablePath()
        let w = 3.4 / CGFloat(petals)
        petal.move(to: .zero)
        petal.addCurve(to: CGPoint(x: 0, y: -1), control1: CGPoint(x: -w, y: -0.5), control2: CGPoint(x: -w, y: -1))
        petal.addCurve(to: .zero, control1: CGPoint(x: w, y: -1), control2: CGPoint(x: w, y: -0.5))
        let tint = color.blended(withFraction: 0.32, of: .white) ?? color
        for i in 0..<petals {
            context.rotate(by: .pi * 2 / CGFloat(petals))
            context.setFillColor(i.isMultiple(of: 2) ? tint.cgColor : color.cgColor)
            context.addPath(petal)
            context.fillPath()
        }
        context.setFillColor(ink.cgColor)
        context.fillEllipse(in: CGRect(x: -0.32, y: -0.32, width: 0.64, height: 0.64))
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: -0.16, y: -0.16, width: 0.32, height: 0.32))
    }

    func flow() {
        context.setFillColor(ink.cgColor)
        context.fill(bounds)
        dots(bounds, step: 6, color: .white.withAlphaComponent(0.09))
        let mint = NSColor(srgbRed: 0.29, green: 0.85, blue: 0.74, alpha: 1)
        let orange = NSColor(srgbRed: 1, green: 0.62, blue: 0.29, alpha: 1)
        let quiet = NSColor(white: 0.8, alpha: 1)

        func halo(_ x: CGFloat, _ y: CGFloat, _ color: NSColor) {
            guard let gradient = NSGradient(starting: color.withAlphaComponent(0.24),
                                            ending: color.withAlphaComponent(0)) else { return }
            let center = CGPoint(x: x, y: y)
            gradient.draw(fromCenter: center, radius: 0, toCenter: center, radius: 98, options: [])
        }

        func arrow(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat,
                   _ color: NSColor, tip: NSColor? = nil) {
            context.saveGState()
            defer { context.restoreGState() }
            context.setStrokeColor(color.cgColor)
            context.setShadow(offset: .zero, blur: 10, color: color.cgColor)
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            let mid = (x + endX) / 2
            context.move(to: CGPoint(x: x, y: y))
            context.addCurve(to: CGPoint(x: endX, y: endY), control1: CGPoint(x: mid, y: y),
                             control2: CGPoint(x: mid, y: endY))
            context.strokePath()
            if let tip {
                context.setStrokeColor(tip.cgColor)
                context.setShadow(offset: .zero, blur: 10, color: tip.cgColor)
            }
            context.move(to: CGPoint(x: endX - 6, y: endY - 5))
            context.addLine(to: CGPoint(x: endX, y: endY))
            context.addLine(to: CGPoint(x: endX - 6, y: endY + 5))
            context.strokePath()
        }

        func task(_ x: CGFloat, _ title: String, _ detail: String) {
            halo(x, 100, blue)
            flower(x, 100, radius: 39, petals: 10, color: blue)
            text(title, x, 152, size: 19, weight: .semibold, centered: true)
            text(detail, x, 179, color: quiet, centered: true)
        }

        func opinion(_ y: CGFloat, _ title: String, _ detail: String, _ color: NSColor, petals: Int) {
            arrow(198, 100, 342, y, color)
            halo(388, y, color)
            flower(388, y, radius: 30, petals: petals, color: color)
            text(title, 438, y - 23, size: 18, weight: .semibold)
            text(detail, 438, y + 3, color: quiet)
            arrow(654, y, 810, 100, color, tip: blue)
        }

        task(140, "Вопрос", "Где открыть Handoff?")
        opinion(68, "Дизайнер", "Оставить задачу на виду", mint, petals: 6)
        opinion(182, "Инженер", "Учесть ширину окна", orange, petals: 12)
        task(868, "Предложение", "Лист справа от Workflow")
    }

    func handoff() {
        context.setFillColor(NSColor(white: 0.965, alpha: 1).cgColor)
        context.fill(bounds)
        dots(bounds, step: 14, color: .black.withAlphaComponent(0.13))
        for after in [false, true] {
            context.saveGState()
            context.translateBy(x: 0, y: after ? 284 : 0)
            text(after ? "После" : "До", 28, 27, size: 19, weight: .bold, color: ink)
            text(after ? "Отчёт открывается рядом" : "Отчёт закрывает задачу", 104, 30, color: ink)
            workflow()
            context.translateBy(x: after ? 328 : 156, y: after ? 74 : 92)
            report()
            context.restoreGState()
        }
    }

    func workflow() {
        let frame = NSBezierPath(roundedRect: CGRect(x: 28, y: 74, width: 260, height: 176), xRadius: 16, yRadius: 16)
        ink.withAlphaComponent(0.25).setStroke()
        frame.stroke()
        text("Workflow", 44, 87, size: 14, weight: .semibold, color: ink)
        let card = CGRect(x: 44, y: 116, width: 228, height: 118)
        ink.setFill()
        NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10).fill()
        dots(card.insetBy(dx: 4, dy: 4), step: 5, color: blue.withAlphaComponent(0.21))
        flower(70, 142, radius: 12, petals: 10, color: blue)
        text("Второе мнение", 90, 132, weight: .semibold)
        text("Ready for acceptance", 60, 158, size: 13, color: .white.withAlphaComponent(0.8))
        NSColor.white.setStroke()
        let envelope = NSBezierPath(roundedRect: CGRect(x: 232, y: 201, width: 23, height: 16), xRadius: 3, yRadius: 3)
        envelope.move(to: CGPoint(x: 233, y: 203))
        envelope.line(to: CGPoint(x: 243.5, y: 211))
        envelope.line(to: CGPoint(x: 254, y: 203))
        envelope.lineWidth = 1.5
        envelope.stroke()
    }

    func report() {
        let page = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 236, height: 176), xRadius: 14, yRadius: 14)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 14, color: NSColor.black.withAlphaComponent(0.14).cgColor)
        NSColor.white.setFill()
        page.fill()
        context.restoreGState()
        ink.withAlphaComponent(0.15).setStroke()
        page.stroke()
        flower(26, 24, radius: 11, petals: 10, color: blue)
        text("Handoff", 44, 15, size: 14, weight: .semibold, color: ink)
        text("−", 204, 11, size: 20, color: ink)
        ink.withAlphaComponent(0.15).setStroke()
        NSBezierPath.strokeLine(from: CGPoint(x: 0, y: 48), to: CGPoint(x: 236, y: 48))
        text("Второе мнение", 16, 63, size: 17, weight: .bold, color: ink)
        text("How to verify", 16, 97, size: 13, weight: .semibold, color: ink)
        text("1. Открой Consilium.", 16, 119, size: 13, color: ink)
        text("2. Выбери пресет.", 16, 140, size: 13, color: ink)
    }
}
