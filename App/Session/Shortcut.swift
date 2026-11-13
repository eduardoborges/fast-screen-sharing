import RFBKit
import SwiftUI

/// Key combinations offered in the session toolbar, which a phone keyboard can't type.
struct Shortcut: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let systemImage: String
    let modifiers: Set<ModifierKey>
    let keysym: UInt32

    var keys: String {
        let symbols: [ModifierKey: String] = [.control: "⌃", .option: "⌥", .shift: "⇧", .command: "⌘"]
        let prefix = [ModifierKey.control, .option, .shift, .command].filter(modifiers.contains).compactMap { symbols[$0] }.joined()
        return prefix + Self.keyName(keysym)
    }

    static func all(for flavor: ServerFlavor) -> [Shortcut] {
        switch flavor {
        case .apple:
            [
                Shortcut(id: "spotlight", title: "Spotlight", systemImage: "magnifyingglass", modifiers: [.command], keysym: KeySym.space),
                Shortcut(id: "switcher", title: "Switch Apps", systemImage: "square.stack.3d.forward.dottedline", modifiers: [.command], keysym: KeySym.tab),
                Shortcut(id: "mission", title: "Mission Control", systemImage: "rectangle.3.group", modifiers: [.control], keysym: KeySym.up),
                Shortcut(id: "copy", title: "Copy", systemImage: "doc.on.doc", modifiers: [.command], keysym: UInt32(UInt8(ascii: "c"))),
                Shortcut(id: "paste", title: "Paste", systemImage: "doc.on.clipboard", modifiers: [.command], keysym: UInt32(UInt8(ascii: "v"))),
                Shortcut(id: "undo", title: "Undo", systemImage: "arrow.uturn.backward", modifiers: [.command], keysym: UInt32(UInt8(ascii: "z"))),
                Shortcut(id: "close", title: "Close Window", systemImage: "xmark.rectangle", modifiers: [.command], keysym: UInt32(UInt8(ascii: "w"))),
                Shortcut(id: "quit", title: "Quit App", systemImage: "xmark.app", modifiers: [.command], keysym: UInt32(UInt8(ascii: "q"))),
                Shortcut(id: "forcequit", title: "Force Quit", systemImage: "exclamationmark.octagon", modifiers: [.command, .option], keysym: KeySym.escape),
                Shortcut(id: "lock", title: "Lock Screen", systemImage: "lock", modifiers: [.control, .command], keysym: UInt32(UInt8(ascii: "q"))),
            ]
        case .standard:
            [
                Shortcut(id: "cad", title: "Ctrl-Alt-Delete", systemImage: "power", modifiers: [.control, .option], keysym: KeySym.delete),
                Shortcut(id: "switcher", title: "Switch Apps", systemImage: "square.stack.3d.forward.dottedline", modifiers: [.option], keysym: KeySym.tab),
                Shortcut(id: "start", title: "Start Menu", systemImage: "square.grid.2x2", modifiers: [], keysym: KeySym.superLeft),
                Shortcut(id: "copy", title: "Copy", systemImage: "doc.on.doc", modifiers: [.control], keysym: UInt32(UInt8(ascii: "c"))),
                Shortcut(id: "paste", title: "Paste", systemImage: "doc.on.clipboard", modifiers: [.control], keysym: UInt32(UInt8(ascii: "v"))),
                Shortcut(id: "undo", title: "Undo", systemImage: "arrow.uturn.backward", modifiers: [.control], keysym: UInt32(UInt8(ascii: "z"))),
                Shortcut(id: "close", title: "Close Window", systemImage: "xmark.rectangle", modifiers: [.option], keysym: KeySym.function(4)),
            ]
        }
    }

    private static func keyName(_ keysym: UInt32) -> String {
        switch keysym {
        case KeySym.space: "Space"
        case KeySym.tab: "⇥"
        case KeySym.up: "↑"
        case KeySym.escape: "⎋"
        case KeySym.delete: "⌦"
        case KeySym.superLeft: "❖"
        case KeySym.function(4): "F4"
        default: Unicode.Scalar(keysym).map { String($0).uppercased() } ?? ""
        }
    }
}
