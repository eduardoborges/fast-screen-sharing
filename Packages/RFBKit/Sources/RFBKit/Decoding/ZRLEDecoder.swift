/// ZRLE (RFC 6143 §7.7.6): 64x64 tiles inside one continuous zlib stream. This is what
/// macOS Screen Sharing sends.
extension UpdateDecoder {
    func decodeZRLE(_ rect: IntRect, from reader: ByteReader) async throws {
        let length = Int(try await reader.readU32())
        try await reader.ensure(length)

        let pixelSize = converter.compactBytes
        let tileCount = ((rect.width + 63) / 64) * ((rect.height + 63) / 64)
        // Worst case: single-pixel runs everywhere plus a full palette in every tile.
        let limit = rect.width * rect.height * (pixelSize + 1) + tileCount * (1 + 127 * pixelSize) + 64
        let produced = try reader.withBytes(length) { compressed in
            try zrleStream.inflate(compressed, into: &scratch, limit: limit)
        }

        try scratch.withUnsafeBytes { bytes in
            var cursor = DataCursor(UnsafeRawBufferPointer(rebasing: bytes[0..<produced]))
            for tileY in stride(from: rect.y, to: rect.maxY, by: 64) {
                for tileX in stride(from: rect.x, to: rect.maxX, by: 64) {
                    let tile = IntRect(x: tileX, y: tileY, width: min(64, rect.maxX - tileX), height: min(64, rect.maxY - tileY))
                    try decodeZRLETile(tile, cursor: &cursor)
                }
            }
        }
    }

    private func decodeZRLETile(_ tile: IntRect, cursor: inout DataCursor) throws {
        let pixelSize = converter.compactBytes
        let subencoding = Int(try cursor.u8())

        switch subencoding {
        case 0:
            let data = try cursor.take(tile.width * tile.height * pixelSize)
            for row in 0..<tile.height {
                let destination = surface.row(tile.y + row) + tile.x
                let source = data + row * tile.width * pixelSize
                for column in 0..<tile.width {
                    destination[column] = converter.compactPixel(at: source + column * pixelSize)
                }
            }

        case 1:
            surface.fill(tile, color: converter.compactPixel(at: try cursor.take(pixelSize)))

        case 2...16:
            let paletteSize = subencoding
            try readPalette(count: paletteSize, cursor: &cursor)
            let bitsPerIndex = paletteSize == 2 ? 1 : paletteSize <= 4 ? 2 : 4
            let rowBytes = (tile.width * bitsPerIndex + 7) / 8
            let data = try cursor.take(rowBytes * tile.height)
            let indexMask = UInt8((1 << bitsPerIndex) - 1)
            for row in 0..<tile.height {
                let destination = surface.row(tile.y + row) + tile.x
                let source = data + row * rowBytes
                for column in 0..<tile.width {
                    let bitOffset = column * bitsPerIndex
                    let byte = source.load(fromByteOffset: bitOffset / 8, as: UInt8.self)
                    let shift = UInt8(8 - bitsPerIndex - bitOffset % 8)
                    let index = Int((byte >> shift) & indexMask)
                    guard index < paletteSize else { throw RFBError.protocolViolation("ZRLE palette index out of range") }
                    destination[column] = palette[index]
                }
            }

        case 128:
            var position = 0
            let total = tile.width * tile.height
            while position < total {
                let color = converter.compactPixel(at: try cursor.take(pixelSize))
                let run = try runLength(&cursor)
                guard position + run <= total else { throw RFBError.protocolViolation("ZRLE run overflows its tile") }
                fillRun(tile, from: position, count: run, color: color)
                position += run
            }

        case 130...255:
            let paletteSize = subencoding - 128
            try readPalette(count: paletteSize, cursor: &cursor)
            var position = 0
            let total = tile.width * tile.height
            while position < total {
                let value = Int(try cursor.u8())
                let index = value & 0x7F
                guard index < paletteSize else { throw RFBError.protocolViolation("ZRLE palette index out of range") }
                let run = value & 0x80 != 0 ? try runLength(&cursor) : 1
                guard position + run <= total else { throw RFBError.protocolViolation("ZRLE run overflows its tile") }
                fillRun(tile, from: position, count: run, color: palette[index])
                position += run
            }

        default:
            throw RFBError.protocolViolation("unknown ZRLE subencoding \(subencoding)")
        }
    }

    private func readPalette(count: Int, cursor: inout DataCursor) throws {
        let pixelSize = converter.compactBytes
        let data = try cursor.take(count * pixelSize)
        for index in 0..<count {
            palette[index] = converter.compactPixel(at: data + index * pixelSize)
        }
    }

    /// Run lengths are a sequence of bytes summed until one is not 255, plus one.
    private func runLength(_ cursor: inout DataCursor) throws -> Int {
        var length = 1
        while true {
            let byte = try cursor.u8()
            length += Int(byte)
            if byte != 255 { return length }
        }
    }

    /// Fills `count` pixels starting at a row-major offset inside the tile, wrapping across rows.
    private func fillRun(_ tile: IntRect, from start: Int, count: Int, color: UInt32) {
        var position = start
        var remaining = count
        while remaining > 0 {
            let row = position / tile.width
            let column = position % tile.width
            let span = min(remaining, tile.width - column)
            (surface.row(tile.y + row) + tile.x + column).update(repeating: color, count: span)
            position += span
            remaining -= span
        }
    }
}
