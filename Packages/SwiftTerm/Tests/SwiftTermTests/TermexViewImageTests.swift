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
    /// Call it in `defer` as soon as the view exists. On iOS a display link keeps the view alive until it is closed.
    private func close(_ view: TerminalView) {
        #if os(iOS)
        view.updateUiClosed()
        #endif
    }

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
        defer { close(view) }
        let terminal: Terminal = view.terminal
        view.createImage(source: terminal, data: photo, width: .auto, height: .auto, preserveAspectRatio: true)
        #expect(terminal.buffer.hasAnyImages)
    }

    @Test func aStatedResolutionReducesThePictureOnce() throws {
        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal
        let cell: CGSize = view.cellDimension
        let scale = view.getImageScale()
        let width = Int(cell.width * scale) * 8
        let context = try #require(CGContext(data: nil, width: width, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let file = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(file as CFMutableData,
                                                                        "public.png" as CFString, 1, nil))
        let resolution = [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary
        CGImageDestinationAddImage(destination, image, resolution)
        try #require(CGImageDestinationFinalize(destination))

        view.createImage(source: terminal, data: file as Data, width: .auto, height: .auto, preserveAspectRatio: true)

        let attached = try #require(terminal.buffer.lines[0].images?.first as? TerminalView.AppleImage)
        #expect(attached.pixelWidth == Int((CGFloat(width) / scale).rounded(.up)))
    }

    @Test func tallImageTakesAtMostFourScreens() throws {
        let view = makeView()
        defer { close(view) }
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
        defer { close(view) }
        let terminal: Terminal = view.terminal
        // One row high at this shape, the image is a thousandth of a point wide.
        view.createImage(source: terminal, data: try png(width: 1, height: 20_000),
                         width: .auto, height: .cells(1), preserveAspectRatio: true)
        #expect(terminal.buffer.hasAnyImages)
    }

    /// A black PNG with one bit per pixel. The file takes about 12 KB for 10,000 x 10,000 pixels.
    private func blackPng(side: Int) throws -> Data {
        func bytes(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
        func chunk(_ type: String, _ content: [UInt8]) -> [UInt8] {
            let body = Array(type.utf8) + content
            var crc = UInt32.max
            for byte in body {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return bytes(UInt32(content.count)) + body + bytes(~crc)
        }
        // Every row is a filter byte and the pixels, all zero, so the checksum follows from the length.
        let length = side * (1 + (side + 7) / 8)
        let deflated = try NSData(data: Data(count: length)).compressed(using: .zlib) as Data
        let pixels = [0x78, 0x9c] + Array(deflated) + bytes(UInt32(length % 65_521) << 16 | 1)
        let size = bytes(UInt32(side)) + bytes(UInt32(side))
        return Data([137, 80, 78, 71, 13, 10, 26, 10]
            + chunk("IHDR", size + [1, 0, 0, 0, 0]) + chunk("IDAT", pixels) + chunk("IEND", []))
    }

    @Test func smallFileWithAHugePictureIsNotDrawn() throws {
        for (side, isDrawn) in [(100, true), (10_000, false)] {
            let view = makeView()
            defer { close(view) }
            let terminal: Terminal = view.terminal
            let file = try blackPng(side: side)
            #expect(file.count < 100_000)
            view.feed(text: "\u{1b}]1337;File=inline=1:\(file.base64EncodedString())\u{07}")
            #expect(terminal.buffer.hasAnyImages == isDrawn)
        }
    }

    @Test func onlyCommonPictureFormatsAreDrawn() throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for type in ["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff"] {
            #expect(TermexImageLimits.canDecode(try encoded(context, as: type)), "\(type)")
        }

        // ImageIO can read a Photoshop file, but no terminal program sends one.
        let photoshop = try encoded(context, as: "com.adobe.photoshop-image")
        #expect(!TermexImageLimits.canDecode(photoshop))
        #expect(TermexImageLimits.image(from: photoshop) == nil)

        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal
        terminal.feed(text: "\u{1b}]1337;File=inline=1:\(photoshop.base64EncodedString())\u{07}")
        #expect(!terminal.buffer.hasAnyImages)
    }

    /// The inputs from the SwiftTerm advisories GHSA-45h2-xwcc-qjvw, GHSA-5f3c-w4m7-9mfw and
    /// GHSA-ggcc-64xw-85x4. Most of them end the process or hang it in an unmodified 1.20.0.
    @Test(arguments: [
        "\u{1b}Pq#0~~\u{1b}\\",
        "\u{1b}Pq#99999999999999999999~\u{1b}\\",
        "\u{1b}Pq#1!99999999999999999999~\u{1b}\\",
        "\u{1b}Pq#1!999999999~-\u{1b}\\",
        "\u{1b}_Ga=T,f=32,s=1,v=1,o=z;AAAA\u{1b}\\",
        "\u{1b}[5;5H\u{1b}_Ga=T,f=32,s=1,v=1,c=999999999999999999;AAD//w==\u{1b}\\",
        "\u{1b}_Ga=T,f=32,s=1,v=1,c=9223372036854775807,r=9223372036854775807;AAD//w==\u{1b}\\",
        "\u{1b}_Ga=d,d=r,x=1,y=4294967296\u{1b}\\",
        "\u{1b}_Ga=T,f=32,s=1,v=1,i=1,p=1;AAD//w==\u{1b}\\\u{1b}_Ga=p,i=1,p=2,P=1,Q=1,V=9223372036854775807\u{1b}\\",
        "\u{1b}_Ga=T,f=32,s=1,v=1,r=999999999;AAD//w==\u{1b}\\",
        "\u{1b}_Ga=T,f=32,s=1,v=1,c=999999999;AAD//w==\u{1b}\\",
        "\u{1b}]1337;File=inline=1;width=5:R0lGODlhAQABAAAAADs=\u{07}",
        "\u{1b}[8;24;80t",
        "\u{1b}]104;-1\u{07}",
        "\u{1b}[?69h\u{1b}[670s\u{1b}[F\u{1F600}\n"
    ])
    func outputFromTheAdvisoriesLeavesTheTerminalWorking(output: String) {
        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal
        view.feed(text: output)
        terminal.resize(cols: 10, rows: 5)
        view.feed(text: "\u{1b}c" + "OK")
        #expect(terminal.buffer.x == 2)
        #expect(terminal.buffer.y == 0)
    }

    @Test func largestPictureInAFileCountsTowardsTheLimit() throws {
        func image(side: Int) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            return try #require(context.makeImage())
        }
        let file = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(file as CFMutableData,
                                                                        "public.tiff" as CFString, 2, nil))
        CGImageDestinationAddImage(destination, try image(side: 8), nil)
        CGImageDestinationAddImage(destination, try image(side: 64), nil)
        try #require(CGImageDestinationFinalize(destination))

        // The system chooses which one it draws, so a small first picture must not hide a large one.
        #expect(!TermexImageLimits.canDecode(file as Data, limit: 63 * 64))
        #expect(TermexImageLimits.canDecode(file as Data, limit: 64 * 64))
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
        defer { close(view) }
        let terminal: Terminal = view.terminal

        for request in requests {
            view.insertImage(empty, width: request.width, height: request.height, preserveAspectRatio: true)
            #expect(!terminal.buffer.hasAnyImages)
        }
    }

    // insertImage checks the size first. These two are the second barrier, so the test calls them.
    @Test func scalingAndCuttingRefuseASizeThatCannotBeDrawn() throws {
        let view = makeView()
        defer { close(view) }
        let picture = try #require(TTImage(data: try png(width: 4, height: 4)))
        #expect(view.scale(image: picture, size: .zero) === picture)
        #expect(view.drawImageInStripe(image: picture, srcY: 0, width: 4, srcHeight: 1, dstHeight: 1,
                                       size: CGSize(width: CGFloat.infinity, height: 1)) == nil)
        #expect(view.drawImageInStripe(image: picture, srcY: 0, width: 4, srcHeight: 1, dstHeight: 1,
                                       size: CGSize(width: 4, height: 1)) != nil)
    }

