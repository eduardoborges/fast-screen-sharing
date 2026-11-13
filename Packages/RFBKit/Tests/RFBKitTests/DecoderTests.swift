import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RFBKit

@Suite("Decoders")
struct DecoderTests {
    let red: UInt32 = 0xFF0000
    let green: UInt32 = 0x00FF00
    let blue: UInt32 = 0x0000FF
    let white: UInt32 = 0xFFFFFF
    let gray: UInt32 = 0x808080

    private func makeDecoder(width: Int, height: Int, format: PixelFormat = .bgrx8888) -> (UpdateDecoder, Framebuffer) {
        let framebuffer = Framebuffer()
        return (UpdateDecoder(width: width, height: height, format: format, framebuffer: framebuffer), framebuffer)
    }

    @Test func raw() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 4, height: 2)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 1, y: 0, width: 2, height: 2, encoding: Encoding.raw)
        [red, green, blue, white].forEach { message.append(bgrx($0)) }
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 0, 0) == 0)
        #expect(pixel(framebuffer, 1, 0) == red)
        #expect(pixel(framebuffer, 2, 0) == green)
        #expect(pixel(framebuffer, 1, 1) == blue)
        #expect(pixel(framebuffer, 2, 1) == white)
    }

    @Test func rawSixteenBit() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 3, height: 1, format: .rgb565)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: 3, height: 1, encoding: Encoding.raw)
        message.append([0x00, 0xF8, 0xE0, 0x07, 0x1F, 0x00])
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 0, 0) == red)
        #expect(pixel(framebuffer, 1, 0) == green)
        #expect(pixel(framebuffer, 2, 0) == blue)
    }

    @Test func copyRectHandlesOverlap() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 4, height: 1)
        var message = ServerMessage.updateHeader(rectangles: 2)
        message.rectangle(x: 0, y: 0, width: 3, height: 1, encoding: Encoding.raw)
        [red, green, blue].forEach { message.append(bgrx($0)) }
        message.rectangle(x: 1, y: 0, width: 3, height: 1, encoding: Encoding.copyRect)
        message.u16(0)
        message.u16(0)
        _ = try await decode(message, into: decoder)

        #expect([0, 1, 2, 3].map { pixel(framebuffer, $0, 0) } == [red, red, green, blue])
    }

    @Test func rreAndCoRRE() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 8, height: 8)
        var message = ServerMessage.updateHeader(rectangles: 2)
        message.rectangle(x: 0, y: 0, width: 4, height: 4, encoding: Encoding.rre)
        message.u32(1)
        message.append(bgrx(gray))
        message.append(bgrx(red))
        message.u16(1); message.u16(1); message.u16(2); message.u16(2)

        message.rectangle(x: 4, y: 4, width: 4, height: 4, encoding: Encoding.coRRE)
        message.u32(1)
        message.append(bgrx(white))
        message.append(bgrx(blue))
        message.append([0, 0, 1, 4])
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 0, 0) == gray)
        #expect(pixel(framebuffer, 1, 1) == red)
        #expect(pixel(framebuffer, 2, 2) == red)
        #expect(pixel(framebuffer, 3, 3) == gray)
        #expect(pixel(framebuffer, 4, 7) == blue)
        #expect(pixel(framebuffer, 5, 4) == white)
    }

    @Test func hextile() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 20, height: 20)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: 20, height: 20, encoding: Encoding.hextile)
        // 16x16: background, foreground, one sub-rectangle in the foreground color at (2,3) 4x5.
        message.u8(0x02 | 0x04 | 0x08)
        message.append(bgrx(gray))
        message.append(bgrx(red))
        message.u8(1)
        message.append([0x23, 0x34])
        // 4x16: raw.
        message.u8(0x01)
        for index in 0..<(4 * 16) { message.append(bgrx(index.isMultiple(of: 2) ? green : blue)) }
        // 16x4: new background and a colored sub-rectangle.
        message.u8(0x02 | 0x08 | 0x10)
        message.append(bgrx(white))
        message.u8(1)
        message.append(bgrx(blue))
        message.append([0x01, 0x00])
        // 4x4: nothing specified, so the previous background carries over.
        message.u8(0)
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 0, 0) == gray)
        #expect(pixel(framebuffer, 2, 3) == red)
        #expect(pixel(framebuffer, 5, 7) == red)
        #expect(pixel(framebuffer, 6, 8) == gray)
        #expect(pixel(framebuffer, 16, 0) == green)
        #expect(pixel(framebuffer, 17, 0) == blue)
        #expect(pixel(framebuffer, 0, 16) == white)
        #expect(pixel(framebuffer, 0, 17) == blue)
        #expect(pixel(framebuffer, 1, 17) == white)
        #expect(pixel(framebuffer, 1, 16) == white)
        #expect(pixel(framebuffer, 19, 19) == white)
    }

    @Test func zlibKeepsItsStreamAcrossRectangles() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 8, height: 2)
        let deflater = Deflater()
        var message = ServerMessage.updateHeader(rectangles: 2)
        for (row, color) in [(0, red), (1, green)] {
            message.rectangle(x: 0, y: row, width: 8, height: 1, encoding: Encoding.zlib)
            let compressed = deflater.compress((0..<8).flatMap { _ in bgrx(color) })
            message.u32(compressed.count)
            message.append(compressed)
        }
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 7, 0) == red)
        #expect(pixel(framebuffer, 7, 1) == green)
    }

    @Test func zrleCoversEverySubencoding() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 70, height: 70)
        let deflater = Deflater()
        var tiles: [UInt8] = []

        // Tile (0,0) 64x64: palette RLE with three colors. Row 0 red, then everything green
        // except the last pixel, which is blue.
        tiles += [128 + 3] + cpixel(red) + cpixel(green) + cpixel(blue)
        tiles += [0x80] + runLength(64)
        tiles += [0x81] + runLength(64 * 63 - 1)
        tiles += [0x02]
        // Tile (64,0) 6x64: two-color packed palette, alternating columns.
        tiles += [2] + cpixel(white) + cpixel(red)
        for _ in 0..<64 { tiles.append(0b0101_0100) }
        // Tile (0,64) 64x6: plain RLE, one run of blue then gray.
        tiles += [128] + cpixel(blue) + runLength(64) + cpixel(gray) + runLength(64 * 5)
        // Tile (64,64) 6x6: raw.
        tiles.append(0)
        for index in 0..<36 { tiles += cpixel(index == 0 ? green : red) }

        var message = ServerMessage.updateHeader(rectangles: 2)
        message.rectangle(x: 0, y: 0, width: 70, height: 70, encoding: Encoding.zrle)
        let first = deflater.compress(tiles)
        message.u32(first.count)
        message.append(first)

        // A second rectangle on the same stream: one solid tile.
        message.rectangle(x: 0, y: 0, width: 2, height: 1, encoding: Encoding.zrle)
        let compressedSecond = deflater.compress([1] + cpixel(white))
        message.u32(compressedSecond.count)
        message.append(compressedSecond)
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 1, 0) == white)
        #expect(pixel(framebuffer, 40, 0) == red)
        #expect(pixel(framebuffer, 10, 1) == green)
        #expect(pixel(framebuffer, 63, 63) == blue)
        #expect(pixel(framebuffer, 64, 5) == white)
        #expect(pixel(framebuffer, 65, 5) == red)
        #expect(pixel(framebuffer, 69, 0) == red)
        #expect(pixel(framebuffer, 30, 64) == blue)
        #expect(pixel(framebuffer, 30, 69) == gray)
        #expect(pixel(framebuffer, 64, 64) == green)
        #expect(pixel(framebuffer, 69, 69) == red)
    }

    @Test func zrlePackedPalettes() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 5, height: 2)
        let deflater = Deflater()
        var tile: [UInt8] = [5] + cpixel(red) + cpixel(green) + cpixel(blue) + cpixel(white) + cpixel(gray)
        // Four bits per index; each row starts on a byte boundary.
        tile += [0x01, 0x23, 0x40, 0x43, 0x21, 0x00]
        var message = ServerMessage.updateHeader(rectangles: 2)
        message.rectangle(x: 0, y: 0, width: 5, height: 2, encoding: Encoding.zrle)
        let compressed = deflater.compress(tile)
        message.u32(compressed.count)
        message.append(compressed)

        // Three colors use two bits per index.
        let threeColors: [UInt8] = [3] + cpixel(blue) + cpixel(white) + cpixel(gray) + [0b0110_0000]
        message.rectangle(x: 0, y: 1, width: 3, height: 1, encoding: Encoding.zrle)
        let compressedThree = deflater.compress(threeColors)
        message.u32(compressedThree.count)
        message.append(compressedThree)
        _ = try await decode(message, into: decoder)

        #expect((0..<5).map { pixel(framebuffer, $0, 0) } == [red, green, blue, white, gray])
        #expect((0..<5).map { pixel(framebuffer, $0, 1) } == [white, gray, blue, green, red])
    }

    @Test func tightFillCopyAndPalette() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 16, height: 8)
        let streams = [Deflater(), Deflater(), Deflater(), Deflater()]
        var message = ServerMessage.updateHeader(rectangles: 4)

        message.rectangle(x: 0, y: 0, width: 16, height: 8, encoding: Encoding.tight)
        message.u8(0x80)
        message.append(tpixel(gray))

        // Copy filter, under 12 bytes, so it is sent uncompressed.
        message.rectangle(x: 0, y: 0, width: 2, height: 1, encoding: Encoding.tight)
        message.u8(0x00)
        message.append(tpixel(red) + tpixel(green))

        // Two-color palette on stream 1: one bit per pixel.
        message.rectangle(x: 0, y: 1, width: 10, height: 2, encoding: Encoding.tight)
        message.u8(0x50)
        message.u8(1)
        message.u8(1)
        message.append(tpixel(blue) + tpixel(white))
        message.append([0b1010_0000, 0b0100_0000, 0b0000_0000, 0b1100_0000])

        // Five-color palette on stream 2, compressed: one byte per pixel.
        message.rectangle(x: 0, y: 4, width: 16, height: 2, encoding: Encoding.tight)
        message.u8(0x60)
        message.u8(1)
        message.u8(4)
        message.append(tpixel(red) + tpixel(green) + tpixel(blue) + tpixel(white) + tpixel(gray))
        let indices = (0..<32).map { UInt8($0 % 5) }
        let compressed = streams[2].compress(indices)
        message.append(compactLength(compressed.count))
        message.append(compressed)
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 15, 7) == gray)
        #expect(pixel(framebuffer, 0, 0) == red)
        #expect(pixel(framebuffer, 1, 0) == green)
        #expect(pixel(framebuffer, 0, 1) == white)
        #expect(pixel(framebuffer, 1, 1) == blue)
        #expect(pixel(framebuffer, 2, 1) == white)
        #expect(pixel(framebuffer, 3, 1) == blue)
        #expect(pixel(framebuffer, 9, 1) == white)
        #expect(pixel(framebuffer, 0, 2) == blue)
        #expect(pixel(framebuffer, 7, 2) == blue)
        #expect(pixel(framebuffer, 8, 2) == white)
        #expect(pixel(framebuffer, 9, 2) == white)
        #expect((0..<6).map { pixel(framebuffer, $0, 4) } == [red, green, blue, white, gray, red])
        #expect(pixel(framebuffer, 0, 5) == green)
    }

    @Test func tightCopyCompressedAndStreamReset() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 8, height: 8)
        var deflater = Deflater()
        var message = ServerMessage.updateHeader(rectangles: 2)
        let first = (0..<64).flatMap { tpixel($0 < 32 ? red : blue) }
        message.rectangle(x: 0, y: 0, width: 8, height: 8, encoding: Encoding.tight)
        message.u8(0x00)
        let compressed = deflater.compress(first)
        message.append(compactLength(compressed.count))
        message.append(compressed)

        // The server resets stream 0 (bit 0) and starts a fresh zlib stream.
        deflater = Deflater()
        let second = (0..<16).flatMap { _ in tpixel(green) }
        message.rectangle(x: 0, y: 0, width: 4, height: 4, encoding: Encoding.tight)
        message.u8(0x01)
        let compressedSecond = deflater.compress(second)
        message.append(compactLength(compressedSecond.count))
        message.append(compressedSecond)
        _ = try await decode(message, into: decoder)

        #expect(pixel(framebuffer, 3, 3) == green)
        #expect(pixel(framebuffer, 7, 3) == red)
        #expect(pixel(framebuffer, 7, 7) == blue)
    }

    @Test func tightGradient() async throws {
        let width = 6
        let height = 4
        let (decoder, framebuffer) = makeDecoder(width: width, height: height)
        var expected: [[Int]] = []
        for y in 0..<height {
            for x in 0..<width {
                expected.append([(x * 40 + y * 3) % 256, (y * 60) % 256, 255 - x * 20])
            }
        }
        // Encode the residuals the way a Tight server does.
        var residuals: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<3 {
                    let above = y > 0 ? expected[(y - 1) * width + x][c] : 0
                    let left = x > 0 ? expected[y * width + x - 1][c] : 0
                    let aboveLeft = (x > 0 && y > 0) ? expected[(y - 1) * width + x - 1][c] : 0
                    let estimate = min(max(above + left - aboveLeft, 0), 255)
                    residuals.append(UInt8((expected[y * width + x][c] - estimate) & 0xFF))
                }
            }
        }
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: width, height: height, encoding: Encoding.tight)
        message.u8(0x70)
        message.u8(2)
        let compressed = Deflater().compress(residuals)
        message.append(compactLength(compressed.count))
        message.append(compressed)
        _ = try await decode(message, into: decoder)

        for y in 0..<height {
            for x in 0..<width {
                let rgb = expected[y * width + x]
                #expect(pixel(framebuffer, x, y) == UInt32(rgb[0] << 16 | rgb[1] << 8 | rgb[2]))
            }
        }
    }

    @Test func tightJPEG() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 32, height: 32)
        let jpeg = try makeJPEG(width: 16, height: 16, red: 200, green: 40, blue: 90)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 8, y: 8, width: 16, height: 16, encoding: Encoding.tight)
        message.u8(0x90)
        message.append(compactLength(jpeg.count))
        message.append(jpeg)
        _ = try await decode(message, into: decoder)

        let center = pixel(framebuffer, 16, 16)
        #expect(abs(Int(center >> 16 & 0xFF) - 200) <= 4)
        #expect(abs(Int(center >> 8 & 0xFF) - 40) <= 4)
        #expect(abs(Int(center & 0xFF) - 90) <= 4)
        #expect(pixel(framebuffer, 7, 7) == 0)
    }

    @Test func cursorAndDesktopSize() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 10, height: 10)
        var message = ServerMessage.updateHeader(rectangles: 2)
        message.rectangle(x: 2, y: 1, width: 3, height: 2, encoding: Encoding.cursor)
        [red, green, blue, white, gray, red].forEach { message.append(bgrx($0)) }
        message.append([0b1010_0000, 0b0100_0000])
        message.rectangle(x: 0, y: 0, width: 30, height: 20, encoding: Encoding.desktopSize)
        let result = try await decode(message, into: decoder)

        #expect(result.resized)
        #expect(framebuffer.size == (30, 20))
        guard case .cursorChanged(let cursor?) = result.events.first else {
            Issue.record("expected a cursor event")
            return
        }
        #expect(cursor.hotspotX == 2 && cursor.hotspotY == 1)
        #expect(cursor.pixels[0] == 0xFF00_0000 | red)
        #expect(cursor.pixels[1] == 0)
        #expect(cursor.pixels[2] == 0xFF00_0000 | blue)
        #expect(cursor.pixels[4] == 0xFF00_0000 | gray)
    }

    @Test func lastRectEndsTheUpdate() async throws {
        let (decoder, framebuffer) = makeDecoder(width: 2, height: 1)
        var message = ServerMessage.updateHeader(rectangles: 0xFFFF)
        message.rectangle(x: 0, y: 0, width: 1, height: 1, encoding: Encoding.raw)
        message.append(bgrx(red))
        message.rectangle(x: 0, y: 0, width: 0, height: 0, encoding: Encoding.lastRect)
        _ = try await decode(message, into: decoder)
        #expect(pixel(framebuffer, 0, 0) == red)
    }

    @Test func rejectsRectanglesOutsideTheScreen() async throws {
        let (decoder, _) = makeDecoder(width: 4, height: 4)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 3, y: 3, width: 2, height: 2, encoding: Encoding.raw)
        message.append([UInt8](repeating: 0, count: 16))
        await #expect(throws: RFBError.self) {
            _ = try await decode(message, into: decoder)
        }
    }

    @Test func rejectsUnknownEncodings() async throws {
        let (decoder, _) = makeDecoder(width: 4, height: 4)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: 1, height: 1, encoding: 1100)
        await #expect(throws: RFBError.unsupportedEncoding(1100)) {
            _ = try await decode(message, into: decoder)
        }
    }

    @Test func dirtyTilesMergeIntoFewRectangles() {
        var tiles = DirtyTiles(width: 300, height: 200)
        tiles.mark(IntRect(x: 0, y: 0, width: 300, height: 200))
        #expect(tiles.take() == [IntRect(x: 0, y: 0, width: 300, height: 200)])
        #expect(tiles.isEmpty)

        tiles.mark(IntRect(x: 10, y: 10, width: 5, height: 5))
        tiles.mark(IntRect(x: 250, y: 150, width: 100, height: 100))
        let rects = Set(tiles.take())
        #expect(rects == [IntRect(x: 0, y: 0, width: 64, height: 64), IntRect(x: 192, y: 128, width: 108, height: 72)])
    }

    // MARK: Helpers

    private func runLength(_ length: Int) -> [UInt8] {
        var remaining = length - 1
        var bytes: [UInt8] = []
        while remaining >= 255 {
            bytes.append(255)
            remaining -= 255
        }
        bytes.append(UInt8(remaining))
        return bytes
    }

    private func compactLength(_ length: Int) -> [UInt8] {
        var bytes = [UInt8(length & 0x7F)]
        if length > 0x7F {
            bytes[0] |= 0x80
            bytes.append(UInt8(length >> 7 & 0x7F))
            if length > 0x3FFF {
                bytes[1] |= 0x80
                bytes.append(UInt8(length >> 14 & 0xFF))
            }
        }
        return bytes
    }

    private func makeJPEG(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) throws -> [UInt8] {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return [UInt8](data as Data)
    }
}
