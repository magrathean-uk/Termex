//
//  TermexViewImageTests.swift
//
//  Termex: limits for inline images, window requests and the row order of Metal image textures.
//

#if os(macOS) || os(iOS)
import CoreGraphics
import Foundation
import ImageIO
import MetalKit
import Testing

@testable import SwiftTerm

@MainActor
@Suite(.serialized) struct TermexViewImageTests {
    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height,
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try encoded(context, as: "public.png")
    }

    /// A TIFF with four 32-bit float channels, 16 bytes per pixel.
    private func floatTiff(width: Int, height: Int) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = try #require(CGContext(data: nil, width: width, height: height,
                                             bitsPerComponent: 32, bytesPerRow: 0,
                                             space: space, bitmapInfo: info))
        return try encoded(context, as: "public.tiff")
    }

    private func encoded(_ context: CGContext, as type: String) throws -> Data {
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData,
                                                                        type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func onlyImagesOfAReasonableSizeAreDecoded() throws {
        #expect(TermexImageLimits.canDecode(width: 4096, height: 4096))
        #expect(!TermexImageLimits.canDecode(width: 4097, height: 4096))
        #expect(!TermexImageLimits.canDecode(width: Int.max, height: 2))
        #expect(!TermexImageLimits.canDecode(width: 0, height: 1))

        let small = try png(width: 3, height: 5)
        #expect(TermexImageLimits.canDecode(small))
        #expect(!TermexImageLimits.canDecode(Data("no image".utf8)))
    }

    @Test func largePhotoIsDrawnFromASmallerCopy() throws {
        let limit = TermexImageLimits.maxSourcePixels
        #expect(TermexImageLimits.canDecode(width: 8064, height: 6048, limit: limit))
        #expect(!TermexImageLimits.canDecode(width: 10_000, height: 10_000, limit: limit))

        let photo = try png(width: 6000, height: 3000)
        #expect(!TermexImageLimits.canDecode(photo))
        let copy = try #require(TermexImageLimits.image(from: photo))
        #expect(copy.size == CGSize(width: 4096, height: 2048))
        #expect(TermexImageLimits.image(from: Data("no image".utf8)) == nil)

        let view = makeView()
        let terminal: Terminal = view.terminal
        view.createImage(source: terminal, data: photo, width: .auto, height: .auto, preserveAspectRatio: true)
        #expect(terminal.buffer.hasAnyImages)
    }

    @Test func tallImageTakesAtMostFourScreens() throws {
        let view = makeView()
        let terminal: Terminal = view.terminal
        let image = try png(width: 1, height: 100)

        // Ten cells wide at this shape would need hundreds of rows.
        view.createImage(source: terminal, data: image, width: .cells(10), height: .auto, preserveAspectRatio: true)

        let lines = terminal.buffer.lines
        let rowsWithImage = (0..<lines.count).filter { lines[$0].images != nil }.count
        #expect(rowsWithImage > 0)
        #expect(rowsWithImage <= terminal.rows * TermexImageLimits.maxScreensHigh + 1)
    }

    @Test func imageThinnerThanAPixelIsDrawn() throws {
        let view = makeView()
        let terminal: Terminal = view.terminal
        // One row high at this shape, the image is a thousandth of a point wide.
        view.createImage(source: terminal, data: try png(width: 1, height: 20_000),
                         width: .auto, height: .cells(1), preserveAspectRatio: true)
        #expect(terminal.buffer.hasAnyImages)
    }

    private func pdf() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 10, height: 10)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func pdfIsNotDrawnAsAnImage() throws {
        let document = try pdf()
        #expect(!TermexImageLimits.canDecode(document))
        #expect(TermexImageLimits.image(from: document) == nil)

        let view = makeView()
        let terminal: Terminal = view.terminal
        terminal.feed(text: "\u{1b}]1337;File=inline=1:\(document.base64EncodedString())\u{07}")
        #expect(!terminal.buffer.hasAnyImages)
    }

    @Test func deepColourCountsTowardsTheDecodedByteLimit() throws {
        // A small limit keeps the test small in memory: 64 x 64 pixels of 8-bit colour.
        let limit = 64 * 64
        let ordinary = try png(width: 64, height: 64)
        let deep = try floatTiff(width: 64, height: 64)

        #expect(TermexImageLimits.canDecode(ordinary, limit: limit))
        #expect(!TermexImageLimits.canDecode(deep, limit: limit))
        #expect(TermexImageLimits.canDecode(deep, limit: limit * 4))
    }

    @Test func imageWithoutASizeIsNotAttached() {
        #if os(macOS)
        let empty = TTImage(size: .zero)
        #else
        let empty = TTImage()
        #endif
        let requests: [(width: ImageSizeRequest, height: ImageSizeRequest)] = [
            (.cells(10), .auto), (.auto, .cells(3)), (.cells(10), .cells(3))
        ]
        let view = makeView()
        let terminal: Terminal = view.terminal

        for request in requests {
            view.insertImage(empty, width: request.width, height: request.height, preserveAspectRatio: true)
            #expect(!terminal.buffer.hasAnyImages)
        }
    }

#if os(macOS)
    @Test func requestsToResizeTheTextAreaAreIgnored() {
        let view = makeView()
        let terminal: Terminal = view.terminal

        terminal.feed(text: "\u{1b}[8;24;80tOK")
        #expect(terminal.buffer.x == 2)
        // The other case with the name `resizeTo`, which no escape sequence sends.
        #expect(view.windowCommand(source: terminal, command: .resizeTo(lines: 24)) == nil)
    }
#endif

#if os(iOS)
    @Test func imageInAViewWithoutASizeIsSkipped() throws {
        let view = TerminalView(frame: .zero)
        let terminal: Terminal = view.terminal
        let image = try png(width: 2, height: 2)

        view.createImage(source: terminal, data: image, width: .percent(50), height: .percent(50), preserveAspectRatio: true)

        #expect(!terminal.buffer.hasAnyImages)
    }
#endif

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func textureOfRawPixelsStartsWithTheLastRow() throws {
        let view = makeView()
        let metalView = MTKView(frame: view.bounds, device: MTLCreateSystemDefaultDevice())
        let renderer = try MetalTerminalRenderer(view: metalView, terminalView: view)
        let top: [UInt8] = [255, 0, 0, 255]
        let bottom: [UInt8] = [0, 0, 255, 255]

        let texture = try #require(renderer.textureFromRGBA(bytes: top + bottom, width: 1, height: 2))

        var pixels = [UInt8](repeating: 0, count: 8)
        texture.getBytes(&pixels, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 2), mipmapLevel: 0)
        #expect(pixels == bottom + top)

        let tooShort = renderer.textureFromRGBA(bytes: top, width: 1, height: 2)
        #expect(tooShort?.width == nil)
    }
}
#endif
