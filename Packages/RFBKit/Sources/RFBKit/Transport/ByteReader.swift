import Foundation

/// Buffers incoming bytes so that parsers can `ensure` a size once and then read fields synchronously.
/// Owned by a single task; not thread-safe.
final class ByteReader {
    /// Upper bound for a single buffered message, so a hostile length field can't exhaust memory.
    static let maximumMessageSize = 256 << 20

    private let transport: any RFBTransport
    private var storage: UnsafeMutableRawPointer
    private var capacity: Int
    private var head = 0
    private var tail = 0

    init(transport: any RFBTransport, initialCapacity: Int = 1 << 16) {
        self.transport = transport
        capacity = initialCapacity
        storage = .allocate(byteCount: initialCapacity, alignment: 16)
    }

    deinit {
        storage.deallocate()
    }

    var available: Int { tail - head }

    func ensure(_ count: Int) async throws {
        guard available < count else { return }
        guard count <= Self.maximumMessageSize else {
            throw RFBError.protocolViolation("message of \(count) bytes is too large")
        }
        makeRoom(for: count)
        while available < count {
            let data = try await transport.receive(atMost: max(capacity - tail, 1 << 14))
            append(data)
        }
    }

    // MARK: Synchronous reads (call `ensure` first)

    func u8() -> UInt8 {
        precondition(available >= 1)
        defer { head += 1 }
        return storage.load(fromByteOffset: head, as: UInt8.self)
    }

    func u16() -> UInt16 {
        precondition(available >= 2)
        defer { head += 2 }
        return UInt16(bigEndian: storage.loadUnaligned(fromByteOffset: head, as: UInt16.self))
    }

    func u32() -> UInt32 {
        precondition(available >= 4)
        defer { head += 4 }
        return UInt32(bigEndian: storage.loadUnaligned(fromByteOffset: head, as: UInt32.self))
    }

    func s32() -> Int32 { Int32(bitPattern: u32()) }

    func bytes(_ count: Int) -> [UInt8] {
        withBytes(count) { Array($0) }
    }

    func skip(_ count: Int) {
        precondition(available >= count)
        head += count
    }

    /// Hands out `count` buffered bytes and consumes them. The pointer is only valid inside `body`.
    func withBytes<R>(_ count: Int, _ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        precondition(count >= 0 && available >= count)
        defer { head += count }
        return try body(UnsafeRawBufferPointer(start: storage + head, count: count))
    }

    // MARK: Async conveniences

    func readU8() async throws -> UInt8 {
        try await ensure(1)
        return u8()
    }

    func readU16() async throws -> UInt16 {
        try await ensure(2)
        return u16()
    }

    func readU32() async throws -> UInt32 {
        try await ensure(4)
        return u32()
    }

    func readS32() async throws -> Int32 {
        try await ensure(4)
        return s32()
    }

    func readBytes(_ count: Int) async throws -> [UInt8] {
        try await ensure(count)
        return bytes(count)
    }

    /// Discards `count` bytes without buffering them all at once.
    func discard(_ count: Int) async throws {
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, 1 << 16)
            try await ensure(chunk)
            skip(chunk)
            remaining -= chunk
        }
    }

    // MARK: Buffer management

    private func makeRoom(for count: Int) {
        if head + count <= capacity { return }
        if count <= capacity {
            compact()
        } else {
            grow(to: max(count, capacity * 2))
        }
    }

    private func append(_ data: Data) {
        if tail + data.count > capacity {
            compact()
            if tail + data.count > capacity {
                grow(to: max(tail + data.count, capacity * 2))
            }
        }
        data.withUnsafeBytes { bytes in
            (storage + tail).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        tail += data.count
    }

    private func compact() {
        guard head > 0 else { return }
        let count = available
        if count > 0 {
            storage.copyMemory(from: storage + head, byteCount: count)
        }
        head = 0
        tail = count
    }

    private func grow(to newCapacity: Int) {
        let count = available
        let newStorage = UnsafeMutableRawPointer.allocate(byteCount: newCapacity, alignment: 16)
        if count > 0 {
            newStorage.copyMemory(from: storage + head, byteCount: count)
        }
        storage.deallocate()
        storage = newStorage
        capacity = newCapacity
        head = 0
        tail = count
    }
}
