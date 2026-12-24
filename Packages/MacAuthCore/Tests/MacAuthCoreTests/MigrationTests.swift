import Foundation
import Testing
@testable import MacAuthCore

/// Fixtures are produced by `Fixtures/generate_migration_fixtures.py` using
/// Google's reference protobuf runtime, independently of MacAuth's decoder.
@Suite("Transfer (otpauth-migration) import")
struct MigrationTests {
    static let fixtures: [String: String] = {
        guard let url = Bundle.module.url(forResource: "migration_fixtures", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return object
    }()

    func fixture(_ name: String) throws -> String {
        try #require(Self.fixtures[name], "missing fixture \(name)")
    }

    func migration(_ name: String) throws -> MigrationImport {
        guard case let .migration(result) = try ProvisioningParser.parse(try fixture(name)) else {
            Issue.record("expected migration")
            throw ProvisioningError.migrationMalformed
        }
        return result
    }

    @Test("Single TOTP entry")
    func single() throws {
        let result = try migration("single_totp")
        #expect(result.drafts.count == 1)
        let draft = try #require(result.drafts.first)
        #expect(draft.issuer == "Example")
        #expect(draft.accountName == "alice@example.com")
        #expect(draft.parameters == .totp())
        #expect(result.batch == MigrationBatchInfo(batchIndex: 0, batchSize: 1, batchID: 42))
        // The imported secret must produce the RFC codes.
        #expect(try OTPGenerator.code(secret: draft.secret, parameters: .totp(digits: .eight), at: Date(timeIntervalSince1970: 59)) == "94287082")
    }

    @Test("Mixed batch: ordering, duplicates, unsupported entries")
    func mixed() throws {
        let result = try migration("multi_mixed")
        #expect(result.drafts.count == 2)
        #expect(result.skippedDuplicate == 1)
        #expect(result.skippedUnsupported == 2) // MD5 + unspecified type
        #expect(result.drafts[0].issuer == "Sample Bank")
        #expect(result.drafts[0].parameters == .totp(algorithm: .sha256, digits: .eight))
        #expect(result.drafts[1].issuer == "Widgets")
        #expect(result.drafts[1].accountName == "bob") // "Widgets:" prefix stripped
        #expect(result.drafts[1].parameters == .hotp(counter: 5))
    }

    @Test("Multi-batch position and negative batch IDs")
    func batch() throws {
        let result = try migration("batch_2_of_3")
        #expect(result.batch.batchIndex == 1)
        #expect(result.batch.batchSize == 3)
        #expect(result.batch.displayPosition == 2)
        #expect(!result.batch.isFinal)
        #expect(result.batch.batchID == -12345)
        #expect(result.drafts.first?.accountName == "dave")
    }

    @Test("Unknown fields are skipped")
    func unknownField() throws {
        #expect(try migration("unknown_field").drafts.count == 1)
    }

    @Test("Version 2 codes from current Google Authenticator are imported")
    func currentVersion() throws {
        let result = try migration("current_version")
        #expect(result.drafts.count == 1)
        #expect(result.drafts.first?.issuer == "Example")
        #expect(result.drafts.first?.accountName == "current")
    }

    @Test("Future version, invalid batch, empty, and truncated payloads are rejected")
    func rejections() throws {
        #expect(throws: ProvisioningError.migrationUnsupportedVersion(3)) { try ProvisioningParser.parse(try fixture("future_version")) }
        #expect(throws: ProvisioningError.migrationInvalidBatch) { try ProvisioningParser.parse(try fixture("invalid_batch")) }
        #expect(throws: ProvisioningError.migrationEmpty) { try ProvisioningParser.parse(try fixture("empty")) }
        #expect(throws: ProvisioningError.migrationMalformed) { try ProvisioningParser.parse(try fixture("truncated")) }
    }

    @Test("Truncation at every byte never crashes and never yields partial success silently")
    func everyTruncation() throws {
        let uri = try fixture("multi_mixed")
        let encoded = try #require(uri.split(separator: "=", maxSplits: 1).last.flatMap { String($0).removingPercentEncoding })
        let full = try #require(Data(base64Encoded: encoded))
        for length in 0..<full.count {
            let prefix = full.prefix(length)
            do {
                let result = try MigrationPayloadDecoder.decode(payload: prefix)
                // A prefix that ends exactly on a field boundary is valid protobuf;
                // it must then contain fewer accounts than the full payload.
                #expect(result.drafts.count <= 2)
            } catch {
                #expect(error == .migrationMalformed || error == .migrationEmpty)
            }
        }
    }

    @Test("Malformed protobuf and bad URIs")
    func malformed() {
        let cases: [Data] = [
            Data([0x0A, 0xFF]),                          // length beyond buffer
            Data([0x0B]),                                // group wire type
            Data([0x08] + [UInt8](repeating: 0xFF, count: 11)), // over-long varint
            Data([0x00, 0x00]),                          // field number 0
            Data([0x12, 0x01, 0x00]),                    // version with wrong wire type
        ]
        for data in cases {
            #expect(throws: ProvisioningError.self) { try MigrationPayloadDecoder.decode(payload: data) }
        }
        #expect(throws: ProvisioningError.migrationMalformed) {
            try ProvisioningParser.parse("otpauth-migration://offline?data=")
        }
        #expect(throws: ProvisioningError.migrationMalformed) {
            try ProvisioningParser.parse("otpauth-migration://online?data=CjgK")
        }
        #expect(throws: ProvisioningError.migrationMalformed) {
            try ProvisioningParser.parse("otpauth-migration://offline?data=%%%")
        }
        #expect(throws: ProvisioningError.migrationMalformed) {
            try ProvisioningParser.parse("otpauth-migration://offline?data=AAAA&data=BBBB")
        }
    }

    @Test("Random and mutated transfer codes and setup links never crash the parsers")
    func fuzz() throws {
        var generator = SystemRandomNumberGenerator()
        for round in 0..<20_000 {
            var bytes = (0..<Int.random(in: 0...200, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if round % 2 == 0 {
                // A valid entry (field 1: secret, name, type) with random damage.
                bytes = [0x0A, 0x14, 0x0A, 0x0A] + Array(repeating: 0x41, count: 10) + [0x12, 0x02, 0x61, 0x3A, 0x30, 0x02]
                for _ in 0..<Int.random(in: 0...4, using: &generator) {
                    bytes[Int.random(in: 0..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator)
                }
            }
            _ = try? MigrationPayloadDecoder.decode(payload: Data(bytes))
            _ = try? ProvisioningParser.parse("otpauth-migration://offline?data=" + Data(bytes).base64EncodedString())
            _ = try? ProvisioningParser.parse("otpauth://totp/" + String(decoding: bytes, as: UTF8.self))
        }
    }

    @Test("Too many entries are rejected")
    func tooMany() {
        var payload = Data()
        let entry: [UInt8] = [0x0A, 0x02, 0x30, 0x02] // otp_parameters { type: TOTP }
        for _ in 0...MigrationPayloadDecoder.maximumEntries { payload.append(contentsOf: entry) }
        #expect(throws: ProvisioningError.migrationTooManyAccounts) { try MigrationPayloadDecoder.decode(payload: payload) }
    }

    @Test("Base64 variants: URL-safe, unpadded, and '+' decoded to space")
    func base64Variants() throws {
        let standard = "ab+/cd=="
        #expect(MigrationPayloadDecoder.decodeBase64(standard) == Data(base64Encoded: standard))
        #expect(MigrationPayloadDecoder.decodeBase64("ab-_cd") == Data(base64Encoded: standard))
        #expect(MigrationPayloadDecoder.decodeBase64("ab /cd") == Data(base64Encoded: standard))
        #expect(MigrationPayloadDecoder.decodeBase64("abcde") == nil)
    }
}

@Suite("QR payload interpretation")
struct QRInterpretationTests {
    @Test("Mixed payloads are classified and de-duplicated")
    func classify() throws {
        let valid = "otpauth://totp/A:me?secret=\(ProvisioningParserTests.secret)"
        let payloads = [
            "https://example.com/menu", valid, valid,
            "otpauth://totp/B:you?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=B",
            "otpauth://totp/bad?secret=1111",
            MigrationTests.fixtures["single_totp"] ?? "",
        ]
        let result = QRPayloadInterpreter.interpret(payloads)
        #expect(result.unrelatedCount == 1)
        #expect(result.drafts.count == 1) // B has the same secret+params as A → duplicate
        #expect(result.invalidCount == 1)
        #expect(result.migrations.count == 1)
        #expect(result.candidateCount == 2)
        #expect(result.firstError == .invalidSecret(.invalidCharacter))
    }

    @Test("Only unrelated QR codes")
    func onlyUnrelated() {
        let result = QRPayloadInterpreter.interpret(["hello", "WIFI:S:x;;"])
        #expect(result.isEmpty)
        #expect(result.unrelatedCount == 2)
    }
}
