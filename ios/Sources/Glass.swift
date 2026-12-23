import SwiftUI

/// Dim colour behind everything: glass over plain black is only grey.
struct Backdrop: View {
    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.6, 0.5], [1, 0.4], [0, 1], [0.4, 1], [1, 1]],
            colors: [
                Color(red: 0.03, green: 0.04, blue: 0.12), Color(red: 0.05, green: 0.06, blue: 0.20), Color(red: 0.08, green: 0.05, blue: 0.20),
                Color(red: 0.04, green: 0.12, blue: 0.26), Color(red: 0.13, green: 0.10, blue: 0.34), Color(red: 0.20, green: 0.08, blue: 0.32),
                Color(red: 0.03, green: 0.18, blue: 0.30), Color(red: 0.07, green: 0.12, blue: 0.36), Color(red: 0.22, green: 0.08, blue: 0.34),
            ]
        )
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// What floats: a question, what goes on, what is heard.
    func glassCard() -> some View { modifier(GlassCard()) }

    /// What stays in the page. Not glass: that is for what lies on top of it.
    func pageCard() -> some View { background(.white.opacity(0.07), in: .rect(cornerRadius: 26)) }
}

extension EnvironmentValues {
    /// The Mac may show a white window there: the glass is darker, so that white text stays readable.
    @Entry var isOverPicture = false
}

private struct GlassCard: ViewModifier {
    @Environment(\.isOverPicture) private var isOverPicture

    func body(content: Content) -> some View {
        content.glassEffect(.regular.tint(isOverPicture ? .black.opacity(0.5) : nil), in: .rect(cornerRadius: 26))
    }
}

/// A shortcut above the text field.
struct GlassChip: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .glassEffect(.regular.interactive(isEnabled), in: .capsule)
    }
}
