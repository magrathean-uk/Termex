//
//  MetalStorageTests.swift
//
//  Termex: storage counters, lazy colour atlas and atlas-pressure recovery
//  (issue #91).
//

#if os(macOS)
import AppKit
import CoreText
import Foundation
import Metal
import MetalKit
import Testing

@testable import SwiftTerm

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil), .serialized)
@MainActor
struct MetalStorageTests {
    private func makeRenderer() throws -> (MetalTerminalRenderer, TerminalView, MTKView) {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let mtk = MTKView(frame: view.bounds, device: MTLCreateSystemDefaultDevice())
        let renderer = try MetalTerminalRenderer(view: mtk, terminalView: view)
        return (renderer, view, mtk)
    }

    private func distinctGlyphs(count: Int, from font: CTFont) -> [CGGlyph] {
        let total = CTFontGetGlyphCount(font)
        return (1..<min(Int(total), count + 1)).map { CGGlyph($0) }
    }

    @Test func colourAtlasIsNotAllocatedUntilAColourGlyphIsUsed() throws {
        let (renderer, _, _) = try makeRenderer()
        var stats = renderer.storageStats
        #expect(stats.colorAtlasSize == 0)
        let gray = stats.nominalAtlasBytes

        let font = CTFontCreateWithName("Apple Color Emoji" as CFString, 24, nil)
        var chars: [UniChar] = [0xD83D, 0xDE00]
        var glyphs = [CGGlyph](repeating: 0, count: 2)
        #expect(CTFontGetGlyphsForCharacters(font, &chars, &glyphs, 2))
        #expect(renderer.debugPrepareGlyph(font: font, glyph: glyphs[0]) == true)
        stats = renderer.storageStats
        #expect(stats.colorAtlasSize == 1024)
        #expect(stats.nominalAtlasBytes > gray)
    }

    @Test func oneAndFourRenderersReportStorage() throws {
        var perRenderer: [Int] = []
        var keep: [(MetalTerminalRenderer, TerminalView, MTKView)] = []
        for _ in 0..<4 {
            let r = try makeRenderer()
            keep.append(r)
            perRenderer.append(r.0.storageStats.nominalAtlasBytes)
        }
        let one = perRenderer[0]
        let four = perRenderer.reduce(0, +)
        print("Termex storage: nominal atlas bytes one=\(one) four=\(four)")
        // Grayscale only (1024^2 * 1 * 2 shadow); colour atlas is lazy.
        #expect(one == 1024 * 1024 * 2)
        #expect(four == one * 4)
    }

    @Test func atlasPressureResetsAndGlyphsRasteriseAgain() throws {
        setenv("SWIFTTERM_ATLAS_MAX", "512", 1)
        defer { unsetenv("SWIFTTERM_ATLAS_MAX") }
        let (renderer, _, _) = try makeRenderer()
        let font = CTFontCreateWithName("Menlo" as CFString, 64, nil)
        let glyphs = distinctGlyphs(count: 400, from: font)
        var placed = 0
        for g in glyphs {
            if let ok = renderer.debugPrepareGlyph(font: font, glyph: g) {
                #expect(ok)
                placed += 1
            }
        }
        let stats = renderer.storageStats
        print("Termex storage: grayscale=\(stats.grayscaleAtlasSize) grows=\(stats.atlasGrows) resets=\(stats.atlasResets) frozen=\(stats.frozenMisses) placed=\(placed)")
        #expect(stats.atlasResets > 0)
        // After a reset, earlier glyphs re-rasterise on their next request.
        for g in glyphs.prefix(50) {
            #expect(renderer.debugPrepareGlyph(font: font, glyph: g) != false)
        }
    }

    @Test func blankGlyphIsCachedAndEachSizeHasItsOwnEntry() throws {
        let (renderer, _, _) = try makeRenderer()
        let small = CTFontCreateWithName("Menlo" as CFString, 12, nil)
        let large = CTFontCreateWithName("Menlo" as CFString, 24, nil)
        var chars: [UniChar] = [0x20, 0x41]
        var glyphs = [CGGlyph](repeating: 0, count: 2)
        #expect(CTFontGetGlyphsForCharacters(small, &chars, &glyphs, 2))

        #expect(renderer.debugPrepareGlyph(font: small, glyph: glyphs[0]) == nil)
        #expect(renderer.debugPrepareGlyph(font: small, glyph: glyphs[0]) == nil)
        #expect(renderer.storageStats.cachedGlyphs == 1)

        #expect(renderer.debugPrepareGlyph(font: small, glyph: glyphs[1]) == true)
        #expect(renderer.debugPrepareGlyph(font: large, glyph: glyphs[1]) == true)
        #expect(renderer.storageStats.cachedGlyphs == 3)
    }

    @Test func frozenAtlasCountsMissesAndRecoversWhenUnfrozen() throws {
        let atlas = try #require(GlyphAtlas(device: MTLCreateSystemDefaultDevice()!, size: 256, maxSize: 256, format: .grayscale))
        var placed = 0
        while atlas.ensureRegion(width: 60, height: 60) != nil, placed < 100 { placed += 1 ; if atlas.resetCount > 0 { break } }
        #expect(atlas.resetCount == 1)
        atlas.frozen = true
        var misses = 0
        for _ in 0..<50 where atlas.ensureRegion(width: 60, height: 60) == nil { misses += 1 }
        #expect(misses > 0)
        #expect(atlas.frozenMissCount == misses)
        atlas.frozen = false
        #expect(atlas.ensureRegion(width: 60, height: 60) != nil)
    }
}
#endif
