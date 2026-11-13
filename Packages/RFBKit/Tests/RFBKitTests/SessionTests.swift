import CryptoKit
import Foundation
import Testing
@testable import RFBKit

@Suite("Handshake and session")
struct SessionTests {
    @Test func versionNegotiation() throws {
        #expect(try Handshake.negotiate("RFB 003.889\n") == (.v3_8, .apple))
        #expect(try Handshake.negotiate("RFB 003.008\n") == (.v3_8, .standard))
        #expect(try Handshake.negotiate("RFB 003.007\n") == (.v3_7, .standard))
        #expect(try Handshake.negotiate("RFB 003.003\n") == (.v3_3, .standard))
        #expect(try Handshake.negotiate("RFB 003.005\n") == (.v3_3, .standard))
        #expect(try Handshake.negotiate("RFB 005.000\n") == (.v3_8, .standard))
        #expect(throws: RFBError.self) { try Handshake.negotiate("HTTP/1.1 400") }
    }

    @Test func securityTypeChoice() throws {
        let apple: [UInt8] = [30, 33, 36, 31, 32, 35]
        #expect(try Handshake.choose(from: apple, username: "maria", password: "x") == 30)
        #expect(throws: RFBError.credentialsRequired(.usernameAndPassword)) {
            try Handshake.choose(from: apple, username: "", password: "x")
        }
        #expect(try Handshake.choose(from: [2, 1], username: "", password: "") == 1)
        #expect(try Handshake.choose(from: [19, 2], username: "", password: "x") == 2)
        #expect(throws: RFBError.credentialsRequired(.password)) {
            try Handshake.choose(from: [2], username: "", password: "")
        }
        #expect(throws: RFBError.unsupportedSecurityTypes([19, 18])) {
            try Handshake.choose(from: [19, 18], username: "a", password: "b")
        }
    }

    /// Plays macOS Screen Sharing: RFB 003.889, Apple types, a 4096-bit DH group, ZRLE.
    @Test(.timeLimit(.minutes(1)))
    func connectsToAppleScreenSharing() async throws {
        let transport = MemoryTransport()
        let session = RFBSession(
            configuration: RFBConfiguration(endpoint: .host("mac.local", port: 5900), username: "maria", password: "senha"),
            transport: transport
        )
        let events = EventRecorder(session)
        session.connect()

        transport.toClient.write(Array("RFB 003.889\n".utf8))
        #expect(try await transport.toServer.read(exactly: 12) == Array("RFB 003.008\n".utf8))
        transport.toClient.write([6, 30, 33, 36, 31, 32, 35])
        #expect(try await transport.toServer.read(exactly: 1) == [30])

        let prime = [UInt8](hex: Vectors.ardPrime)
        var challenge = ServerMessage()
        challenge.append([0, 5])
        challenge.u16(prime.count)
        challenge.append(prime)
        challenge.append([UInt8](hex: Vectors.ardServerPublicKey))
        transport.toClient.write(challenge.bytes)

        let reply = try await transport.toServer.read(exactly: 128 + prime.count)
        let modulus = try #require(MontgomeryModulus(bigEndianBytes: prime))
        let shared = modulus.power(
            base: Array(reply[128...]),
            exponent: [UInt8](hex: Vectors.ardServerPrivateKey),
            outputLength: prime.count
        )
        let credentials = aesDecrypt(Array(reply[0..<128]), key: Array(Insecure.MD5.hash(data: shared)))
        #expect(Array(credentials[0..<6]) == Array("maria".utf8) + [0])
        #expect(Array(credentials[64..<70]) == Array("senha".utf8) + [0])

        transport.toClient.write([0, 0, 0, 0])
        #expect(try await transport.toServer.read(exactly: 1) == [1])

        var serverInit = ServerMessage()
        serverInit.u16(80)
        serverInit.u16(40)
        serverInit.append(PixelFormat.bgrx8888.wireBytes)
        serverInit.u32(10)
        serverInit.append(Array("Mac Studio".utf8))
        transport.toClient.write(serverInit.bytes)

        let setPixelFormat = try await transport.toServer.read(exactly: 20)
        #expect(setPixelFormat[0] == 0)
        #expect(PixelFormat(wire: Array(setPixelFormat[4...])) == .bgrx8888)
        let encodingsHeader = try await transport.toServer.read(exactly: 4)
        #expect(encodingsHeader[0] == 2)
        let encodingCount = Int(encodingsHeader[2]) << 8 | Int(encodingsHeader[3])
        let encodings = try await transport.toServer.read(exactly: encodingCount * 4)
        #expect(Array(encodings[0..<8]) == [0, 0, 0, 7, 0, 0, 0, 16])
        let firstRequest = try await transport.toServer.read(exactly: 10)
        #expect(firstRequest == [3, 0, 0, 0, 0, 0, 0, 80, 0, 40])

        // One ZRLE rectangle covering the screen with a solid color, plus a cursor.
        let deflater = Deflater()
        var update = ServerMessage()
        update.u8(0)
        update.append(ServerMessage.updateHeader(rectangles: 2).bytes)
        update.rectangle(x: 0, y: 0, width: 80, height: 40, encoding: Encoding.zrle)
        let tiles = deflater.compress([1] + cpixel(0x3366CC) + [1] + cpixel(0x3366CC))
        update.u32(tiles.count)
        update.append(tiles)
        update.rectangle(x: 0, y: 0, width: 1, height: 1, encoding: Encoding.cursor)
        update.append(bgrx(0xFFFFFF))
        update.append([0x80])
        transport.toClient.write(update.bytes)

        let nextRequest = try await transport.toServer.read(exactly: 10)
        #expect(nextRequest == [3, 1, 0, 0, 0, 0, 0, 80, 0, 40])
        #expect(pixel(session.framebuffer, 79, 39) == 0x3366CC)

        session.sendKey(KeySym.forCharacter("a"), down: true)
        #expect(try await transport.toServer.read(exactly: 8) == [4, 1, 0, 0, 0, 0, 0, 0x61])
        session.sendPointer(x: 300, y: 2, buttons: [.left, .wheelDown])
        #expect(try await transport.toServer.read(exactly: 6) == [5, 0x11, 0x01, 0x2C, 0, 2])

        session.disconnect()
        let recorded = await events.finish()
        #expect(recorded.contains("connected:Mac Studio:apple"))
        #expect(recorded.contains("cursor:1x1"))
        #expect(recorded.last == "disconnected:nil")
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsVNCAuthenticationFailure() async throws {
        let transport = MemoryTransport()
        let session = RFBSession(
            configuration: RFBConfiguration(endpoint: .host("pi", port: 5900), password: "wrong"),
            transport: transport
        )
        let events = EventRecorder(session)
        session.connect()

        transport.toClient.write(Array("RFB 003.008\n".utf8))
        _ = try await transport.toServer.read(exactly: 12)
        transport.toClient.write([1, 2])
        #expect(try await transport.toServer.read(exactly: 1) == [2])
        let challenge = [UInt8](hex: Vectors.vncChallenge)
        transport.toClient.write(challenge)
        let response = try await transport.toServer.read(exactly: 16)
        #expect(response == (try VNCAuthentication.response(challenge: challenge, password: "wrong")))

        var failure = ServerMessage()
        failure.u32(1)
        failure.u32(22)
        failure.append(Array("Authentication failure".utf8))
        transport.toClient.write(failure.bytes)

        let recorded = await events.finish()
        #expect(recorded.last == "disconnected:authenticationFailed(Optional(\"Authentication failure\"))")
    }

    @Test(.timeLimit(.minutes(1)))
    func connectsWithVersion33AndNoAuthentication() async throws {
        let transport = MemoryTransport()
        let session = RFBSession(configuration: RFBConfiguration(endpoint: .host("old", port: 5900)), transport: transport)
        let events = EventRecorder(session)
        session.connect()

        transport.toClient.write(Array("RFB 003.003\n".utf8))
        #expect(try await transport.toServer.read(exactly: 12) == Array("RFB 003.003\n".utf8))
        // 3.3: the server picks the type, and None has no SecurityResult.
        transport.toClient.write([0, 0, 0, 1])
        #expect(try await transport.toServer.read(exactly: 1) == [1])
        var serverInit = ServerMessage()
        serverInit.u16(16)
        serverInit.u16(16)
        serverInit.append(PixelFormat.rgb565.wireBytes)
        serverInit.u32(0)
        transport.toClient.write(serverInit.bytes)
        _ = try await transport.toServer.read(exactly: 20)

        transport.close()
        let recorded = await events.finish()
        #expect(recorded.contains("connected::standard"))
        #expect(recorded.last == "disconnected:connectionClosed")
    }

    @Test(.timeLimit(.minutes(1)))
    func asksForCredentialsWhenTheMacNeedsThem() async throws {
        let transport = MemoryTransport()
        let session = RFBSession(configuration: RFBConfiguration(endpoint: .host("mac", port: 5900)), transport: transport)
        let events = EventRecorder(session)
        session.connect()
        transport.toClient.write(Array("RFB 003.889\n".utf8))
        transport.toClient.write([2, 30, 33])

        let recorded = await events.finish()
        #expect(recorded.last == "disconnected:credentialsRequired(RFBKit.CredentialKind.usernameAndPassword)")
    }

    @Test(.timeLimit(.minutes(1)))
    func timesOutWhenTheServerIsSilent() async throws {
        let transport = MemoryTransport()
        let session = RFBSession(
            configuration: RFBConfiguration(endpoint: .host("slow", port: 5900), connectTimeout: .milliseconds(200)),
            transport: transport
        )
        let events = EventRecorder(session)
        session.connect()
        let recorded = await events.finish()
        #expect(recorded.last == "disconnected:timeout")
    }
}

/// Collects session events as short strings until the stream ends.
final class EventRecorder: Sendable {
    private let task: Task<[String], Never>

    init(_ session: RFBSession) {
        task = Task {
            var recorded: [String] = []
            for await event in session.events {
                switch event {
                case .connecting: recorded.append("connecting")
                case .authenticating: recorded.append("authenticating")
                case .connected(let info): recorded.append("connected:\(info.name):\(info.flavor)")
                case .resized(let width, let height): recorded.append("resized:\(width)x\(height)")
                case .cursorChanged(let cursor): recorded.append("cursor:\(cursor.map { "\($0.width)x\($0.height)" } ?? "none")")
                case .desktopNameChanged(let name): recorded.append("name:\(name)")
                case .clipboard(let text): recorded.append("clipboard:\(text)")
                case .bell: recorded.append("bell")
                case .disconnected(let error): recorded.append("disconnected:\(error.map { "\($0)" } ?? "nil")")
                }
            }
            return recorded
        }
    }

    func finish() async -> [String] {
        await task.value
    }
}
