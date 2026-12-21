import SwiftUI

/// What a task is doing now. The card shows it through the grain window, not a label.
enum TaskPhase: Equatable, Codable {
    case discussing, working, reviewing, needsYou

    var spoken: String {
        switch self {
        case .discussing: "Discussing"
        case .working: "Working"
        case .reviewing: "In review"
        case .needsYou: "Needs you"
        }
    }
}

/// The board's own greys. Each is given as it is on the light board; on the dark board (the
/// system's dark appearance) it is mirrored, so white paper turns near black and ink turns pale.
enum Paper {
    static func mirrored(_ white: Double) -> Double { min(1, max(0, 0.075 + (1 - white) * 0.95)) }

    static func color(_ white: Double, dark: Double? = nil) -> NSColor {
        NSColor(name: nil) { look in
            let night = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(white: night ? dark ?? mirrored(white) : white, alpha: 1)
        }
    }
}

extension Color {
    static func paper(_ white: Double, dark: Double? = nil) -> Color { Color(nsColor: Paper.color(white, dark: dark)) }
}

private struct NodeSurfaceKey: EnvironmentKey { static let defaultValue = CardSurface.dark }

extension EnvironmentValues {
    /// The ground of the board's node cards. The board sets it against its own ground.
    var nodeSurface: CardSurface {
        get { self[NodeSurfaceKey.self] }
        set { self[NodeSurfaceKey.self] = newValue }
    }
}

/// The card's ground: light dots on dark, or ink dots on paper.
enum CardSurface: Equatable {
    case dark, light

    /// A node's card stands out from the board: black cards on the white board, white on the black.
    static func node(on board: ColorScheme) -> CardSurface { board == .dark ? .light : .dark }

    var ground: Color {
        switch self {
        case .dark: Color(red: 0.071, green: 0.071, blue: 0.075)
        case .light: Color(red: 0.953, green: 0.953, blue: 0.941)
        }
    }
}

/// Two colors that tell one task's card from another's. The phase is carried by motion, not hue.
struct TaskPalette: Equatable {
    var primary: (Double, Double, Double)
    var secondary: (Double, Double, Double)

    static let indigo = TaskPalette(primary: (0.42, 0.55, 1), secondary: (0.8, 0.45, 0.95))
    static let lagoon = TaskPalette(primary: (0.25, 0.85, 0.7), secondary: (1, 0.72, 0.35))

    static func == (a: TaskPalette, b: TaskPalette) -> Bool {
        a.primary == b.primary && a.secondary == b.secondary
    }
}

/// A dark surface of dense colored dots. A large soft patch of light flows across
/// them and never repeats; its speed and shape carry the task's phase.
struct GrainWindow: View {
    let phase: TaskPhase
    var palette = TaskPalette.indigo
    var surface = CardSurface.dark
    /// Points from the top kept dim so text over the grain stays readable.
    var calmHeight: CGFloat = 0
    /// Points from the bottom kept dim for the controls there.
    var calmBottom: CGFloat = 0
    /// Minimum brightness before dimming the areas behind labels and controls.
    var minimumLight = 0.0
    /// The pointer inside the surface, if any. The light leans toward it.
    var pointer: CGPoint?
    /// Holds the last frame: for a card that is behind something and not looked at.
    var still = false
    /// 0 to 1, the task's own: gives its grain a pattern, a direction and a moment of its own, so
    /// two cards side by side never move in step.
    var seed = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ease = PointerEase()

