import SwiftUI
import UIKit

// MARK: - Design Tokens

struct DesignTokens {
    // Spacing: 4pt grid system
    static let spacing: [CGFloat] = [4, 8, 12, 16, 20, 24, 32]

    // Corner radius: consistent across components
    static let cornerRadius: [CGFloat] = [12, 16, 20, 24]

    // Materials and effects
    static let cardMaterial = Material.ultraThinMaterial
    static let cardStrokeOpacity: CGFloat = 0.1
}

// MARK: - Color Tokens

struct ColorTokens {
    // Base colors
    static var background: Color { Color(hex: "0B0F1A") }
    static var surface: Color { Color.white.opacity(0.06) }
    static var surface2: Color { Color.white.opacity(0.04) }
    static var separator: Color { Color.white.opacity(0.1) }

    // Text colors
    static var textPrimary: Color { Color.white }
    static var textSecondary: Color { Color.white.opacity(0.7) }
    static var accent: Color { Color(hex: "4CD7C9") }

    // Terminal colors
    static var terminalBackground: Color { Color(UIColor.systemBackground) }
    static var terminalForeground: Color { Color(UIColor.label) }

    static var terminalBackgroundUI: UIColor { .systemBackground }
    static var terminalForegroundUI: UIColor { .label }
}

// MARK: - Typography

extension Font {
    // Title hierarchy
    static let title = Font.system(size: 28, weight: .bold)
    static let heading = Font.system(size: 20, weight: .semibold)

    // Body text
    static let body = Font.system(size: 16, weight: .regular)
    static let bodySemibold = Font.system(size: 16, weight: .semibold)

    // Supporting text
    static let caption = Font.system(size: 14, weight: .regular)
    static let captionSemibold = Font.system(size: 14, weight: .semibold)
    static let footnote = Font.system(size: 12, weight: .regular)
    static let footnoteSemibold = Font.system(size: 12, weight: .semibold)
}

// MARK: - Reusable Components

struct SurfaceCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(DesignTokens.spacing[2])
            .background(ColorTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cornerRadius[0]))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.cornerRadius[0])
                    .stroke(ColorTokens.separator, lineWidth: 1)
            )
    }
}

struct ServerRowCard<Content: View>: View {
    let leading: AnyView?
    let content: Content
    let trailing: AnyView?
    let action: (() -> Void)?

    init(
        @ViewBuilder leading: () -> some View = { EmptyView() },
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> some View = { EmptyView() },
        action: (() -> Void)? = nil
    ) {
        self.leading = AnyView(leading())
        self.content = content()
        self.trailing = AnyView(trailing())
        self.action = action
    }

    var body: some View {
        Button(action: action ?? {}) {
            HStack(spacing: DesignTokens.spacing[2]) {
                leading
                content
                Spacer()
                trailing
            }
            .padding(.vertical, DesignTokens.spacing[1])
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct PrimaryActionCard<Content: View>: View {
    let action: () -> Void
    let content: Content

    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            SurfaceCard {
                content
            }
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.captionSemibold)
            .foregroundStyle(ColorTokens.textSecondary)
            .textCase(.uppercase)
            .padding(.bottom, DesignTokens.spacing[0])
    }
}

struct TopTitleHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[0]) {
            Text(title)
                .font(.title)
                .foregroundStyle(ColorTokens.textPrimary)
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(ColorTokens.textSecondary)
            }
        }
    }
}

struct InsetGroupedSection<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: DesignTokens.spacing[1]) {
            content
        }
        .padding(DesignTokens.spacing[2])
        .background(ColorTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cornerRadius[0]))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.cornerRadius[0])
                .stroke(ColorTokens.separator, lineWidth: 1)
        )
    }
}

struct PillSegmentedControl: View {
    let options: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: DesignTokens.spacing[1]) {
            ForEach(options.indices, id: \.self) { index in
                Button(action: { selection = index }) {
                    Text(options[index])
                        .font(.captionSemibold)
                         .foregroundStyle(.white)
                         .padding(.horizontal, DesignTokens.spacing[2])
                         .padding(.vertical, DesignTokens.spacing[0])
                         .background(
                             Capsule()
                                 .fill(ColorTokens.surface)
                         )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct CompactToolbarStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    content
                }
            }
    }
}
