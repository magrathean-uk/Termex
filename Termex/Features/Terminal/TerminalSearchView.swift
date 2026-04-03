import SwiftUI
import TerminalKit

struct TerminalSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var controller: TerminalController
    @State private var query = ""

    var body: some View {
        VStack(spacing: 16) {
            TextField("Search transcript", text: $query)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal)
                .padding(.top)
                .onAppear {
                    query = controller.currentSearchQuery
                    if !query.isEmpty {
                        _ = controller.search(for: query)
                    }
                }
                .onChange(of: query) { _, newValue in
                    _ = controller.search(for: newValue)
                }

            HStack(spacing: 12) {
                Button {
                    _ = controller.selectPreviousSearchResult()
                } label: {
                    Label("Previous", systemImage: "chevron.up")
                }
                .disabled(controller.currentSearchResults.isEmpty)

                Button {
                    _ = controller.selectNextSearchResult()
                } label: {
                    Label("Next", systemImage: "chevron.down")
                }
                .disabled(controller.currentSearchResults.isEmpty)

                Spacer()

                if controller.currentSearchResults.isEmpty {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "No matches")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Match \(controller.currentSearchIndex + 1) of \(controller.currentSearchResults.count)")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)

            if controller.currentSearchResults.isEmpty {
                Spacer()
                ContentUnavailableView(
                    "No Matches",
                    systemImage: "magnifyingglass",
                    description: Text("Searches run against the terminal transcript captured on this device.")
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
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                if controller.lastVisibleRange.contains(match.lineIndex) {
                                    Text("Visible")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.blue.opacity(0.15))
                                        .foregroundStyle(.blue)
                                        .clipShape(Capsule())
                                }
                                if index == controller.currentSearchIndex {
                                    Text("Current")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.15))
                                        .foregroundStyle(Color.accentColor)
                                        .clipShape(Capsule())
                                }
                            }
                            Text(match.preview.isEmpty ? " " : match.preview)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Find")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if !controller.currentSearchResults.isEmpty {
                    Button("Clear") {
                        query = ""
                        controller.resetSearch()
                    }
                }
            }
        }
    }
}