    var body: some View {
        // Unlit while the task is only discussed, so nothing needs redrawing.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still || reduceMotion || phase == .discussing)) { timeline in
            let seconds = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
            if let library = GrainShader.library, phase != .discussing {
                // Drawn on the GPU: thousands of circles a frame on the CPU made the app stutter (see DESIGN.md).
                GeometryReader { area in
                    let pull = ease.stepped(toward: pointer, now: seconds)
                    Rectangle()
                        .fill(surface.ground)
                        .colorEffect(GrainShader.shader(library, field: GrainField(
                            phase: phase, size: area.size, time: seconds, seed: seed, palette: palette, surface: surface,
                            calmHeight: calmHeight, calmBottom: calmBottom, minimumLight: minimumLight, pointer: pull.point, pointerStrength: pull.strength)))
                }
            } else {
                // Without the compiled shader (tests, a broken bundle) the same picture is drawn on the CPU.
                Canvas(rendersAsynchronously: true) { context, size in
                    ease.step(toward: pointer, now: seconds)
                    let field = GrainField(phase: phase, size: size, time: seconds, seed: seed, palette: palette, surface: surface,
                                           calmHeight: calmHeight, calmBottom: calmBottom, minimumLight: minimumLight, pointer: ease.point, pointerStrength: ease.strength)
                    for batch in field.batches() {
                        context.fill(batch.path, with: .color(batch.color))
                    }
                }
            }
        }
        .background(surface.ground)
        .accessibilityHidden(true)
    }
}

/// The compiled GPU program for the grain and the values it is given each frame.
enum GrainShader {
    /// From the app's bundle; `whycode_grain_lib` lets a tool without a bundle point at one.
    static let library: ShaderLibrary? = {
        let environment = ProcessInfo.processInfo.environment
        let key = "whycode_grain_lib"
        let named = (environment[key] ?? environment[key.uppercased()]).map { URL(fileURLWithPath: $0) }
        guard let url = named ?? Bundle.main.url(forResource: "Grain", withExtension: "metallib"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return ShaderLibrary(url: url)
    }()

    static func shader(_ library: ShaderLibrary, field: GrainField) -> Shader {
        let ground = field.surface == .dark ? (0.071, 0.071, 0.075) : (0.953, 0.953, 0.941)
        return Shader(function: ShaderFunction(library: library, name: "grain"), arguments: [
            .float2(field.size),
            .float(field.clock),
            .float(field.phase == .working ? 1 : field.phase == .reviewing ? 2 : field.phase == .needsYou ? 3 : 0),
            .float3(field.palette.primary.0, field.palette.primary.1, field.palette.primary.2),
            .float3(field.palette.secondary.0, field.palette.secondary.1, field.palette.secondary.2),
            .float3(ground.0, ground.1, ground.2),
            .float(field.surface == .dark ? 1 : 0),
            .float3(field.calmHeight, field.calmBottom, field.minimumLight),
            .float2(field.pointer),
            .float(field.pointerStrength),
            .float3(field.drift.x, field.drift.y, field.drift.angle),
        ])
    }
}

/// Follows the pointer with a short lag, and fades the pull in and out, so the light never jumps.
final class PointerEase {
    private(set) var point = CGPoint.zero
    private(set) var strength = 0.0
    private var last: Double?

    func stepped(toward target: CGPoint?, now: Double) -> (point: CGPoint, strength: Double) {
        step(toward: target, now: now)
        return (point, strength)
    }

    func step(toward target: CGPoint?, now: Double) {
        let elapsed = min(max(now - (last ?? now), 0), 0.1)
        last = now
        if let target {
            let pull = 1 - exp(-elapsed * 9)
            if strength < 0.01 {
                point = target
            } else {
                point.x += (target.x - point.x) * pull
                point.y += (target.y - point.y) * pull
            }
            strength += (1 - strength) * (1 - exp(-elapsed * 6))
        } else {
            strength -= strength * (1 - exp(-elapsed * 3.5))
        }
    }
}

/// The dot lattice and its light at one moment. Kept apart from the view so it can be checked without a window.
struct GrainField {
    struct Dot {
        let center: CGPoint
        let radius: CGFloat
        let color: Color
        /// 0 is dark, 1 is fully lit.
        let light: Double
    }

