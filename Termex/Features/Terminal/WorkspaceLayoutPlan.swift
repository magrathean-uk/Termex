import CoreGraphics
import Foundation

/// Pure sizing rules for the multi-pane workspace. The arrangement is chosen from the space
/// the window really offers, so one pane fills it and no track is left empty.
struct WorkspaceLayoutPlan: Equatable {
    enum Arrangement: Equatable {
        case single
        case sideBySide
        case stacked
        /// Two panes on top and one spanning the row below.
        case twoOverOne
        case grid
        /// One pane at a time, chosen with the switcher. Every pane stays alive.
        case focused
    }

    static let minimumPaneWidth: CGFloat = 120
    static let minimumPaneHeight: CGFloat = 120
    /// Columns a pane needs to be usable as a terminal at the current font.
    static let minimumColumns = 40
    static let spacing: CGFloat = 8
    static let padding: CGFloat = 8

    let arrangement: Arrangement
    /// One frame per pane, in pane order, inside the padded area.
    let frames: [CGRect]
    let contentInsets: CGFloat

    var isFocusedPresentation: Bool { arrangement == .focused }

    /// Narrowest pane that still gives `minimumColumns` at this font size (cell width is about 0.6 em).
    static func minimumWidth(fontSize: CGFloat) -> CGFloat {
        max(minimumPaneWidth, (CGFloat(minimumColumns) * fontSize * 0.6).rounded(.up))
    }

    /// `decisionSize` picks the arrangement and must not include the keyboard inset, so raising the
    /// keyboard never flips the choice. `size` is the space actually available for the frames.
    static func make(
        size: CGSize,
        decisionSize: CGSize,
        paneCount: Int,
        minimumWidth: CGFloat = minimumPaneWidth
    ) -> WorkspaceLayoutPlan {
        let count = max(0, paneCount)
        let arrangement = arrangement(for: decisionSize, paneCount: count, minimumWidth: minimumWidth)
        let area = CGSize(
            width: max(0, size.width - padding * 2),
            height: max(0, size.height - padding * 2)
        )
        return WorkspaceLayoutPlan(
            arrangement: arrangement,
            frames: frames(for: arrangement, in: area, count: count),
            contentInsets: padding
        )
    }

    static func arrangement(for decisionSize: CGSize, paneCount: Int, minimumWidth: CGFloat) -> Arrangement {
        let w = max(0, decisionSize.width - padding * 2)
        let h = max(0, decisionSize.height - padding * 2)
        let halfW = (w - spacing) / 2
        let halfH = (h - spacing) / 2
        switch paneCount {
        case ...1:
            return .single
        case 2:
            if halfW >= minimumWidth && h >= minimumPaneHeight { return .sideBySide }
            if w >= minimumWidth && halfH >= minimumPaneHeight { return .stacked }
            return .focused
        default:
            if halfW >= minimumWidth && halfH >= minimumPaneHeight {
                return paneCount == 3 ? .twoOverOne : .grid
            }
            return .focused
        }
    }

    static func frames(for arrangement: Arrangement, in area: CGSize, count: Int) -> [CGRect] {
        let w = area.width
        let h = area.height
        let s = spacing
        let halfW = max(0, (w - s) / 2)
        let halfH = max(0, (h - s) / 2)
        let origin = CGPoint(x: padding, y: padding)
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: origin.x + x, y: origin.y + y, width: width, height: height)
        }
        switch arrangement {
        case .single, .focused:
            return Array(repeating: rect(0, 0, w, h), count: count)
        case .sideBySide:
            return (0..<count).map { rect(CGFloat($0) * (halfW + s), 0, halfW, h) }
        case .stacked:
            return (0..<count).map { rect(0, CGFloat($0) * (halfH + s), w, halfH) }
        case .twoOverOne:
            return [
                rect(0, 0, halfW, halfH),
                rect(halfW + s, 0, halfW, halfH),
                rect(0, halfH + s, w, halfH)
            ].prefix(count).map { $0 }
        case .grid:
            return (0..<count).map { rect(CGFloat($0 % 2) * (halfW + s), CGFloat($0 / 2) * (halfH + s), halfW, halfH) }
        }
    }
}

/// Which pane receives the shared accessory keys and shows the focus rule.
enum WorkspaceFocusTarget {
    /// The pane holding the keyboard wins; otherwise the last one that had it; otherwise the first.
    /// Pointer position is never an input, so hovering cannot move keystrokes.
    static func resolve(keyboardFocused: UUID?, lastFocused: UUID?, members: [UUID]) -> UUID? {
        if let keyboardFocused, members.contains(keyboardFocused) { return keyboardFocused }
        if let lastFocused, members.contains(lastFocused) { return lastFocused }
        return members.first
    }

    /// The pane in front when only one fits. An unavailable member can be chosen, so that the user can remove
    /// it, but it never comes to the front by itself while another member is available.
    static func front(keyboardFocused: UUID?, lastFocused: UUID?, members: [UUID], available: [UUID]) -> UUID? {
        for id in [keyboardFocused, lastFocused] {
            if let id, members.contains(id) { return id }
        }
        return available.first ?? members.first
    }

    /// The members this window may send keys to. A terminal that another window owns shows only a notice
    /// here; one that no window owns yet is about to be claimed and counts.
    static func reachable(_ members: [UUID], scene: String, owner: (UUID) -> String?) -> [UUID] {
        members.filter { (owner($0) ?? scene) == scene }
    }

    /// True when the pane in use cannot receive a snippet and the only pane that can is another one, which
    /// the confirmation sheet would select by itself.
    static func snippetWouldChangeTarget(focused: UUID?, recipients: [UUID]) -> Bool {
        guard let focused else { return false }
        return recipients.count == 1 && recipients[0] != focused
    }
}

/// Which members get a pane when a workspace has more of them than the device shows.
enum WorkspacePaneLimit {
    /// The first members, in order. A `preferred` member beyond the limit takes the last place.
    static func shown(members: [UUID], preferred: UUID?, limit: Int) -> [UUID] {
        let first = Array(members.prefix(limit))
        guard let preferred, members.contains(preferred), !first.contains(preferred) else { return first }
        return Array(first.dropLast()) + [preferred]
    }

    /// The count under the title, for example "2 of 4 sessions" or "2 of 3 sessions shown".
    static func summary(members: Int, unavailable: Int, limit: Int) -> String {
        let count = members > limit
            ? "\(limit) of \(members) sessions shown"
            : "\(members) of \(limit) sessions"
        return unavailable > 0 ? "\(count), \(unavailable) unavailable" : count
    }
}
