import Foundation

public enum RFBError: Error, Sendable, Equatable {
    case connectionFailed(String)
    case connectionClosed
    case timeout
    case unsupportedVersion(String)
    case serverRefused(String)
    case unsupportedSecurityTypes([UInt8])
    case credentialsRequired(CredentialKind)
    case authenticationFailed(String?)
    case protocolViolation(String)
    case unsupportedEncoding(Int32)
    case unsupportedMessage(UInt8)
}

public enum CredentialKind: Sendable, Equatable {
    case password
    case usernameAndPassword
}

extension RFBError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let detail): "Connection failed: \(detail)"
        case .connectionClosed: "The server closed the connection."
        case .timeout: "The server did not answer in time."
        case .unsupportedVersion(let banner): "Unsupported protocol version \(banner)."
        case .serverRefused(let reason): "The server refused the connection: \(reason)"
        case .unsupportedSecurityTypes(let types): "No supported authentication method (server offers \(types))."
        case .credentialsRequired(.password): "A password is required."
        case .credentialsRequired(.usernameAndPassword): "A user name and password are required."
        case .authenticationFailed(let reason): "Authentication failed" + (reason.map { ": \($0)" } ?? ".")
        case .protocolViolation(let detail): "Protocol error: \(detail)"
        case .unsupportedEncoding(let encoding): "The server used an unsupported encoding (\(Encoding.name(encoding)))."
        case .unsupportedMessage(let type): "The server sent an unknown message (\(type))."
        }
    }
}

/// Servers that need special handling.
public enum ServerFlavor: Sendable, Equatable {
    /// macOS Screen Sharing. Announces RFB 003.889, maps Meta to Option and ignores cut-text messages.
    case apple
    case standard
}

public struct ServerInfo: Sendable, Equatable {
    public var name: String
    public var width: Int
    public var height: Int
    public var flavor: ServerFlavor
    public var protocolVersion: String
    public var securityType: UInt8
}

public enum StreamQuality: String, Sendable, CaseIterable, Codable {
    /// ZRLE first, no JPEG.
    case lossless
    /// Tight with JPEG when the server has it, ZRLE otherwise.
    case balanced
    /// 16-bit color and stronger JPEG compression for slow links.
    case low

    var pixelFormat: PixelFormat {
        self == .low ? .rgb565 : .bgrx8888
    }

    var encodings: [Int32] {
        let pseudo: [Int32] = [
            Encoding.cursor, Encoding.desktopSize, Encoding.extendedDesktopSize,
            Encoding.lastRect, Encoding.desktopName,
        ]
        let rest: [Int32] = [Encoding.hextile, Encoding.zlib, Encoding.copyRect, Encoding.rre, Encoding.coRRE, Encoding.raw]
        switch self {
        case .lossless:
            return [Encoding.zrle, Encoding.tight] + rest + pseudo + [Encoding.compressLevel(1)]
        case .balanced:
            return [Encoding.tight, Encoding.zrle] + rest + pseudo + [Encoding.qualityLevel(8), Encoding.compressLevel(2)]
        case .low:
            return [Encoding.tight, Encoding.zrle] + rest + pseudo + [Encoding.qualityLevel(4), Encoding.compressLevel(6)]
        }
    }
}

public struct RFBConfiguration: Sendable {
    public enum Endpoint: Sendable, Hashable {
        case host(String, port: UInt16)
        /// A service found with Bonjour, such as "MacBook Pro" of type `_rfb._tcp`.
        case service(name: String, type: String, domain: String)
    }

    public var endpoint: Endpoint
    public var username: String
    public var password: String
    public var quality: StreamQuality
    /// Ask the server to keep other viewers connected.
    public var shared: Bool
    public var connectTimeout: Duration
    /// Encoding names to request instead of the quality preset, e.g. ["hextile"]. For diagnostics.
    public var encodingOverride: [String]?

    public init(
        endpoint: Endpoint,
        username: String = "",
        password: String = "",
        quality: StreamQuality = .balanced,
        shared: Bool = true,
        connectTimeout: Duration = .seconds(20),
        encodingOverride: [String]? = nil
    ) {
        self.endpoint = endpoint
        self.username = username
        self.password = password
        self.quality = quality
        self.shared = shared
        self.connectTimeout = connectTimeout
        self.encodingOverride = encodingOverride
    }

    var requestedEncodings: [Int32] {
        guard let encodingOverride else { return quality.encodings }
        let pseudo = quality.encodings.filter { $0 < 0 }
        return encodingOverride.compactMap(Encoding.number(named:)) + pseudo
    }
}

public struct PointerButtons: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let left = PointerButtons(rawValue: 1 << 0)
    public static let middle = PointerButtons(rawValue: 1 << 1)
    public static let right = PointerButtons(rawValue: 1 << 2)
    public static let wheelUp = PointerButtons(rawValue: 1 << 3)
    public static let wheelDown = PointerButtons(rawValue: 1 << 4)
    public static let wheelLeft = PointerButtons(rawValue: 1 << 5)
    public static let wheelRight = PointerButtons(rawValue: 1 << 6)
}

public struct IntRect: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func union(_ other: IntRect) -> IntRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let minX = Swift.min(x, other.x)
        let minY = Swift.min(y, other.y)
        return IntRect(x: minX, y: minY, width: Swift.max(maxX, other.maxX) - minX, height: Swift.max(maxY, other.maxY) - minY)
    }

    public func intersection(_ other: IntRect) -> IntRect {
        let minX = Swift.max(x, other.x)
        let minY = Swift.max(y, other.y)
        let maxX = Swift.min(self.maxX, other.maxX)
        let maxY = Swift.min(self.maxY, other.maxY)
        guard maxX > minX, maxY > minY else { return IntRect(x: 0, y: 0, width: 0, height: 0) }
        return IntRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// A cursor shape from the Cursor pseudo-encoding, with premultiplied BGRA pixels.
public struct CursorImage: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var hotspotX: Int
    public var hotspotY: Int
    public var pixels: [UInt32]

    public init(width: Int, height: Int, hotspotX: Int, hotspotY: Int, pixels: [UInt32]) {
        self.width = width
        self.height = height
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.pixels = pixels
    }
}

public enum RFBSessionEvent: Sendable {
    case connecting
    case authenticating
    case connected(ServerInfo)
    case resized(width: Int, height: Int)
    case cursorChanged(CursorImage?)
    case desktopNameChanged(String)
    case clipboard(String)
    case bell
    case disconnected(RFBError?)
}