    let phase: TaskPhase
    let size: CGSize
    let time: Double
    /// 0 to 1, the task's own; 0 is the plain field.
    var seed = 0.0
    /// The field's time: the phase sets its pace, the seed where in its life it is.
    var clock: Double { time * speed + seed * 400 }
    /// Where and at what angle this task looks into the noise: x, y, radians.
    var drift: (x: Double, y: Double, angle: Double) {
        (seed * 37, (seed * 91).truncatingRemainder(dividingBy: 1) * 53, seed * 2 * .pi)
    }
    var palette = TaskPalette.indigo
    var surface = CardSurface.dark
    var calmHeight: CGFloat = 0
    var calmBottom: CGFloat = 0
    var minimumLight = 0.0
    var pointer = CGPoint.zero
    var pointerStrength = 0.0

    /// Distance between neighboring dots, in points.
    static let pitch = 4.8

    var speed: Double {
        switch phase {
        case .discussing: 0
        case .working: 1
        case .reviewing: 0.5
        case .needsYou: 0.16
        }
    }

    func dots() -> [Dot] {
        guard phase != .discussing, size.width >= 1, size.height >= 1,
              size.width.isFinite, size.height.isFinite else { return [] }
        let pitch = Self.pitch, rowHeight = pitch * 0.866, t = clock
        let rows = Int(size.height / rowHeight) + 2, columns = Int(size.width / pitch) + 2
        var dots: [Dot] = []
        dots.reserveCapacity(rows * columns)
        for row in -1..<rows {
            let shift = row.isMultiple(of: 2) ? 0 : pitch / 2
            for column in -1..<columns {
                let x = (Double(column) + 0.5) * pitch + shift, y = (Double(row) + 0.5) * rowHeight
                let light = light(x: x, y: y, t: t)
                guard light > 0.02 else { continue }
                // The lattice itself sways a little, so the dots drift instead of only blinking.
                let center = CGPoint(x: x - pitch * 1.5 * sin(y / (pitch * 9) + t * 0.9),
                                     y: y - pitch * 1.5 * cos(x / (pitch * 11) - t * 0.7))
                let edge = min(min(center.x, size.width - center.x), min(center.y, size.height - center.y))
                let fade = smooth(0, 5, edge)
                guard fade > 0 else { continue }
                dots.append(Dot(center: center, radius: pitch * 0.43 * pow(light, 0.45),
                                color: color(row: row, column: column, light: light, strength: (0.12 + 0.88 * light) * fade),
                                light: light))
            }
        }
        return dots
    }

    /// Dots of one color and brightness, drawn in one fill.
    struct Batch {
        let color: Color
        var path = Path()
        var count = 0
    }

    /// Brightness steps per hue. Neighboring dots differ by less than the eye separates.
    static let levels = 24
    /// The flowing light is smooth, so it is worked out once per this many dots and blended between.
    static let stride = 3

    /// The same picture as `dots()`, at a fraction of the work: the costly light is sampled on a
    /// coarse grid, and dots that look alike share one fill.
    func batches() -> [Batch] {
        guard phase != .discussing, size.width >= 1, size.height >= 1,
              size.width.isFinite, size.height.isFinite else { return [] }
        let pitch = Self.pitch, rowHeight = pitch * 0.866, t = clock
        let rows = Int(size.height / rowHeight) + 2, columns = Int(size.width / pitch) + 2
        let coarse = Coarse(field: self, t: t)
        var batches = (0..<3 * Self.levels).map { index -> Batch in
            let strength = (Double(index % Self.levels) + 0.5) / Double(Self.levels)
            return Batch(color: color(hue: index / Self.levels, light: max((strength - 0.12) / 0.88, 0), strength: strength))
        }
        for row in -1..<rows {
            let shift = row.isMultiple(of: 2) ? 0 : pitch / 2
            let y = (Double(row) + 0.5) * rowHeight
            let swayX = pitch * 1.5 * sin(y / (pitch * 9) + t * 0.9)
            for column in -1..<columns {
                let x = (Double(column) + 0.5) * pitch + shift
                let light = shaped(coarse.light(x: x, y: y), x: x, y: y)
                guard light > 0.02 else { continue }
                let centerX = x - swayX, centerY = y - pitch * 1.5 * cos(x / (pitch * 11) - t * 0.7)
                let edge = min(min(centerX, size.width - centerX), min(centerY, size.height - centerY))
                let fade = smooth(0, 5, edge)
                guard fade > 0 else { continue }
                let radius = pitch * 0.43 * pow(light, 0.45)
                let level = min(Int((0.12 + 0.88 * light) * fade * Double(Self.levels)), Self.levels - 1)
                let index = hue(row: row, column: column) * Self.levels + level
                batches[index].path.addEllipse(in: CGRect(x: centerX - radius, y: centerY - radius, width: radius * 2, height: radius * 2))
                batches[index].count += 1
            }
        }
        return batches.filter { $0.count > 0 }
    }

