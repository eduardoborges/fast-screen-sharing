import CoreGraphics
import Foundation
import ImageIO

/// Tight encoding: solid fills, JPEG, and zlib data with copy, palette or gradient filters,
/// over four zlib streams that the server can reset independently.
extension UpdateDecoder {
    func decodeTight(_ rect: IntRect, from reader: ByteReader) async throws {
        let control = Int(try await reader.readU8())
        for stream in 0..<4 where control & (1 << stream) != 0 {
            tightStreams[stream].reset()
        }

        let kind = control >> 4
        let pixelSize = converter.tightBytes
        switch kind {
        case 0x08:
            try await reader.ensure(pixelSize)
            let color = reader.withBytes(pixelSize) { converter.tightPixel(at: $0.baseAddress!) }
            if !rect.isEmpty {
                surface.fill(rect, color: color)
            }

        case 0x09:
            let length = try await readCompactLength(from: reader)
            try await reader.ensure(length)
            try reader.withBytes(length) { try drawJPEG($0, in: rect) }

        case 0..<8:
            let stream = kind & 0x03
            let filter = kind & 0x04 != 0 ? Int(try await reader.readU8()) : 0
            switch filter {
            case 0:
                let size = rect.width * rect.height * pixelSize
                try await readTightData(size: size, stream: stream, from: reader)
                scratch.withUnsafeBytes { bytes in
                    for row in 0..<rect.height {
                        let destination = surface.row(rect.y + row) + rect.x
                        let source = bytes.baseAddress! + row * rect.width * pixelSize
                        for column in 0..<rect.width {
                            destination[column] = converter.tightPixel(at: source + column * pixelSize)
                        }
                    }
                }

            case 1:
                let colorCount = Int(try await reader.readU8()) + 1
                try await reader.ensure(colorCount * pixelSize)
                reader.withBytes(colorCount * pixelSize) { bytes in
                    for index in 0..<colorCount {
                        palette[index] = converter.tightPixel(at: bytes.baseAddress! + index * pixelSize)
                    }
                }
                let rowBytes = colorCount == 2 ? (rect.width + 7) / 8 : rect.width
                try await readTightData(size: rowBytes * rect.height, stream: stream, from: reader)
                scratch.withUnsafeBytes { bytes in
                    for row in 0..<rect.height {
                        let destination = surface.row(rect.y + row) + rect.x
                        let source = bytes.baseAddress! + row * rowBytes
                        for column in 0..<rect.width {
                            let index: Int
                            if colorCount == 2 {
                                index = Int(source.load(fromByteOffset: column / 8, as: UInt8.self) >> (7 - UInt8(column % 8))) & 1
                            } else {
                                index = min(Int(source.load(fromByteOffset: column, as: UInt8.self)), colorCount - 1)
                            }
                            destination[column] = palette[index]
                        }
                    }
                }

            case 2:
                let size = rect.width * rect.height * pixelSize
                try await readTightData(size: size, stream: stream, from: reader)
                applyGradient(rect)

            default:
                throw RFBError.protocolViolation("unknown Tight filter \(filter)")
            }

        default:
            throw RFBError.protocolViolation("unsupported Tight compression \(kind)")
        }
    }

    /// Lengths of 1 to 3 bytes, 7 bits each, least significant first.
    private func readCompactLength(from reader: ByteReader) async throws -> Int {
        var byte = Int(try await reader.readU8())
        var length = byte & 0x7F
        if byte & 0x80 != 0 {
            byte = Int(try await reader.readU8())
            length |= (byte & 0x7F) << 7
            if byte & 0x80 != 0 {
                byte = Int(try await reader.readU8())
                length |= byte << 14
            }
        }
        return length
    }

    /// Leaves `size` bytes at the start of `scratch`. Data under 12 bytes is sent uncompressed.
    private func readTightData(size: Int, stream: Int, from reader: ByteReader) async throws {
        if scratch.count < size {
            scratch.append(contentsOf: repeatElement(0, count: size - scratch.count))
        }
        if size < 12 {
            try await reader.ensure(size)
            reader.withBytes(size) { bytes in
                scratch.withUnsafeMutableBytes { $0.copyMemory(from: bytes) }
            }
            return
        }
        let length = try await readCompactLength(from: reader)
        try await reader.ensure(length)
        let produced = try reader.withBytes(length) { compressed in
            try tightStreams[stream].inflate(compressed, into: &scratch, limit: size)
        }
        guard produced == size else {
            throw RFBError.protocolViolation("Tight data has \(produced) bytes, expected \(size)")
        }
    }

    /// Each component is predicted from its left, upper and upper-left neighbors; the data holds the difference.
    private func applyGradient(_ rect: IntRect) {
        let width = rect.width
        let format = converter.format
        let threeBytes = converter.tightBytes == 3
        let maxima: [Int] = threeBytes ? [255, 255, 255] : [Int(format.redMax), Int(format.greenMax), Int(format.blueMax)]
        let shifts: [UInt32] = [UInt32(format.redShift), UInt32(format.greenShift), UInt32(format.blueShift)]
        var previousRow = [Int](repeating: 0, count: width * 3)
        var currentRow = [Int](repeating: 0, count: width * 3)

        scratch.withUnsafeBytes { bytes in
            let data = bytes.baseAddress!
            for row in 0..<rect.height {
                let destination = surface.row(rect.y + row) + rect.x
                for column in 0..<width {
                    let source = data + (row * width + column) * converter.tightBytes
                    let raw = threeBytes ? 0 : converter.rawValue(at: source)
                    var components = (0, 0, 0)
                    for c in 0..<3 {
                        let left = column > 0 ? currentRow[(column - 1) * 3 + c] : 0
                        let upperLeft = column > 0 ? previousRow[(column - 1) * 3 + c] : 0
                        let estimate = min(max(previousRow[column * 3 + c] + left - upperLeft, 0), maxima[c])
                        let delta = threeBytes
                            ? Int(source.load(fromByteOffset: c, as: UInt8.self))
                            : Int((raw >> shifts[c]) & UInt32(maxima[c]))
                        let value = (estimate + delta) & maxima[c]
                        currentRow[column * 3 + c] = value
                        switch c {
                        case 0: components.0 = value
                        case 1: components.1 = value
                        default: components.2 = value
                        }
                    }
                    if threeBytes {
                        destination[column] = converter.rgb(UInt32(components.0), UInt32(components.1), UInt32(components.2))
                    } else {
                        let value = UInt32(components.0) << shifts[0] | UInt32(components.1) << shifts[1] | UInt32(components.2) << shifts[2]
                        destination[column] = converter.convert(value)
                    }
                }
                swap(&previousRow, &currentRow)
            }
        }
    }

    private func drawJPEG(_ bytes: UnsafeRawBufferPointer, in rect: IntRect) throws {
        guard !rect.isEmpty else { return }
        let data = Data(bytes)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw RFBError.protocolViolation("invalid JPEG in Tight rectangle")
        }
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: surface.row(rect.y) + rect.x,
            width: rect.width,
            height: rect.height,
            bitsPerComponent: 8,
            bytesPerRow: surface.width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw RFBError.protocolViolation("could not draw JPEG rectangle")
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    }
}
