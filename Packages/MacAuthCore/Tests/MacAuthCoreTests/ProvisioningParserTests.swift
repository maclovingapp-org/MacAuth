import Foundation
import Testing
@testable import MacAuthCore

@Suite("otpauth:// parsing")
struct ProvisioningParserTests {
    static let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" // RFC sample key "1234…890"

    func single(_ uri: String) throws -> ProvisioningDraft {
        guard case let .single(draft) = try ProvisioningParser.parse(uri) else {
            Issue.record("expected single account")
            throw ProvisioningError.malformedURI
        }
        return draft
    }

    @Test("Canonical TOTP URI with issuer prefix and parameter")
    func canonical() throws {
        let draft = try single("otpauth://totp/Example:alice@example.com?secret=\(Self.secret)&issuer=Example&algorithm=SHA256&digits=8&period=60")
        #expect(draft.issuer == "Example")
        #expect(draft.accountName == "alice@example.com")
        #expect(draft.parameters == .totp(algorithm: .sha256, digits: .eight, period: 60))
        #expect(draft.warnings.isEmpty)
        #expect(draft.secret.withUnsafeBytes { Array($0) } == Array("12345678901234567890".utf8))
    }

    @Test("Defaults: SHA-1, 6 digits, 30 seconds")
    func defaults() throws {
        let draft = try single("otpauth://totp/alice?secret=\(Self.secret)")
        #expect(draft.issuer.isEmpty)
        #expect(draft.accountName == "alice")
        #expect(draft.parameters == .totp())
    }

    @Test("Percent-encoded label, spaces, and encoded colon")
    func percentEncoding() throws {
        let draft = try single("otpauth://totp/ACME%20Co%3Ajohn.doe%40email.com?secret=\(Self.secret)&issuer=ACME%20Co")
        #expect(draft.issuer == "ACME Co")
        #expect(draft.accountName == "john.doe@email.com")
        // "+" is not a space in URI paths or these parameters.
        let plus = try single("otpauth://totp/a+b?secret=\(Self.secret)&issuer=Plus+Co")
        #expect(plus.accountName == "a+b")
        #expect(plus.issuer == "Plus+Co")
    }

    @Test("Scheme, type, and parameter names are case-insensitive")
    func caseInsensitivity() throws {
        let draft = try single("OTPAUTH://TOTP/x?SECRET=\(Self.secret.lowercased())&Algorithm=sha512")
        #expect(draft.parameters.algorithm == .sha512)
    }

    @Test("Issuer mismatch is a warning and the parameter wins")
    func issuerMismatch() throws {
        let draft = try single("otpauth://totp/Old:bob?secret=\(Self.secret)&issuer=New")
        #expect(draft.issuer == "New")
        #expect(draft.warnings == [.issuerMismatch(labelIssuer: "Old", parameterIssuer: "New")])
        let sameIgnoringCase = try single("otpauth://totp/new:bob?secret=\(Self.secret)&issuer=New")
        #expect(sameIgnoringCase.warnings.isEmpty)
    }

