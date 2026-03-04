import SwiftUI

struct ExtraKeysSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var enabledIDs: Set<String> = []
    @State private var orderedKeys: [ExtraKey] = []

    var body: some View {
        List {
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
                Button("Reset to Defaults") {
                    orderedKeys = ExtraKey.allCases
                    enabledIDs = Set(ExtraKey.defaultKeys.map(\.rawValue))
                    save()
                }
                .foregroundStyle(.red)
            }
        }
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
}
