import CommonCrypto
import Foundation
import Synchronization
import zlib
@testable import RFBKit

/// One direction of an in-memory byte stream.
final class MemoryPipe: Sendable {
    private struct State {
        var buffer: [UInt8] = []
        var closed = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private enum ReadOutcome {
        case data([UInt8])
        case closed
        case wait
    }

    private let state = Mutex(State())

    func write(_ bytes: [UInt8]) {
        let waiters = state.withLock { state in
            state.buffer += bytes
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func close() {
        let waiters = state.withLock { state in
            state.closed = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }

    func read(atMost maxLength: Int) async throws -> [UInt8] {
        while true {
            let outcome: ReadOutcome = state.withLock { state in
                if !state.buffer.isEmpty {
                    let count = min(maxLength, state.buffer.count)
                    let chunk = Array(state.buffer.prefix(count))
                    state.buffer.removeFirst(count)
                    return .data(chunk)
                }
                return state.closed ? .closed : .wait
            }
            switch outcome {
            case .data(let chunk): return chunk
            case .closed: throw RFBError.connectionClosed
            case .wait:
                await withCheckedContinuation { continuation in
                    let resumeNow = state.withLock { state in
                        if !state.buffer.isEmpty || state.closed { return true }
                        state.waiters.append(continuation)
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            }
        }
    }

    func read(exactly count: Int) async throws -> [UInt8] {
        var bytes: [UInt8] = []
        while bytes.count < count {
            bytes += try await read(atMost: count - bytes.count)
        }
        return bytes
    }
}

/// Client end of an in-memory connection; the test plays the server through `server`.
final class MemoryTransport: RFBTransport {
    let toClient = MemoryPipe()
    let toServer = MemoryPipe()

    func open() async throws {}

    func receive(atMost maxLength: Int) async throws -> Data {
        Data(try await toClient.read(atMost: maxLength))
    }

    func send(_ data: Data) {
        toServer.write(Array(data))
    }

    func close() {
        toClient.close()
        toServer.close()
    }
}

/// Continuous zlib stream with a sync flush per chunk, like an RFB server.
final class Deflater {
    private let stream: UnsafeMutablePointer<z_stream>

    init(level: Int32 = 6) {
        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
        deflateInit_(stream, level, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    }

    deinit {
        deflateEnd(stream)
        stream.deallocate()
    }

    func compress(_ input: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: input.count + input.count / 8 + 1024)
        var produced = 0
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                stream.pointee.next_in = UnsafeMutablePointer(mutating: source.baseAddress)
                stream.pointee.avail_in = uInt(source.count)
                stream.pointee.next_out = destination.baseAddress
                stream.pointee.avail_out = uInt(destination.count)
                deflate(stream, Z_SYNC_FLUSH)
                produced = destination.count - Int(stream.pointee.avail_out)
            }
        }
        return Array(output.prefix(produced))
    }
}

struct ServerMessage {
    var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u16(_ value: Int) { bytes += [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    mutating func u32(_ value: Int) { bytes += [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    mutating func s32(_ value: Int32) { u32(Int(UInt32(bitPattern: value))) }
    mutating func append(_ other: [UInt8]) { bytes += other }

    /// FramebufferUpdate header without the message type byte, which the session reads first.
    static func updateHeader(rectangles: Int) -> ServerMessage {
        var message = ServerMessage()
        message.u8(0)
        message.u16(rectangles)
        return message
    }

    mutating func rectangle(x: Int, y: Int, width: Int, height: Int, encoding: Int32) {
        u16(x)
        u16(y)
        u16(width)
        u16(height)
        s32(encoding)
    }
}

/// Little-endian BGRX, the pixel format the decoder asks for by default.
func bgrx(_ color: UInt32) -> [UInt8] {
    [UInt8(color & 0xFF), UInt8(color >> 8 & 0xFF), UInt8(color >> 16 & 0xFF), 0]
}

/// ZRLE CPIXEL for BGRX: the three low bytes.
func cpixel(_ color: UInt32) -> [UInt8] {
    Array(bgrx(color).prefix(3))
}

/// Tight TPIXEL for 24-bit color: red, green, blue.
func tpixel(_ color: UInt32) -> [UInt8] {
    [UInt8(color >> 16 & 0xFF), UInt8(color >> 8 & 0xFF), UInt8(color & 0xFF)]
}

extension Array where Element == UInt8 {
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = bytes
    }

    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

func aesDecrypt(_ data: [UInt8], key: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: data.count)
    var written = 0
    CCCrypt(
        CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
        key, key.count, nil, data, data.count, &output, output.count, &written
    )
    return output
}

/// Runs `decodeUpdate` on a message that is already fully buffered.
func decode(_ message: ServerMessage, into decoder: UpdateDecoder) async throws -> UpdateDecoder.Result {
    let transport = MemoryTransport()
    transport.toClient.write(message.bytes)
    transport.toClient.close()
    let reader = ByteReader(transport: transport)
    return try await decoder.decodeUpdate(from: reader)
}

/// Reads a pixel from the published framebuffer, with the padding byte cleared.
func pixel(_ framebuffer: Framebuffer, _ x: Int, _ y: Int) -> UInt32 {
    framebuffer.read { $0.pixels[y * $0.width + x] & 0x00FF_FFFF }
}
