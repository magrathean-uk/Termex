// Fuzz target: TerminalKit byte-stream sanitisers, the first code that sees bytes from a remote host:
// UTF8StreamDecoder, ANSITextSanitizer / PasteSanitizer / BracketedPaste / TerminalPaste, TerminalLinkPolicy.
//
// Input: byte 0 = chunk size (0 = whole), rest = the byte stream.
// Oracles:
//   - decoding is independent of chunking: decode(all)+flush == concat(decode(chunk_i))+flush
//   - the decoder always emits valid UTF-8, and is the identity on input that already is valid UTF-8
//   - ANSITextSanitizer output never contains ESC (0x1B), is never longer than its input and is idempotent
//   - paste filtering also removes C0 (except tab and line endings), DEL and UTF-8-encoded C1 controls
//   - BracketedPaste.wrap output is exactly start + sanitised payload + end, and the payload never contains the
//     end sequence (a paste cannot close the bracket early)
//   - TerminalLinkPolicy only returns .open for http/https and never a URL with a scheme outside its list
// Caps: input at most 64 KiB; linear work only.
import Foundation
import TerminalKit

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 65536 else { return 0 }
    let chunk = Int(data[0])
    let stream = Array(UnsafeBufferPointer(start: data + 1, count: size - 1))

    // UTF-8 stream decoder: whole vs chunked.
    let whole = UTF8StreamDecoder()
    let wholeOut = whole.decode(stream[...]) + whole.flush()
    let chunked = UTF8StreamDecoder()
    var chunkedOut: [UInt8] = []
    var i = 0
    let step = chunk == 0 ? max(stream.count, 1) : chunk
    while i < stream.count {
        let end = min(i + step, stream.count)
        chunkedOut += chunked.decode(stream[i..<end])
        i = end
    }
    chunkedOut += chunked.flush()
    if wholeOut != chunkedOut { fatalError("UTF8StreamDecoder output depends on chunking (chunk \(chunk))") }
    if String(bytes: wholeOut, encoding: .utf8) == nil { fatalError("UTF8StreamDecoder emitted invalid UTF-8") }
    if String(bytes: stream, encoding: .utf8) != nil, wholeOut != stream {
        fatalError("UTF8StreamDecoder altered valid UTF-8 input")
    }

    // Escape sequence stripping.
    let stripped = ANSITextSanitizer.stripEscapeSequences(from: stream[...])
    if stripped.contains(0x1B) { fatalError("sanitiser output still contains ESC") }
    if stripped.count > stream.count { fatalError("sanitiser output longer than input") }
    if ANSITextSanitizer.stripEscapeSequences(from: stripped[...]) != stripped { fatalError("sanitiser not idempotent") }
    let pasteBytes = PasteSanitizer.sanitize(stream[...])
    let expectedPaste = stripped.indices.compactMap { index -> UInt8? in
        let byte = stripped[index]
        switch byte {
        case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F:
            return nil
        case 0xC2 where index + 1 < stripped.endIndex && (0x80...0x9F).contains(stripped[index + 1]):
            return nil
        case 0x80...0x9F where index > stripped.startIndex && stripped[index - 1] == 0xC2:
            return nil
        default:
            return byte
        }
    }
    if pasteBytes != expectedPaste { fatalError("PasteSanitizer did not preserve exactly the allowed bytes") }

    // Bracketed paste.
    let wrapped = BracketedPaste.wrap(stream[...])
    let expected = BracketedPaste.startSequence + pasteBytes + BracketedPaste.endSequence
    if wrapped != expected { fatalError("bracketed paste framing differs from start + payload + end") }
    let payload = wrapped.dropFirst(BracketedPaste.startSequence.count).dropLast(BracketedPaste.endSequence.count)
    if payload.count >= BracketedPaste.endSequence.count {
        for j in 0...(payload.count - BracketedPaste.endSequence.count) {
            let start = payload.startIndex + j
            if Array(payload[start..<(start + BracketedPaste.endSequence.count)]) == BracketedPaste.endSequence {
                fatalError("paste payload contains the bracketed paste end sequence")
            }
        }
    }
    let text = String(decoding: stream, as: UTF8.self)
    let paste = TerminalPaste(text: text, bracketed: chunk & 1 == 0)
    if paste.sanitizedBytes.contains(0x1B) { fatalError("TerminalPaste.sanitizedBytes contains ESC") }
    if paste.bracketed {
        if Array(paste.encoded.prefix(6)) != BracketedPaste.startSequence { fatalError("bracketed paste lost its start") }
    } else if paste.encoded.contains(0x1B) {
        fatalError("unbracketed paste contains ESC")
    }

    // Link policy on the text as a URL string.
    for mode in TerminalLinkHandlingMode.allCases {
        switch TerminalLinkPolicy.action(for: text, mode: mode) {
        case .ignore:
            break
        case .open(let url):
            if mode != .automatic { fatalError("open returned in mode \(mode)") }
            if !["http", "https"].contains(url.scheme?.lowercased() ?? "") { fatalError("open for scheme \(String(describing: url.scheme))") }
        case .confirm(let url):
            if mode == .off { fatalError("confirm returned in mode off") }
            if !["http", "https", "ssh", "ftp", "ftps"].contains(url.scheme?.lowercased() ?? "") {
                fatalError("confirm for scheme \(String(describing: url.scheme))")
            }
        }
    }
    return 0
}
