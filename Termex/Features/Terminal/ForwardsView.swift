import Foundation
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
    /// True while a start from the form is under way, so that a second tap cannot start it twice.
    @State private var isStarting = false
    /// Rows whose Retry or Stop is under way.
    @State private var busyForwardIDs: Set<UUID> = []
    @State private var previewWaits = ForwardPreviewWaits()
    /// A start that would let other devices in and waits for the user's consent.
    @State private var pendingStart: ForwardStart?
    @FocusState private var focusedField: ForwardField?

    var body: some View {
        NavigationStack {
            Form {
                if viewModel.isDemoSession {
                    Section {
                        Label("Demo Mode: forwards are simulated. No connection to a server is opened.", systemImage: "sparkles")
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
                            forwardRow(session)
                        }
                    }
                }

                Section {
                    Picker("Kind", selection: $kind) {
                        Text("Local").tag(SSHForwardKind.local)
                        Text("Remote").tag(SSHForwardKind.remote)
                        Text("Dynamic (SOCKS5)").tag(SSHForwardKind.dynamic)
                    }
                    LabeledContent("Bind Address") {
                        TextField("127.0.0.1", text: $bindAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.none)
                            .focused($focusedField, equals: .bindAddress)
                            .simultaneousGesture(TapGesture().onEnded { focusedField = .bindAddress })
                            .accessibilityIdentifier("forwards.bindAddress")
                    }
                    // Simulated forwards open nothing to the network.
                    if !viewModel.isDemoSession {
                        ForwardExposureWarning(bindAddress: bindAddress, listensOnServer: kind == .remote)
                    }
                    LabeledContent("Bind Port") {
                        TextField("Port", text: $bindPort)
                            .keyboardType(.numberPad)
                            .textContentType(.none)
                            .focused($focusedField, equals: .bindPort)
                            .simultaneousGesture(TapGesture().onEnded { focusedField = .bindPort })
                            .accessibilityIdentifier("forwards.bindPort")
                    }

                    if kind != .dynamic {
                        LabeledContent("Target Host") {
                            TextField("127.0.0.1", text: $targetHost)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.none)
                                .submitLabel(.next)
                                .focused($focusedField, equals: .targetHost)
                                .onSubmit { focusedField = .targetPort }
                                .simultaneousGesture(TapGesture().onEnded { focusedField = .targetHost })
                                .accessibilityIdentifier("forwards.targetHost")
                        }
                        LabeledContent("Target Port") {
                            TextField("Port", text: $targetPort)
                                .keyboardType(.numberPad)
                                .textContentType(.none)
                                .focused($focusedField, equals: .targetPort)
                                .simultaneousGesture(TapGesture().onEnded { focusedField = .targetPort })
                                .accessibilityIdentifier("forwards.targetPort")
                        }
                    }

                    Button {
                        startManualForward()
                    } label: {
                        HStack {
                            Text("Start")
                            if isStarting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isStarting)
                    .accessibilityIdentifier("forwards.start")

                    if kind == .local {
                        Button("Start & Preview") {
                            startManualForward(preview: true)
                        }
                        .disabled(isStarting)
                        .accessibilityIdentifier("forwards.startPreview")
                    }
                } header: {
                    Text("Add Forward")
                } footer: {
                    if kind == .dynamic {
                        Text(Self.socksHint(bindAddress: bindAddress, bindPort: bindPort))
                    }
                }

                if let error = viewModel.forwardError {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }
            // Refresh only while this sheet is presented; the task is cancelled on dismissal.
            .task {
                while !Task.isCancelled {
                    await viewModel.updateForwardStatus()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            .onDisappear {
                previewWaits.cancelAll()
            }
            .alert(
                "Let Other Devices Use This Forward?",
                isPresented: Binding(
                    get: { pendingStart != nil },
                    set: { if !$0 { pendingStart = nil } }
                ),
                presenting: pendingStart
            ) { start in
                Button("Start Anyway", role: .destructive) {
                    ForwardExposureApproval.approve(start.forward, serverID: viewModel.server.id)
                    perform(start)
                }
                Button("Cancel", role: .cancel) {}
            } message: { start in
                Text(ForwardExposureApproval.question(for: start.forward))
            }
            .navigationTitle("Forwards")
            .screenTitleStyle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("terminal.forwardsSheet")
    }

    private func forwardRow(_ session: ForwardSession) -> some View {
        HStack {
            Circle()
                .fill(statusColor(for: session.status))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(session.directionTitle) • \(session.status.rawValue.capitalized)")
                    .font(TermexDesign.Typography.rowTitle)
                Text("Listening: \(session.listeningDescription)")
                    .font(TermexDesign.Typography.metadata)
                    .monospacedDigit()
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                Text("To: \(session.destinationDescription)")
                    .font(TermexDesign.Typography.metadata)
                    .monospacedDigit()
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
                Text(SavedForwards.contains(session.forward, in: viewModel.server)
                    ? "Source: \(session.source.rawValue.capitalized) • Saved to Server"
                    : "Source: \(session.source.rawValue.capitalized)")
                    .font(TermexDesign.Typography.metadata)
                    .foregroundStyle(.secondary)
                if session.status == .active, session.forward.acceptsOtherDevices, !viewModel.isDemoSession {
                    Label("Reachable from other devices on your network", systemImage: "exclamationmark.triangle.fill")
                        .font(TermexDesign.Typography.metadata)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("forwards.reachable")
                }
                if let lastError = session.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(TermexDesign.Typography.metadata)
                        .foregroundStyle(.red)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            // Several buttons share this Form row; borderless
            // styles keep a tap from firing all of them.
            Group {
                if let previewURL = ForwardWebPreviewPlanner.previewURL(for: session) {
                    Button("Preview") {
                        onPreview?(previewURL)
                    }
                }
                if !session.requiresRemoteStop {
                    Button(session.isStoppedByUser ? "Start" : "Retry") {
                        request(.retry(session))
                    }
                }
                Button(session.actionTitle) {
                    stop(session)
                }
            }
            .buttonStyle(.borderless)
            .disabled(busyForwardIDs.contains(session.id))
        }
        .contextMenu {
            saveButton(for: session)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            saveButton(for: session)
                .tint(.blue)
        }
    }

    @ViewBuilder
    private func saveButton(for session: ForwardSession) -> some View {
        if SavedForwards.canSave(session, to: viewModel.server) {
            Button("Save to Server", systemImage: "square.and.arrow.down") {
                do {
                    try SavedForwards.save(session.forward, to: viewModel.server)
                } catch {
                    viewModel.forwardError = "The forward could not be saved. \(error.localizedDescription)"
                }
            }
            .accessibilityIdentifier("forwards.saveToServer")
        }
    }

    private func startManualForward(preview: Bool = false) {
        guard var bindPortValue = Self.bindPort(from: bindPort, preview: preview) else {
            viewModel.forwardError = "Valid bind port (1-65535) is required."
            return
        }
        if bindPortValue == 0, viewModel.isDemoSession {
            // Nothing binds a simulated forward, so nobody else would choose the free port.
            bindPortValue = Int.random(in: 49_152...65_535)
        }

        let address = bindAddress.trimmingCharacters(in: .whitespaces)
        var forward = SSHForward(kind: kind, bindAddress: address.isEmpty ? "127.0.0.1" : address, bindPort: bindPortValue)
        if kind != .dynamic {
            let host = targetHost.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty, let targetPortValue = Int(targetPort), targetPortValue > 0, targetPortValue < 65536 else {
                viewModel.forwardError = "Valid target host and port (1-65535) are required."
                return
            }
            forward.targetHost = host
            forward.targetPort = targetPortValue
        }

        request(.manual(forward, preview: preview))
    }

    /// The port to listen on, or nil when the text is not one. Only a preview may leave it empty, and then
    /// 0 asks for a free port.
    static func bindPort(from text: String, preview: Bool) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return preview ? 0 : nil }
        guard let port = Int(text), (1...65_535).contains(port) else { return nil }
        return port
    }

    static func socksHint(bindAddress: String, bindPort: String) -> String {
        let address = bindAddress.trimmingCharacters(in: .whitespaces)
        // An app on this device reaches a listener on all addresses through loopback.
        let host = ["", "0.0.0.0", "::"].contains(address) ? "127.0.0.1" : address
        let port = Self.bindPort(from: bindPort, preview: false).map(String.init) ?? "the bind port"
        return "Dynamic starts a SOCKS5 proxy. In the other app, choose SOCKS5 and enter \(host) as the server and \(port) as the port."
    }

    /// Starts at once, or asks first when the forward would let other devices in for the first time.
    private func request(_ start: ForwardStart) {
        if viewModel.isDemoSession
            || ForwardExposureApproval.isApproved(start.forward, serverID: viewModel.server.id) {
            perform(start)
        } else {
            pendingStart = start
        }
    }

    private func perform(_ start: ForwardStart) {
        switch start {
        case let .manual(forward, preview):
            guard !isStarting else { return }
            isStarting = true
            let starting = Task { await viewModel.startForward(forward, source: preview ? .preview : .manual) }
            openPreview(when: starting, wanted: preview) { isStarting = false }
        case let .retry(session):
            guard !busyForwardIDs.contains(session.id) else { return }
            busyForwardIDs.insert(session.id)
            let retrying = Task { await viewModel.retryForward(session) }
            openPreview(when: retrying, wanted: session.source == .preview) { busyForwardIDs.remove(session.id) }
        }
    }

    private func openPreview(
        when start: Task<ForwardSession?, Never>,
        wanted: Bool,
        onEnd: @escaping @MainActor () -> Void
    ) {
        previewWaits.add(start, wanted: wanted, onEnd: onEnd) { onPreview?($0) }
    }

    private func stop(_ session: ForwardSession) {
        guard !busyForwardIDs.contains(session.id) else { return }
        busyForwardIDs.insert(session.id)
        Task {
            await viewModel.stopForward(session)
            busyForwardIDs.remove(session.id)
        }
    }

    private func statusColor(for status: ForwardSession.Status) -> Color {
        switch status {
        case .starting: return .orange
        case .active: return .green
        case .inactive: return .gray
        case .error: return .red
        }
    }
}