    /// The phase's light on a grid a few dots wide, blended between its points.
    struct Coarse {
        private let values: [Double]
        private let columns: Int, rows: Int
        private let step: Double, origin: Double

        init(field: GrainField, t: Double) {
            // The light's detail scales with the surface's height, so a small surface gets a finer grid.
            step = max(min(GrainField.pitch * Double(GrainField.stride), field.size.height / 24), GrainField.pitch / 4)
            origin = -GrainField.pitch
            columns = Int((field.size.width + 2 * GrainField.pitch) / step) + 2
            rows = Int((field.size.height + 2 * GrainField.pitch) / step) + 2
            var values = [Double](repeating: 0, count: columns * rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    values[row * columns + column] = field.phaseLight(x: origin + Double(column) * step, y: origin + Double(row) * step, t: t)
                }
            }
            self.values = values
        }

        func light(x: Double, y: Double) -> Double {
            let gx = min(max((x - origin) / step, 0), Double(columns - 1) - 0.0001)
            let gy = min(max((y - origin) / step, 0), Double(rows - 1) - 0.0001)
            let column = Int(gx), row = Int(gy), fx = gx - Double(column), fy = gy - Double(row)
            let index = row * columns + column
            let top = values[index] + (values[index + 1] - values[index]) * fx
            let bottom = values[index + columns] + (values[index + columns + 1] - values[index + columns]) * fx
            return top + (bottom - top) * fy
        }
    }

    /// The light as the fast path sees it at any point: blended from the coarse grid, then shaped.
    func fastLight() -> (_ x: Double, _ y: Double) -> Double {
        let coarse = Coarse(field: self, t: clock)
        return { x, y in shaped(coarse.light(x: x, y: y), x: x, y: y) }
    }

    /// Light at a lattice point: the phase's light, dimmed under the text and lifted near the pointer.
    func light(x: Double, y: Double, t: Double) -> Double {
        shaped(phaseLight(x: x, y: y, t: t), x: x, y: y)
    }

    /// Dims the light under the text and the controls and lifts it near the pointer. Exact for every dot.
    private func shaped(_ light: Double, x: Double, y: Double) -> Double {
        var light = light
        var calm = 1.0
        if calmHeight > 0 {
            calm = 0.2 + 0.8 * smooth(calmHeight - 8, calmHeight + 46, y)
        }
        if calmBottom > 0 {
            calm = min(calm, 0.2 + 0.8 * smooth(calmBottom - 8, calmBottom + 40, size.height - y))
        }
        light = max(light, minimumLight) * calm
        if pointerStrength > 0.001 {
            let dx = x - pointer.x, dy = y - pointer.y
            let lift = pointerStrength * exp(-(dx * dx + dy * dy) / (2 * 58 * 58)) * (0.1 + 0.9 * calm)
            light += (1 - light) * lift * 0.85
        }
        return light
    }

