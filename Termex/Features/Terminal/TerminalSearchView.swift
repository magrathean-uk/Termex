import SwiftUI
import TerminalKit

struct TerminalSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: TerminalController
    @State private var query = ""
    @State private var hasSearched = false
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var isQueryFocused: Bool
    private var theme: TerminalColorScheme { AppSettings.shared.terminalColorScheme }

    var body: some View {
        ZStack {
            Color(uiColor: theme.backgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                searchField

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
                        if controller.currentSearchResults.isEmpty && hasSearched {
                            Text("No matches")
                                .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                        } else if !controller.currentSearchResults.isEmpty {
                            Text("Match \(controller.currentSearchIndex + 1) of \(controller.currentSearchResults.count)")
                                .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                        }
                    }
                }
                .padding(.horizontal)

                if !hasQuery {
                    Spacer()
                    ContentUnavailableView(
                        "Search Transcript",
                        systemImage: "magnifyingglass",
                        description: Text("Find text in the local transcript captured on this device.")
                    )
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
                    List(controller.currentSearchResults.indices, id: \.self) { index in
                        let match = controller.currentSearchResults[index]
                        Button {
                            _ = controller.selectSearchResult(at: index)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Line \(match.lineIndex + 1)")
                                        .font(TermexDesign.Typography.badge)
                                        .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
                                    if controller.lastVisibleRange.contains(match.lineIndex) {
                                        Text("Visible")
                                            .font(TermexDesign.Typography.badge)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.15))
                                            .foregroundStyle(.blue)
                                            .clipShape(Capsule())
                                    }
                                    if index == controller.currentSearchIndex {
                                        Text("Current")
                                            .font(TermexDesign.Typography.badge)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15))
                                            .foregroundStyle(Color.accentColor)
                                            .clipShape(Capsule())
                                    }
                                }
                                Text(match.preview.isEmpty ? " " : match.preview)
                                    .font(TermexDesign.Typography.body.monospaced())
                                    .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color(uiColor: theme.backgroundColor))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .navigationTitle("Find")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(uiColor: theme.chromeBackgroundColor), for: .navigationBar)
        .toolbarColorScheme(theme.preferredChromeColorScheme, for: .navigationBar)
        .preferredColorScheme(theme.preferredChromeColorScheme)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if hasQuery {
                    Button("Clear") {
                        query = ""
                        controller.resetSearch()
                        hasSearched = false
                        isQueryFocused = true
                    }
                }
            }
        }
        .onAppear {
            let existingQuery = controller.currentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            query = existingQuery
            if !existingQuery.isEmpty {
                runSearch(existingQuery)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                isQueryFocused = existingQuery.isEmpty
            }
        }
        .onChange(of: query) { _, newValue in
            scheduleSearch(for: newValue)
        }
        .onDisappear {
            searchTask?.cancel()
            controller.suspendLiveSearch()
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))

            TextField("Search transcript", text: $query)
                .focused($isQueryFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: theme.chromeElevatedColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(uiColor: theme.chromeBorderColor), lineWidth: 1)
        )
        .padding(.horizontal)
        .padding(.top)
    }

    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func runSearch(_ rawValue: String) {
        let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedValue.isEmpty {
            controller.resetSearch()
            hasSearched = false
            return
        }

        hasSearched = true
        _ = controller.search(for: trimmedValue)
    }

    private func scheduleSearch(for rawValue: String) {
        searchTask?.cancel()

        let trimmedValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else {
            runSearch(rawValue)
            return
        }

        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, trimmedValue == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            runSearch(trimmedValue)
        }
    }
}
