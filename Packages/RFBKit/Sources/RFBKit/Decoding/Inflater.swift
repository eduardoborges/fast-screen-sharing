import zlib

/// One continuous zlib stream. RFB servers keep each stream open for the whole session and
/// flush it per rectangle, so every chunk must go through the same `z_stream`.
final class Inflater {
    // Heap-allocated because zlib keeps a pointer back to the z_stream and rejects it if it moves.
    private let stream: UnsafeMutablePointer<z_stream>
    private var isInitialized = false

    init() {
        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
    }

    deinit {
        if isInitialized {
            inflateEnd(stream)
        }
        stream.deinitialize(count: 1)
        stream.deallocate()
    }

    func reset() {
        if isInitialized {
            inflateReset(stream)
        }
    }

    /// Inflates `input` into the start of `output`, growing it up to `limit` bytes.
    /// Returns the number of bytes produced.
    func inflate(_ input: UnsafeRawBufferPointer, into output: inout [UInt8], limit: Int) throws -> Int {
        try initializeIfNeeded()
        guard let base = input.baseAddress, input.count > 0 else { return 0 }

        stream.pointee.next_in = UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: Bytef.self))
        stream.pointee.avail_in = uInt(input.count)
        var produced = 0
        var spill: UInt8 = 0
        while true {
            if produced == output.count, output.count < limit {
                let growth = min(max(output.count, 1 << 16), limit - output.count)
                output.append(contentsOf: repeatElement(0, count: growth))
            }
            // With the output full, zlib still has to read the trailing sync-flush marker, which
            // produces nothing. A one-byte spill buffer lets it do that and exposes real overflow.
            let atLimit = produced == output.count
            let status: Int32 = output.withUnsafeMutableBufferPointer { buffer in
                withUnsafeMutablePointer(to: &spill) { spillPointer in
                    if atLimit {
                        stream.pointee.next_out = spillPointer
                        stream.pointee.avail_out = 1
                    } else {
                        stream.pointee.next_out = buffer.baseAddress! + produced
                        stream.pointee.avail_out = uInt(buffer.count - produced)
                    }
                    let status = zlib.inflate(stream, Z_SYNC_FLUSH)
                    if !atLimit {
                        produced = buffer.count - Int(stream.pointee.avail_out)
                    }
                    return status
                }
            }
            if atLimit, stream.pointee.avail_out == 0 {
                throw RFBError.protocolViolation("compressed data expands beyond \(limit) bytes")
            }
            switch status {
            case Z_STREAM_END:
                inflateReset(stream)
                return produced
            case Z_OK, Z_BUF_ERROR:
                if stream.pointee.avail_in == 0, stream.pointee.avail_out > 0 {
                    return produced
                }
                if status == Z_BUF_ERROR {
                    throw RFBError.protocolViolation("compressed data expands beyond \(limit) bytes")
                }
            default:
                throw RFBError.protocolViolation("zlib error \(status)")
            }
        }
    }

    private func initializeIfNeeded() throws {
        guard !isInitialized else { return }
        let status = inflateInit_(stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else {
            throw RFBError.protocolViolation("zlib init failed (\(status))")
        }
        isInitialized = true
    }
}
