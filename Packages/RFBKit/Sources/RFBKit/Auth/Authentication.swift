import CommonCrypto
import CryptoKit
import Foundation
import Security

enum SecurityType {
    static let invalid: UInt8 = 0
    static let none: UInt8 = 1
    static let vncAuthentication: UInt8 = 2
    static let appleRemoteDesktop: UInt8 = 30
}

/// Classic VNC authentication (RFC 6143 §7.2.2): DES-encrypt the 16-byte challenge with the password.
enum VNCAuthentication {
    static func response(challenge: [UInt8], password: String) throws -> [UInt8] {
        precondition(challenge.count == 16)
        // Only the first 8 bytes of the password count, and VNC reverses the bit order of each key byte.
        var key = [UInt8](repeating: 0, count: 8)
        for (index, byte) in password.utf8.prefix(8).enumerated() {
            key[index] = reverseBits(byte)
        }
        return try crypt(algorithm: CCAlgorithm(kCCAlgorithmDES), key: key, input: challenge)
    }

    static func reverseBits(_ byte: UInt8) -> UInt8 {
        var input = byte
        var output: UInt8 = 0
        for _ in 0..<8 {
            output = output << 1 | input & 1
            input >>= 1
        }
        return output
    }
}

/// Apple Remote Desktop authentication (security type 30), used by macOS Screen Sharing for
/// account logins: Diffie-Hellman, then the user name and password encrypted with AES-128-ECB
/// under MD5 of the shared secret.
enum AppleRemoteDesktopAuthentication {
    struct Response {
        var encryptedCredentials: [UInt8]
        var publicKey: [UInt8]
    }

    static func response(
        generator: [UInt8],
        prime: [UInt8],
        serverPublicKey: [UInt8],
        username: String,
        password: String,
        privateKey: [UInt8]? = nil
    ) throws -> Response {
        let keyLength = prime.count
        guard (64...1024).contains(keyLength), serverPublicKey.count == keyLength else {
            throw RFBError.protocolViolation("unexpected Diffie-Hellman key length \(keyLength)")
        }
        guard let modulus = MontgomeryModulus(bigEndianBytes: prime) else {
            throw RFBError.protocolViolation("invalid Diffie-Hellman prime")
        }
        let generatorValue = generator.drop(while: { $0 == 0 })
        guard generatorValue.count > 1 || (generatorValue.first ?? 0) > 1 else {
            throw RFBError.protocolViolation("invalid Diffie-Hellman generator")
        }
        guard isUsablePublicKey(serverPublicKey, prime: prime) else {
            throw RFBError.protocolViolation("invalid Diffie-Hellman public key")
        }

        // 512 random bits keep the exponentiation fast on a 4096-bit group without weakening the exchange.
        let secret = try privateKey ?? randomBytes(64)
        let publicKey = modulus.power(base: generator, exponent: secret, outputLength: keyLength)
        let sharedSecret = modulus.power(base: serverPublicKey, exponent: secret, outputLength: keyLength)
        let aesKey = Array(Insecure.MD5.hash(data: sharedSecret))

        var credentials = try randomBytes(128)
        write(username, into: &credentials, at: 0)
        write(password, into: &credentials, at: 64)
        let encrypted = try crypt(algorithm: CCAlgorithm(kCCAlgorithmAES), key: aesKey, input: credentials)
        return Response(encryptedCredentials: encrypted, publicKey: publicKey)
    }

    /// Writes a NUL-terminated UTF-8 string of at most 63 bytes, cut at a character boundary.
    private static func write(_ string: String, into buffer: inout [UInt8], at offset: Int) {
        var bytes: [UInt8] = []
        for character in string {
            let encoded = Array(String(character).utf8)
            guard bytes.count + encoded.count <= 63 else { break }
            bytes += encoded
        }
        buffer.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        buffer[offset + bytes.count] = 0
    }

    /// Rejects 0, 1 and p-1, which would make the shared secret predictable.
    private static func isUsablePublicKey(_ key: [UInt8], prime: [UInt8]) -> Bool {
        let value = key.drop(while: { $0 == 0 })
        if value.isEmpty || (value.count == 1 && value.first == 1) { return false }
        var primeMinusOne = prime
        if let last = primeMinusOne.indices.last { primeMinusOne[last] &-= 1 }
        let paddedKey = [UInt8](repeating: 0, count: max(0, prime.count - key.count)) + key
        return paddedKey.lexicographicallyPrecedes(primeMinusOne)
    }
}

private func randomBytes(_ count: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    guard status == errSecSuccess else {
        throw RFBError.protocolViolation("random number generator failed (\(status))")
    }
    return bytes
}

/// Block-aligned ECB encryption with no padding, as both VNC and ARD authentication expect.
private func crypt(algorithm: CCAlgorithm, key: [UInt8], input: [UInt8]) throws -> [UInt8] {
    var output = [UInt8](repeating: 0, count: input.count)
    var written = 0
    let status = CCCrypt(
        CCOperation(kCCEncrypt), algorithm, CCOptions(kCCOptionECBMode),
        key, key.count, nil,
        input, input.count,
        &output, output.count, &written
    )
    guard status == kCCSuccess, written == input.count else {
        throw RFBError.protocolViolation("encryption failed (\(status))")
    }
    return output
}
