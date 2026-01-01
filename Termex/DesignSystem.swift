import SwiftUI
import UIKit

// MARK: - App Spacing
struct AppSpacing {
    static let xs: CGFloat = 6
    static let s: CGFloat = 10
    static let m: CGFloat = 14
    static let l: CGFloat = 18
    static let xl: CGFloat = 24
    
    // Legacy support
    static let spacing: [CGFloat] = [4, 8, 12, 16, 20, 24, 32]
}

// MARK: - App Radius
struct AppCornerRadius {
    static let card: CGFloat = 16
    static let control: CGFloat = 12
    static let button: CGFloat = 14
    static let pill: CGFloat = 999
    
    // Legacy
    static let cornerRadius: [CGFloat] = [12, 16, 20, 24]
}

// MARK: - App Colors
struct ColorTokens {
    // Base colors (Glassmorphism dark theme)
    static var background: Color { Color(hex: "05050A") } // Very dark, almost black
    static var glassBackground: Color { Color.black.opacity(0.4) }
    
    static var surface: Color { Color.white.opacity(0.08) }
    static var surface2: Color { Color.white.opacity(0.05) }
    static var separator: Color { Color.white.opacity(0.15) }

    // Brand / Functional
    static var accent: Color { Color(hex: "3498DB") } // Driving Blue style
    static var success: Color { Color(hex: "2ECC71") } // Charging Green
    static var warning: Color { Color(hex: "F1C40F") }
    static var error: Color { Color(hex: "E74C3C") }

    // Text
    static var textPrimary: Color { Color.white }
    static var textSecondary: Color { Color.white.opacity(0.65) }
    static var textTertiary: Color { Color.white.opacity(0.4) }

    // Terminal Specific
    static var terminalBackground: Color { Color(hex: "000000") }
    static var terminalForeground: Color { Color(hex: "E0E0E0") }
    
    static var terminalBackgroundUI: UIColor { .black }
    static var terminalForegroundUI: UIColor { UIColor(white: 0.9, alpha: 1) }
}

struct DesignTokens {
    static let spacing = AppSpacing.spacing
    static let cornerRadius = AppCornerRadius.cornerRadius
    static let cardMaterial = Material.ultraThinMaterial
    static let cardStrokeOpacity: CGFloat = 0.2
}

// MARK: - Typography
extension Font {
    static let appTitle = Font.system(size: 28, weight: .bold, design: .rounded)
    static let appHeading = Font.system(size: 20, weight: .semibold, design: .rounded)
    static let appBody = Font.system(size: 16, weight: .regular, design: .default)
    static let appBodyBold = Font.system(size: 16, weight: .semibold, design: .rounded)
    static let appCaption = Font.system(size: 14, weight: .regular, design: .default)
    static let appCaptionBold = Font.system(size: 14, weight: .semibold, design: .rounded)
    
    // Legacy Mapping
    static let title = appTitle
    static let heading = appHeading
    static let body = appBody
    static let bodySemibold = appBodyBold
    static let caption = appCaption
    static let captionSemibold = appCaptionBold
    static let footnote = Font.system(size: 12, weight: .regular)
    static let footnoteSemibold = Font.system(size: 12, weight: .semibold)
}

// MARK: - Glass Components

struct GlassCard<Content: View>: View {
    let content: Content
    let cornerRadius: CGFloat
    
    init(cornerRadius: CGFloat = AppCornerRadius.card, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }
    
    var body: some View {
        content
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.2)) // Tint
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.2), radius: 10, x: 0, y: 5)
    }
}

// MARK: - Legacy / Adapters

struct SurfaceCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GlassCard(cornerRadius: AppCornerRadius.card) {
            content
                .padding(AppSpacing.m)
        }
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
            GlassCard(cornerRadius: AppCornerRadius.card) {
                content
                    .padding(AppSpacing.m)
            }
        }
        .buttonStyle(PressableButtonStyle())
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Rectangle()
            .frame(height: 1)
            .foregroundStyle(ColorTokens.separator)
            .padding(.horizontal, AppSpacing.m)
    }
}

struct InsetGroupedSection<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        GlassCard(cornerRadius: AppCornerRadius.card) {
            VStack(spacing: 0) {
                content
            }
        }
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.appCaptionBold)
            .foregroundStyle(ColorTokens.textSecondary)
            .textCase(.uppercase)
            .padding(.leading, AppSpacing.xs)
            .padding(.bottom, AppSpacing.xs)
    }
}

struct TopTitleHeader: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Text(title)
                .font(.appTitle)
                .foregroundStyle(ColorTokens.textPrimary)
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.appBody)
                    .foregroundStyle(ColorTokens.textSecondary)
            }
        }
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}