/// Whether the Forwards sheet is shown, and the preview to open once it has gone.
struct ForwardsSheetState {
    var isPresented = false
    private var previewURL: URL?

    /// Closes the sheet for this preview. A start can still end while the sheet slides away, and its preview
    /// must not open then or replace the chosen one.
    mutating func choosePreview(_ url: URL) {
        guard isPresented else { return }
        previewURL = url
        isPresented = false
    }

    mutating func takePreview() -> URL? {
        defer { previewURL = nil }
        return previewURL
    }
}

/// Waits for starts and retries in order to open their previews. Several can be under way at once, and each
/// goes on without the sheet: closing it must not cancel a start, and a start that ends after that must not
/// open a preview.
@MainActor
final class ForwardPreviewWaits {
    private var waits: [UUID: Task<Void, Never>] = [:]

    /// `onEnd` runs when the start has ended, even after `cancelAll()`.
    @discardableResult
    func add(
        _ start: Task<ForwardSession?, Never>,
        wanted: Bool,
        onEnd: @escaping @MainActor () -> Void,
        open: @escaping @MainActor (URL) -> Void
    ) -> Task<Void, Never> {
        let id = UUID()
        let wait = Task {
            let session = await start.value
            onEnd()
            waits[id] = nil
            guard wanted, !Task.isCancelled, let session,
                  let url = ForwardWebPreviewPlanner.previewURL(for: session) else { return }
            // Opening a preview closes the sheet, so the other waits end here too.
            cancelAll()
            open(url)
        }
        if wanted { waits[id] = wait }
        return wait
    }

    func cancelAll() {
        waits.values.forEach { $0.cancel() }
        waits.removeAll()
    }
}

private enum ForwardField: Hashable {
    case bindAddress
    case bindPort
    case targetHost
    case targetPort
}

private enum ForwardStart {
    case manual(SSHForward, preview: Bool)
    case retry(ForwardSession)

    var forward: SSHForward {
        switch self {
        case let .manual(forward, _): return forward
        case let .retry(session): return session.forward
        }
    }
}