    @Test("HOTP requires a valid counter")
    func hotpCounter() throws {
        let draft = try single("otpauth://hotp/Example:bob?secret=\(Self.secret)&counter=42")
        #expect(draft.parameters == .hotp(counter: 42))
        #expect(throws: ProvisioningError.missingCounter) {
            try ProvisioningParser.parse("otpauth://hotp/bob?secret=\(Self.secret)")
        }
        for bad in ["-1", "abc", "1.5", "+3", " 3", "18446744073709551616", ""] {
            let encoded = bad.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? bad
            #expect(throws: ProvisioningError.invalidCounter, "\(bad)") {
                try ProvisioningParser.parse("otpauth://hotp/bob?secret=\(Self.secret)&counter=\(encoded)")
            }
        }
        let maxCounter = try single("otpauth://hotp/bob?secret=\(Self.secret)&counter=18446744073709551615")
        #expect(maxCounter.parameters.counter == .max)
    }

    @Test("TOTP ignores a stray counter with a warning")
    func strayCounter() throws {
        let draft = try single("otpauth://totp/bob?secret=\(Self.secret)&counter=3")
        #expect(draft.warnings.contains(.ignoredCounter))
    }

    @Test("Invalid digits, algorithm, and period are rejected")
    func invalidParameters() {
        for digits in ["5", "7", "9", "10", "six", "-6", "06x"] {
            #expect(throws: ProvisioningError.invalidDigits) {
                try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&digits=\(digits)")
            }
        }
        for algorithm in ["MD5", "SHA3", "sha-1", ""] {
            #expect(throws: ProvisioningError.invalidAlgorithm) {
                try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&algorithm=\(algorithm)")
            }
        }
        for period in ["0", "14", "301", "86400", "30s", "-30"] {
            #expect(throws: ProvisioningError.invalidPeriod) {
                try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&period=\(period)")
            }
        }
    }

    @Test("Duplicate parameters are rejected rather than guessed")
    func duplicates() {
        #expect(throws: ProvisioningError.duplicateParameter("secret")) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&secret=JBSWY3DPEHPK3PXP")
        }
        #expect(throws: ProvisioningError.duplicateParameter("issuer")) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&issuer=A&ISSUER=B")
        }
    }

    @Test("Missing, malformed, short, and long secrets")
    func secrets() {
        #expect(throws: ProvisioningError.missingSecret) { try ProvisioningParser.parse("otpauth://totp/a?issuer=X") }
        #expect(throws: ProvisioningError.missingSecret) { try ProvisioningParser.parse("otpauth://totp/a?secret=") }
        #expect(throws: ProvisioningError.invalidSecret(.invalidCharacter)) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=GEZDGNB1")
        }
        #expect(throws: ProvisioningError.secretTooShort) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=MZXW6YTB") // 5 bytes
        }
        let long = Base32.encode(bytes: [UInt8](repeating: 7, count: 200))
        #expect(throws: ProvisioningError.secretTooLong) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=\(long)")
        }
    }

    @Test("Short-but-allowed secret produces a warning")
    func shortSecretWarning() throws {
        let tenBytes = Base32.encode(bytes: [UInt8](repeating: 1, count: 10))
        let draft = try single("otpauth://totp/a?secret=\(tenBytes)")
        #expect(draft.warnings.contains(.shortSecret(bits: 80)))
    }

    @Test("Unsupported schemes, types, and structure")
    func unsupported() {
        #expect(throws: ProvisioningError.unsupportedScheme) { try ProvisioningParser.parse("https://example.com") }
        #expect(throws: ProvisioningError.unsupportedScheme) { try ProvisioningParser.parse("hello") }
        #expect(throws: ProvisioningError.empty) { try ProvisioningParser.parse("   ") }
        #expect(throws: ProvisioningError.unsupportedType) {
            try ProvisioningParser.parse("otpauth://motp/a?secret=\(Self.secret)")
        }
        #expect(throws: ProvisioningError.malformedURI) {
            try ProvisioningParser.parse("otpauth://totp/a b?secret=\(Self.secret)")
        }
        #expect(throws: ProvisioningError.invalidLabel) {
            try ProvisioningParser.parse("otpauth://totp/%E0%A4%A?secret=\(Self.secret)")
        }
        #expect(throws: ProvisioningError.invalidLabel) {
            try ProvisioningParser.parse("otpauth://totp/a%0Ab?secret=\(Self.secret)")
        }
    }

    @Test("Maliciously large input is rejected before parsing")
    func largeInput() {
        let padding = String(repeating: "A", count: ProvisioningParser.maximumMigrationURILength)
        #expect(throws: ProvisioningError.tooLarge) {
            try ProvisioningParser.parse("otpauth://totp/a?secret=\(Self.secret)&x=\(padding)")
        }
        let label = String(repeating: "x", count: ProvisioningParser.maximumLabelComponentLength + 1)
        #expect(throws: ProvisioningError.invalidLabel) {
            try ProvisioningParser.parse("otpauth://totp/\(label)?secret=\(Self.secret)")
        }
    }

    @Test("Errors and drafts never echo the secret")
    func noSecretEcho() throws {
        let secretText = "JBSWY3DPEHPK3PXPJBSWY3DP"
        let draft = try single("otpauth://totp/Svc:me?secret=\(secretText)")
        #expect(!"\(draft)".contains(secretText))
        #expect(!String(reflecting: draft).contains(secretText))
        let errors: [ProvisioningError] = [
            .invalidSecret(.invalidCharacter), .invalidSecret(.invalidLength), .duplicateParameter("secret"),
            .secretTooShort, .malformedURI, .migrationMalformed,
        ]
        for error in errors {
            #expect(!error.message.contains(secretText))
            #expect(!error.title.isEmpty)
        }
    }
}

@Suite("Manual setup key entry")
struct ManualEntryTests {
    @Test("Valid entry produces a draft with a live-previewable code")
    func valid() throws {
        var entry = ManualEntry()
        entry.issuer = "Example"
        entry.accountName = "me"
        entry.secretText = "gezd gnbv gy3t qojq gezd gnbv gy3t qojq"
        let validation = entry.validate()
        #expect(validation.isValid)
        let draft = try #require(validation.draft)
        let code = try OTPGenerator.code(secret: draft.secret, parameters: draft.parameters, at: Date(timeIntervalSince1970: 59))
        #expect(code == "287082")
    }

    @Test("Field errors are reported per field")
    func errors() {
        var entry = ManualEntry()
        entry.secretText = "not base32!"
        entry.periodText = "5"
        let validation = entry.validate()
        #expect(validation.errors[.name] != nil)
        #expect(validation.errors[.secret] != nil)
        #expect(validation.errors[.period] != nil)
        #expect(validation.draft == nil)
        #expect(!(validation.errors[.secret] ?? "").contains("not base32"))

        entry = ManualEntry()
        entry.issuer = "X"
        entry.secretText = ProvisioningParserTests.secret
        entry.type = .hotp
        entry.counterText = "-2"
        #expect(entry.validate().errors[.counter] != nil)
        #expect(!"\(entry)".contains(ProvisioningParserTests.secret))
    }
}
