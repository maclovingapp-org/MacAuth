import Foundation
import Testing
@testable import MacAuthCore

/// RFC 4226 Appendix D and RFC 6238 Appendix B published test vectors, plus
/// edge cases around truncation, digits, and step boundaries.
@Suite("OTP generation")
struct OTPGeneratorTests {
    static let rfcSHA1Key = SecretBytes(copying: Array("12345678901234567890".utf8))
    static let rfcSHA256Key = SecretBytes(copying: Array("12345678901234567890123456789012".utf8))
    static let rfcSHA512Key = SecretBytes(copying: Array(
        "1234567890123456789012345678901234567890123456789012345678901234".utf8
    ))

    @Test("RFC 4226 HOTP vectors for counters 0–9")
    func rfc4226Vectors() {
        let expected = ["755224", "287082", "359152", "969429", "338314",
                        "254676", "287922", "162583", "399871", "520489"]
        for (counter, code) in expected.enumerated() {
            #expect(
                OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: UInt64(counter), algorithm: .sha1, digits: .six) == code,
                "counter \(counter)"
            )
        }
    }

    struct TOTPVector: Sendable, CustomTestStringConvertible {
        var time: Int64
        var algorithm: OTPAlgorithm
        var code: String
        var testDescription: String { "\(algorithm.rawValue) @ \(time)" }
    }

    static let rfc6238Vectors: [TOTPVector] = [
        .init(time: 59, algorithm: .sha1, code: "94287082"),
        .init(time: 59, algorithm: .sha256, code: "46119246"),
        .init(time: 59, algorithm: .sha512, code: "90693936"),
        .init(time: 1_111_111_109, algorithm: .sha1, code: "07081804"),
        .init(time: 1_111_111_109, algorithm: .sha256, code: "68084774"),
        .init(time: 1_111_111_109, algorithm: .sha512, code: "25091201"),
        .init(time: 1_111_111_111, algorithm: .sha1, code: "14050471"),
        .init(time: 1_111_111_111, algorithm: .sha256, code: "67062674"),
        .init(time: 1_111_111_111, algorithm: .sha512, code: "99943326"),
        .init(time: 1_234_567_890, algorithm: .sha1, code: "89005924"),
        .init(time: 1_234_567_890, algorithm: .sha256, code: "91819424"),
        .init(time: 1_234_567_890, algorithm: .sha512, code: "93441116"),
        .init(time: 2_000_000_000, algorithm: .sha1, code: "69279037"),
        .init(time: 2_000_000_000, algorithm: .sha256, code: "90698825"),
        .init(time: 2_000_000_000, algorithm: .sha512, code: "38618901"),
        .init(time: 20_000_000_000, algorithm: .sha1, code: "65353130"),
        .init(time: 20_000_000_000, algorithm: .sha256, code: "77737706"),
        .init(time: 20_000_000_000, algorithm: .sha512, code: "47863826"),
    ]

    static func key(for algorithm: OTPAlgorithm) -> SecretBytes {
        switch algorithm {
        case .sha1: rfcSHA1Key
        case .sha256: rfcSHA256Key
        case .sha512: rfcSHA512Key
        }
    }

    @Test("RFC 6238 TOTP vectors (8 digits, 30 s)", arguments: rfc6238Vectors)
    func rfc6238(vector: TOTPVector) throws {
        let code = try OTPGenerator.totp(
            secret: Self.key(for: vector.algorithm),
            unixTime: vector.time,
            period: 30,
            algorithm: vector.algorithm,
            digits: .eight
        )
        #expect(code == vector.code)
    }

    @Test("Six-digit codes are the low six digits of the eight-digit value")
    func sixDigitTruncation() throws {
        let eight = try OTPGenerator.totp(secret: Self.rfcSHA1Key, unixTime: 59, period: 30, algorithm: .sha1, digits: .eight)
        let six = try OTPGenerator.totp(secret: Self.rfcSHA1Key, unixTime: 59, period: 30, algorithm: .sha1, digits: .six)
        #expect(six == String(eight.suffix(6)))
        #expect(six == "287082") // equals HOTP counter 1
    }

    @Test("Leading zeros are preserved")
    func leadingZeros() {
        // Counter 36 of the RFC key yields a code starting with "00".
        let code = OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 36, algorithm: .sha1, digits: .six)
        #expect(code == "003784")
        #expect(code.count == 6)
        #expect(OTPGenerator.format(7, digits: .eight) == "00000007")
    }

    @Test("Counter is encoded as 8-byte big-endian")
    func bigEndianCounter() throws {
        // TOTP at t=59 with a 30 s step is counter 1, so it must equal HOTP(1).
        let viaTOTP = try OTPGenerator.totp(secret: Self.rfcSHA1Key, unixTime: 59, period: 30, algorithm: .sha1, digits: .six)
        let viaHOTP = OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 1, algorithm: .sha1, digits: .six)
        #expect(viaTOTP == viaHOTP)
        // A counter with high bytes set must differ from its byte-swapped form.
        let high = OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 0x0100_0000_0000_0000, algorithm: .sha1, digits: .six)
        let low = OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 1, algorithm: .sha1, digits: .six)
        #expect(high != low)
        _ = OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: .max, algorithm: .sha512, digits: .eight)
    }

    @Test("Dynamic truncation uses the low nibble of the last byte as offset")
    func dynamicTruncationRFCExample() {
        // RFC 4226 §5.4 worked example.
        let mac: [UInt8] = [0x1f, 0x86, 0x98, 0x69, 0x0e, 0x02, 0xca, 0x16, 0x61, 0x85,
                            0x50, 0xef, 0x7f, 0x19, 0xda, 0x8e, 0x94, 0x5b, 0x55, 0x5a]
        struct FixedMAC: MessageAuthenticationCode {
            var bytes: [UInt8]
            var byteCount: Int { bytes.count }
            var description: String { "fixed" }
            func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
                try bytes.withUnsafeBytes(body)
            }
            static func == (lhs: FixedMAC, rhs: FixedMAC) -> Bool { lhs.bytes == rhs.bytes }
            func hash(into hasher: inout Hasher) { hasher.combine(bytes) }
            func makeIterator() -> Array<UInt8>.Iterator { bytes.makeIterator() }
        }
        let value = OTPGenerator.truncate(FixedMAC(bytes: mac))
        #expect(value == 0x50ef_7f19)
        #expect(value % 1_000_000 == 872_921)
    }

    @Test("Time-step boundaries and non-default periods")
    func stepBoundaries() throws {
        #expect(try OTPGenerator.timeStep(unixTime: 29, period: 30) == 0)
        #expect(try OTPGenerator.timeStep(unixTime: 30, period: 30) == 1)
        #expect(try OTPGenerator.timeStep(unixTime: 59, period: 60) == 0)
        #expect(try OTPGenerator.timeStep(unixTime: 60, period: 60) == 1)
        let before = try OTPGenerator.totp(secret: Self.rfcSHA1Key, unixTime: 89, period: 30, algorithm: .sha1, digits: .six)
        let at = try OTPGenerator.totp(secret: Self.rfcSHA1Key, unixTime: 90, period: 30, algorithm: .sha1, digits: .six)
        #expect(before == OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 2, algorithm: .sha1, digits: .six))
        #expect(at == OTPGenerator.hotp(secret: Self.rfcSHA1Key, counter: 3, algorithm: .sha1, digits: .six))
        #expect(throws: OTPGenerator.GenerationError.invalidPeriod) {
            try OTPGenerator.timeStep(unixTime: 10, period: 0)
        }
        #expect(throws: OTPGenerator.GenerationError.timeBeforeEpoch) {
            try OTPGenerator.timeStep(unixTime: -1, period: 30)
        }
    }

    @Test("HOTP code(at:) uses the stored counter and never advances it")
    func hotpCodeDoesNotAdvance() throws {
        let parameters = OTPParameters.hotp(counter: 4)
        let first = try OTPGenerator.code(secret: Self.rfcSHA1Key, parameters: parameters, at: Date())
        let second = try OTPGenerator.code(secret: Self.rfcSHA1Key, parameters: parameters, at: Date().addingTimeInterval(1_000))
        #expect(first == "338314")
        #expect(first == second)
    }

    @Test("Code formatting groups visually but copies raw digits")
    func formatting() {
        #expect(CodeFormatting.grouped("123456") == "123 456")
        #expect(CodeFormatting.grouped("12345678") == "1234 5678")
        #expect(CodeFormatting.placeholder(digits: .six) == "••• •••")
        #expect(CodeFormatting.spokenDigits("123456") == "1 2 3, 4 5 6")
    }
}
