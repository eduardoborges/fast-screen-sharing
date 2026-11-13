import Foundation
import Testing
@testable import RFBKit

/// Decode speed on a Retina-sized screen. Run with:
/// RFBKIT_BENCHMARK=1 swift test -c release --filter Performance
@Suite("Performance", .enabled(if: ProcessInfo.processInfo.environment["RFBKIT_BENCHMARK"] != nil))
struct PerformanceTests {
    let width = 2880
    let height = 1800

    @Test func zrleFullScreen() async throws {
        // A desktop-like mix: mostly flat tiles, some text-like palette tiles, a few photo tiles.
        var tiles: [UInt8] = []
        var tileIndex = 0
        for tileY in stride(from: 0, to: height, by: 64) {
            for tileX in stride(from: 0, to: width, by: 64) {
                let tileWidth = min(64, width - tileX)
                let tileHeight = min(64, height - tileY)
                let pixels = tileWidth * tileHeight
                switch tileIndex % 10 {
                case 0:
                    tiles.append(0)
                    for index in 0..<pixels {
                        tiles += cpixel(UInt32(truncatingIfNeeded: index &* 2_654_435_761))
                    }
                case 1, 2, 3:
                    tiles.append(128 + 2)
                    tiles += cpixel(0xFFFFFF) + cpixel(0x202020)
                    var remaining = pixels
                    var color: UInt8 = 0
                    while remaining > 0 {
                        let run = min(remaining, 1 + (remaining % 7))
                        tiles.append(0x80 | color)
                        tiles += runLengthBytes(run)
                        remaining -= run
                        color ^= 1
                    }
                default:
                    tiles += [1] + cpixel(0x3366CC)
                }
                tileIndex += 1
            }
        }
        let compressed = Deflater(level: 1).compress(tiles)
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: width, height: height, encoding: Encoding.zrle)
        message.u32(compressed.count)
        message.append(compressed)

        let milliseconds = try await measure(iterations: 10) {
            let decoder = UpdateDecoder(width: width, height: height, format: .bgrx8888, framebuffer: Framebuffer())
            _ = try await decode(message, into: decoder)
        }
        print("ZRLE \(width)x\(height), \(compressed.count / 1024) KB compressed: \(String(format: "%.1f", milliseconds)) ms per frame")
    }

    @Test func rawFullScreen() async throws {
        var message = ServerMessage.updateHeader(rectangles: 1)
        message.rectangle(x: 0, y: 0, width: width, height: height, encoding: Encoding.raw)
        message.append([UInt8](repeating: 0x7F, count: width * height * 4))

        let milliseconds = try await measure(iterations: 10) {
            let decoder = UpdateDecoder(width: width, height: height, format: .bgrx8888, framebuffer: Framebuffer())
            _ = try await decode(message, into: decoder)
        }
        print("Raw \(width)x\(height) (\(width * height * 4 / 1_048_576) MB): \(String(format: "%.1f", milliseconds)) ms per frame")
    }

    private func measure(iterations: Int, _ body: () async throws -> Void) async rethrows -> Double {
        try await body()
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<iterations {
            try await body()
        }
        let elapsed = clock.now - start
        return Double(elapsed.components.seconds) * 1000 / Double(iterations)
            + Double(elapsed.components.attoseconds) / 1e15 / Double(iterations)
    }

    private func runLengthBytes(_ length: Int) -> [UInt8] {
        var remaining = length - 1
        var bytes: [UInt8] = []
        while remaining >= 255 {
            bytes.append(255)
            remaining -= 255
        }
        bytes.append(UInt8(remaining))
        return bytes
    }
}
