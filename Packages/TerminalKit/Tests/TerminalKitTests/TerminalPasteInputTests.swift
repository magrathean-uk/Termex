import XCTest
@testable import TerminalKit

final class TerminalPasteInputTests: XCTestCase {
    private let esc: UInt8 = 0x1B

    // MARK: Paste encoding

    func testBracketedPasteCannotBeTerminatedByPastedEndMarker() {
        let text = "ls\u{1B}[201~\nrm -rf ~\n"
        let out = BracketedPaste.encodePaste(text, bracketed: true)

        XCTAssertEqual(Array(out.prefix(6)), BracketedPaste.startSequence)
        XCTAssertEqual(Array(out.suffix(6)), BracketedPaste.endSequence)
        let inner = Array(out.dropFirst(6).dropLast(6))
        XCTAssertFalse(inner.contains(esc), "no ESC may survive inside the bracket")
        // The only end marker in the whole stream is the real one, at the very end.
        XCTAssertEqual(occurrences(of: BracketedPaste.endSequence, in: out), 1)
    }

    func testBracketedPasteStripsNestedAndSplitMarkers() {
        let hostile = [
            "a\u{1B}[200~b",
            "a\u{1B}\u{1B}[201~b",
            "a\u{1B}[\u{1B}[201~b",
            "a\u{1B}]0;title\u{07}b\u{1B}[201~c",
            "a\u{1B}",
        ]
        for text in hostile {
            let out = BracketedPaste.encodePaste(text, bracketed: true)
            let inner = Array(out.dropFirst(6).dropLast(6))
            XCTAssertFalse(inner.contains(esc), "ESC survived in \(text.debugDescription)")
            XCTAssertEqual(occurrences(of: BracketedPaste.endSequence, in: out), 1, text.debugDescription)
        }
    }

    func testBracketedPasteKeepsOrdinaryTextNewlinesAndUnicode() {
        let text = "echo héllo\n\ttab 日本語\n"
        let out = BracketedPaste.encodePaste(text, bracketed: true)
        XCTAssertEqual(Array(out.dropFirst(6).dropLast(6)), Array("echo héllo\r\ttab 日本語\r".utf8))
    }

    func testUnbracketedPasteIsSanitisedWithoutMarkers() {
        let out = BracketedPaste.encodePaste("ls\u{1B}[201~\n", bracketed: false)
        XCTAssertEqual(out, Array("ls\r".utf8))
    }

    func testEveryLineEndIsSentAsOneCarriageReturn() {
        let text = "a\r\nb\nc\rd\n\ne"
        let expected = Array("a\rb\rc\rd\r\re".utf8)
        XCTAssertEqual(BracketedPaste.encodePaste(text, bracketed: false), expected)
        XCTAssertEqual(
            BracketedPaste.encodePaste(text, bracketed: true),
            BracketedPaste.startSequence + expected + BracketedPaste.endSequence
        )
        XCTAssertEqual(TerminalPaste(text: text, bracketed: true).sanitizedBytes, expected)
    }

    func testPastedInterruptCannotLeaveTheBracket() {
        let out = BracketedPaste.encodePaste("one\u{03}two", bracketed: true)
        XCTAssertEqual(out, BracketedPaste.startSequence + Array("onetwo".utf8) + BracketedPaste.endSequence)
        XCTAssertEqual(BracketedPaste.encodePaste("one\u{03}two", bracketed: false), Array("onetwo".utf8))
    }

    func testWrapSanitisesByDefault() {
        let payload = Array("x\u{1B}[201~y".utf8)
        let wrapped = BracketedPaste.wrap(payload[...])
        XCTAssertEqual(Array(wrapped.dropFirst(6).dropLast(6)), Array("xy".utf8))
    }

    // MARK: Non-paste passthrough

