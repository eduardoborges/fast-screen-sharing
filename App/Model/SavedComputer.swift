import Foundation
import RFBKit

enum InputMode: String, Codable, CaseIterable, Identifiable {
    /// Tap where you want to click.
    case touch
    /// Drag anywhere to move the pointer, like a laptop trackpad.
    case trackpad

    var id: Self { self }
}

struct SavedComputer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int = 5900
    /// Set when the computer was found with Bonjour and has no manual address.
    var bonjourName: String?
    var username: String = ""
    var quality: StreamQuality = .balanced
    var inputMode: InputMode = .touch
    var viewOnly = false
    var lastConnected: Date?

    var endpoint: RFBConfiguration.Endpoint {
        if let bonjourName, host.isEmpty {
            return .service(name: bonjourName, type: "_rfb._tcp", domain: "local.")
        }
        return .host(host, port: UInt16(clamping: port))
    }

    var address: String {
        if let bonjourName, host.isEmpty { return bonjourName }
        return port == 5900 ? host : "\(host):\(port)"
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (!host.trimmingCharacters(in: .whitespaces).isEmpty || bonjourName != nil)
            && (1...65535).contains(port)
    }
}
