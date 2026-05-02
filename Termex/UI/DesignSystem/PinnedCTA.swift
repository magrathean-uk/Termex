import SwiftUI

struct TermexPinnedCTA<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.2)

            VStack(spacing: TermexDesign.Spacing.s) {
                content
            }
            .frame(maxWidth: TermexDesign.contentMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, TermexDesign.Spacing.m)
            .padding(.top, TermexDesign.Spacing.s)
            .padding(.bottom, TermexDesign.Spacing.m)
            .glassEffect(.regular, in: .rect(cornerRadius: 0))
        }
    }
}
