import SwiftUI

struct TermexPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(minHeight: TermexDesign.Control.fullButtonMinHeight)
            .padding(.horizontal, TermexDesign.Spacing.m)
            .padding(.vertical, 10)
            .foregroundStyle(.white)
            // Accent-tinted glass: a confident, on-brand primary that matches
            // the dashboard's Quick Connect rather than a flat black pill.
            .background {
                RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous)
                    .fill(TermexDesign.Brand.gradient)
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: TermexDesign.Radius.control))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.92 : 1)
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
