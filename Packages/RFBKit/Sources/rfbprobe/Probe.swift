import CoreGraphics
import Foundation
import ImageIO
import RFBKit
import Synchronization
import UniformTypeIdentifiers

/// Connects to a VNC server, waits for the screen, and saves it as a PNG.
/// The password comes from RFB_PASSWORD or an interactive prompt, never from argv.
struct Options {
    var host = "127.0.0.1"
    var port: UInt16 = 5900
    var username = ""
    var quality = StreamQuality.balanced
    var output = "screen.png"
    var seconds = 3.0
    var typeText: String?
    var click: (Int, Int)?
    var askPassword = false
    var encodings: [String]?

    static let usage = """
    usage: rfbprobe [--host H] [--port P] [--user NAME] [--ask-password]
                    [--quality lossless|balanced|low] [--seconds S] [--out FILE.png]
                    [--type TEXT] [--click X,Y] [--encodings hextile,zlib,...]
    The password is read from RFB_PASSWORD, or prompted with --ask-password.
    --type and --click send input: only use them on test servers.
    """

    init(arguments: [String]) throws {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            func value() throws -> String {
                guard let next = iterator.next() else { throw ProbeError.usage }
                return next
            }
            switch argument {
            case "--host": host = try value()
            case "--port": port = UInt16(try value()) ?? 5900
            case "--user": username = try value()
            case "--quality": quality = StreamQuality(rawValue: try value()) ?? .balanced
            case "--seconds": seconds = Double(try value()) ?? 3
            case "--out": output = try value()
            case "--type": typeText = try value()
            case "--ask-password": askPassword = true
            case "--encodings": encodings = try value().split(separator: ",").map(String.init)
            case "--click":
                let parts = try value().split(separator: ",").compactMap { Int($0) }
                guard parts.count == 2 else { throw ProbeError.usage }
                click = (parts[0], parts[1])
            default: throw ProbeError.usage
            }
        }
    }
}

enum ProbeError: Error {
    case usage
}

@main
struct Probe {
    static func main() async {
        let options: Options
        do {
            options = try Options(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            print(Options.usage)
            exit(2)
        }

        var password = ProcessInfo.processInfo.environment["RFB_PASSWORD"] ?? ""
        if options.askPassword, let typed = getpass("Password: ") {
            password = String(cString: typed)
        }

        let session = RFBSession(configuration: RFBConfiguration(
            endpoint: .host(options.host, port: options.port),
            username: options.username,
            password: password,
            quality: options.quality,
            encodingOverride: options.encodings
        ))
        let updates = Atomic<Int>(0)
        session.framebuffer.setObserver {
            updates.add(1, ordering: .relaxed)
        }

        let start = ContinuousClock.now
        session.connect()
        var connectedAt: ContinuousClock.Instant?

        let deadline = Task {
            try? await Task.sleep(for: .seconds(options.seconds) + .seconds(10))
            session.disconnect()
        }

        for await event in session.events {
            switch event {
            case .connecting:
                print("connecting to \(options.host):\(options.port)")
            case .authenticating:
                print("authenticating")
            case .connected(let info):
                connectedAt = .now
                let flavor = info.flavor
                print("connected: \"\(info.name)\" \(info.width)x\(info.height) \(info.protocolVersion) security=\(info.securityType) flavor=\(info.flavor)")
                print("handshake took \(ContinuousClock.now - start)")
                Task {
                    try? await Task.sleep(for: .seconds(options.seconds / 2))
                    sendInput(options, to: session, flavor: flavor)
                    try? await Task.sleep(for: .seconds(options.seconds / 2))
                    session.disconnect()
                }
            case .resized(let width, let height):
                print("resized to \(width)x\(height)")
            case .cursorChanged(let cursor):
                print("cursor: \(cursor.map { "\($0.width)x\($0.height) hotspot \($0.hotspotX),\($0.hotspotY)" } ?? "hidden")")
            case .desktopNameChanged(let name):
                print("desktop name: \(name)")
            case .clipboard(let text):
                print("clipboard: \(text.prefix(80))")
            case .bell:
                print("bell")
            case .disconnected(let error):
                deadline.cancel()
                if let error {
                    print("disconnected with error: \(error.localizedDescription)")
                }
            }
            // Keep the observer firing: it only notifies again after a read.
            session.framebuffer.read { _ in }
        }

        guard connectedAt != nil else { exit(1) }
        print("screen updates: \(updates.load(ordering: .relaxed))")
        print("encodings used: \(session.encodingsUsed.joined(separator: ", "))")
        if let image = session.framebuffer.makeImage() {
            save(image, to: options.output)
            print("saved \(image.width)x\(image.height) to \(options.output)")
        }
    }

    static func sendInput(_ options: Options, to session: RFBSession, flavor: ServerFlavor) {
        if let (x, y) = options.click {
            session.sendPointer(x: x, y: y, buttons: [])
            session.sendPointer(x: x, y: y, buttons: .left)
            session.sendPointer(x: x, y: y, buttons: [])
        }
        if let text = options.typeText {
            for scalar in text.unicodeScalars {
                let keysym = KeySym.forCharacter(scalar)
                session.sendKey(keysym, down: true)
                session.sendKey(keysym, down: false)
            }
        }
    }

    static func save(_ image: CGImage, to path: String) {
        let url = URL(fileURLWithPath: path)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            print("could not write \(path)")
            return
        }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }
}
