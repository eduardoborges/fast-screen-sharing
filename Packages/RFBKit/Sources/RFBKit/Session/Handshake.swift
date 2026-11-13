import Foundation

/// Version, security and initialization phases (RFC 6143 §7.1 to §7.3).
struct Handshake {
    struct Outcome {
        var info: ServerInfo
        var pixelFormat: PixelFormat
    }

    enum Version: Equatable {
        case v3_3, v3_7, v3_8

        var banner: String {
            switch self {
            case .v3_3: "RFB 003.003\n"
            case .v3_7: "RFB 003.007\n"
            case .v3_8: "RFB 003.008\n"
            }
        }
    }

    let reader: ByteReader
    let transport: any RFBTransport
    let configuration: RFBConfiguration
    let onAuthenticating: @Sendable () -> Void

    func run() async throws -> Outcome {
        let serverBanner = String(decoding: try await reader.readBytes(12), as: UTF8.self)
        let (version, flavor) = try Self.negotiate(serverBanner)
        transport.send(Data(version.banner.utf8))

        let securityType = try await selectSecurityType(version: version)
        onAuthenticating()
        try await authenticate(securityType, version: version)

        transport.send(Data([configuration.shared ? 1 : 0]))
        try await reader.ensure(24)
        let width = Int(reader.u16())
        let height = Int(reader.u16())
        let pixelFormat = PixelFormat(wire: reader.bytes(16))
        let nameLength = Int(reader.u32())
        let name = String(decoding: try await reader.readBytes(nameLength), as: UTF8.self)

        let info = ServerInfo(
            name: name,
            width: width,
            height: height,
            flavor: flavor,
            protocolVersion: serverBanner.trimmingCharacters(in: .whitespacesAndNewlines),
            securityType: securityType
        )
        return Outcome(info: info, pixelFormat: pixelFormat)
    }

    /// Picks the highest version both sides speak. macOS announces "RFB 003.889" and
    /// otherwise behaves as 3.8.
    static func negotiate(_ banner: String) throws -> (Version, ServerFlavor) {
        let scanner = banner.utf8
        guard banner.hasPrefix("RFB "), scanner.count == 12, scanner.last == UInt8(ascii: "\n"),
              let major = Int(banner.dropFirst(4).prefix(3)),
              let minor = Int(banner.dropFirst(8).prefix(3))
        else {
            throw RFBError.unsupportedVersion(banner.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let flavor: ServerFlavor = (major == 3 && minor == 889) ? .apple : .standard
        if major > 3 { return (.v3_8, flavor) }
        guard major == 3 else {
            throw RFBError.unsupportedVersion(banner.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        switch minor {
        case 8...: return (.v3_8, flavor)
        case 7: return (.v3_7, flavor)
        default: return (.v3_3, flavor)
        }
    }

    private func selectSecurityType(version: Version) async throws -> UInt8 {
        if version == .v3_3 {
            let type = try await reader.readU32()
            if type == UInt32(SecurityType.invalid) {
                throw RFBError.serverRefused(try await readReason())
            }
            guard type <= UInt32(UInt8.max) else { throw RFBError.unsupportedSecurityTypes([]) }
            let chosen = UInt8(type)
            guard [SecurityType.none, SecurityType.vncAuthentication].contains(chosen) else {
                throw RFBError.unsupportedSecurityTypes([chosen])
            }
            return chosen
        }

        let count = Int(try await reader.readU8())
        if count == 0 {
            throw RFBError.serverRefused(try await readReason())
        }
        let offered = try await reader.readBytes(count)
        let chosen = try Self.choose(from: offered, username: configuration.username, password: configuration.password)
        transport.send(Data([chosen]))
        return chosen
    }

    static func choose(from offered: [UInt8], username: String, password: String) throws -> UInt8 {
        let ard = offered.contains(SecurityType.appleRemoteDesktop)
        let vnc = offered.contains(SecurityType.vncAuthentication)
        if offered.contains(SecurityType.none) { return SecurityType.none }
        if ard, !username.isEmpty, !password.isEmpty { return SecurityType.appleRemoteDesktop }
        if vnc, !password.isEmpty { return SecurityType.vncAuthentication }
        if ard { throw RFBError.credentialsRequired(.usernameAndPassword) }
        if vnc { throw RFBError.credentialsRequired(.password) }
        throw RFBError.unsupportedSecurityTypes(offered)
    }

    private func authenticate(_ type: UInt8, version: Version) async throws {
        switch type {
        case SecurityType.none:
            // 3.3 and 3.7 skip SecurityResult when there is no authentication.
            if version == .v3_8 {
                try await readSecurityResult(version: version)
            }

        case SecurityType.vncAuthentication:
            guard !configuration.password.isEmpty else { throw RFBError.credentialsRequired(.password) }
            let challenge = try await reader.readBytes(16)
            let response = try VNCAuthentication.response(challenge: challenge, password: configuration.password)
            transport.send(Data(response))
            try await readSecurityResult(version: version)

        case SecurityType.appleRemoteDesktop:
            try await reader.ensure(4)
            let generator = reader.bytes(2)
            let keyLength = Int(reader.u16())
            guard (64...1024).contains(keyLength) else {
                throw RFBError.protocolViolation("unexpected Diffie-Hellman key length \(keyLength)")
            }
            try await reader.ensure(keyLength * 2)
            let prime = reader.bytes(keyLength)
            let serverPublicKey = reader.bytes(keyLength)
            let response = try AppleRemoteDesktopAuthentication.response(
                generator: generator,
                prime: prime,
                serverPublicKey: serverPublicKey,
                username: configuration.username,
                password: configuration.password
            )
            transport.send(Data(response.encryptedCredentials + response.publicKey))
            try await readSecurityResult(version: version)

        default:
            throw RFBError.unsupportedSecurityTypes([type])
        }
    }

    private func readSecurityResult(version: Version) async throws {
        let result = try await reader.readU32()
        guard result != 0 else { return }
        // Only 3.8 follows a failure with a reason string.
        let reason = version == .v3_8 ? try? await readReason() : nil
        throw RFBError.authenticationFailed(reason)
    }

    private func readReason() async throws -> String {
        let length = Int(try await reader.readU32())
        guard length <= 1 << 16 else { throw RFBError.protocolViolation("reason of \(length) bytes") }
        return String(decoding: try await reader.readBytes(length), as: UTF8.self)
    }
}
