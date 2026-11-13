import Testing
@testable import RFBKit

@Suite("Authentication crypto")
struct CryptoTests {
    @Test func vncResponseMatchesOpenSSL() throws {
        let response = try VNCAuthentication.response(challenge: [UInt8](hex: Vectors.vncChallenge), password: "password")
        #expect(response.hex == Vectors.vncResponsePassword)
    }

    @Test func vncUsesOnlyTheFirstEightBytesOfThePassword() throws {
        let challenge = [UInt8](hex: Vectors.vncChallenge)
        let short = try VNCAuthentication.response(challenge: challenge, password: "password")
        let long = try VNCAuthentication.response(challenge: challenge, password: "password123")
        #expect(short == long)
    }

    @Test func bitReversal() {
        #expect(VNCAuthentication.reverseBits(0b0000_0001) == 0b1000_0000)
        #expect(VNCAuthentication.reverseBits(0x70) == 0x0E)
    }

    @Test func modularExponentiationMatchesPython() {
        for vector in [Vectors.pow1, Vectors.pow2, Vectors.pow3] {
            let modulus = MontgomeryModulus(bigEndianBytes: [UInt8](hex: vector.modulus))!
            let result = modulus.power(
                base: [UInt8](hex: vector.base),
                exponent: [UInt8](hex: vector.exponent),
                outputLength: vector.result.count / 2
            )
            #expect(result.hex == vector.result)
        }
    }

    @Test func montgomeryRejectsEvenModulus() {
        #expect(MontgomeryModulus(bigEndianBytes: [0x10, 0x00]) == nil)
        #expect(MontgomeryModulus(bigEndianBytes: [0x01]) == nil)
    }

    @Test func appleRemoteDesktopMatchesPython() throws {
        let response = try AppleRemoteDesktopAuthentication.response(
            generator: [UInt8](hex: Vectors.ardGenerator),
            prime: [UInt8](hex: Vectors.ardPrime),
            serverPublicKey: [UInt8](hex: Vectors.ardServerPublicKey),
            username: "maria",
            password: "senha secreta",
            privateKey: [UInt8](hex: Vectors.ardClientPrivateKey)
        )
        #expect(response.publicKey.hex == Vectors.ardClientPublicKey)
        #expect(response.encryptedCredentials.count == 128)

        let credentials = aesDecrypt(response.encryptedCredentials, key: [UInt8](hex: Vectors.ardAESKey))
        #expect(Array(credentials[0..<6]) == Array("maria".utf8) + [0])
        #expect(Array(credentials[64..<78]) == Array("senha secreta".utf8) + [0])
    }

    @Test func appleRemoteDesktopTruncatesAtACharacterBoundary() throws {
        let username = String(repeating: "á", count: 40)
        let response = try AppleRemoteDesktopAuthentication.response(
            generator: [UInt8](hex: Vectors.ardGenerator),
            prime: [UInt8](hex: Vectors.ardPrime),
            serverPublicKey: [UInt8](hex: Vectors.ardServerPublicKey),
            username: username,
            password: "x",
            privateKey: [UInt8](hex: Vectors.ardClientPrivateKey)
        )
        let credentials = aesDecrypt(response.encryptedCredentials, key: [UInt8](hex: Vectors.ardAESKey))
        // 31 two-byte characters fit in 63 bytes, then the terminator.
        #expect(Array(credentials[0..<62]) == Array(String(repeating: "á", count: 31).utf8))
        #expect(credentials[62] == 0)
    }

    @Test func appleRemoteDesktopRejectsDegeneratePublicKeys() {
        let prime = [UInt8](hex: Vectors.ardPrime)
        var one = [UInt8](repeating: 0, count: prime.count)
        one[one.count - 1] = 1
        var primeMinusOne = prime
        primeMinusOne[primeMinusOne.count - 1] -= 1
        for key in [one, primeMinusOne] {
            #expect(throws: RFBError.self) {
                try AppleRemoteDesktopAuthentication.response(
                    generator: [0, 5], prime: prime, serverPublicKey: key, username: "a", password: "b"
                )
            }
        }
    }
}
