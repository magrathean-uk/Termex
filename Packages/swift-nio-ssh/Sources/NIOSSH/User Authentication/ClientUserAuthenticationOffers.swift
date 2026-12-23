//===----------------------------------------------------------------------===//
//
// Termex addition to the vendored swift-nio-ssh fork.
// Written by MAGRATHEAN UK LTD for Termex, 2026; not part of the upstream project.
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import Dispatch
import NIOCore

/// Turns the offers of a client's authentication delegate into messages for the server.
///
/// This is a class because its work goes on in callbacks, while the state machine is a value that moves on.
/// It is only used on the event loop.
final class ClientUserAuthenticationOffers {
    private let delegate: NIOSSHClientUserAuthenticationDelegate
    private let loop: EventLoop
    private let sessionID: ByteBuffer

    /// Where the authentication stood after the server's last answer.
    private var progress = NIOSSHUserAuthenticationProgress(lastStep: .started, availableMethods: .all, serverMethodNames: [])

    /// A key that the server was asked about and that hasn't signed yet.
    private var offerAwaitingAnswer: NIOSSHUserAuthenticationOffer?

    init(delegate: NIOSSHClientUserAuthenticationDelegate, loop: EventLoop, sessionID: ByteBuffer) {
        self.delegate = delegate
        self.loop = loop
        self.sessionID = sessionID
    }

    func firstRequest() -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        self.nextRequest()
    }

    func nextRequest(after failure: SSHMessage.UserAuthFailureMessage) -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        self.progress = NIOSSHUserAuthenticationProgress(
            lastStep: failure.partialSuccess ? .partialSuccess : .rejected,
            availableMethods: .init(failure),
            serverMethodNames: failure.authentications.map { String($0) }
        )
        return self.nextRequest()
    }

    /// The server would accept this key, so now it is worth waiting for the signature.
    func signedRequest(for acceptedKey: NIOSSHPublicKey) throws -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        guard let offer = self.offerAwaitingAnswer,
              case .privateKey(let key) = offer.offer,
              key.publicKey == acceptedKey
        else {
            throw NIOSSHError.protocolViolation(protocolName: "userauth", violation: "server accepted a key that it was not asked about")
        }
        self.offerAwaitingAnswer = nil

        let request = SSHMessage.UserAuthRequestMessage(askingAbout: key.publicKey, username: offer.username)
        let work = SignatureWork(
            privateKey: key.privateKey,
            payload: UserAuthSignablePayload(
                sessionIdentifier: self.sessionID,
                userName: request.username,
                serviceName: request.service,
                publicKey: key.publicKey
            )
        )
        let promise = self.loop.makePromise(of: FinishedSignature.self)
        DispatchQueue.global(qos: .userInitiated).async {
            promise.completeWith(Result { try work.run() })
        }

        return promise.futureResult.map { finished -> SSHMessage.UserAuthRequestMessage? in
            var request = request
            request.method = .publicKey(.known(key: key.publicKey, signature: finished.signature))
            return request
        }.flatMapError { error in
            self.nextRequest(afterSigningError: error)
        }
    }

    private func nextRequest() -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        self.offerAwaitingAnswer = nil

        let promise = self.loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
        self.delegate.nextAuthenticationType(after: self.progress, nextChallengePromise: promise)
        return promise.futureResult.flatMap { offer in
            self.request(for: offer)
        }
    }

    /// A key that can't sign, for instance because the user cancelled, is an offer that failed. The next one may still work.
    private func nextRequest(afterSigningError error: Error) -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        self.progress.lastStep = .signingFailed(error)
        return self.nextRequest()
    }

    private func request(for offer: NIOSSHUserAuthenticationOffer?) -> EventLoopFuture<SSHMessage.UserAuthRequestMessage?> {
        guard let offer = offer else {
            return self.loop.makeSucceededFuture(nil)
        }

        if case .privateKey(let key) = offer.offer, key.privateKey.signingMayBlock {
            // The signature can need a person, so ask the server first whether it wants this key at all.
            self.offerAwaitingAnswer = offer
            let question: SSHMessage.UserAuthRequestMessage? = SSHMessage.UserAuthRequestMessage(askingAbout: key.publicKey, username: offer.username)
            return self.loop.makeSucceededFuture(question)
        }

        do {
            let request: SSHMessage.UserAuthRequestMessage? = try SSHMessage.UserAuthRequestMessage(request: offer, sessionID: self.sessionID)
            return self.loop.makeSucceededFuture(request)
        } catch {
            return self.nextRequest(afterSigningError: error)
        }
    }
}

/// Takes a key and its input to another thread. Only that thread uses them until the result is back.
private struct SignatureWork: @unchecked Sendable {
    let privateKey: NIOSSHPrivateKey
    let payload: UserAuthSignablePayload

    func run() throws -> FinishedSignature {
        FinishedSignature(signature: try self.privateKey.sign(self.payload))
    }
}

/// Brings a signature back to the event loop. The thread that made it doesn't keep it.
private struct FinishedSignature: @unchecked Sendable {
    let signature: NIOSSHSignature
}
