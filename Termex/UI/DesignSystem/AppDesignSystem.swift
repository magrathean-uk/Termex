import SwiftUI

enum TermexDesign {
    enum Typography {
        static let display: Font = .system(size: 20, weight: .semibold)
        static let body: Font = .system(size: 15)
        static let caption: Font = .system(size: 12)
        static let rowTitle: Font = body.weight(.semibold)
        static let rowSubtitle: Font = caption
        static let helper: Font = caption
        static let badge: Font = caption.weight(.semibold)
        static let chromeTitle: Font = caption.weight(.semibold)
        static let chromeMeta: Font = caption
        static let sheetTitle: Font = body.weight(.semibold)
        static let action: Font = body.weight(.semibold)
    }

    enum Icon {
        static let toolbar: CGFloat = 17
        static let chrome: CGFloat = 16
        static let inline: CGFloat = 14
        static let feature: CGFloat = 18
        static let emptyState: CGFloat = 32
    }

    enum Control {
        static let minTapSize: CGFloat = 44
        static let chromeCircle: CGFloat = 34
        static let fullButtonMinHeight: CGFloat = 44
        static let compactPillMinHeight: CGFloat = 44
    }

    enum Spacing {
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 20
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let card: CGFloat = 10
        static let control: CGFloat = 8
        static let field: CGFloat = 8
        static let tile: CGFloat = 10
    }

    /// Brand palette + gradients. The accent matches the app icon's azure and
    /// has a brighter dark-mode variant (see AccentColor asset). Use `gradient`
    /// for hero/primary surfaces to give the app a confident identity instead
    /// of flat system fills.
    enum Brand {
        static let accent = Color.accentColor
        static let cyan = Color(red: 0.18, green: 0.78, blue: 0.92)
        static let violet = Color(red: 0.46, green: 0.40, blue: 0.96)

        static var gradient: LinearGradient {
            LinearGradient(
                colors: [accent, violet],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }

        static var heroGradient: LinearGradient {
            LinearGradient(
                colors: [accent.opacity(0.16), cyan.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    /// Soft elevation for cards/tiles. Keep shadows subtle so glass reads as
    /// floating, not heavy.
    enum Elevation {
        static let cardColor = Color.black.opacity(0.04)
        static let cardRadius: CGFloat = 8
        static let cardY: CGFloat = 3
    }

    /// Shared motion language. Use these instead of inline curves so the whole
    /// app feels coherent — see `using-the-motion-tokens` in the design notes.
    enum Motion {
        /// Tactile button / press feedback. Short and snappy.
        static let quick: Animation = .spring(response: 0.22, dampingFraction: 0.78)
        /// Default for content updates: list inserts, value changes, badge toggles.
        static let standard: Animation = .spring(response: 0.32, dampingFraction: 0.86)
        /// Hero transitions: paywall ↔ main, onboarding step changes, sheet entrance.
        static let emphasis: Animation = .spring(response: 0.42, dampingFraction: 0.86)
        /// Close / dismiss easing — directional, slightly faster than entrance.
        static let dismissal: Animation = .easeIn(duration: 0.20)
        /// Slow ambient loops (status pulses, breathing dots).
        static let pulse: Animation = .easeInOut(duration: 1.2).repeatForever(autoreverses: true)
        /// Skeleton / shimmer cadence.
        static let shimmer: Animation = .easeInOut(duration: 1.4).repeatForever(autoreverses: false)
    }

    static let contentMaxWidth: CGFloat = 560
}

/// Animated status dot — pulses while `isPending`, settles to a steady fill otherwise.
/// Use anywhere a connection / activity state is shown (terminal chrome, server rows,
/// transfer toolbar badge).
struct TermexStatusDot: View {
    let color: Color
    var isPending: Bool = false
    var size: CGFloat = 8
    /// Color-only state is invisible to VoiceOver; pass e.g. "Connected".
    var accessibilityLabel: String? = nil

    @State private var pulseScale: CGFloat = 1
    @State private var pulseOpacity: Double = 0.55

    var body: some View {
        ZStack {
            if isPending {
                Circle()
                    .fill(color.opacity(pulseOpacity))
                    .frame(width: size * pulseScale, height: size * pulseScale)
                    .blur(radius: 1.5)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
        .accessibilityHidden(accessibilityLabel == nil)
        .accessibilityLabel(accessibilityLabel ?? "")
        .accessibilityValue(isPending ? "In progress" : "")
        .onAppear { restart() }
        .onChange(of: isPending) { _, _ in restart() }
    }

    private func restart() {
        pulseScale = 1
        pulseOpacity = 0.55
        guard isPending else { return }
        withAnimation(TermexDesign.Motion.pulse) {
            pulseScale = 2.2
            pulseOpacity = 0
        }
    }
}

/// Subtle horizontal shimmer used during auth-in-flight skeleton states.
/// Apply with `.termexShimmer(active:)` — when inactive it's a no-op.
struct TermexShimmerModifier: ViewModifier {
    let active: Bool
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if active {
            content
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0),
                            Color.white.opacity(0.18),
                            Color.white.opacity(0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 140)
                    .offset(x: phase * 220)
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
                )
                .clipped()
                .onAppear {
                    withAnimation(TermexDesign.Motion.shimmer) {
                        phase = 1
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func termexShimmer(active: Bool) -> some View {
        modifier(TermexShimmerModifier(active: active))
    }
}

struct TermexRowLabel: View {
    let title: String
    let subtitle: String?
    var meta: String?
    var warning: String?

    init(_ title: String, subtitle: String? = nil, meta: String? = nil, warning: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.meta = meta
        self.warning = warning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(TermexDesign.Typography.rowTitle)
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(TermexDesign.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let meta {
                Text(meta)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let warning {
                Text(warning)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
    }
}

struct TermexIconButton: View {
    enum Variant {
        case toolbar
        case chrome
        case inline
        case destructive
    }

    let systemName: String
    var variant: Variant = .toolbar
    var foreground: Color?
    var background: Color?
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(resolvedForeground)
                .frame(width: circleSize, height: circleSize)
                .modifier(TermexIconGlassModifier(tint: resolvedBackground))
                .overlay {
                    if resolvedBackground != nil {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
                    }
                }
                .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var iconSize: CGFloat {
        switch variant {
        case .toolbar:
            return TermexDesign.Icon.toolbar
        case .chrome:
            return TermexDesign.Icon.chrome
        case .inline, .destructive:
            return TermexDesign.Icon.inline
        }
    }

    private var circleSize: CGFloat {
        switch variant {
        case .chrome, .destructive:
            return TermexDesign.Control.chromeCircle
        case .toolbar:
            return TermexDesign.Control.minTapSize
        case .inline:
            return TermexDesign.Control.compactPillMinHeight
        }
    }

    private var resolvedForeground: Color {
        if let foreground { return foreground }
        switch variant {
        case .destructive:
            return .red
        default:
            return .secondary
        }
    }

    private var resolvedBackground: Color? {
        if let background { return background }
        switch variant {
        case .chrome, .destructive:
            return Color(.secondarySystemBackground)
        case .toolbar, .inline:
            return nil
        }
    }
}

private struct TermexIconGlassModifier: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        if let tint {
            content
                .termexGlassSurface(cornerRadius: 7, tint: tint, interactive: true)
        } else {
            content
        }
    }
}