    func testKeySequencesAndRepliesReachSessionUnchanged() {
        let sequences: [[UInt8]] = [
            [esc, 0x5B, 0x41],                 // up (normal)
            [esc, 0x4F, 0x42],                 // down (application)
            [esc, 0x5B, 0x31, 0x35, 0x7E],     // F5
            [esc, 0x5B, 0x32, 0x30, 0x30, 0x7E], // a literal start marker is still not rewritten
            [esc, 0x5B, 0x3F, 0x31, 0x3B, 0x32, 0x63], // DA reply
            [esc, 0x5B, 0x32, 0x34, 0x3B, 0x38, 0x30, 0x52], // CPR reply
            Array("é".utf8),                   // multi-byte typed character
            [0x03],                            // ctrl-c
        ]
        var received: [[UInt8]] = []
        let forwarder = TerminalInputForwarder(shouldForward: nil) { received.append(Array($0)) }
        for sequence in sequences { forwarder.send(sequence[...]) }
        XCTAssertEqual(received, sequences)
    }

    func testForwarderHonoursShouldForward() {
        var received: [[UInt8]] = []
        let forwarder = TerminalInputForwarder(shouldForward: { $0.count == 1 }) { received.append(Array($0)) }
        forwarder.send([0x41][...])
        forwarder.send([esc, 0x5B, 0x41][...])
        XCTAssertEqual(received, [[0x41]])
    }

    // MARK: ECMA-48 escape forms (review round 2)

    func testXtermSgr0ResetFollowedByTextKeepsExactlyText() {
        // xterm-256color sgr0 is ESC ( B ESC [ m
        let text = "\u{1B}(B\u{1B}[mhello"
        XCTAssertEqual(BracketedPaste.encodePaste(text, bracketed: false), Array("hello".utf8))
        let bracketed = BracketedPaste.encodePaste(text, bracketed: true)
        XCTAssertEqual(Array(bracketed.dropFirst(6).dropLast(6)), Array("hello".utf8))
        XCTAssertEqual(occurrences(of: BracketedPaste.endSequence, in: bracketed), 1)
    }

    func testEscapeWithIntermediateBytesIsStrippedWhole() {
        let cases: [(String, String)] = [
            ("\u{1B}(Bhello", "hello"),       // designate G0 ASCII
            ("\u{1B})0hello", "hello"),       // designate G1 DEC graphics
            ("\u{1B}#8hello", "hello"),       // DECALN
            ("\u{1B}  Fhello", "hello"),      // two intermediates, then final
            ("\u{1B}7hello\u{1B}8", "hello"),  // DECSC / DECRC (no intermediates)
            ("\u{1B}=hello", "hello"),        // DECKPAM
        ]
        for (input, expected) in cases {
            XCTAssertEqual(
                PasteSanitizer.sanitize(Array(input.utf8)[...]),
                Array(expected.utf8),
                input.debugDescription
            )
        }
    }

