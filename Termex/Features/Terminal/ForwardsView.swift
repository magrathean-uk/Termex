import Combine
import SSHCore
import SwiftUI

struct ForwardsView: View {
    var viewModel: TerminalSessionViewModel
    var onPreview: ((URL) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var kind: SSHForwardKind = .local
    @State private var bindAddress: String = "127.0.0.1"
    @State private var bindPort: String = ""
    @State private var targetHost: String = ""
    @State private var targetPort: String = ""
    @FocusState private var focusedField: ForwardField?

    var body: some View {
        NavigationStack {
            Form {
                if viewModel.isDemoSession {
                    Section {
                        Label("Demo Mode: forwards are simulated and nothing leaves this device.", systemImage: "sparkles")
                            .font(TermexDesign.Typography.helper)
                            .accessibilityIdentifier("forwards.demoNotice")
                    }
                }

                Section("Forwards") {
                    if viewModel.activeForwards.isEmpty {
                        Text("No forwards.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.activeForwards) { session in
                            HStack {
                                Circle()
                                    .fill(statusColor(for: session.status))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(format(session.forward))
                                        .font(TermexDesign.Typography.rowTitle)
                                    Text("\(session.source.rawValue.capitalized) • \(session.status.rawValue.capitalized)")
                                        .font(TermexDesign.Typography.caption)
                                        .foregroundStyle(.secondary)
                                    if let lastError = session.lastError, !lastError.isEmpty {
                                        Text(lastError)
                                            .font(TermexDesign.Typography.caption)
                                            .foregroundStyle(.red)
                                    }
                                }
                                Spacer()
                                // Several buttons share this Form row; borderless
                                // styles keep a tap from firing all of them.
                                Group {
                                    if let previewURL = ForwardWebPreviewPlanner.previewURL(for: session) {
                                        Button("Preview") {
                                            onPreview?(previewURL)
                                        }
                                    }
                                    if session.requiresRemoteStop {
                                        Button(session.actionTitle) {
                                            Task {
                                                await viewModel.stopForward(session)
                                            }
                                        }
                                    } else {
                                        Button("Retry") {
                                            Task {
                                                let restarted = await viewModel.retryForward(session)
                                                if session.source == .preview,
                                                   let restarted,
                                                   let previewURL = ForwardWebPreviewPlanner.previewURL(for: restarted) {
                                                    onPreview?(previewURL)
                                                }
                                            }
                                        }
                                        Button(session.actionTitle) {
                                            Task {
                                                await viewModel.stopForward(session)
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .onAppear {
                    Task {
                        await viewModel.updateForwardStatus()
                    }
                }
                .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
                    Task {
                        await viewModel.updateForwardStatus()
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
                        .focused($focusedField, equals: .bindAddress)
                        .simultaneousGesture(TapGesture().onEnded { focusedField = .bindAddress })
                        .accessibilityIdentifier("forwards.bindAddress")
                    TextField("Bind Port", text: $bindPort)
                        .keyboardType(.numberPad)
                        .textContentType(.none)
                        .focused($focusedField, equals: .bindPort)
                        .simultaneousGesture(TapGesture().onEnded { focusedField = .bindPort })
                        .accessibilityIdentifier("forwards.bindPort")

                    if kind != .dynamic {
                        TextField("Target Host", text: $targetHost)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.none)
                            .submitLabel(.next)
                            .focused($focusedField, equals: .targetHost)
                            .onSubmit { focusedField = .targetPort }
                            .simultaneousGesture(TapGesture().onEnded { focusedField = .targetHost })
                            .accessibilityIdentifier("forwards.targetHost")
                        TextField("Target Port", text: $targetPort)
                            .keyboardType(.numberPad)
                            .textContentType(.none)
                            .focused($focusedField, equals: .targetPort)
                            .simultaneousGesture(TapGesture().onEnded { focusedField = .targetPort })
                            .accessibilityIdentifier("forwards.targetPort")
                    }

                    Button("Start") {
                        startManualForward()
                    }
                    .accessibilityIdentifier("forwards.start")

                    if kind == .local {
                        Button("Start & Preview") {
                            startManualForward(preview: true)
                        }
                        .accessibilityIdentifier("forwards.startPreview")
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
        .accessibilityIdentifier("terminal.forwardsSheet")
    }

    private func startManualForward(preview: Bool = false) {
        let bindPortValue = Int(bindPort) ?? (preview ? 0 : -1)
        guard bindPortValue >= 0, bindPortValue < 65536 else {
            viewModel.forwardError = "Valid bind port (1-65535) is required."
            return
        }

        var forward = SSHForward(kind: kind, bindAddress: bindAddress.trimmingCharacters(in: .whitespaces), bindPort: bindPortValue)
        if kind != .dynamic {
            let host = targetHost.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty, let targetPortValue = Int(targetPort), targetPortValue > 0, targetPortValue < 65536 else {
                viewModel.forwardError = "Valid target host and port (1-65535) are required."
                return
            }
            forward.targetHost = host
            forward.targetPort = targetPortValue
        }

        Task {
            let session = await viewModel.startForward(forward, source: preview ? .preview : .manual)
            if preview, let session, let url = ForwardWebPreviewPlanner.previewURL(for: session) {
                onPreview?(url)
            }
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

    private func statusColor(for status: ForwardSession.Status) -> Color {
        switch status {
        case .active: return .green
        case .inactive: return .gray
        case .error: return .red
        }
    }
}

private enum ForwardField: Hashable {
    case bindAddress
    case bindPort
    case targetHost
    case targetPort
}
