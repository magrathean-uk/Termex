// Fuzz target: the NIOSSH key exchange state machine fed with attacker-controlled KEXINIT and KEX reply/init
// messages, including the hybrid mlkem768x25519-sha256 exchange (enabled through the fuzz-only CryptoKit shim)
// next to curve25519 and the NIST curves.
//
// Input: byte 0 = flags, bytes 1-2 = big endian length L, then L bytes of the peer's KEXINIT payload
// (SSH message 20 including the type byte), then the second peer message payload for the rest of the input:
// SSH_MSG_KEX_ECDH_REPLY (31) when we act as client, SSH_MSG_KEX_ECDH_INIT (30) when we act as server.
//   flags bit 0 : 0 = we are the client, 1 = we are the server (Termex only ever runs the client side, the
//                 server side shares the algorithm code and the same parsers)
//   flags bit 1 : hybrid ML-KEM-768 + X25519 enabled in our algorithm list
//   flags bit 2 : AES-CTR transport protection included next to AES-GCM (changes negotiation)
// What runs: negotiation of kex, host key, cipher and MAC lists, our KEXINIT generation, the client's
// host key / algorithm consistency check, ML-KEM/X25519/ECDH payload validation, exchange hash and signature
// verification (always fails for fuzz data, so the handshake never completes; the oracle is "no trap").
// Our own key material is random per input, so only the parsers/validators, not the secrets, are deterministic.
// Cap: input at most 16 KiB.
import Foundation
import NIOCore
import NIOEmbedded
@testable import NIOSSH

private let allocator = ByteBufferAllocator()
private let loop = EmbeddedEventLoop()

private struct AcceptAllHostKeys: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        validationCompletePromise.succeed(())
    }
}

private struct NoAuth: NIOSSHClientUserAuthenticationDelegate {
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        nextChallengePromise.succeed(nil)
    }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 3, size <= 16384 else { return 0 }
    let flags = data[0]
    let firstLength = Int(data[1]) << 8 | Int(data[2])
    guard 3 + firstLength <= size else { return 0 }
    let isServer = flags & 1 != 0
    let hybrid = flags & 2 != 0

    var first = allocator.buffer(bytes: UnsafeBufferPointer(start: data + 3, count: firstLength))
    var second = allocator.buffer(bytes: UnsafeBufferPointer(start: data + 3 + firstLength, count: size - 3 - firstLength))

    guard case .keyExchange(let peerKexInit)? = try? first.readSSHMessage() else { return 0 }

    var schemes: [NIOSSHTransportProtection.Type] = [AES128GCMOpenSSHTransportProtection.self,
                                                     AES256GCMOpenSSHTransportProtection.self]
    if flags & 4 != 0 { schemes += SSHConnectionStateMachine.bundledTransportProtectionSchemes }

    let role: SSHConnectionRole = isServer
        ? .server(.init(hostKeys: [.init(ed25519Key: .init()), .init(p256Key: .init())],
                        userAuthDelegate: DenyAllServerAuthDelegate()))
        : .client(.init(userAuthDelegate: NoAuth(), serverAuthDelegate: AcceptAllHostKeys()))

    var machine = SSHKeyExchangeStateMachine(
        allocator: allocator, loop: loop, role: role, remoteVersion: Constants.version,
        keyExchangeAlgorithms: SSHKeyExchangeStateMachine.keyExchangeImplementations(hybridEnabled: hybrid),
        transportProtectionSchemes: schemes, previousSessionIdentifier: nil)

    let ours = machine.createKeyExchangeMessage()
    machine.send(keyExchange: ours)

    do {
        let reply = try machine.handle(keyExchange: peerKexInit)
        guard let message = try second.readSSHMessage() else { return 0 }
        if isServer {
            guard case .keyExchangeInit(let ecdhInit) = message else { return 0 }
            _ = try machine.handle(keyExchangeInit: ecdhInit.publicKey)
        } else {
            guard let out = reply, case .keyExchangeInit(let ecdhInit)? = out.first else { return 0 }
            machine.send(keyExchangeInit: ecdhInit)
            guard case .keyExchangeReply(let kexReply) = message else { return 0 }
            let future = try machine.handle(keyExchangeReply: kexReply)
            loop.run()
            _ = future
        }
    } catch {
        // Expected for malformed or unacceptable input.
    }
    loop.run()
    return 0
}
