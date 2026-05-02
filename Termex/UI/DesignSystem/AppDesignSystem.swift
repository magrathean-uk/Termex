import SwiftUI

enum TermexDesign {
    enum Typography {
        static let rowTitle: Font = .headline
        static let rowSubtitle: Font = .subheadline
        static let helper: Font = .footnote
        static let badge: Font = .caption2.weight(.semibold)
        static let chromeTitle: Font = .subheadline.weight(.semibold)
        static let chromeMeta: Font = .caption2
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
        static let chromeCircle: CGFloat = 36
        static let fullButtonMinHeight: CGFloat = 50
        static let compactPillMinHeight: CGFloat = 40
    }

    enum Spacing {
        static let xs: CGFloat = 8
        static let s: CGFloat = 12
        static let m: CGFloat = 16
        static let l: CGFloat = 20
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let card: CGFloat = 8
        static let control: CGFloat = 10
        static let field: CGFloat = 8
    }

    static let contentMaxWidth: CGFloat = 560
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
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let meta {
                Text(meta)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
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
                        Circle()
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
                .glassEffect(.regular.tint(tint).interactive(), in: Circle())
        } else {
            content
        }
    }
}
