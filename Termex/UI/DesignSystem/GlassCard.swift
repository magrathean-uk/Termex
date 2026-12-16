import SwiftUI

/// A grouped content surface. Content-layer cards use the system grouped
/// background, not Liquid Glass: glass belongs to controls and navigation that
/// float above content (HIG, Materials).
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
            .termexContentSurface()
    }
}

extension View {
    func termexGlassCard(padding: CGFloat = TermexDesign.Spacing.m) -> some View {
        self.padding(padding)
            .termexContentSurface()
    }

    /// Grouped content background with the system's container corner radius.
    func termexContentSurface() -> some View {
        background(
            Color(.secondarySystemGroupedBackground),
            in: .rect(cornerRadius: TermexDesign.Radius.card, style: .continuous)
        )
    }

    /// Liquid Glass for a floating control. Use only for controls above content.
    func termexGlassSurface(
        cornerRadius: CGFloat = TermexDesign.Radius.card,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        glassEffect(
            .regular.tint(tint).interactive(interactive),
            in: .rect(cornerRadius: cornerRadius)
        )
    }

    func termexGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        glassEffect(.regular.tint(tint).interactive(interactive), in: .capsule)
    }
}

struct TermexGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        GlassEffectContainer(spacing: spacing) {
            content
        }
    }
}
