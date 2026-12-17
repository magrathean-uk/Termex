import SwiftUI

/// Bottom action area for flows such as onboarding. Attach with
/// `.safeAreaBar(edge: .bottom)`: the system supplies the scroll edge effect
/// behind it and the buttons inside carry their own glass.
struct TermexPinnedCTA<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: TermexDesign.Spacing.s) {
            content
        }
        .frame(maxWidth: TermexDesign.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, TermexDesign.Spacing.m)
        .padding(.top, TermexDesign.Spacing.s)
        .padding(.bottom, TermexDesign.Spacing.xs)
    }
}
