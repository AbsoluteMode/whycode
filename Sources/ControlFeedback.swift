import SwiftUI

extension Color {
    // The same tint works on paper, dark cards and buttons with inverted foregrounds.
    static let focusTint = Color(red: 0.24, green: 0.52, blue: 0.98)
}

extension View {
    /// Apply to one control, before .disabled. Keep its native keyboard navigation and activation.
    func controlFocus(radius: CGFloat = 8) -> some View {
        modifier(ControlFocus(radius: radius))
    }

    func controlStyle<S: ButtonStyle>(_ style: S, radius: CGFloat = 8) -> some View {
        buttonStyle(style).controlFocus(radius: radius)
    }

    /// Use the existing focus binding when a control also acts on focus changes.
    func focusFill(_ active: Bool, radius: CGFloat) -> some View {
        focusEffectDisabled()
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.focusTint.opacity(0.24))
                        .allowsHitTesting(false)
                }
            }
    }

    /// Apply before the editor's resting background so the tint sits below text and the caret.
    func fieldBorder(focused: Bool, radius: CGFloat, ink: Color = .primary, edge: Color? = nil) -> some View {
        modifier(FieldBorder(focused: focused, radius: radius, ink: ink, edge: edge))
    }
}

private struct ControlFocus: ViewModifier {
    let radius: CGFloat
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusFill(enabled && focused, radius: radius)
    }
}

private struct FieldBorder: ViewModifier {
    let focused: Bool
    let radius: CGFloat
    let ink: Color
    let edge: Color?
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        let active = enabled && focused
        let lit = enabled && hovered
        let rest = edge ?? ink.opacity(0.18)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .focusEffectDisabled()
            .background(ink.opacity(lit ? 0.06 : 0), in: shape)
            .background(Color.focusTint.opacity(active ? 0.16 : 0), in: shape)
            .overlay { shape.strokeBorder(rest).allowsHitTesting(false) }
            .opacity(enabled ? 1 : 0.48)
            .onHover { hovered = $0 }
    }
}

/// For picker rows and compact labels that don't have their own pressed appearance.
struct ChoiceStyle: ButtonStyle {
    var ink: Color = .primary
    var radius: CGFloat = 8
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let strength = !enabled ? 0 : configuration.isPressed ? 0.18 : hovered ? 0.1 : 0
        configuration.label
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(ink.opacity(strength)).allowsHitTesting(false)
            }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
            .onHover { hovered = $0 }
    }
}
