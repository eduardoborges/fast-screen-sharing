import Foundation

/// Decodes FramebufferUpdate messages into a private surface, then publishes the changed
/// areas to the shared `Framebuffer`.
final class UpdateDecoder {
    struct Result {
        var resized = false
        var events: [RFBSessionEvent] = []
    }

    let framebuffer: Framebuffer
    let surface: Surface
    var converter: PixelConverter
    /// Encodings the server has used so far, for diagnostics.
    private(set) var encodingsSeen: Set<Int32> = []

    let zlibStream = Inflater()
    let zrleStream = Inflater()
    let tightStreams = (0..<4).map { _ in Inflater() }
    /// Reused output buffer for decompression.
    var scratch: [UInt8] = []
    var palette = [UInt32](repeating: 0, count: 256)

    private var dirty: DirtyTiles
    private let clock = ContinuousClock()
    private var lastPublish: ContinuousClock.Instant
    /// Long updates are shown in steps instead of all at once at the end.
    private let publishInterval = Duration.milliseconds(50)

    init(width: Int, height: Int, format: PixelFormat, framebuffer: Framebuffer) {
        self.framebuffer = framebuffer
        surface = Surface(width: width, height: height)
        converter = PixelConverter(format: format)
        dirty = DirtyTiles(width: width, height: height)
        lastPublish = clock.now
        framebuffer.resize(width: width, height: height)
    }

    func decodeUpdate(from reader: ByteReader) async throws -> Result {
        var result = Result()
        try await reader.ensure(3)
        reader.skip(1)
        let rectangleCount = Int(reader.u16())

        for _ in 0..<rectangleCount {
            try await reader.ensure(12)
            let rect = IntRect(
                x: Int(reader.u16()), y: Int(reader.u16()),
                width: Int(reader.u16()), height: Int(reader.u16())
            )
            let encoding = reader.s32()
            encodingsSeen.insert(encoding)

            switch encoding {
            case Encoding.lastRect:
                publish()
                return result
            case Encoding.cursor:
                result.events.append(.cursorChanged(try await decodeCursor(rect, from: reader)))
                continue
            case Encoding.desktopSize:
                resize(width: rect.width, height: rect.height, result: &result)
                continue
            case Encoding.extendedDesktopSize:
                try await decodeExtendedDesktopSize(rect, from: reader, result: &result)
                continue
            case Encoding.desktopName:
                let length = Int(try await reader.readU32())
                let name = String(decoding: try await reader.readBytes(length), as: UTF8.self)
                result.events.append(.desktopNameChanged(name))
                continue
            default:
                break
            }

            guard rect.maxX <= surface.width, rect.maxY <= surface.height else {
                throw RFBError.protocolViolation("rectangle \(rect) is outside the \(surface.width)x\(surface.height) screen")
            }

            switch encoding {
            case Encoding.raw: try await decodeRaw(rect, from: reader)
            case Encoding.copyRect: try await decodeCopyRect(rect, from: reader)
            case Encoding.rre: try await decodeRRE(rect, from: reader, compact: false)
            case Encoding.coRRE: try await decodeRRE(rect, from: reader, compact: true)
            case Encoding.hextile: try await decodeHextile(rect, from: reader)
            case Encoding.zlib: try await decodeZlib(rect, from: reader)
            case Encoding.tight: try await decodeTight(rect, from: reader)
            case Encoding.zrle: try await decodeZRLE(rect, from: reader)
            default: throw RFBError.unsupportedEncoding(encoding)
            }

            dirty.mark(rect)
            if clock.now - lastPublish > publishInterval {
                publish()
            }
        }
        publish()
        return result
    }

    func setColorMapEntries(first: Int, colors: [(UInt16, UInt16, UInt16)]) {
        for (offset, color) in colors.enumerated() {
            converter.setColorMapEntry(first + offset, red: color.0, green: color.1, blue: color.2)
        }
    }

    private func publish() {
        framebuffer.publish(from: surface, rects: dirty.take())
        lastPublish = clock.now
    }

    private func resize(width: Int, height: Int, result: inout Result) {
        guard width != surface.width || height != surface.height else { return }
        publish()
        surface.resize(width: width, height: height)
        dirty.reset(width: width, height: height)
        framebuffer.resize(width: width, height: height)
        result.resized = true
        result.events.append(.resized(width: width, height: height))
    }

    private func decodeExtendedDesktopSize(_ rect: IntRect, from reader: ByteReader, result: inout Result) async throws {
        try await reader.ensure(4)
        let screenCount = Int(reader.u8())
        reader.skip(3)
        try await reader.discard(screenCount * 16)
        // x carries the reason and y the status; a non-zero status rejects a client request.
        if rect.y == 0 {
            resize(width: rect.width, height: rect.height, result: &result)
        }
    }

    private func decodeCursor(_ rect: IntRect, from reader: ByteReader) async throws -> CursorImage? {
        let width = rect.width
        let height = rect.height
        guard width > 0, height > 0 else { return nil }
        guard width <= 1024, height <= 1024 else {
            throw RFBError.protocolViolation("cursor of \(width)x\(height) is too large")
        }
        let bytesPerPixel = converter.bytesPerPixel
        let maskRowBytes = (width + 7) / 8
        let size = width * height * bytesPerPixel + maskRowBytes * height
        try await reader.ensure(size)
        return reader.withBytes(size) { bytes in
            let base = bytes.baseAddress!
            let mask = base + width * height * bytesPerPixel
            var pixels = [UInt32](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let bit = mask.load(fromByteOffset: y * maskRowBytes + x / 8, as: UInt8.self) >> (7 - UInt8(x % 8))
                    guard bit & 1 == 1 else { continue }
                    let index = y * width + x
                    pixels[index] = converter.pixel(at: base + index * bytesPerPixel) | 0xFF00_0000
                }
            }
            return CursorImage(width: width, height: height, hotspotX: rect.x, hotspotY: rect.y, pixels: pixels)
        }
    }
}

/// Bounds-checked reads over decompressed rectangle data.
struct DataCursor {
    private let buffer: UnsafeRawBufferPointer
    private(set) var offset = 0

    init(_ buffer: UnsafeRawBufferPointer) {
        self.buffer = buffer
    }

    var remaining: Int { buffer.count - offset }

    mutating func u8() throws -> UInt8 {
        guard offset < buffer.count else { throw Self.truncated }
        defer { offset += 1 }
        return buffer[offset]
    }

    mutating func take(_ count: Int) throws -> UnsafeRawPointer {
        guard count >= 0, count <= remaining, let base = buffer.baseAddress else { throw Self.truncated }
        defer { offset += count }
        return base + offset
    }

    private static let truncated = RFBError.protocolViolation("rectangle data is truncated")
}

extension UnsafeRawPointer {
    @inline(__always)
    func bigEndianU16(at offset: Int) -> Int {
        Int(UInt16(bigEndian: loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
    }
}
