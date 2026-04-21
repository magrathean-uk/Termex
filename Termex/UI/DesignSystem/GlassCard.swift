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
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                    .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
            )
    }
}

extension View {
    func termexGlassCard(padding: CGFloat = TermexDesign.Spacing.m) -> some View {
        modifier(TermexGlassCardModifier(padding: padding))
    }
}

private struct TermexGlassCardModifier: ViewModifier {
    let padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                    .stroke(Color(.separator).opacity(0.22), lineWidth: 1)
            )
    }
}
