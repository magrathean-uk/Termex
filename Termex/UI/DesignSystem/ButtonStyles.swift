import SwiftUI

struct TermexPrimaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let background = colorScheme == .dark ? Color.white : Color.black
        let foreground = colorScheme == .dark ? Color.black : Color.white

        configuration.label
            .font(.headline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
            .padding(.horizontal, TermexDesign.Spacing.m)
            .padding(.vertical, 10)
            .foregroundStyle(foreground)
            .termexGlassSurface(cornerRadius: TermexDesign.Radius.control, tint: background, interactive: true)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(TermexDesign.Motion.quick, value: configuration.isPressed)
    }
}

struct TermexSecondaryButtonStyle: ButtonStyle {
    var isEmphasized: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
            .padding(.horizontal, TermexDesign.Spacing.m)
            .padding(.vertical, 10)
            .foregroundStyle(isEmphasized ? Color.green : .primary)
            .termexGlassSurface(cornerRadius: TermexDesign.Radius.control, tint: Color(.secondarySystemBackground), interactive: true)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(TermexDesign.Motion.quick, value: configuration.isPressed)
    }
}
