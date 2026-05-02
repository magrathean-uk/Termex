import SwiftUI

struct TermexGlassCard<Content: View>: View {
    let padding: CGFloat
    let content: Content

    init(
        padding: CGFloat = TermexDesign.Spacing.m,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .termexGlassSurface(cornerRadius: TermexDesign.Radius.card)
    }
}

extension View {
    func termexGlassCard(padding: CGFloat = TermexDesign.Spacing.m) -> some View {
        modifier(TermexGlassCardModifier(padding: padding))
    }

    func termexGlassSurface(
        cornerRadius: CGFloat = TermexDesign.Radius.card,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(TermexGlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }

    func termexGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(TermexGlassCapsuleModifier(tint: tint, interactive: interactive))
    }
}

private struct TermexGlassCardModifier: ViewModifier {
    let padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .termexGlassSurface(cornerRadius: TermexDesign.Radius.card)
    }
}

private struct TermexGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        content
            .glassEffect(
                .regular.tint(tint).interactive(interactive),
                in: .rect(cornerRadius: cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
            )
    }
}

private struct TermexGlassCapsuleModifier: ViewModifier {
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        content
            .glassEffect(.regular.tint(tint).interactive(interactive), in: .capsule)
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color(.separator).opacity(0.2), lineWidth: 1)
            )
    }
}
