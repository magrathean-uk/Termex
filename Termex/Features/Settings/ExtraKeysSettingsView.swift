import SwiftUI

struct ExtraKeysSettingsView: View {
    private var settings = AppSettings.shared
    @State private var enabledIDs: Set<String> = []
    @State private var orderedKeys: [ExtraKey] = []

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Accessory Bar Preview")
                        .font(.headline)
                    Text("Keep the most useful shell keys close. The terminal bar follows your current terminal theme.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    ExtraKeysView(ctrlMode: .inactive, altMode: .inactive) { _, _ in }
                        .allowsHitTesting(false)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
                        )
                }
                .padding(.vertical, 4)
            }

            Section("Presets") {
                ForEach(ExtraKeyPreset.allCases) { preset in
                    Button {
                        applyPreset(preset)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.label)
                                .font(.headline)
                            Text(preset.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("settings.extraKeys.preset.\(preset.rawValue)")
                }
            }

            Section {
                ForEach(orderedKeys, id: \.rawValue) { key in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(key.label)
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { enabledIDs.contains(key.rawValue) },
                            set: { enabled in
                                if enabled {
                                    enabledIDs.insert(key.rawValue)
                                } else {
                                    enabledIDs.remove(key.rawValue)
                                }
                                save()
                            }
                        ))
                        .labelsHidden()
                    }
                }
                .onMove { from, to in
                    orderedKeys.move(fromOffsets: from, toOffset: to)
                    save()
                }
            } footer: {
                Text("Drag to reorder. Enabled keys appear in the terminal accessory bar.")
            }

            Section {
                LabeledContent("Esc") {
                    Text("Send Escape")
                }
                LabeledContent("Cmd-R") {
                    Text("Reconnect")
                }
                LabeledContent("Cmd-W") {
                    Text("Disconnect")
                }
                LabeledContent("Cmd-F") {
                    Text("Search Transcript")
                }
                LabeledContent("Cmd-Shift-F") {
                    Text("Forwards")
                }
                LabeledContent("Cmd-Shift-E") {
                    Text("Export Diagnostics")
                }
            } header: {
                Text("Hardware Keyboard")
            } footer: {
                Text("These shortcuts work well on iPad and external keyboards even when the extra key bar is hidden.")
            }

            Section {
                Button("Reset to Defaults") {
                    orderedKeys = ExtraKey.allCases
                    enabledIDs = Set(ExtraKey.defaultKeys.map(\.rawValue))
                    save()
                }
                .foregroundStyle(.red)
            }
        }
        .listSectionSpacing(18)
        .navigationTitle("Extra Keys")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { load() }
    }

    private func load() {
        let savedIDs = settings.extraKeyIDs
        enabledIDs = Set(savedIDs)
        // Build ordered list: saved enabled keys first (in saved order), then remaining keys
        var ordered: [ExtraKey] = savedIDs.compactMap { ExtraKey(rawValue: $0) }
        let remaining = ExtraKey.allCases.filter { !enabledIDs.contains($0.rawValue) }
        ordered.append(contentsOf: remaining)
        orderedKeys = ordered
    }

    private func save() {
        settings.extraKeyIDs = orderedKeys
            .filter { enabledIDs.contains($0.rawValue) }
            .map(\.rawValue)
    }

    private func applyPreset(_ preset: ExtraKeyPreset) {
        enabledIDs = Set(preset.keys.map(\.rawValue))
        let remaining = ExtraKey.allCases.filter { !enabledIDs.contains($0.rawValue) }
        orderedKeys = preset.keys + remaining
        save()
    }
}
