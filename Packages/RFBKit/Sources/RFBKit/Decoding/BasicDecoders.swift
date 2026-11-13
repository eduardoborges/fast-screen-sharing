/// Raw, CopyRect, RRE, CoRRE, Hextile and Zlib (RFC 6143 §7.7, plus the Zlib encoding from the RFB community spec).
extension UpdateDecoder {
    func decodeRaw(_ rect: IntRect, from reader: ByteReader) async throws {
        guard !rect.isEmpty else { return }
        let rowBytes = rect.width * converter.bytesPerPixel
        let rowsPerChunk = max(1, (1 << 18) / rowBytes)
        var y = rect.y
        while y < rect.maxY {
            let rows = min(rowsPerChunk, rect.maxY - y)
            try await reader.ensure(rows * rowBytes)
            reader.withBytes(rows * rowBytes) { bytes in
                for row in 0..<rows {
                    converter.convertRow(
                        bytes.baseAddress! + row * rowBytes,
                        into: surface.row(y + row) + rect.x,
                        count: rect.width
                    )
                }
            }
            y += rows
        }
    }

    func decodeCopyRect(_ rect: IntRect, from reader: ByteReader) async throws {
        try await reader.ensure(4)
        let source = IntRect(x: Int(reader.u16()), y: Int(reader.u16()), width: rect.width, height: rect.height)
        guard source.maxX <= surface.width, source.maxY <= surface.height else {
            throw RFBError.protocolViolation("CopyRect source \(source) is outside the screen")
        }
        guard !rect.isEmpty else { return }
        surface.move(from: source, toX: rect.x, y: rect.y)
    }

    /// RRE and its compact variant CoRRE, which uses 8-bit sub-rectangle coordinates.
    func decodeRRE(_ rect: IntRect, from reader: ByteReader, compact: Bool) async throws {
        let bytesPerPixel = converter.bytesPerPixel
        try await reader.ensure(4 + bytesPerPixel)
        var remaining = Int(reader.u32())
        let background = reader.withBytes(bytesPerPixel) { converter.pixel(at: $0.baseAddress!) }
        if !rect.isEmpty {
            surface.fill(rect, color: background)
        }

        let itemSize = bytesPerPixel + (compact ? 4 : 8)
        while remaining > 0 {
            let batch = min(remaining, 4096)
            try await reader.ensure(batch * itemSize)
            reader.withBytes(batch * itemSize) { bytes in
                for index in 0..<batch {
                    let item = bytes.baseAddress! + index * itemSize
                    let color = converter.pixel(at: item)
                    let geometry = item + bytesPerPixel
                    let subrect: IntRect
                    if compact {
                        subrect = IntRect(
                            x: rect.x + Int(geometry.load(as: UInt8.self)),
                            y: rect.y + Int(geometry.load(fromByteOffset: 1, as: UInt8.self)),
                            width: Int(geometry.load(fromByteOffset: 2, as: UInt8.self)),
                            height: Int(geometry.load(fromByteOffset: 3, as: UInt8.self))
                        )
                    } else {
                        subrect = IntRect(
                            x: rect.x + geometry.bigEndianU16(at: 0),
                            y: rect.y + geometry.bigEndianU16(at: 2),
                            width: geometry.bigEndianU16(at: 4),
                            height: geometry.bigEndianU16(at: 6)
                        )
                    }
                    let clipped = subrect.intersection(rect)
                    if !clipped.isEmpty {
                        surface.fill(clipped, color: color)
                    }
                }
            }
            remaining -= batch
        }
    }

    func decodeHextile(_ rect: IntRect, from reader: ByteReader) async throws {
        let bytesPerPixel = converter.bytesPerPixel
        var background: UInt32 = 0xFF00_0000
        var foreground: UInt32 = 0xFF00_0000

        for tileY in stride(from: rect.y, to: rect.maxY, by: 16) {
            for tileX in stride(from: rect.x, to: rect.maxX, by: 16) {
                let tile = IntRect(x: tileX, y: tileY, width: min(16, rect.maxX - tileX), height: min(16, rect.maxY - tileY))
                let mask = try await reader.readU8()

                if mask & 0x01 != 0 {
                    let rowBytes = tile.width * bytesPerPixel
                    try await reader.ensure(rowBytes * tile.height)
                    reader.withBytes(rowBytes * tile.height) { bytes in
                        for row in 0..<tile.height {
                            converter.convertRow(
                                bytes.baseAddress! + row * rowBytes,
                                into: surface.row(tile.y + row) + tile.x,
                                count: tile.width
                            )
                        }
                    }
                    continue
                }

                var headerSize = 0
                if mask & 0x02 != 0 { headerSize += bytesPerPixel }
                if mask & 0x04 != 0 { headerSize += bytesPerPixel }
                if mask & 0x08 != 0 { headerSize += 1 }
                try await reader.ensure(headerSize)
                if mask & 0x02 != 0 {
                    background = reader.withBytes(bytesPerPixel) { converter.pixel(at: $0.baseAddress!) }
                }
                if mask & 0x04 != 0 {
                    foreground = reader.withBytes(bytesPerPixel) { converter.pixel(at: $0.baseAddress!) }
                }
                surface.fill(tile, color: background)
                guard mask & 0x08 != 0 else { continue }

                let count = Int(reader.u8())
                let colored = mask & 0x10 != 0
                let itemSize = colored ? bytesPerPixel + 2 : 2
                try await reader.ensure(count * itemSize)
                reader.withBytes(count * itemSize) { bytes in
                    for index in 0..<count {
                        var item = bytes.baseAddress! + index * itemSize
                        var color = foreground
                        if colored {
                            color = converter.pixel(at: item)
                            item += bytesPerPixel
                        }
                        let position = item.load(as: UInt8.self)
                        let size = item.load(fromByteOffset: 1, as: UInt8.self)
                        let subrect = IntRect(
                            x: tile.x + Int(position >> 4),
                            y: tile.y + Int(position & 0x0F),
                            width: Int(size >> 4) + 1,
                            height: Int(size & 0x0F) + 1
                        ).intersection(tile)
                        if !subrect.isEmpty {
                            surface.fill(subrect, color: color)
                        }
                    }
                }
            }
        }
    }

    func decodeZlib(_ rect: IntRect, from reader: ByteReader) async throws {
        let length = Int(try await reader.readU32())
        try await reader.ensure(length)
        let expected = rect.width * rect.height * converter.bytesPerPixel
        let produced = try reader.withBytes(length) { compressed in
            try zlibStream.inflate(compressed, into: &scratch, limit: expected)
        }
        guard produced == expected else {
            throw RFBError.protocolViolation("Zlib rectangle has \(produced) bytes, expected \(expected)")
        }
        guard !rect.isEmpty else { return }
        let rowBytes = rect.width * converter.bytesPerPixel
        scratch.withUnsafeBytes { bytes in
            for row in 0..<rect.height {
                converter.convertRow(
                    bytes.baseAddress! + row * rowBytes,
                    into: surface.row(rect.y + row) + rect.x,
                    count: rect.width
                )
            }
        }
    }
}
