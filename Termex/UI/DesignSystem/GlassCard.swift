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

    func termexGlassCircle(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(TermexGlassCircleModifier(tint: tint, interactive: interactive))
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
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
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
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26, *) {
            content
                .glassEffect(
                    .regular.tint(tint).interactive(interactive),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .overlay(shape.stroke(Color(.separator).opacity(0.22), lineWidth: 1))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background((tint ?? Color(.secondarySystemBackground)).opacity(0.3), in: shape)
                .overlay(shape.stroke(Color(.separator).opacity(0.22), lineWidth: 1))
        }
    }
}

private struct TermexGlassCapsuleModifier: ViewModifier {
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular.tint(tint).interactive(interactive), in: .capsule)
                .overlay(shape.stroke(Color(.separator).opacity(0.2), lineWidth: 1))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background((tint ?? Color(.secondarySystemBackground)).opacity(0.3), in: shape)
                .overlay(shape.stroke(Color(.separator).opacity(0.2), lineWidth: 1))
        }
    }
}

private struct TermexGlassCircleModifier: ViewModifier {
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .glassEffect(.regular.tint(tint).interactive(interactive), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .background((tint ?? Color(.secondarySystemBackground)).opacity(0.3), in: Circle())
        }
    }
}
