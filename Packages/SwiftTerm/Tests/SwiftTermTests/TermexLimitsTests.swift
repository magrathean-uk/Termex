//
//  TermexLimitsTests.swift
//
//  Terminal output comes from the remote side. These tests go just past a limit and check that the
//  command is ignored and that the terminal keeps working.
//
#if os(macOS)
import Foundation
import Testing

@testable import SwiftTerm

final class TermexLimitsTests {
    private let esc = "\u{1b}"

    private struct MockKittyImage: KittyPlacementImage {
        var pixelWidth = 1
        var pixelHeight = 1
        var col = 0
        var kittyIsKitty = true
        var kittyImageId: UInt32? = 1
        var kittyImageNumber: UInt32? = nil
        var kittyPlacementId: UInt32? = 1
        var kittyZIndex = 0
        var kittyCol = 0
        var kittyRow = 0
        var kittyCols = 1
        var kittyRows = 1
        var kittyPixelOffsetX = 0
        var kittyPixelOffsetY = 0
    }

    private func sendKitty(_ terminal: Terminal, _ control: String, payload: [UInt8] = [1, 2, 3]) {
        terminal.feed(text: "\(esc)_G\(control);\(Data(payload).base64EncodedString())\(esc)\\")
    }

    private func replies(_ delegate: TerminalTestDelegate) -> String {
        String(decoding: delegate.sentData.flatMap { $0 }, as: UTF8.self)
    }

    private func screen(_ terminal: Terminal) -> [String] {
        TerminalTestHarness.visibleLinesText(buffer: terminal.buffer, terminal: terminal)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - Kitty graphics

    @Test func kittyDeleteByRangeIgnoresIdsThatDoNotFit() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1,q=2")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)

        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967296\(esc)\\")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)
        // The command names no image, so there is no reply.
        #expect(replies(delegate).isEmpty)

        terminal.feed(text: "\(esc)_Ga=d,d=r,x=1,y=4294967295\(esc)\\")
        #expect(terminal.kittyGraphicsState.placementsByKey.isEmpty)
    }

