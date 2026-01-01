import SwiftUI

struct SwipeActionRow<Content: View>: View {
    struct Action: Identifiable {
        let id = UUID()
        let title: String
        let systemImage: String
        let tint: Color
        let handler: () -> Void
    }

    private let leadingActions: [Action]
    private let trailingActions: [Action]
    private let contentBackground: Color?
    private let cornerRadius: CGFloat
    private let content: Content

    @State private var offset: CGFloat = 0
    @GestureState private var dragOffset: CGFloat = 0

    private let actionWidth: CGFloat = 84

    init(
        leadingActions: [Action] = [],
        trailingActions: [Action] = [],
        contentBackground: Color? = nil,
        cornerRadius: CGFloat = DesignTokens.cornerRadius[0],
        @ViewBuilder content: () -> Content
    ) {
        self.leadingActions = leadingActions
        self.trailingActions = trailingActions
        self.contentBackground = contentBackground
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        ZStack {
            actionBackground
                .opacity(isRevealing ? 1 : 0)

            content
                .background(contentBackground ?? Color.clear)
                .offset(x: currentOffset)
                .allowsHitTesting(offset == 0)
        }
        .animation(.easeOut(duration: 0.2), value: offset)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .simultaneousGesture(dragGesture)
        .overlay(closeOverlay)
    }

    private var currentOffset: CGFloat {
        clamp(offset + dragOffset)
    }

    private var isRevealing: Bool {
        abs(currentOffset) > 1
    }

    private var leadingWidth: CGFloat {
        CGFloat(leadingActions.count) * actionWidth
    }

    private var trailingWidth: CGFloat {
        CGFloat(trailingActions.count) * actionWidth
    }

    private var actionBackground: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(leadingActions) { action in
                    actionButton(action)
                }
            }

            Spacer()

            HStack(spacing: 0) {
                ForEach(trailingActions) { action in
                    actionButton(action)
                }
            }
        }
    }

    private func actionButton(_ action: Action) -> some View {
        Button {
            action.handler()
            close()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 16, weight: .semibold))
                Text(action.title)
                    .font(.captionSemibold)
            }
            .foregroundStyle(Color.white)
            .frame(width: actionWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(action.tint)
    }

    private var closeOverlay: some View {
        Group {
            if offset != 0 {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        close()
                    }
            }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($dragOffset) { value, state, _ in
                guard isHorizontal(value) else { return }
                let raw = offset + value.translation.width
                let clamped = clamp(raw)
                state = clamped - offset
            }
            .onEnded { value in
                guard isHorizontal(value) else { return }
                let raw = offset + value.translation.width
                let leadingThreshold = leadingWidth * 0.4
                let trailingThreshold = trailingWidth * 0.4

                if raw > leadingThreshold, leadingWidth > 0 {
                    offset = leadingWidth
                } else if raw < -trailingThreshold, trailingWidth > 0 {
                    offset = -trailingWidth
                } else {
                    offset = 0
                }
            }
    }

    private func isHorizontal(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.width) > abs(value.translation.height)
    }

    private func clamp(_ value: CGFloat) -> CGFloat {
        let minOffset = -trailingWidth
        let maxOffset = leadingWidth
        return min(max(value, minOffset), maxOffset)
    }

    private func close() {
        offset = 0
    }
}
