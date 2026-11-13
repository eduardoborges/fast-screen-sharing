/// RFB pixel format, as sent in ServerInit and SetPixelFormat (RFC 6143 §7.4).
public struct PixelFormat: Hashable, Sendable {
    public var bitsPerPixel: UInt8
    public var depth: UInt8
    public var bigEndian: Bool
    public var trueColor: Bool
    public var redMax: UInt16
    public var greenMax: UInt16
    public var blueMax: UInt16
    public var redShift: UInt8
    public var greenShift: UInt8
    public var blueShift: UInt8

    public init(
        bitsPerPixel: UInt8, depth: UInt8, bigEndian: Bool, trueColor: Bool,
        redMax: UInt16, greenMax: UInt16, blueMax: UInt16,
        redShift: UInt8, greenShift: UInt8, blueShift: UInt8
    ) {
        self.bitsPerPixel = bitsPerPixel
        self.depth = depth
        self.bigEndian = bigEndian
        self.trueColor = trueColor
        self.redMax = redMax
        self.greenMax = greenMax
        self.blueMax = blueMax
        self.redShift = redShift
        self.greenShift = greenShift
        self.blueShift = blueShift
    }

    /// Same byte layout as `MTLPixelFormat.bgra8Unorm`, so raw pixels can be copied straight into a texture.
    public static let bgrx8888 = PixelFormat(
        bitsPerPixel: 32, depth: 24, bigEndian: false, trueColor: true,
        redMax: 255, greenMax: 255, blueMax: 255,
        redShift: 16, greenShift: 8, blueShift: 0
    )

    public static let rgb565 = PixelFormat(
        bitsPerPixel: 16, depth: 16, bigEndian: false, trueColor: true,
        redMax: 31, greenMax: 63, blueMax: 31,
        redShift: 11, greenShift: 5, blueShift: 0
    )

    public var bytesPerPixel: Int { Int(bitsPerPixel) / 8 }

    var isSupported: Bool {
        guard [8, 16, 32].contains(bitsPerPixel) else { return false }
        if !trueColor { return bitsPerPixel == 8 }
        return redMax > 0 && greenMax > 0 && blueMax > 0
            && redShift < bitsPerPixel && greenShift < bitsPerPixel && blueShift < bitsPerPixel
    }

    init(wire bytes: [UInt8]) {
        precondition(bytes.count >= 16)
        bitsPerPixel = bytes[0]
        depth = bytes[1]
        bigEndian = bytes[2] != 0
        trueColor = bytes[3] != 0
        redMax = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        greenMax = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        blueMax = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        redShift = bytes[10]
        greenShift = bytes[11]
        blueShift = bytes[12]
    }

    var wireBytes: [UInt8] {
        var writer = ByteWriter()
        writer.u8(bitsPerPixel)
        writer.u8(depth)
        writer.u8(bigEndian ? 1 : 0)
        writer.u8(trueColor ? 1 : 0)
        writer.u16(redMax)
        writer.u16(greenMax)
        writer.u16(blueMax)
        writer.u8(redShift)
        writer.u8(greenShift)
        writer.u8(blueShift)
        writer.zeros(3)
        return writer.bytes
    }
}

/// Turns server pixels into the framebuffer's native BGRX layout.
struct PixelConverter {
    let format: PixelFormat
    let bytesPerPixel: Int
    /// Size of a ZRLE CPIXEL (RFC 6143 §7.7.6).
    let compactBytes: Int
    /// Size of a Tight TPIXEL: 3 bytes in R, G, B order for 24-bit color.
    let tightBytes: Int
    let isNative: Bool
    var colorMap: [UInt32]

    private let compactUsesHighBytes: Bool
    private let redTable: [UInt32]
    private let greenTable: [UInt32]
    private let blueTable: [UInt32]

    init(format: PixelFormat) {
        self.format = format
        bytesPerPixel = format.bytesPerPixel
        isNative = format.bitsPerPixel == 32 && format.trueColor && !format.bigEndian
            && format.redMax == 255 && format.greenMax == 255 && format.blueMax == 255
            && format.redShift == 16 && format.greenShift == 8 && format.blueShift == 0

        let usedBits = UInt64(format.redMax) << format.redShift
            | UInt64(format.greenMax) << format.greenShift
            | UInt64(format.blueMax) << format.blueShift
        let fitsLow = usedBits & 0xFF00_0000 == 0
        let fitsHigh = usedBits & 0x0000_00FF == 0
        if format.trueColor, format.bitsPerPixel == 32, format.depth <= 24, fitsLow || fitsHigh {
            compactBytes = 3
            compactUsesHighBytes = !fitsLow
        } else {
            compactBytes = bytesPerPixel
            compactUsesHighBytes = false
        }

        let cutsZeros = format.trueColor && format.bitsPerPixel == 32 && format.depth == 24
            && format.redMax == 255 && format.greenMax == 255 && format.blueMax == 255
        tightBytes = cutsZeros ? 3 : bytesPerPixel

        redTable = Self.scaleTable(max: format.redMax, outputShift: 16)
        greenTable = Self.scaleTable(max: format.greenMax, outputShift: 8)
        blueTable = Self.scaleTable(max: format.blueMax, outputShift: 0)
        colorMap = Array(repeating: 0xFF00_0000, count: 256)
    }

