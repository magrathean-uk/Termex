import SwiftUI

// MARK: - Colors

extension Color {
    static let appBackgroundStart = Color(hex: "0F172A") // Deep Navy
    static let appBackgroundEnd = Color(hex: "1E1B4B")   // Deep Purple
    
    static let semanticGreen = Color(hex: "10B981")
    static let semanticYellow = Color(hex: "F59E0B")
    static let semanticRed = Color(hex: "EF4444")
    static let semanticBlue = Color(hex: "3B82F6")
    
    static let cardBackgroundDark = Color.white.opacity(0.05)
    static let cardBackgroundLight = Color(.secondarySystemBackground)
    
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.7)
    static let textTertiary = Color.white.opacity(0.5)
}


// MARK: - Typography

enum AppTypography {
    static let largeTitle = Font.system(.largeTitle, design: .default).weight(.bold)
    static let title = Font.system(.title, design: .default).weight(.semibold)
    static let title2 = Font.system(.title2, design: .default).weight(.semibold)
    static let title3 = Font.system(.title3, design: .default).weight(.semibold)
    static let headline = Font.system(.headline, design: .default).weight(.semibold)
    static let body = Font.system(.body, design: .default)
    static let subheadline = Font.system(.subheadline, design: .default)
    static let footnote = Font.system(.footnote, design: .default)
    static let caption = Font.system(.caption, design: .default)
    static let caption2 = Font.system(.caption2, design: .default)
    
    static let metricNumber = Font.system(.title2, design: .monospaced).weight(.bold)
    static let metricLabel = Font.system(.caption, design: .default).weight(.medium)
    static let code = Font.system(.caption, design: .monospaced)
}

// MARK: - Components

struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [.appBackgroundStart, .appBackgroundEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    let content: Content
    
    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    
    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.thinMaterial)
                    .opacity(colorScheme == .dark ? 0.6 : 0.8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.1 : 0.2), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05), radius: 10, x: 0, y: 4)
    }
}

extension View {
    func glassCardStyle(padding: CGFloat = 16) -> some View {
        GlassCard(padding: padding) { self }
    }
}

struct MetricTile: View {
    let title: String
    let icon: String
    let value: String
    let subtitle: String?
    let progress: Double?
    let color: Color
    var action: (() -> Void)? = nil
    
    var body: some View {
        Button(action: { action?() }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: icon)
                        .font(.headline)
                        .foregroundStyle(color)
                    Spacer()
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(value)
                        .font(AppTypography.metricNumber)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    
                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                
                if let progress = progress {
                    ProgressView(value: progress)
                        .tint(color)
                        .scaleEffect(x: 1, y: 0.5, anchor: .center)
                }
            }
        }
        .buttonStyle(PlainButtonStyle())
        .glassCardStyle(padding: 12)
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil
    
    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.caption2.bold())
            }
            Text(text)
                .font(.caption.bold())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(0.3), lineWidth: 0.5)
        )
    }
}

struct ListRow<Content: View>: View {
    let content: Content
    var action: (() -> Void)?
    
    init(@ViewBuilder content: () -> Content, action: (() -> Void)? = nil) {
        self.content = content()
        self.action = action
    }
    
    var body: some View {
        Button(action: { action?() }) {
            HStack {
                content
                Spacer()
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary.opacity(0.5))
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }
}

struct AppSegmentedControl<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    
    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .padding(4)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
    }
}


// MARK: - Scroll Offset tracking

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

extension View {
    func onScrollOffset(in space: String, perform: @escaping (CGFloat) -> Void) -> some View {
        self
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(key: ScrollOffsetPreferenceKey.self, value: geo.frame(in: .named(space)).minY)
                }
            )
            .onPreferenceChange(ScrollOffsetPreferenceKey.self, perform: perform)
    }
    
    func hapticRefreshable(action: @escaping () async -> Void) -> some View {
        self.refreshable {
            // HapticManager.lightTap() // Simplified for minimal design
            await action()
            // HapticManager.success() // Simplified for minimal design
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
