import Foundation
import Testing
@testable import MacAuthCore

@Suite("Encrypted backup")
struct BackupArchiveTests {
    static let password = SecretBytes(copying: Array("correct horse battery".utf8))
    static let iterations = PasswordKDF.minimumIterations // keep tests fast; creation floor is enforced in the app

    static func entries() -> [BackupEntry] {
        [
            BackupEntry(
                draft: ProvisioningDraft(
                    issuer: "Example", accountName: "alice",
                    secret: SecretBytes(copying: Array("12345678901234567890".utf8)),
                    parameters: .totp(), source: .manualEntry
                ),
                groupName: "Work", isFavorite: true, note: "primary"
            ),
            BackupEntry(
                draft: ProvisioningDraft(
                    issuer: "Counter", accountName: "bob",
                    secret: SecretBytes(copying: [UInt8](repeating: 0x42, count: 20)),
                    parameters: .hotp(algorithm: .sha256, digits: .eight, counter: 9), source: .manualEntry
                )
            ),
        ]
    }

    static func sealed() throws -> Data {
        try BackupArchive.seal(entries(), password: password, iterations: iterations, creatorVersion: "1.0.0 (1)")
    }

    @Test("PBKDF2-HMAC-SHA256 matches RFC 7914 §11 vectors")
    func pbkdf2Vectors() throws {
        let one = try PasswordKDF.deriveKey(
            password: SecretBytes(copying: Array("passwd".utf8)), salt: Array("salt".utf8), iterations: 1, byteCount: 64
        )
        #expect(one.withUnsafeBytes { Data($0) }.hex ==
            "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783")
        let many = try PasswordKDF.deriveKey(
            password: SecretBytes(copying: Array("Password".utf8)), salt: Array("NaCl".utf8), iterations: 80_000, byteCount: 64
        )
        #expect(many.withUnsafeBytes { Data($0) }.hex ==
            "4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56a1d425a1225833549adb841b51c9b3176a272bdebba1d078478f62b397f33c8d")
    }

    @Test("Round trip preserves every field")
    func roundTrip() throws {
        let data = try Self.sealed()
        let contents = try BackupArchive.open(data, password: Self.password)
        #expect(contents.creatorVersion == "1.0.0 (1)")
        #expect(contents.entries.count == 2)
        let first = contents.entries[0]
        #expect(first.draft.issuer == "Example")
        #expect(first.draft.accountName == "alice")
        #expect(first.groupName == "Work")
        #expect(first.isFavorite)
        #expect(first.note == "primary")
        #expect(first.draft.secret.withUnsafeBytes { Array($0) } == Array("12345678901234567890".utf8))
        #expect(contents.entries[1].draft.parameters == .hotp(algorithm: .sha256, digits: .eight, counter: 9))
    }

    @Test("Ciphertext does not contain plaintext names or secrets")
    func noPlaintext() throws {
        let data = try Self.sealed()
        for needle in ["Example", "alice", "12345678901234567890", "GEZDGNBV", "Work", "primary"] {
            #expect(data.range(of: Data(needle.utf8)) == nil, "\(needle)")
        }
        // Base64 of the secret must not appear either.
        #expect(data.range(of: Data("MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=".utf8)) == nil)
    }

    @Test("Each backup uses a fresh salt and nonce")
    func freshRandomness() throws {
        let a = try Self.sealed()
        let b = try Self.sealed()
        #expect(a != b)
        #expect(a.prefix(15) == b.prefix(15)) // magic, version, kdf, iterations match
        #expect(a[16..<48] != b[16..<48])      // salt differs
    }

    @Test("Wrong password fails without revealing which part was wrong")
    func wrongPassword() throws {
        let data = try Self.sealed()
        #expect(throws: BackupArchive.ArchiveError.wrongPasswordOrDamaged) {
            try BackupArchive.open(data, password: SecretBytes(copying: Array("incorrect horse".utf8)))
        }
    }

    @Test("Any tampered byte is detected")
    func tamper() throws {
        let data = try Self.sealed()
        // Header fields covered by AAD, salt, nonce, ciphertext, and tag.
        for index in [10 + 0, 20, 50, 60, data.count / 2, data.count - 1] {
            var modified = data
            modified[index] ^= 0x01
            #expect(throws: BackupArchive.ArchiveError.self, "byte \(index)") {
                try BackupArchive.open(modified, password: Self.password)
            }
        }
        // Iteration downgrade is caught by AAD (still in range, but different).
        var downgraded = data
        downgraded[13] ^= 0x01
        #expect(throws: BackupArchive.ArchiveError.wrongPasswordOrDamaged) {
            try BackupArchive.open(downgraded, password: Self.password)
        }
    }

    @Test("The slowest header a file may ask for finishes in seconds, and more is refused at once")
    func costlyHeaders() throws {
        var file = [UInt8](try Self.sealed())
        file.replaceSubrange(11..<15, with: [0xFF, 0xFF, 0xFF, 0xFF])
        let password = SecretBytes(copying: Array("any password".utf8))
        let clock = ContinuousClock()
        #expect(clock.measure {
            #expect(throws: BackupArchive.ArchiveError.invalidHeader) { try BackupArchive.open(Data(file), password: password) }
        } < .seconds(1))
        withUnsafeBytes(of: PasswordKDF.maximumIterations.bigEndian) { file.replaceSubrange(11..<15, with: $0) }
        let elapsed = clock.measure {
            #expect(throws: BackupArchive.ArchiveError.wrongPasswordOrDamaged) { try BackupArchive.open(Data(file), password: password) }
        }
        print("maximum-cost header:", elapsed)
        #expect(elapsed < .seconds(30))
    }

    @Test("Truncated files are rejected at every length")
    func truncation() throws {
        let data = try Self.sealed()
        for length in stride(from: 0, to: data.count, by: 7) {
            #expect(throws: BackupArchive.ArchiveError.self, "length \(length)") {
                try BackupArchive.open(data.prefix(length), password: Self.password)
            }
        }
        #expect(throws: BackupArchive.ArchiveError.notABackup) {
            try BackupArchive.open(Data("hello world, not a backup".utf8), password: Self.password)
        }
        #expect(throws: BackupArchive.ArchiveError.truncated) {
            try BackupArchive.open(Data("MACAUTHB".utf8), password: Self.password)
        }
    }

    @Test("Future versions and unknown KDFs are rejected before decryption")
    func futureVersion() throws {
        var data = try Self.sealed()
        data[8] = 0x00
        data[9] = 0x02
        #expect(throws: BackupArchive.ArchiveError.unsupportedVersion(2)) {
            try BackupArchive.open(data, password: Self.password)
        }
        var kdf = try Self.sealed()
        kdf[10] = 9
        #expect(throws: BackupArchive.ArchiveError.unsupportedKeyDerivation) {
            try BackupArchive.open(kdf, password: Self.password)
        }
        var iterations = try Self.sealed()
        iterations[11] = 0xFF // absurd iteration count
        #expect(throws: BackupArchive.ArchiveError.invalidHeader) {
            try BackupArchive.open(iterations, password: Self.password)
        }
    }

    @Test("Short passwords are refused when creating a backup")
    func shortPassword() {
        #expect(throws: BackupArchive.ArchiveError.passwordTooShort) {
            try BackupArchive.seal(Self.entries(), password: SecretBytes(copying: Array("short".utf8)),
                                   iterations: Self.iterations, creatorVersion: "x")
        }
    }

    @Test("Calibration never goes below the creation floor")
    func calibration() {
        let iterations = PasswordKDF.calibratedIterations(targetSeconds: 0.01)
        #expect(iterations >= PasswordKDF.minimumCreationIterations)
        #expect(iterations <= PasswordKDF.maximumIterations)
    }

    @Test("Decrypted-but-invalid contents are rejected as a whole")
    func invalidContents() {
        #expect(throws: BackupArchive.ArchiveError.invalidContents) {
            try BackupArchive.decodePayload(Data(#"{"format":1}"#.utf8))
        }
        let badDigits = #"{"format":1,"createdAt":"2026-01-01T00:00:00Z","creatorVersion":"x","accounts":[{"issuer":"a","accountName":"b","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","type":"totp","algorithm":"SHA1","digits":7,"period":30,"counter":0,"isFavorite":false,"note":""}]}"#
        #expect(throws: BackupArchive.ArchiveError.invalidContents) {
            try BackupArchive.decodePayload(Data(badDigits.utf8))
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
