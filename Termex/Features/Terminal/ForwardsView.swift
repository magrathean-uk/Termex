import SSHCore
import SwiftUI

struct ForwardsView: View {
    @ObservedObject var viewModel: TerminalSessionViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: SSHForwardKind = .local
    @State private var bindAddress: String = "127.0.0.1"
    @State private var bindPort: String = ""
    @State private var targetHost: String = ""
    @State private var targetPort: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Active Forwards") {
                    if viewModel.activeForwards.isEmpty {
                        Text("No active forwards.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.activeForwards) { session in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(format(session.forward))
                                        .font(.headline)
                                    Text(session.source.rawValue.capitalized)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Stop") {
                                    Task {
                                        await viewModel.stopForward(session)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Add Forward") {
                    Picker("Kind", selection: $kind) {
                        Text("Local").tag(SSHForwardKind.local)
                        Text("Remote").tag(SSHForwardKind.remote)
                        Text("Dynamic").tag(SSHForwardKind.dynamic)
                    }
                    TextField("Bind Address", text: $bindAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.none)
                    TextField("Bind Port", text: $bindPort)
                        .keyboardType(.numberPad)
                        .textContentType(.none)

                    if kind != .dynamic {
                        TextField("Target Host", text: $targetHost)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.none)
                        TextField("Target Port", text: $targetPort)
                            .keyboardType(.numberPad)
                            .textContentType(.none)
                    }

                    Button("Start") {
                        startManualForward()
                    }
                }

                if let error = viewModel.forwardError {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Forwards")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func startManualForward() {
        guard let bindPortValue = Int(bindPort) else {
            viewModel.forwardError = "Bind port is required."
            return
        }

        var forward = SSHForward(kind: kind, bindAddress: bindAddress, bindPort: bindPortValue)
        if kind != .dynamic {
            guard !targetHost.isEmpty, let targetPortValue = Int(targetPort) else {
                viewModel.forwardError = "Target host and port are required."
                return
            }
            forward.targetHost = targetHost
            forward.targetPort = targetPortValue
        }

        Task {
            await viewModel.startForward(forward, source: .manual)
        }
    }

    private func format(_ forward: SSHForward) -> String {
        switch forward.kind {
        case .local:
            return
                "L \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .remote:
            return
                "R \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .dynamic:
            return "D \(forward.bindAddress):\(forward.bindPort)"
        }
    }
}
