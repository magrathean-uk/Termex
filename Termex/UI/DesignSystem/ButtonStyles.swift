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
            .background(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .fill(background)
            )
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.9 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
            .background(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .stroke(Color(.separator).opacity(0.2), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
