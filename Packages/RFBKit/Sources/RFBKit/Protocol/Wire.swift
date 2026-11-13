import Foundation

/// Encoding numbers from the RFB registry.
enum Encoding {
    static let raw: Int32 = 0
    static let copyRect: Int32 = 1
    static let rre: Int32 = 2
    static let coRRE: Int32 = 4
    static let hextile: Int32 = 5
    static let zlib: Int32 = 6
    static let tight: Int32 = 7
    static let zrle: Int32 = 16

    static let cursor: Int32 = -239
    static let desktopSize: Int32 = -223
    static let lastRect: Int32 = -224
    static let desktopName: Int32 = -307
    static let extendedDesktopSize: Int32 = -308

    static func compressLevel(_ level: Int) -> Int32 { -256 + Int32(min(max(level, 0), 9)) }
    static func qualityLevel(_ level: Int) -> Int32 { -32 + Int32(min(max(level, 0), 9)) }

    static func number(named name: String) -> Int32? {
        let all = [raw, copyRect, rre, coRRE, hextile, zlib, tight, zrle]
        return all.first { Self.name($0).lowercased() == name.lowercased() }
    }

    static func name(_ encoding: Int32) -> String {
        switch encoding {
        case raw: "Raw"
        case copyRect: "CopyRect"
        case rre: "RRE"
        case coRRE: "CoRRE"
        case hextile: "Hextile"
        case zlib: "Zlib"
        case tight: "Tight"
        case zrle: "ZRLE"
        case cursor: "Cursor"
        case desktopSize: "DesktopSize"
        case lastRect: "LastRect"
        case desktopName: "DesktopName"
        case extendedDesktopSize: "ExtendedDesktopSize"
        default: "\(encoding)"
        }
    }
}

struct ByteWriter {
    private(set) var bytes: [UInt8] = []

    init(capacity: Int = 16) {
        bytes.reserveCapacity(capacity)
    }

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u16(_ value: UInt16) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func u32(_ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value))
    }

    mutating func s32(_ value: Int32) { u32(UInt32(bitPattern: value)) }

    mutating func zeros(_ count: Int) { bytes.append(contentsOf: repeatElement(0, count: count)) }

    mutating func append(_ other: [UInt8]) { bytes.append(contentsOf: other) }

    var data: Data { Data(bytes) }
}

/// Client-to-server messages (RFC 6143 §7.5).
enum ClientMessage {
    static func setPixelFormat(_ format: PixelFormat) -> Data {
        var w = ByteWriter(capacity: 20)
        w.u8(0)
        w.zeros(3)
        w.append(format.wireBytes)
        return w.data
    }

    static func setEncodings(_ encodings: [Int32]) -> Data {
        var w = ByteWriter(capacity: 4 + encodings.count * 4)
        w.u8(2)
        w.u8(0)
        w.u16(UInt16(encodings.count))
        encodings.forEach { w.s32($0) }
        return w.data
    }

    static func framebufferUpdateRequest(incremental: Bool, x: Int, y: Int, width: Int, height: Int) -> Data {
        var w = ByteWriter(capacity: 10)
        w.u8(3)
        w.u8(incremental ? 1 : 0)
        w.u16(UInt16(clamping: x))
        w.u16(UInt16(clamping: y))
        w.u16(UInt16(clamping: width))
        w.u16(UInt16(clamping: height))
        return w.data
    }

    static func keyEvent(keysym: UInt32, down: Bool) -> Data {
        var w = ByteWriter(capacity: 8)
        w.u8(4)
        w.u8(down ? 1 : 0)
        w.zeros(2)
        w.u32(keysym)
        return w.data
    }

    static func pointerEvent(x: Int, y: Int, buttons: UInt8) -> Data {
        var w = ByteWriter(capacity: 6)
        w.u8(5)
        w.u8(buttons)
        w.u16(UInt16(clamping: x))
        w.u16(UInt16(clamping: y))
        return w.data
    }

    /// The text field is Latin-1 (RFC 6143 §7.5.6); characters outside it become "?".
    static func clientCutText(_ text: String) -> Data {
        let latin1 = text.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : UInt8(ascii: "?") }
        var w = ByteWriter(capacity: 8 + latin1.count)
        w.u8(6)
        w.zeros(3)
        w.u32(UInt32(latin1.count))
        w.append(latin1)
        return w.data
    }
}
