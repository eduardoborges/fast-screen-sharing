/// Just enough big-integer math for Diffie-Hellman: modular exponentiation over an odd modulus,
/// using Montgomery multiplication with 64-bit limbs (least significant limb first).
struct MontgomeryModulus {
    let modulus: [UInt64]
    private let limbCount: Int
    private let inverse: UInt64
    private let rSquared: [UInt64]
    private let rModN: [UInt64]

    /// - Parameter bigEndianBytes: an odd modulus greater than 1.
    init?(bigEndianBytes bytes: [UInt8]) {
        let limbs = Self.limbs(fromBigEndian: bytes)
        guard let first = limbs.first, first & 1 == 1, !(limbs.count == 1 && first == 1) else { return nil }
        modulus = limbs
        limbCount = limbs.count

        // Newton's iteration: each step doubles the number of correct low bits of first⁻¹ mod 2⁶⁴.
        var inv: UInt64 = 1
        for _ in 0..<6 {
            inv = inv &* (2 &- first &* inv)
        }
        inverse = 0 &- inv

        // R = 2^(64·k). R mod n and R² mod n come from repeated doubling, which needs no division.
        var value = [UInt64](repeating: 0, count: limbs.count)
        value[0] = 1
        for _ in 0..<(64 * limbs.count) {
            Self.doubleModulo(&value, limbs)
        }
        rModN = value
        for _ in 0..<(64 * limbs.count) {
            Self.doubleModulo(&value, limbs)
        }
        rSquared = value
    }

    var byteCount: Int {
        let bits = 64 * limbCount - (modulus.last.map { $0.leadingZeroBitCount } ?? 0)
        return (bits + 7) / 8
    }

    /// base^exponent mod n, as big-endian bytes padded to `outputLength`.
    func power(base: [UInt8], exponent: [UInt8], outputLength: Int) -> [UInt8] {
        var baseLimbs = Self.limbs(fromBigEndian: base)
        baseLimbs = Self.resize(baseLimbs, to: limbCount)
        if base.count > limbCount * 8 || compare(baseLimbs, modulus) >= 0 {
            baseLimbs = reduce(base)
        }

        let baseMont = multiply(baseLimbs, rSquared)
        var accumulator = rModN
        var started = false
        for byte in exponent {
            for bit in stride(from: 7, through: 0, by: -1) {
                if started {
                    accumulator = multiply(accumulator, accumulator)
                }
                if (byte >> UInt8(bit)) & 1 == 1 {
                    accumulator = multiply(accumulator, baseMont)
                    started = true
                }
            }
        }
        var one = [UInt64](repeating: 0, count: limbCount)
        one[0] = 1
        let result = multiply(accumulator, one)
        return Self.bigEndianBytes(result, length: outputLength)
    }

    /// Montgomery product a·b·R⁻¹ mod n (CIOS method). Inputs must have `limbCount` limbs and b < n.
    func multiply(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let k = limbCount
        var t = [UInt64](repeating: 0, count: k + 2)
        t.withUnsafeMutableBufferPointer { t in
            a.withUnsafeBufferPointer { a in
                b.withUnsafeBufferPointer { b in
                    modulus.withUnsafeBufferPointer { n in
                        for i in 0..<k {
                            var carry: UInt64 = 0
                            let bi = b[i]
                            for j in 0..<k {
                                let product = a[j].multipliedFullWidth(by: bi)
                                let (s1, c1) = t[j].addingReportingOverflow(product.low)
                                let (s2, c2) = s1.addingReportingOverflow(carry)
                                t[j] = s2
                                carry = product.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
                            }
                            let (sk, ck) = t[k].addingReportingOverflow(carry)
                            t[k] = sk
                            t[k + 1] = ck ? 1 : 0

                            let m = t[0] &* inverse
                            let first = m.multipliedFullWidth(by: n[0])
                            let (_, c0) = t[0].addingReportingOverflow(first.low)
                            carry = first.high &+ (c0 ? 1 : 0)
                            for j in 1..<k {
                                let product = m.multipliedFullWidth(by: n[j])
                                let (s1, c1) = t[j].addingReportingOverflow(product.low)
                                let (s2, c2) = s1.addingReportingOverflow(carry)
                                t[j - 1] = s2
                                carry = product.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
                            }
                            let (s, c) = t[k].addingReportingOverflow(carry)
                            t[k - 1] = s
                            t[k] = t[k + 1] &+ (c ? 1 : 0)
                            t[k + 1] = 0
                        }
                    }
                }
            }
        }
        var result = Array(t[0..<k])
        if t[k] != 0 || compare(result, modulus) >= 0 {
            Self.subtract(&result, modulus)
        }
        return result
    }

    /// value mod n for an arbitrary-length value, bit by bit.
    private func reduce(_ bigEndian: [UInt8]) -> [UInt64] {
        var value = [UInt64](repeating: 0, count: limbCount)
        for byte in bigEndian {
            for bit in stride(from: 7, through: 0, by: -1) {
                Self.doubleModulo(&value, modulus)
                if (byte >> UInt8(bit)) & 1 == 1 {
                    Self.increment(&value)
                    if compare(value, modulus) >= 0 {
                        Self.subtract(&value, modulus)
                    }
                }
            }
        }
        return value
    }

    private func compare(_ a: [UInt64], _ b: [UInt64]) -> Int {
        for i in stride(from: limbCount - 1, through: 0, by: -1) {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
        }
        return 0
    }

    private static func doubleModulo(_ value: inout [UInt64], _ modulus: [UInt64]) {
        var carry: UInt64 = 0
        for i in 0..<value.count {
            let next = value[i] >> 63
            value[i] = value[i] << 1 | carry
            carry = next
        }
        var greaterOrEqual = carry != 0
        if !greaterOrEqual {
            greaterOrEqual = true
            for i in stride(from: value.count - 1, through: 0, by: -1) where value[i] != modulus[i] {
                greaterOrEqual = value[i] > modulus[i]
                break
            }
        }
        if greaterOrEqual {
            subtract(&value, modulus)
        }
    }

    private static func subtract(_ value: inout [UInt64], _ other: [UInt64]) {
        var borrow = false
        for i in 0..<value.count {
            let (d1, b1) = value[i].subtractingReportingOverflow(other[i])
            let (d2, b2) = d1.subtractingReportingOverflow(borrow ? 1 : 0)
            value[i] = d2
            borrow = b1 || b2
        }
    }

    private static func increment(_ value: inout [UInt64]) {
        for i in 0..<value.count {
            let (sum, overflow) = value[i].addingReportingOverflow(1)
            value[i] = sum
            if !overflow { return }
        }
    }

    static func limbs(fromBigEndian bytes: [UInt8]) -> [UInt64] {
        let trimmed = bytes.drop(while: { $0 == 0 })
        let count = max(1, (trimmed.count + 7) / 8)
        var limbs = [UInt64](repeating: 0, count: count)
        for (offset, byte) in trimmed.reversed().enumerated() {
            limbs[offset / 8] |= UInt64(byte) << (UInt64(offset % 8) * 8)
        }
        return limbs
    }

    static func bigEndianBytes(_ limbs: [UInt64], length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        for i in 0..<length {
            let limb = i / 8
            guard limb < limbs.count else { break }
            bytes[length - 1 - i] = UInt8(truncatingIfNeeded: limbs[limb] >> (UInt64(i % 8) * 8))
        }
        return bytes
    }

    private static func resize(_ limbs: [UInt64], to count: Int) -> [UInt64] {
        if limbs.count >= count { return Array(limbs[0..<count]) }
        return limbs + [UInt64](repeating: 0, count: count - limbs.count)
    }
}
