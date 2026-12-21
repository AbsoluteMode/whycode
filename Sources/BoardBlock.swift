import SwiftUI

struct BoardBlock<Content: View>: View {
    let title: String
    let size: CGSize
    let content: Content
    let activate: () -> Void
    let move: (CGSize) -> Void
    /// The content draws the whole block itself: no title, no padding.
    var bare = false
    /// The board's zoom this block is shown at.
    var zoom: CGFloat = 1
    /// Told how far the block is dragged on screen while it is held; nil once it is let go.
    var held: (CGSize?) -> Void = { _ in }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.nodeSurface) private var node
    @GestureState private var translation: CGSize?
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let dragging = enabled && translation != nil
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        // Bare cards paint over the entire block and use the opposite theme from the board.
        let ink = bare ? CardInk(surface: node).title : Color.primary

        VStack(alignment: .leading, spacing: 12) {
            if !bare {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.paper(0.18))
                    .accessibilityHidden(true)
            }
            content
        }
        .padding(bare ? 0 : 16)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Color.paper(1), in: shape)
        .overlay {
            shape.fill(ink.opacity(dragging ? 0.13 : enabled && hovered ? 0.055 : 0)).allowsHitTesting(false)
            shape.fill(Color.focusTint.opacity(enabled && focused ? 0.14 : 0)).allowsHitTesting(false)
            shape.strokeBorder(Color.paper(0.79)).allowsHitTesting(false)
        }
        .contentShape(shape)
        .pointerStyle(!enabled ? .default : dragging ? .grabActive : .grabIdle)
        .onHover { hovered = $0 }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityHint("Drag to move, or use the arrow keys.")
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($translation) { drag, value, _ in value = drag.translation }
                .onChanged { _ in activate() }
                .onEnded { move($0.translation) }
        )
        .onMoveCommand { direction in
            activate()
            switch direction {
            case .left: move(CGSize(width: -8, height: 0))
            case .right: move(CGSize(width: 8, height: 0))
            case .up: move(CGSize(width: 0, height: -8))
            case .down: move(CGSize(width: 0, height: 8))
            @unknown default: break
            }
        }
        // The drag is measured on screen; inside a zoomed board the block's own points are larger or smaller.
        .offset(x: (translation?.width ?? 0) / zoom, y: (translation?.height ?? 0) / zoom)
        .onChange(of: translation) { held(translation) }
    }
}

extension BoardBlock {
    /// Tells the block the board's zoom, so a drag keeps it under the pointer.
    func zoom(_ zoom: CGFloat) -> BoardBlock {
        var block = self
        block.zoom = zoom
        return block
    }

    /// Whatever is drawn to the block, such as a link, hears where it is while it is dragged.
    func held(_ held: @escaping (CGSize?) -> Void) -> BoardBlock {
        var block = self
        block.held = held
        return block
    }

    func plain() -> BoardBlock {
        var block = self
        block.bare = true
        return block
    }
}
