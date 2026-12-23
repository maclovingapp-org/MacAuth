import Foundation
import Testing
@testable import MacAuthCore

@Suite("Base32")
struct Base32Tests {
    func decoded(_ text: String) throws -> [UInt8] {
        try Base32.decode(text).withUnsafeBytes { Array($0) }
    }

    @Test("RFC 4648 §10 vectors")
    func rfc4648Vectors() throws {
        let vectors: [(String, String)] = [
            ("f", "MY======"), ("fo", "MZXQ===="), ("foo", "MZXW6==="),
            ("foob", "MZXW6YQ="), ("fooba", "MZXW6YTB"), ("foobar", "MZXW6YTBOI======"),
        ]
        for (plain, encoded) in vectors {
            #expect(try decoded(encoded) == Array(plain.utf8))
            #expect(Base32.encode(bytes: Array(plain.utf8)) == encoded.replacingOccurrences(of: "=", with: ""))
        }
    }

    @Test("Case, whitespace, and optional padding are normalised")
    func normalisation() throws {
        let expected = Array("12345678901234567890".utf8)
        #expect(try decoded("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ") == expected)
        #expect(try decoded("gezdgnbvgy3tqojqgezdgnbvgy3tqojq") == expected)
        #expect(try decoded("gezd gnbv gy3t qojq\ngezd gnbv\tgy3t qojq") == expected)
        #expect(try decoded("MZXW6===") == Array("foo".utf8))
        #expect(try decoded("MZXW6") == Array("foo".utf8))
    }

    @Test("Invalid alphabet is rejected, not skipped")
    func invalidAlphabet() {
        for bad in ["GEZDGNB1", "GEZDGNB0", "GEZD-GNBV", "GEZDGNB8", "ÄEZDGNBV", "GEZ%GNBV"] {
            #expect(throws: Base32.DecodingError.invalidCharacter, "\(bad)") { try Base32.decode(bad) }
        }
    }

    @Test("Impossible lengths and misplaced padding are rejected")
    func lengthAndPadding() {
        #expect(throws: Base32.DecodingError.invalidLength) { try Base32.decode("A") }
        #expect(throws: Base32.DecodingError.invalidLength) { try Base32.decode("ABC") }
        #expect(throws: Base32.DecodingError.invalidLength) { try Base32.decode("ABCDEF") }
        #expect(throws: Base32.DecodingError.invalidPadding) { try Base32.decode("MY=A====") }
        #expect(throws: Base32.DecodingError.invalidPadding) { try Base32.decode("MZXW6=") }
    }

    @Test("Empty and oversized input")
    func bounds() {
        #expect(throws: Base32.DecodingError.empty) { try Base32.decode("") }
        #expect(throws: Base32.DecodingError.empty) { try Base32.decode("   \n ") }
        #expect(throws: Base32.DecodingError.empty) { try Base32.decode("========") }
        let huge = String(repeating: "A", count: Base32.maximumInputLength + 1)
        #expect(throws: Base32.DecodingError.tooLong) { try Base32.decode(huge) }
    }

    @Test("Round trip, including grouped output")
    func roundTrip() throws {
        let secret = SecretBytes.random(count: 20)
        let encoded = Base32.encode(secret)
        #expect(encoded.count == 32)
        #expect(try Base32.decode(encoded).constantTimeEquals(secret))
        let grouped = Base32.encode(secret, grouped: true)
        #expect(grouped.split(separator: " ").count == 8)
        #expect(try Base32.decode(grouped).constantTimeEquals(secret))
    }
}

@Suite("SecretBytes")
struct SecretBytesTests {
    @Test("Never reveals contents through descriptions or reflection")
    func redaction() {
        let sentinel = SecretBytes(copying: Array("SENTINEL-SECRET-XYZ".utf8))
        let rendered = [
            "\(sentinel)", String(describing: sentinel), String(reflecting: sentinel),
            { var out = ""; dump(sentinel, to: &out); return out }(),
        ]
        for text in rendered {
            #expect(!text.contains("SENTINEL"))
            #expect(!text.contains("53454e54")) // hex of "SENT"
        }
    }

    @Test("Consuming initialisers wipe the caller's buffer")
    func consumingWipes() {
        var bytes: [UInt8] = [1, 2, 3, 4]
        let secret = SecretBytes(consuming: &bytes)
        #expect(bytes.isEmpty)
        #expect(secret.count == 4)
        var data = Data([9, 9, 9])
        _ = SecretBytes(consuming: &data)
        #expect(data.isEmpty)
    }

    @Test("Constant-time equality")
    func equality() {
        let a = SecretBytes(copying: [1, 2, 3])
        #expect(a.constantTimeEquals(SecretBytes(copying: [1, 2, 3])))
        #expect(!a.constantTimeEquals(SecretBytes(copying: [1, 2, 4])))
        #expect(!a.constantTimeEquals(SecretBytes(copying: [1, 2])))
    }
}
