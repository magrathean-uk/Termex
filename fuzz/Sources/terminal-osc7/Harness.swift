// Fuzz target: TerminalKit OSC7Parser, the streaming scanner that extracts the remote working directory
// from `ESC ] 7 ; file://host/path BEL|ST` in terminal output.
//
// Input: byte 0 = chunk size (0 = whole), rest = terminal output bytes.
// Oracles: the result is independent of chunking (parser state machine across feed() boundaries); a recorded
// cwd never grows beyond the 4096 byte OSC buffer bound; feeding the same stream twice never loses a cwd.
// Caps: input at most 64 KiB; linear work only.
import Foundation
import TerminalKit

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 65536 else { return 0 }
    let chunk = Int(data[0])
    let stream = Data(UnsafeBufferPointer(start: data + 1, count: size - 1))

    var whole = OSC7Parser()
    whole.feed(stream)

    var chunked = OSC7Parser()
    let step = chunk == 0 ? max(stream.count, 1) : chunk
    var i = 0
    while i < stream.count {
        let end = min(i + step, stream.count)
        chunked.feed(stream.subdata(in: i..<end))
        i = end
    }
    if whole.latestCWD != chunked.latestCWD {
        fatalError("OSC7Parser result depends on chunking: \(String(describing: whole.latestCWD)) vs \(String(describing: chunked.latestCWD)) (chunk \(chunk))")
    }
    if let cwd = whole.latestCWD, cwd.utf8.count > 4096 { fatalError("cwd longer than the OSC buffer bound") }

    // A second pass over the same stream keeps (or replaces) the cwd, never clears it.
    if whole.latestCWD != nil {
        whole.feed(stream)
        if whole.latestCWD == nil { fatalError("cwd lost after a second feed") }
    }
    return 0
}
