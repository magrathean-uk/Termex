import Foundation
#if canImport(MoshCoreBridge)
import MoshCoreBridge
#endif

enum MoshClientCoreProviderFactory {
    static var isBundled: Bool {
        #if canImport(MoshCoreBridge)
        true
        #else
        false
        #endif
    }

    static func makeFactory() -> MoshClientCoreFactory? {
        #if canImport(MoshCoreBridge)
        { connectInfo, terminalSize in
            let core = try MoshCoreSession(
                host: connectInfo.serverAddress,
                port: connectInfo.udpPort,
                key: connectInfo.sessionKey,
                columns: terminalSize.columns,
                rows: terminalSize.rows
            )
            return MoshCoreTerminalTransportSession(core: core)
        }
        #else
        nil
        #endif
    }
}

#if canImport(MoshCoreBridge)
private final class MoshCoreTerminalTransportSession: TerminalTransportSession, @unchecked Sendable {
    let output: AsyncStream<[UInt8]>
    let bannerMessage: String? = nil

    private let core: MoshCoreSession

    init(core: MoshCoreSession) {
        self.core = core
        output = core.output
    }

    func send(_ data: Data) async throws {
        try core.send(data)
    }

    func send(_ text: String) async throws {
        try core.send(Data(text.utf8))
    }

    func resize(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        _ = (pixelWidth, pixelHeight)
        core.resize(columns: columns, rows: rows)
    }

    func close() async {
        core.close()
    }
}
#endif