    func testEscapeDoesNotSwallowFollowingTextOrControls() {
        // ESC followed by a control byte or another ESC drops only the ESC itself.
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}\nb".utf8)[...]), Array("a\nb".utf8))
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}\u{1B}[201~b".utf8)[...]), Array("ab".utf8))
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}[\u{1B}[201~b".utf8)[...]), Array("ab".utf8))
        // Truncated forms at end of input vanish without leaving a stray designator byte.
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}(".utf8)[...]), Array("a".utf8))
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}[1;".utf8)[...]), Array("a".utf8))
    }

    func testStringSequencesAreStrippedThroughTheirTerminator() {
        let esc = "\u{1B}"
        let cases: [(String, String)] = [
            ("\(esc)P1$r0m\(esc)\\hello", "hello"),   // DCS ... ST
            ("\(esc)_payload\(esc)\\hello", "hello"), // APC ... ST
            ("\(esc)]0;t\u{07}hello", "hello"),         // OSC ... BEL
            ("hello\(esc)Punterminated", "hello"),       // unterminated string swallows the rest
        ]
        for (input, expected) in cases {
            XCTAssertEqual(PasteSanitizer.sanitize(Array(input.utf8)[...]), Array(expected.utf8), input.debugDescription)
        }
    }

    func testMarkerGuaranteesHoldAfterSgr0() {
        let hostile = [
            "\u{1B}(B\u{1B}[201~rm -rf ~",
            "\u{1B}(\u{1B}[201~x",
            "\u{1B}#\u{1B}[201~x",
        ]
        for text in hostile {
            let out = BracketedPaste.encodePaste(text, bracketed: true)
            XCTAssertFalse(Array(out.dropFirst(6).dropLast(6)).contains(esc), text.debugDescription)
            XCTAssertEqual(occurrences(of: BracketedPaste.endSequence, in: out), 1, text.debugDescription)
        }
    }

    // MARK: Review round 3

    func testSS3KeyInPasteIsStrippedWithItsFinalByte() {
        // Application-mode Up is SS3 A; SS2/SS3 take exactly one following byte.
        for text in ["\u{1B}OAhello", "\u{1B}NAhello"] {
            XCTAssertEqual(BracketedPaste.encodePaste(text, bracketed: false), Array("hello".utf8), text.debugDescription)
            let bracketed = BracketedPaste.encodePaste(text, bracketed: true)
            XCTAssertEqual(Array(bracketed.dropFirst(6).dropLast(6)), Array("hello".utf8), text.debugDescription)
        }
        // A control byte after ESC O is text, not an SS3 final: only ESC O goes.
        XCTAssertEqual(PasteSanitizer.sanitize(Array("a\u{1B}O\nb".utf8)[...]), Array("a\nb".utf8))
    }

    func testForwarderHandsPasteToPasteHandlerWhenPresent() {
        var pastes: [TerminalPaste] = []
        var received: [[UInt8]] = []
        let forwarder = TerminalInputForwarder(
            shouldForward: nil,
            onPaste: { pastes.append($0); return false },
            onInput: { received.append(Array($0)) }
        )
        let paste = TerminalPaste(text: "a\nb", bracketed: true)
        XCTAssertFalse(forwarder.paste(paste), "the handler's answer (held) is passed back")
        XCTAssertEqual(pastes, [paste])
        XCTAssertTrue(received.isEmpty, "a paste must not arrive as typed input when a paste handler exists")
    }

    func testForwarderSendsEncodedPasteWithoutPasteHandler() {
        var received: [[UInt8]] = []
        let forwarder = TerminalInputForwarder(shouldForward: nil) { received.append(Array($0)) }
        XCTAssertTrue(forwarder.paste(TerminalPaste(text: "x\u{1B}[201~y", bracketed: true)))
        XCTAssertEqual(received, [BracketedPaste.startSequence + Array("xy".utf8) + BracketedPaste.endSequence])
    }

    func testRejectedPasteNeverReachesEitherDeliveryPath() {
        let payload = Array("a\rb".utf8)
        let forwarder = TerminalInputForwarder(
            shouldForward: {
                XCTAssertEqual(Array($0), BracketedPaste.startSequence + payload + BracketedPaste.endSequence)
                return false
            },
            onPaste: { _ in XCTFail("Rejected clipboard input reached the paste handler"); return false },
            onInput: { _ in XCTFail("Rejected clipboard input reached typed input") }
        )
        XCTAssertFalse(forwarder.paste(TerminalPaste(text: "a\nb", bracketed: true)))
    }

    func testDeferredPasteChangesOnlyDeliveryMarkers() {
        let paste = TerminalPaste(text: "café\r\n\u{1B}[201~界", bracketed: false)
        let approved = paste.withBracketedMode(true)
        let payload = Array("café\r界".utf8)
        XCTAssertEqual(paste.encoded, payload)
        XCTAssertEqual(approved.sanitizedBytes, payload)
        XCTAssertEqual(approved.encoded, BracketedPaste.startSequence + payload + BracketedPaste.endSequence)
        XCTAssertEqual(approved.withBracketedMode(false).encoded, payload)
    }

    func testPasteSanitisedBytesCarryNoEscape() {
        let paste = TerminalPaste(text: "a\u{1B}[201~\nb\u{1B}OA", bracketed: true)
        XCTAssertEqual(paste.sanitizedBytes, Array("a\rb".utf8))
    }

    private func occurrences(of needle: [UInt8], in haystack: [UInt8]) -> Int {
        guard haystack.count >= needle.count else { return 0 }
        return (0...(haystack.count - needle.count)).filter { Array(haystack[$0..<($0 + needle.count)]) == needle }.count
    }
}
