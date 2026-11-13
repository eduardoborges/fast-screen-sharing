/// X11 keysyms, the key codes RFB uses for every server.
public enum KeySym {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let returnKey: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let delete: UInt32 = 0xFFFF
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let insert: UInt32 = 0xFF63
    public static let menu: UInt32 = 0xFF67
    public static let capsLock: UInt32 = 0xFFE5
    public static let shiftLeft: UInt32 = 0xFFE1
    public static let shiftRight: UInt32 = 0xFFE2
    public static let controlLeft: UInt32 = 0xFFE3
    public static let controlRight: UInt32 = 0xFFE4
    public static let metaLeft: UInt32 = 0xFFE7
    public static let metaRight: UInt32 = 0xFFE8
    public static let altLeft: UInt32 = 0xFFE9
    public static let altRight: UInt32 = 0xFFEA
    public static let superLeft: UInt32 = 0xFFEB
    public static let superRight: UInt32 = 0xFFEC
    public static let space: UInt32 = 0x0020

    /// F1 to F35.
    public static func function(_ number: Int) -> UInt32 {
        0xFFBE + UInt32(min(max(number, 1), 35) - 1)
    }

    /// The keysym that types `scalar`. Latin-1 maps to itself; the rest of Unicode uses the
    /// 0x01000000 range.
    public static func forCharacter(_ scalar: Unicode.Scalar) -> UInt32 {
        switch scalar.value {
        case 0x0A, 0x0D: returnKey
        case 0x09: tab
        case 0x08: backspace
        case 0x1B: escape
        case 0x7F: delete
        case 0x20...0x7E, 0xA0...0xFF: scalar.value
        default: 0x0100_0000 | scalar.value
        }
    }
}

public enum ModifierKey: String, Sendable, CaseIterable, Hashable {
    case control, option, command, shift

    /// macOS Screen Sharing reads Meta as Option and Super as Command. Other servers use Alt for
    /// Option; Command becomes the Windows/Super key.
    public func keysym(for flavor: ServerFlavor, right: Bool = false) -> UInt32 {
        switch self {
        case .shift: right ? KeySym.shiftRight : KeySym.shiftLeft
        case .control: right ? KeySym.controlRight : KeySym.controlLeft
        case .option:
            switch flavor {
            case .apple: right ? KeySym.metaRight : KeySym.metaLeft
            case .standard: right ? KeySym.altRight : KeySym.altLeft
            }
        case .command: right ? KeySym.superRight : KeySym.superLeft
        }
    }
}
