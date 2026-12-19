import SwiftUI
import TerminalKit

struct TerminalSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: TerminalController
    @State private var query = ""
    @FocusState private var isQueryFocused: Bool
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    var body: some View {
        ZStack {
            Color(uiColor: theme.backgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Button {
                        _ = controller.selectPreviousSearchResult()
                    } label: {
                        Label("Previous", systemImage: "chevron.up")
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.currentSearchResults.isEmpty)

                    Button {
                        _ = controller.selectNextSearchResult()
                    } label: {
                        Label("Next", systemImage: "chevron.down")
                    }
                    .buttonStyle(.bordered)
                    .disabled(controller.currentSearchResults.isEmpty)

                    Spacer()

                    if hasQuery {
                        statusLabel
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)

                revealBanner

                if !hasQuery {
                    Spacer()
                    ContentUnavailableView(
                        "Search Transcript",
                        systemImage: "magnifyingglass",
                        description: Text("Find text in the local transcript captured on this device.")
                    )
                    Spacer()
                } else if controller.searchState == .searching || controller.searchState == .idle {
                    // Idle with a query is the instant before the controller sees the edit: never "No Matches".
                    Spacer()
                    ProgressView("Searching transcript…")
                        .tint(.secondary)
                    Spacer()
                } else if controller.currentSearchResults.isEmpty {
                    Spacer()
                    ContentUnavailableView(
                        "No Matches",
                        systemImage: "magnifyingglass",
                        description: Text("Try a shorter term, command name, hostname, or path.")
                    )
                    Spacer()
                } else {
                    List(Array(controller.currentSearchResults.enumerated()), id: \.element.id) { index, match in
                        Button {
                            _ = controller.selectSearchResult(at: index)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(match.preview.isEmpty ? " " : match.preview)
                                        .font(TermexDesign.Typography.body.monospaced())
                                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if controller.hasSelectedSearchMatch, index == controller.currentSearchIndex {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Current")
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color(uiColor: theme.backgroundColor))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search transcript"
        )
        .searchFocused($isQueryFocused)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Search transcript")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(theme.preferredChromeColorScheme, for: .navigationBar)
        .preferredColorScheme(theme.preferredChromeColorScheme)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .onAppear {
            let existingQuery = controller.currentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            query = existingQuery
            if !existingQuery.isEmpty {
                controller.search(for: existingQuery, debounce: 0)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                isQueryFocused = existingQuery.isEmpty
            }
        }
        .onChange(of: query) { _, newValue in
            // The controller debounces, cancels superseded work and never publishes an older
            // query's results for this one.
            controller.search(for: newValue)
        }
        .onDisappear {
            controller.suspendLiveSearch()
        }
    }

    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch controller.searchState {
        case .idle:
            EmptyView()
        case .searching:
            Text("Searching…")
                .foregroundStyle(.secondary)
        case .noMatches:
            Text("No matches")
                .foregroundStyle(.secondary)
        case .results:
            if controller.hasSelectedSearchMatch {
                Text("Match \(controller.currentSearchIndex + 1) of \(controller.currentSearchResults.count)")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(controller.currentSearchResults.count) matches")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var revealBanner: some View {
        let reveal = controller.searchReveal
        if reveal != .none || controller.selectedSearchMatchWasTrimmed {
            VStack(alignment: .leading, spacing: 8) {
                switch reveal {
                case .none:
                    EmptyView()
                case .liveBuffer:
                    Label("Shown in the terminal", systemImage: "text.cursor")
                        .foregroundStyle(.secondary)
                case .earlierHistory(let match):
                    Label("From earlier history – no longer on the terminal screen", systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                    Text(match.preview)
                        .font(TermexDesign.Typography.body.monospaced())
                        .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                        .textSelection(.enabled)
                }
                if controller.selectedSearchMatchWasTrimmed {
                    Text("The selected match has left the retained history.")
                        .foregroundStyle(.secondary)
                }
                Button("Return to live output") {
                    controller.returnToLiveOutput()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
        }
    }
}