    private static func scaleTable(max: UInt16, outputShift: UInt32) -> [UInt32] {
        guard max > 0 else { return [0] }
        let maxValue = UInt32(max)
        return (0...maxValue).map { value in
            ((value * 255 + maxValue / 2) / maxValue) << outputShift
        }
    }

    /// Reads one PIXEL in the server's byte order, without color conversion.
    @inline(__always)
    func rawValue(at p: UnsafeRawPointer) -> UInt32 {
        switch bytesPerPixel {
        case 4:
            let v = p.loadUnaligned(as: UInt32.self)
            return format.bigEndian ? UInt32(bigEndian: v) : UInt32(littleEndian: v)
        case 2:
            let v = p.loadUnaligned(as: UInt16.self)
            return UInt32(format.bigEndian ? UInt16(bigEndian: v) : UInt16(littleEndian: v))
        default:
            return UInt32(p.load(as: UInt8.self))
        }
    }

    @inline(__always)
    func convert(_ value: UInt32) -> UInt32 {
        if isNative { return value | 0xFF00_0000 }
        guard format.trueColor else { return colorMap[Int(value & 0xFF)] }
        let r = redTable[Int((value >> UInt32(format.redShift)) & UInt32(format.redMax))]
        let g = greenTable[Int((value >> UInt32(format.greenShift)) & UInt32(format.greenMax))]
        let b = blueTable[Int((value >> UInt32(format.blueShift)) & UInt32(format.blueMax))]
        return 0xFF00_0000 | r | g | b
    }

    @inline(__always)
    func pixel(at p: UnsafeRawPointer) -> UInt32 {
        convert(rawValue(at: p))
    }

    @inline(__always)
    func compactPixel(at p: UnsafeRawPointer) -> UInt32 {
        guard compactBytes == 3 else { return pixel(at: p) }
        let b0 = UInt32(p.load(as: UInt8.self))
        let b1 = UInt32(p.load(fromByteOffset: 1, as: UInt8.self))
        let b2 = UInt32(p.load(fromByteOffset: 2, as: UInt8.self))
        let value: UInt32
        switch (format.bigEndian, compactUsesHighBytes) {
        case (false, false): value = b0 | b1 << 8 | b2 << 16
        case (false, true): value = b0 << 8 | b1 << 16 | b2 << 24
        case (true, false): value = b0 << 16 | b1 << 8 | b2
        case (true, true): value = b0 << 24 | b1 << 16 | b2 << 8
        }
        return convert(value)
    }

    @inline(__always)
    func tightPixel(at p: UnsafeRawPointer) -> UInt32 {
        guard tightBytes == 3 else { return pixel(at: p) }
        let r = UInt32(p.load(as: UInt8.self))
        let g = UInt32(p.load(fromByteOffset: 1, as: UInt8.self))
        let b = UInt32(p.load(fromByteOffset: 2, as: UInt8.self))
        return rgb(r, g, b)
    }

    /// Packs 8-bit components with the server's shifts. Only valid when every max is 255.
    @inline(__always)
    func rgb(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> UInt32 {
        if isNative { return 0xFF00_0000 | r << 16 | g << 8 | b }
        let value = r << UInt32(format.redShift) | g << UInt32(format.greenShift) | b << UInt32(format.blueShift)
        return convert(value)
    }

    /// Converts `count` consecutive PIXELs into BGRX.
    @inline(__always)
    func convertRow(_ source: UnsafeRawPointer, into destination: UnsafeMutablePointer<UInt32>, count: Int) {
        if isNative {
            UnsafeMutableRawPointer(destination).copyMemory(from: source, byteCount: count * 4)
            return
        }
        var p = source
        for i in 0..<count {
            destination[i] = pixel(at: p)
            p += bytesPerPixel
        }
    }

    mutating func setColorMapEntry(_ index: Int, red: UInt16, green: UInt16, blue: UInt16) {
        guard index >= 0, index < colorMap.count else { return }
        colorMap[index] = 0xFF00_0000 | UInt32(red >> 8) << 16 | UInt32(green >> 8) << 8 | UInt32(blue >> 8)
    }
}
