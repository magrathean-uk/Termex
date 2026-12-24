import Foundation
#if canImport(MoshCoreBridge)
import MoshCoreBridge
#endif

/// The licence note for Mosh and the place where its source is published. The tag carries the release that
/// `Packages/MoshCore/Package.swift` links; `scripts/check_third_party_versions.py` compares the two.
enum MoshLicence {
    static let sourceURL = URL(string: "https://github.com/magrathean-uk/Termex/releases/tag/mosh-source-1.4.0+blink-18.4.5")!

    static var notice: AttributedString {
        var address = AttributedString(sourceURL.absoluteString)
        address.link = sourceURL
        return AttributedString(
            "Mosh is free software under the GNU General Public License, version 3. Read the licence and get the source at "
        ) + address + AttributedString(".")
    }
}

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