    @Test func kittyPlacementWithTooManyCellsIsRefusedWithAllItsChunks() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        let tooMany = terminal.kittyMaxPlacementCellsLimit + 1
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1,r=1,c=\(tooMany),m=1")
        sendKitty(terminal, "m=1")
        sendKitty(terminal, "m=0")
        #expect(terminal.kittyGraphicsState.imagesById.isEmpty)
        #expect(terminal.kittyGraphicsState.placementsByKey.isEmpty)
        #expect(replies(delegate).contains("EINVAL"))

        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1,r=1,c=\(terminal.kittyMaxPlacementCellsLimit)")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)
    }

    @Test func kittyChunksStopAtTheImageLimit() {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=1,m=1")
        terminal.kittyGraphicsState.pending?.base64Payload =
            [UInt8](repeating: UInt8(ascii: "A"), count: EscapeSequenceParser.maximumApcBytes)
        sendKitty(terminal, "m=1")
        #expect(terminal.kittyGraphicsState.pending == nil)
        #expect(replies(delegate).contains("EINVAL"))

        sendKitty(terminal, "m=0")
        #expect(terminal.kittyGraphicsState.imagesById.isEmpty)
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=2")
        #expect(terminal.kittyGraphicsState.imagesById[2] != nil)
    }

    @Test func onlyAFullResetDropsAPendingKittyTransfer() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=1,m=1")
        terminal.feed(text: "\(esc)[2J")
        #expect(terminal.kittyGraphicsState.pending != nil)

        terminal.feed(text: "\(esc)c")
        #expect(terminal.kittyGraphicsState.pending == nil)
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=2")
        #expect(terminal.kittyGraphicsState.imagesById[2] != nil)
    }

    @Test func fullResetStopsDiscardingTheChunksOfARefusedKittyTransfer() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1,r=1,c=\(terminal.kittyMaxPlacementCellsLimit + 1),m=1")
        #expect(terminal.kittyGraphicsState.discardsChunks)

        terminal.feed(text: "\(esc)c")
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=2")
        #expect(terminal.kittyGraphicsState.imagesById[2] != nil)
    }

    @Test func kittyParentChainHasALimitedDepth() {
        func reply(chainLength: Int) -> String {
            let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
            sendKitty(terminal, "a=t,f=24,s=1,v=1,i=1")
            for index in 0..<chainLength {
                terminal.registerKittyPlacement(imageId: UInt32(100 + index),
                                                placementId: 1,
                                                parentImageId: index == 0 ? nil : UInt32(99 + index),
                                                parentPlacementId: index == 0 ? nil : 1,
                                                parentOffsetH: 0,
                                                parentOffsetV: 0,
                                                pixelOffsetX: 0,
                                                pixelOffsetY: 0,
                                                col: 0,
                                                row: 0,
                                                cols: 1,
                                                rows: 1,
                                                zIndex: 0,
                                                isVirtual: false)
            }
            delegate.clearSentData()
            terminal.feed(text: "\(esc)_Ga=p,i=1,p=1,P=\(99 + chainLength),Q=1\(esc)\\")
            return replies(delegate)
        }

        #expect(reply(chainLength: Terminal.kittyMaxParentDepth).contains("OK"))
        #expect(reply(chainLength: Terminal.kittyMaxParentDepth + 1).contains("ENOPARENT"))
    }

    @Test func kittyPlacementRecordsAreLimited() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=t,f=24,s=1,v=1,i=1,q=2")
        for _ in 0..<(Terminal.kittyMaxPlacements + 5) {
            terminal.feed(text: "\(esc)_Ga=p,i=1,U=1,q=2\(esc)\\")
        }
        #expect(terminal.kittyGraphicsState.placementsByKey.count == Terminal.kittyMaxPlacements)
    }

    @Test func kittyImageSentAgainReplacesItsPlacements() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1")
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,U=1")
        #expect(terminal.kittyGraphicsState.placementsByKey.count == 1)
    }

    @Test func kittyImageNumberDoesNotTakeAnIdInUse() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        sendKitty(terminal, "a=T,f=24,s=1,v=1,i=1,p=1,U=1")
        sendKitty(terminal, "a=t,f=24,s=1,v=1,I=7")
        let state = terminal.kittyGraphicsState
        #expect(state.placementsByKey[KittyPlacementKey(imageId: 1, placementId: 1)] != nil)
        #expect(state.imagesById.count == 2)
        #expect(state.imageNumbers[7] != nil)
        #expect(state.imageNumbers[7] != 1)
    }

    @Test func kittyCompressedDataMayHaveAZlibHeader() {
        // One stored block with the bytes 1, 2, 3.
        let raw: [UInt8] = [0x01, 0x03, 0x00, 0xfc, 0xff, 1, 2, 3]
        let withHeader: [UInt8] = [0x78, 0x01] + raw + [0x00, 0x0d, 0x00, 0x07]
        for stream in [raw, withHeader] {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
            sendKitty(terminal, "a=t,f=24,s=1,v=1,o=z,i=1", payload: stream)
            #expect(terminal.kittyGraphicsState.imagesById[1] != nil)
        }
        for stream in [Array(raw.dropLast(2)), Array(withHeader.dropLast(6))] {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
            sendKitty(terminal, "a=t,f=24,s=1,v=1,o=z,i=1", payload: stream)
            #expect(terminal.kittyGraphicsState.imagesById.isEmpty)
        }
    }

    @Test func inflatingStopsAtTheLimit() throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let data = Data(count: 200_000)
        let packed = try (data as NSData).compressed(using: .zlib) as Data
        #expect(Terminal.decompressZlib(packed, limit: data.count) == data)
        #expect(Terminal.decompressZlib(packed, limit: data.count - 1) == nil)
    }

    // MARK: - Sixel

    @Test func sixelImagesBeyondTheLimitsAreIgnored() {
        let h = HeadlessTerminal(queue: SwiftTermTests.queue, options: TerminalOptions(cols: 10, rows: 5)) { _ in }
        let t = h.terminal!
        let tooWide = "#1!\(SixelDcsHandler.maximumDimension + 1)~-"
        let hugeNumber = "#1!99999999999999999999999999~-"
        let tooTall = "#1" + String(repeating: "~-", count: SixelDcsHandler.maximumDimension / 6 + 1)
        let overpainted = "#1" + String(repeating: "!4096~$", count: SixelDcsHandler.maximumDimension + 1)
        for body in [tooWide, hugeNumber, tooTall, overpainted] {
            t.feed(text: "\(esc)Pq\(body)\(esc)\\")
            #expect(h.images.isEmpty)
        }

        t.feed(text: "\(esc)Pq#1!10~-\(esc)\\")
        #expect(h.images.count == 1)
        #expect(h.images.first?.1 == 10)
        #expect(h.images.first?.2 == 6)
    }

    @Test func sixelImageIsDrawnWhenItsTerminatorArrivesLater() {
        let h = HeadlessTerminal(queue: SwiftTermTests.queue, options: TerminalOptions(cols: 10, rows: 5)) { _ in }
        let t = h.terminal!
        t.feed(text: "\(esc)Pq#1!10~-")
        #expect(h.images.isEmpty)
        t.feed(text: "\(esc)\\")
        #expect(h.images.count == 1)
        #expect(h.images.first?.1 == 10)
        #expect(h.images.first?.2 == 6)
    }

    @Test func cancelledSixelImageIsNotDrawnByTheNextControlString() {
        let h = HeadlessTerminal(queue: SwiftTermTests.queue, options: TerminalOptions(cols: 10, rows: 5)) { _ in }
        let t = h.terminal!
        t.feed(text: "\(esc)Pq#1!10~-")
        t.feed(text: "\u{1a}")
        // No handler exists for this request.
        t.feed(text: "\(esc)P+q5443\(esc)\\")
        #expect(h.images.isEmpty)
    }

    // MARK: - Control strings and numbers

    @Test func longControlStringsAreReadToTheirEndAndIgnored() {
        let parser = EscapeSequenceParser()
        var received: [Int] = []
        var printed = 0
        parser.oscHandlerFallback = { code, _ in received.append(code) }
        parser.printHandler = { slice in printed += slice.count }
        let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: EscapeSequenceParser.maximumOscLength)

        // A title must stay short, the clipboard may be long.
        for code in [2, 52] {
            parser.parse(data: [UInt8]("\(esc)]\(code);".utf8)[...])
            parser.parse(data: chunk[...])
            parser.parse(data: chunk[...])
            parser.parse(data: [UInt8]("\u{07}x".utf8)[...])
        }

        #expect(received == [52])
        #expect(printed == 2)
    }

    @Test func unfinishedStatusRequestIsNotCollected() throws {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        terminal.feed(text: "\(esc)P$q")
        for _ in 0..<16 {
            terminal.feed(byteArray: [UInt8](repeating: UInt8(ascii: "r"), count: 4096))
        }
        let handler = try #require(terminal.parser.activeDcsHandler as? Terminal.DECRQSS)
        #expect((handler.payload.bytes?.count ?? 0) <= 16)

        terminal.feed(text: "\(esc)\\")
        #expect(replies(delegate) == "\(esc)P0$r\(esc)\\")
    }

    @Test func combiningMarksPerCellAreLimited() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        terminal.feed(text: "e" + String(repeating: "\u{301}", count: 100) + "x")
        let line = terminal.buffer.lines[0]
        #expect(terminal.getCharacter(for: line[0]).unicodeScalars.count == Terminal.maximumScalarsPerCell)
        #expect(terminal.getCharacter(for: line[1]) == "x")
    }

    @Test func colourResetSkipsWhatIsNotAColourNumber() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        terminal.feed(text: "\(esc)]4;0;rgb:12/34/56\u{07}")
        let changed = terminal.ansiColors[0]
        #expect(changed != terminal.defaultAnsiColors[0])

        for part in ["-1", "256", "x", ";", "99999999999999999999999999"] {
            terminal.feed(text: "\(esc)]104;\(part)\u{07}")
        }
        #expect(terminal.ansiColors[0] == changed)

        terminal.feed(text: "\(esc)]104;x;0\u{07}")
        #expect(terminal.ansiColors[0] == terminal.defaultAnsiColors[0])
    }

    @Test func savedTitlesAreLimitedAndTheNewestStay() {
        // Terminal holds its delegate weakly. Window operations, including the title stack, return at once when it is gone.
        let (terminal, delegate) = TerminalTestHarness.makeTerminal()
        let limit = Terminal.maximumTitleStackDepth
        for index in 0..<(limit + 5) {
            terminal.feed(text: "\(esc)]1;title \(index)\u{07}\(esc)]2;title \(index)\u{07}\(esc)[22;0t")
        }
        #expect(terminal.terminalTitleStack == (5..<(limit + 5)).map { "title \($0)" })
        #expect(terminal.terminalIconStack == terminal.terminalTitleStack)

        terminal.feed(text: "\(esc)[22;1t\(esc)[22;2t")
        #expect(terminal.terminalTitleStack.count == limit)
        #expect(terminal.terminalIconStack.count == limit)

        terminal.feed(text: "\(esc)]2;other\u{07}\(esc)[23;0t")
        #expect(terminal.terminalTitle == "title \(limit + 4)")
        _ = delegate
    }

    @Test func rectangleChecksumKeepsSixteenBits() throws {
        let (terminal, delegate) = TerminalTestHarness.makeTerminal(cols: 100, rows: 50)
        terminal.feed(text: String(repeating: "\u{10fffd}", count: 5000))
        delegate.clearSentData()
        terminal.feed(text: "\(esc)[1;1;1;1;50;100*y")

        let reply = replies(delegate)
        let start = try #require(reply.range(of: "!~")).upperBound
        #expect(reply[start...].prefix(while: { $0.isHexDigit }).count == 4)
    }

    // MARK: - Margins and cell edges

    @Test func cursorStaysOnTheLineWhenTheLeftMarginCounts() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "\(esc)[?69h\(esc)[11;20s\(esc)[?6h\(esc)[20G\(esc)[?69l")
        #expect(terminal.buffer.x == 19)

        terminal.feed(text: "\(esc)[P\(esc)['~x")
        #expect(terminal.getCharacter(for: terminal.buffer.lines[0][19]) == "x")
    }

    @Test func lineOperationsStayInsideTheLine() {
        let blank = CharData(attribute: CharData.defaultAttr)
        let mark = CharData(attribute: CharData.defaultAttr, code: 120)
        let line = BufferLine(cols: 5)
        line.deleteCells(pos: 7, n: 1, rightMargin: 4, fillData: blank)
        line.fill(with: mark, atCol: 3, len: 10)
        line.copyFrom(BufferLine(cols: 2, fillData: mark), srcCol: 0, dstCol: 0, len: 5)
        #expect((0..<5).map { line[$0].code } == [120, 120, 0, 120, 120])
    }

    @Test func insertingAfterAFullLineLeavesTheLineAlone() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 3)
        terminal.feed(text: "abcde\(esc)[@")
        #expect(screen(terminal).first == "abcde")
    }

    // tmux leaves margin mode on, with margins that span the full width.
    @Test(arguments: ["1;10", "1;9"])
    func insertAndDeleteLinesMoveOnlyTheRowsBelowTheCursor(margins: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        terminal.feed(text: "a\r\nb\r\nc\r\nd\r\ne")
        terminal.feed(text: "\(esc)[?69h\(esc)[\(margins)s\(esc)[1;4r\(esc)[3;1H")

        terminal.feed(text: "\(esc)[L")
        #expect(screen(terminal) == ["a", "b", "", "c", "e"])
        terminal.feed(text: "\(esc)[3;1H\(esc)[M")
        #expect(screen(terminal) == ["a", "b", "c", "", "e"])
        terminal.feed(text: "\(esc)[3;1H\(esc)[9M")
        #expect(screen(terminal) == ["a", "b", "", "", "e"])
    }

    // Each row that is inserted takes one blank line, so their number is the number of moves.
    @Test func insertingMoreLinesThanFitMovesTheRowsOnlyAsOftenAsNeeded() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5, scrollback: 500)
        terminal.feed(text: "a\r\nb\r\nc\r\nd\r\ne\(esc)[1;4r\(esc)[2;1H")
        var moves = 0
        let attached = terminal.buffer.lines.onLineAttached
        terminal.buffer.lines.onLineAttached = { line in
            moves += 1
            attached?(line)
        }

        terminal.feed(text: "\(esc)[3L")
        let needed = moves
        #expect(screen(terminal) == ["a", "", "", "", "e"])

        moves = 0
        terminal.feed(text: "\(esc)[99999L")
        #expect(needed > 0)
        #expect(moves == needed)
        #expect(screen(terminal) == ["a", "", "", "", "e"])
    }

    @Test func wideCharacterCutAtTheEdgeIsBlanked() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 3, scrollback: 10)
        terminal.feed(text: "abc世\(esc)[1;1H\(esc)[@")
        #expect(terminal.buffer.lines[0][4].width == 1)

        terminal.feed(text: "\(esc)[2J\(esc)[1;1Habc世")
        terminal.resize(cols: 4, rows: 3)
        #expect(terminal.buffer.lines[terminal.buffer.yBase + terminal.buffer.y][3].width == 1)
        terminal.resize(cols: 3, rows: 3)
        terminal.resize(cols: 8, rows: 3)
        #expect(screen(terminal).first == "abc")
    }

    @Test(arguments: [2, 5])
    func wideCharacterIsDroppedWithoutAWrapWhenTheRegionHasOneColumn(row: Int) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 30, rows: 5, scrollback: 10)
        terminal.feed(text: "\(esc)[?69h\(esc)[6;21s")
        // Only the first column of the region is left.
        terminal.resize(cols: 6, rows: 5)
        #expect(terminal.buffer.marginLeft == 5)
        #expect(terminal.buffer.marginRight == 5)
        let top = terminal.buffer.yBase

        // On the last row a wrap would scroll the screen.
        terminal.feed(text: "\(esc)[\(row);6H\u{1F600}")

        #expect(terminal.buffer.x == 5)
        #expect(terminal.buffer.y == row - 1)
        #expect(terminal.buffer.yBase == top)
        #expect(terminal.buffer.lines[top + row - 1][5].width != 2)
    }

    /// Rows always have the width of the screen, so terminal output cannot reach this. The test makes
    /// shorter rows by hand to show that reflow does not index past them.
    @Test(arguments: [[80, 30], [80, 40, 80]])
    func narrowingStaysInsideRowsThatAreTooShort(widths: [Int]) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 80, rows: 24)
        terminal.feed(text: "\(esc)[20;1H")
        let buffer = terminal.buffer
        let letter = CharData(attribute: CharData.defaultAttr, scalar: "x", size: 1)
        for (row, width) in widths.enumerated() {
            let line = buffer.lines[buffer.yBase + row]
            line.resize(cols: width, fillData: CharData.Null)
            line.fill(with: letter, atCol: 0, len: width)
            line.isWrapped = row > 0
        }

        terminal.resize(cols: 60, rows: 24)

        for row in 0..<buffer.lines.count {
            #expect(buffer.lines[row].count == 60)
        }
    }

    @Test func rectangleCopyBlanksAWideCharacterThatItCuts() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 3)
        terminal.feed(text: "a世\(esc)[1;1;1;2;1;2;1;1$v")
        let line = terminal.buffer.lines[1]
        #expect(terminal.getCharacter(for: line[0]) == "a")
        #expect(line[1].width == 1)
        #expect(line[1].code == 0)
    }

    // MARK: - Resizing

    @Test func growingTheScreenWithTheCursorAtTheTopLeavesTheScrollbackAlone() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 3, scrollback: 100)
        terminal.feed(text: "1\r\n2\r\n3\r\n4\r\n5\(esc)[H\(esc)[2J$")
        terminal.resize(cols: 10, rows: 5)
        #expect(terminal.buffer.y == 0)
        #expect(screen(terminal) == ["$", "", "", "", ""])
    }

    @Test func repaintedRowsAreNotJoinedAtTheNextWidening() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 6, scrollback: 10)
        terminal.feed(text: "abcdefgh\r\n")
        terminal.resize(cols: 5, rows: 6)
        #expect(Array(screen(terminal).prefix(2)) == ["abcde", "fgh"])

        terminal.feed(text: "\(esc)[1;1HOne\(esc)[K\r\nTwo\(esc)[K\r\n\r\n")
        terminal.resize(cols: 10, rows: 6)
        #expect(Array(screen(terminal).prefix(2)) == ["One", "Two"])
    }

    @Test func erasingARowFromItsStartEndsTheWrap() {
        for erase in ["\r\(esc)[K", "\(esc)[2K"] {
            let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 3)
            terminal.feed(text: "abcdefg")
            #expect(terminal.buffer.lines[1].isWrapped)
            terminal.feed(text: erase)
            #expect(!terminal.buffer.lines[1].isWrapped)
        }
    }

    @Test func lineFeedInsideAMarkedPromptKeepsTheWrappedCommand() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 3)
        terminal.feed(text: "\(esc)]133;A\u{07}>\(esc)]133;B\u{07}abcdefg\(esc)[1;1H\n")
        #expect(terminal.buffer.lines[1].isWrapped)
    }

    @Test func wideningMeasuresTheRowsItJoins() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 5, rows: 6, scrollback: 10)
        terminal.feed(text: "abcd\r\n世\r\nABCDEFG\r\n\r\n")
        terminal.resize(cols: 10, rows: 6)
        #expect(screen(terminal)[2] == "ABCDEFG")
    }

    // MARK: - Attached images

    @Test func attachedImagesHaveAByteLimitAndTheNewestStays() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        for index in 0..<40 {
            let image = MockTerminalImage(pixelWidth: 1000, pixelHeight: 1000, col: index)
            terminal.buffer.attachImage(image, toLineAt: 0)
        }
        let images = terminal.buffer.lines[0].images ?? []
        let total = images.reduce(0) { $0 + Buffer.estimatedBytes(of: $1) }
        #expect(total <= Buffer.maximumAttachedImageBytes)
        #expect(images.last?.col == 39)
    }

    @Test func imagesThinnerThanOnePointCountTowardsTheLimit() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        #expect(Buffer.estimatedBytes(of: MockTerminalImage(pixelWidth: 0, pixelHeight: 20, col: 0)) > 0)

        let most = Buffer.maximumAttachedImageBytes / Buffer.minimumImageBytes
        for index in 0..<(most + most / 4) {
            terminal.buffer.attachImage(MockTerminalImage(pixelWidth: 0, pixelHeight: 20, col: index), toLineAt: 0)
        }
        #expect((terminal.buffer.lines[0].images?.count ?? 0) <= most)
    }

    @Test func imageOfTheLargestDisplaySizeKeepsAllItsRows() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5, scrollback: 100)
        let buffer = terminal.buffer
        #expect(Buffer.maximumImageScreensHigh == TermexImageLimits.maxScreensHigh)

        // Two screens wide and four high on a 1024 x 1366 point iPad, attached as the view does it.
        let rowCount = buffer.rows * TermexImageLimits.maxScreensHigh
        let rowHeight = 1366 * TermexImageLimits.maxScreensHigh / rowCount
        func draw(col: Int) {
            for _ in 0..<rowCount {
                let stripe = MockTerminalImage(pixelWidth: 2048, pixelHeight: rowHeight, col: col)
                buffer.attachImage(stripe, toLineAt: buffer.y + buffer.yBase)
                terminal.cmdLineFeed()
            }
        }
        func rowsWithImage(col: Int) -> Int {
            (0..<buffer.lines.count).filter { row in
                (buffer.lines[row].images ?? []).contains { $0.col == col }
            }.count
        }

        let stripe = MockTerminalImage(pixelWidth: 2048, pixelHeight: rowHeight, col: 0)
        #expect(Buffer.estimatedBytes(of: stripe) * rowCount > Buffer.maximumAttachedImageBytes)

        draw(col: 1)
        #expect(rowsWithImage(col: 1) == rowCount)

        // The next image still pushes the older one out.
        draw(col: 2)
        #expect(rowsWithImage(col: 2) == rowCount)
        #expect(rowsWithImage(col: 1) <= 1)
    }

    @Test func eraseBelowRemovesTheImagesOfErasedRowsButNotKittyPlacements() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 5)
        terminal.buffer.attachImage(MockTerminalImage(), toLineAt: 0)
        terminal.buffer.attachImage(MockTerminalImage(), toLineAt: 1)
        terminal.buffer.attachImage(MockKittyImage(), toLineAt: 1)

        terminal.feed(text: "\(esc)[1;3H\(esc)[J")
        #expect(terminal.buffer.lines[0].images?.count == 1)
        let remaining = terminal.buffer.lines[1].images ?? []
        let isKitty = remaining.first is KittyPlacementImage
        #expect(remaining.count == 1)
        #expect(isKitty)

        terminal.feed(text: "\(esc)[1;1H\(esc)[J")
        #expect(terminal.buffer.lines[0].images == nil)
        #expect(terminal.buffer.hasAnyImages)
    }
}
#endif