    /// A warped noise field, reshaped by the phase.
    fileprivate func phaseLight(x: Double, y: Double, t: Double) -> Double {
        let nx = x / size.height, ny = y / size.height
        // Turned and moved by the task's seed: the same noise, seen from another place.
        let drift = drift, turnX = cos(drift.angle), turnY = sin(drift.angle)
        let mx = nx * turnX - ny * turnY + drift.x, my = nx * turnY + ny * turnX + drift.y
        let warpX = fbm(mx * 1.1 + t * 0.42, my * 1.1 - t * 0.33)
        let warpY = fbm(mx * 1.1 - t * 0.37 + 5.2, my * 1.1 + t * 0.45 + 5.2)
        let field = smooth(0.2, 0.72, fbm(mx * 1.3 + 2.4 * warpX + t * 0.22, my * 1.3 + 2.4 * warpY + t * 0.13))
        switch phase {
        case .discussing:
            return 0
        case .working:
            return field
        case .reviewing:
            // A band sweeps across, like a scan.
            let aspect = size.width / size.height
            let band = (t * 1.6).truncatingRemainder(dividingBy: aspect + 1.4) - 0.7
            return max(field * 0.8, exp(-pow((nx - band) / 0.22, 2)))
        case .needsYou:
            // The light gathers in the bottom-right corner, clear of the text, and almost stops.
            let fromX = (size.width - x) / size.height, fromY = (size.height - y) / size.height
            let corner = 1 - smooth(0.05, 1.5, (fromX * fromX + fromY * fromY).squareRoot())
            return field * 0.45 + (1 - field * 0.45) * corner
        }
    }

    private func hue(row: Int, column: Int) -> Int { ((column + row * 2) % 3 + 3) % 3 }

    private func color(row: Int, column: Int, light: Double, strength: Double) -> Color {
        color(hue: hue(row: row, column: column), light: light, strength: strength)
    }

    private func color(hue: Int, light: Double, strength: Double) -> Color {
        let first = palette.primary, second = palette.secondary
        // The third hue sits between the two, lifted toward white, so the grain shimmers.
        let third = ((first.0 + second.0) / 2 * 0.6 + 0.4, (first.1 + second.1) / 2 * 0.6 + 0.4, (first.2 + second.2) / 2 * 0.6 + 0.4)
        let base = [first, second, third][hue]
        let white = light * light * 0.3
        func channel(_ own: Double) -> Double {
            // On paper the dots are ink: the same hues, deepened so they hold against the light ground.
            surface == .dark ? own + (1 - own) * white : own * (0.74 - 0.16 * light)
        }
        return Color(red: channel(base.0), green: channel(base.1), blue: channel(base.2)).opacity(strength)
    }

    private func smooth(_ low: Double, _ high: Double, _ value: Double) -> Double {
        let x = min(max((value - low) / (high - low), 0), 1)
        return x * x * (3 - 2 * x)
    }

    private func hash(_ x: Double, _ y: Double) -> Double {
        let value = sin(x * 127.1 + y * 311.7) * 43758.5453
        return value - value.rounded(.down)
    }

    private func noise(_ x: Double, _ y: Double) -> Double {
        let cellX = x.rounded(.down), cellY = y.rounded(.down)
        var fx = x - cellX, fy = y - cellY
        fx = fx * fx * (3 - 2 * fx)
        fy = fy * fy * (3 - 2 * fy)
        let top = hash(cellX, cellY) + (hash(cellX + 1, cellY) - hash(cellX, cellY)) * fx
        let bottom = hash(cellX, cellY + 1) + (hash(cellX + 1, cellY + 1) - hash(cellX, cellY + 1)) * fx
        return top + (bottom - top) * fy
    }

    private func fbm(_ x: Double, _ y: Double) -> Double {
        var x = x, y = y, amplitude = 0.5, sum = 0.0
        for _ in 0..<4 {
            sum += amplitude * noise(x, y)
            x = x * 2.03 + 17.3
            y = y * 2.03 + 9.1
            amplitude *= 0.5
        }
        return sum
    }
}