#if os(macOS)
    @Test func imageWhoseShapeGivesAnEndlessWidthIsNotAttached() {
        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal
        let image = TTImage(size: CGSize(width: 1e300, height: 1e-300))
        view.insertImage(image, width: .auto, height: .cells(3), preserveAspectRatio: true)
        #expect(!terminal.buffer.hasAnyImages)
    }

    @Test func requestsToResizeTheTextAreaAreIgnored() {
        let view = makeView()
        defer { close(view) }
        let terminal: Terminal = view.terminal

        terminal.feed(text: "\u{1b}[8;24;80tOK")
        #expect(terminal.buffer.x == 2)
        // The other case with the name `resizeTo`, which no escape sequence sends.
        #expect(view.windowCommand(source: terminal, command: .resizeTo(lines: 24)) == nil)
    }
#endif

    @Test func aSmallerCopyFitsAlsoWhenItsShortSideIsRoundedUp() {
        let limit = TermexImageLimits.maxPixels * 4
        // 16 bits per channel, in the shape of a camera picture: 3547 by 2365 is just too large.
        #expect(TermexImageLimits.reducedSide(3547, ratio: 2.0 / 3.0, bytesPerPixel: 8, maxBytes: limit) == 3546)
        #expect(TermexImageLimits.reducedSide(4096, ratio: 1, bytesPerPixel: 4, maxBytes: limit) == 4096)
        #expect(TermexImageLimits.reducedSide(1, ratio: 1, bytesPerPixel: 8, maxBytes: 1) == 1)
    }

    @Test func placeholderPicturesCountWithTheirDecodedSize() throws {
        #expect(TermexImageLimits.decodedBytes(of: .png(try png(width: 30, height: 20))) == 30 * 20 * 4)
        #expect(TermexImageLimits.decodedBytes(of: .png(Data([1, 2, 3]))) == 0)
        // Sent as `f=100` too.
        let context = try #require(CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        #expect(TermexImageLimits.decodedBytes(of: .png(try encoded(context, as: "public.jpeg"))) == 30 * 20 * 4)
        #expect(TermexImageLimits.decodedBytes(of: .rgba(bytes: [1, 2, 3, 4], width: 1, height: 1)) == 4)
    }

#if os(iOS)
    @Test func imageInAViewWithoutASizeIsSkipped() throws {
        let view = TerminalView(frame: .zero)
        defer { close(view) }
        let terminal: Terminal = view.terminal
        let image = try png(width: 2, height: 2)

        view.createImage(source: terminal, data: image, width: .percent(50), height: .percent(50), preserveAspectRatio: true)

        #expect(!terminal.buffer.hasAnyImages)
    }
#endif

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func textureOfRawPixelsStartsWithTheLastRow() throws {
        let view = makeView()
        defer { close(view) }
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
