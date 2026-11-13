import Foundation
import os
import Synchronization

/// One connection to a VNC server. Decoding runs on a background task; input methods can be
/// called from any thread and go straight to the socket.
public final class RFBSession: Sendable {
    public let framebuffer = Framebuffer()
    public let events: AsyncStream<RFBSessionEvent>
    public let configuration: RFBConfiguration

    private let transport: any RFBTransport
    private let continuation: AsyncStream<RFBSessionEvent>.Continuation
    private let isReady = Atomic<Bool>(false)
    private let control = Mutex(Control())
    private static let log = Logger(subsystem: "RFBKit", category: "session")

    private struct Control {
        var task: Task<Void, Never>?
        var paused = false
        var stoppedByUser = false
        var timedOut = false
        var encodingsUsed: Set<Int32> = []
    }

    public init(configuration: RFBConfiguration, transport: (any RFBTransport)? = nil) {
        self.configuration = configuration
        self.transport = transport ?? NetworkTransport(configuration.endpoint)
        (events, continuation) = AsyncStream.makeStream(of: RFBSessionEvent.self)
    }

    public func connect() {
        control.withLock { control in
            guard control.task == nil else { return }
            control.task = Task.detached(priority: .userInitiated) { [self] in
                await run()
            }
        }
    }

    public func disconnect() {
        control.withLock { $0.stoppedByUser = true }
        transport.close()
    }

    /// Names of the encodings the server has used, for diagnostics.
    public var encodingsUsed: [String] {
        control.withLock { $0.encodingsUsed.sorted().map(Encoding.name) }
    }

    // MARK: Input

    public func sendPointer(x: Int, y: Int, buttons: PointerButtons) {
        guard isReady.load(ordering: .acquiring) else { return }
        transport.send(ClientMessage.pointerEvent(x: x, y: y, buttons: buttons.rawValue))
    }

    public func sendKey(_ keysym: UInt32, down: Bool) {
        guard isReady.load(ordering: .acquiring) else { return }
        transport.send(ClientMessage.keyEvent(keysym: keysym, down: down))
    }

    /// Sets the server clipboard. macOS ignores this message, so type the text there instead.
    public func sendClipboard(_ text: String) {
        guard isReady.load(ordering: .acquiring) else { return }
        transport.send(ClientMessage.clientCutText(text))
    }

    /// Stops asking for screen updates, e.g. while the app is in the background.
    public func setPaused(_ paused: Bool) {
        let resumed = control.withLock { control in
            defer { control.paused = paused }
            return control.paused && !paused
        }
        if resumed {
            requestFullUpdate()
        }
    }

    public func requestFullUpdate() {
        let (width, height) = framebuffer.size
        guard isReady.load(ordering: .acquiring), width > 0, height > 0 else { return }
        transport.send(ClientMessage.framebufferUpdateRequest(incremental: false, x: 0, y: 0, width: width, height: height))
    }

    // MARK: Session task

    private func run() async {
        continuation.yield(.connecting)
        let timeout = configuration.connectTimeout
        let watchdog = Task { [self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            control.withLock { $0.timedOut = true }
            transport.close()
        }

        var failure: RFBError?
        do {
            try await transport.open()
            let reader = ByteReader(transport: transport)
            let handshake = Handshake(
                reader: reader,
                transport: transport,
                configuration: configuration,
                onAuthenticating: { [continuation] in continuation.yield(.authenticating) }
            )
            let outcome = try await handshake.run()
            watchdog.cancel()
            Self.log.info("Connected to \(outcome.info.name, privacy: .public) \(outcome.info.width)x\(outcome.info.height) via \(outcome.info.protocolVersion, privacy: .public), security \(outcome.info.securityType)")

            let format = configuration.quality.pixelFormat
            let decoder = UpdateDecoder(
                width: outcome.info.width,
                height: outcome.info.height,
                format: format,
                framebuffer: framebuffer
            )
            transport.send(ClientMessage.setPixelFormat(format))
            transport.send(ClientMessage.setEncodings(configuration.requestedEncodings))
            transport.send(ClientMessage.framebufferUpdateRequest(
                incremental: false, x: 0, y: 0, width: outcome.info.width, height: outcome.info.height
            ))
            isReady.store(true, ordering: .releasing)
            continuation.yield(.connected(outcome.info))

            try await receiveMessages(from: reader, decoder: decoder)
        } catch let error as RFBError {
            failure = error
        } catch {
            failure = .connectionFailed(error.localizedDescription)
        }

        watchdog.cancel()
        isReady.store(false, ordering: .releasing)
        transport.close()
        let (stoppedByUser, timedOut) = control.withLock { ($0.stoppedByUser, $0.timedOut) }
        if stoppedByUser {
            failure = nil
        } else if timedOut {
            failure = .timeout
        }
        if let failure {
            Self.log.error("Session ended: \(failure.localizedDescription, privacy: .public)")
        }
        continuation.yield(.disconnected(failure))
        continuation.finish()
    }

    private func receiveMessages(from reader: ByteReader, decoder: UpdateDecoder) async throws {
        while true {
            let type = try await reader.readU8()
            switch type {
            case 0:
                let result = try await decoder.decodeUpdate(from: reader)
                result.events.forEach { continuation.yield($0) }
                let (paused, newEncodings) = control.withLock { control in
                    let added = !decoder.encodingsSeen.isSubset(of: control.encodingsUsed)
                    control.encodingsUsed.formUnion(decoder.encodingsSeen)
                    return (control.paused, added)
                }
                if newEncodings {
                    Self.log.debug("Encodings in use: \(self.encodingsUsed.joined(separator: ", "), privacy: .public)")
                }
                if !paused {
                    transport.send(ClientMessage.framebufferUpdateRequest(
                        incremental: !result.resized, x: 0, y: 0,
                        width: decoder.surface.width, height: decoder.surface.height
                    ))
                }

            case 1:
                try await reader.ensure(5)
                reader.skip(1)
                let first = Int(reader.u16())
                let count = Int(reader.u16())
                try await reader.ensure(count * 6)
                let colors = (0..<count).map { _ in (reader.u16(), reader.u16(), reader.u16()) }
                decoder.setColorMapEntries(first: first, colors: colors)

            case 2:
                continuation.yield(.bell)

            case 3:
                try await reader.ensure(7)
                reader.skip(3)
                let length = reader.s32()
                // A negative length belongs to the Extended Clipboard extension, which we never enable.
                guard length >= 0 else {
                    try await reader.discard(Int(length.magnitude))
                    continue
                }
                let bytes = try await reader.readBytes(Int(length))
                let text = String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
                continuation.yield(.clipboard(text))

            default:
                throw RFBError.unsupportedMessage(type)
            }
        }
    }
}