/// Both states use the same dot positions. Only their light changes as a turn starts or ends.
struct AgentWave {
    let angle: Double
    let amount: Double
    let breath: Double
    let separation: Double

    init(seconds: Double, amount: Double) {
        angle = seconds.truncatingRemainder(dividingBy: 6) * (.pi / 3)
        self.amount = min(1, max(0, amount))
        breath = 0.5 - 0.5 * cos(angle)
        separation = 75 + 38 * cos(2 * angle)
    }

    /// The fallback canvas and tests use the same waves as agentGrain in Grain.metal.
    func light(x: Double, y: Double) -> Double {
        func bell(_ x: Double) -> Double { exp(-x * x) }
        let v = y - 1.6 * sin(0.028 * x + angle - 0.21 * x / 120) * (0.5 + 0.5 * breath)
        let rest = bell(x / (75 + 12 * breath)) * (0.32 + 0.19 * breath)
            * (0.72 * bell(v / (6 + 2.7 * breath)) + 0.28 * bell(v / 21))
        let left = bell((x + separation) / 43) * bell((y - 10 * sin(2 * angle - x * 0.023)) / 15)
        let right = bell((x - separation) / 43) * bell((y + 10 * sin(2 * angle + x * 0.023)) / 15)
        return rest * (1 - amount) + 0.85 * amount * (left + right)
    }
}

struct AgentGrain: View, Animatable {
    let palette: TaskPalette
    let surface: CardSurface
    let seed: Double
    var amount: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: amount == 0 ? 1.0 / 24 : 1.0 / 60, paused: reduced)) { frame in
            let time = reduced ? 2 : frame.date.timeIntervalSinceReferenceDate + seed * 6
            let wave = AgentWave(seconds: time, amount: amount)
            let a = palette.primary, b = palette.secondary
            if let library = GrainShader.library {
                GeometryReader { area in
                    Rectangle().fill(surface.ground).colorEffect(library.agentGrain(
                        .float2(area.size), .float4(wave.angle, wave.amount, wave.breath, wave.separation),
                        .float3(a.0, a.1, a.2), .float3(b.0, b.1, b.2), .float(surface == .dark ? 1 : 0)))
                }
            } else {
                Canvas { context, size in
                    let colors = [Color(red:a.0, green:a.1, blue:a.2), Color(red:b.0, green:b.1, blue:b.2),
                                  Color(red:0.4+0.3*(a.0+b.0), green:0.4+0.3*(a.1+b.1), blue:0.4+0.3*(a.2+b.2))]
                    let pitch = GrainField.pitch
                    for row in 0..<Int(ceil(size.height / (pitch * 0.866))) {
                        let y = (Double(row) + 0.5) * pitch * 0.866
                        let dy = y - size.height / 2 - 8
                        let clear = max(0, min(1, (size.height / 2 - 56 - abs(dy)) / 16))
                        for col in 0..<Int(ceil(size.width / pitch)) {
                            let x = (Double(col) + (row.isMultiple(of:2) ? 0.5 : 1)) * pitch
                            let dx = x - size.width / 2
                            let light = 0.05 + clear * (0.055 + wave.light(x: dx, y: dy))
                            let r = 2.1 * sqrt(light)
                            let cx = x + 1.6 * sin(y * 0.036 + 0.23 * sin(wave.angle))
                            let cy = y + 2.3 * cos(dx * 0.033 + 0.28 * sin(wave.angle))
                            let color = colors[(col + row * 2) % 3]
                            context.opacity = (0.11 + light * 0.98) * (0.32 + 0.68 * clear)
                            context.fill(Path(ellipseIn:CGRect(x:cx-r,y:cy-r,width:r*2,height:r*2)),
                                         with:.color(surface == .dark ? color : color.mix(with:.black,by:0.42)))
                        }
                    }
                }
            }
        }
        .background(surface.ground)
        .accessibilityHidden(true)
    }
}
