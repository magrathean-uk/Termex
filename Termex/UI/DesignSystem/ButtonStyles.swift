import SwiftUI

// Buttons use the system's own Liquid Glass styles. Size, shape, press,
// focus, disabled and Reduce Transparency handling follow the current OS.
extension View {
    /// The one most likely action on a screen: prominent glass, full width.
    func termexPrimaryAction() -> some View {
        buttonStyle(.glassProminent)
            .controlSize(.large)
            .buttonSizing(.flexible)
    }

    /// A secondary full-width action beside or below the primary one.
    func termexSecondaryAction() -> some View {
        buttonStyle(.glass)
            .controlSize(.large)
            .buttonSizing(.flexible)
    }
}
