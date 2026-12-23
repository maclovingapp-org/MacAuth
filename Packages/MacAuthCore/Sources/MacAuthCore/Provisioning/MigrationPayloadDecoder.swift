import Foundation

/// Result of reading one transfer ("otpauth-migration") QR code.
public struct MigrationImport: Sendable {
    public var drafts: [ProvisioningDraft]
    public var batch: MigrationBatchInfo
    /// Entries skipped because they use a type, algorithm, or length MacAuth
    /// does not support (for example MD5). Their details are not retained.
    public var skippedUnsupported: Int
    /// Entries skipped because the same secret and parameters appeared earlier
    /// in the same code.
    public var skippedDuplicate: Int
}

/// Compatibility importer for Google Authenticator's "Transfer accounts" QR codes.
///
/// MacAuth does not own this format. The schema below is the community-documented
/// `MigrationPayload` message used by open-source authenticators for interop,
/// and every fixture in the test suite is generated independently from that
/// schema with the reference protobuf implementation:
///
/// ```proto
/// message MigrationPayload {
///   enum Algorithm { UNSPECIFIED = 0; SHA1 = 1; SHA256 = 2; SHA512 = 3; MD5 = 4; }
///   enum DigitCount { UNSPECIFIED = 0; SIX = 1; EIGHT = 2; }
///   enum OtpType { UNSPECIFIED = 0; HOTP = 1; TOTP = 2; }
///   message OtpParameters {
///     bytes secret = 1; string name = 2; string issuer = 3;
///     Algorithm algorithm = 4; DigitCount digits = 5; OtpType type = 6; int64 counter = 7;
///   }
///   repeated OtpParameters otp_parameters = 1;
///   int32 version = 2; int32 batch_size = 3; int32 batch_index = 4; int32 batch_id = 5;
/// }
/// ```
///
/// Decoding is bounded (input size, entry count, varint length, field lengths),
/// unknown fields are skipped, and anything MacAuth cannot represent exactly is
/// skipped and counted rather than imported with guessed parameters. The format
/// has no period field; every TOTP entry uses the 30-second default.
public enum MigrationPayloadDecoder {
    /// Google Authenticator exports have been stamped version 2 since its 2023
    /// cloud-sync release; the message layout above is unchanged.
    public static let supportedVersions: ClosedRange<Int> = 0...2
    public static let maximumPayloadBytes = 12_288
    public static let maximumEntries = 200
    public static let maximumBatchSize = 1_000

    public static func decode(uri: String) throws(ProvisioningError) -> MigrationImport {
        let prefixLength = "otpauth-migration://".count
        // Structural URI problems are reported as a damaged transfer code.
        guard let components = try? ProvisioningParser.splitURI(uri, schemeLength: prefixLength),
              components.host.lowercased() == "offline", components.path.isEmpty,
              let query = try? ProvisioningParser.parseQuery(components.query) else {
            throw .migrationMalformed
        }
        guard let encoded = query["data"], !encoded.isEmpty else { throw .migrationMalformed }
        guard var data = decodeBase64(encoded) else { throw .migrationMalformed }
        defer { SecretBytes.wipe(&data) }
        guard data.count <= maximumPayloadBytes else { throw .tooLarge }
        return try decode(payload: data)
    }

    public static func decode(payload data: Data) throws(ProvisioningError) -> MigrationImport {
        var bytes = [UInt8](data)
        defer { SecretBytes.wipe(&bytes) }

        var reader = ProtobufReader(bytes[...])
        var entrySlices: [ArraySlice<UInt8>] = []
        var version = 0
        var batchSize = 0
        var batchIndex = 0
        var batchID: Int32 = 0

        do {
            while !reader.isAtEnd {
                let (number, field) = try reader.next()
                switch (number, field) {
                case let (1, .bytes(slice)):
                    entrySlices.append(slice)
                    guard entrySlices.count <= maximumEntries else { throw ProvisioningError.migrationTooManyAccounts }
                case let (2, .varint(value)):
                    version = Int(Int32(truncatingIfNeeded: value))
                case let (3, .varint(value)):
                    batchSize = Int(Int32(truncatingIfNeeded: value))
                case let (4, .varint(value)):
                    batchIndex = Int(Int32(truncatingIfNeeded: value))
                case let (5, .varint(value)):
                    batchID = Int32(truncatingIfNeeded: value)
                case (1...5, _):
                    // A known field with the wrong wire type is corruption, not an extension.
                    throw ProvisioningError.migrationMalformed
                default:
                    continue // Unknown field: skipped by the reader already.
                }
            }
        } catch let error as ProvisioningError {
            throw error
        } catch {
            throw .migrationMalformed
        }

        guard supportedVersions.contains(version) else {
            throw version < 0 ? .migrationMalformed : .migrationUnsupportedVersion(version)
        }
        if batchSize == 0, batchIndex == 0 { batchSize = 1 }
        guard batchSize > 0, batchSize <= maximumBatchSize, batchIndex >= 0, batchIndex < batchSize else {
            throw .migrationInvalidBatch
        }
        guard !entrySlices.isEmpty else { throw .migrationEmpty }

        let batch = MigrationBatchInfo(batchIndex: batchIndex, batchSize: batchSize, batchID: batchID)
        var drafts: [ProvisioningDraft] = []
        var unsupported = 0
        var duplicates = 0

        for slice in entrySlices {
            switch try decodeEntry(slice, batch: batch) {
            case let .draft(draft):
                let isDuplicate = drafts.contains { existing in
                    existing.parameters == draft.parameters && existing.secret.constantTimeEquals(draft.secret)
                }
                if isDuplicate { duplicates += 1 } else { drafts.append(draft) }
            case .unsupported:
                unsupported += 1
            }
        }

        return MigrationImport(
            drafts: drafts,
            batch: batch,
            skippedUnsupported: unsupported,
            skippedDuplicate: duplicates
        )
    }

    private enum EntryResult {
        case draft(ProvisioningDraft)
        case unsupported
    }

    private static func decodeEntry(
        _ slice: ArraySlice<UInt8>,
        batch: MigrationBatchInfo
    ) throws(ProvisioningError) -> EntryResult {
        var reader = ProtobufReader(slice)
        var secretBytes: [UInt8] = []
        defer { SecretBytes.wipe(&secretBytes) }
        var name = ""
        var issuer = ""
        var algorithmValue: UInt64 = 0
        var digitsValue: UInt64 = 0
        var typeValue: UInt64 = 0
        var counter: UInt64 = 0

        do {
            while !reader.isAtEnd {
                let (number, field) = try reader.next()
                switch (number, field) {
                case let (1, .bytes(value)):
                    SecretBytes.wipe(&secretBytes)
                    secretBytes = Array(value)
                case let (2, .bytes(value)):
                    guard let text = String(validating: value, as: UTF8.self) else { return .unsupported }
                    name = text
                case let (3, .bytes(value)):
                    guard let text = String(validating: value, as: UTF8.self) else { return .unsupported }
                    issuer = text
                case let (4, .varint(value)): algorithmValue = value
                case let (5, .varint(value)): digitsValue = value
                case let (6, .varint(value)): typeValue = value
                case let (7, .varint(value)): counter = value
                case (1...7, _):
                    throw ProvisioningError.migrationMalformed
                default:
                    continue
                }
            }
        } catch let error as ProvisioningError {
            throw error
        } catch {
            throw .migrationMalformed
        }

        // UNSPECIFIED algorithm/digits follow the schema's documented defaults
        // (SHA-1, six digits). Anything else unknown is skipped, never guessed.
        let algorithm: OTPAlgorithm
        switch algorithmValue {
        case 0, 1: algorithm = .sha1
        case 2: algorithm = .sha256
        case 3: algorithm = .sha512
        default: return .unsupported // includes MD5
        }
        let digits: OTPDigits
        switch digitsValue {
        case 0, 1: digits = .six
        case 2: digits = .eight
        default: return .unsupported
        }
        let parameters: OTPParameters
        switch typeValue {
        case 1: parameters = .hotp(algorithm: algorithm, digits: digits, counter: counter)
        case 2: parameters = .totp(algorithm: algorithm, digits: digits)
        default: return .unsupported
        }

        guard secretBytes.count >= ProvisioningParser.minimumSecretBytes,
              secretBytes.count <= ProvisioningParser.maximumSecretBytes else {
            return .unsupported
        }

        guard let cleanedIssuer = try? ProvisioningParser.cleanLabelComponent(issuer),
              let cleanedName = try? ProvisioningParser.cleanLabelComponent(name) else {
            return .unsupported
        }

        // Names are often "Issuer:account"; strip a matching issuer prefix.
        var accountName = cleanedName
        var resolvedIssuer = cleanedIssuer
        if let colon = cleanedName.firstIndex(of: ":") {
            let prefix = cleanedName[..<colon].trimmingCharacters(in: .whitespaces)
            let remainder = cleanedName[cleanedName.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if resolvedIssuer.isEmpty {
                resolvedIssuer = prefix
                accountName = remainder
            } else if prefix.compare(resolvedIssuer, options: .caseInsensitive) == .orderedSame {
                accountName = remainder
            }
        }

        var warnings: [ProvisioningWarning] = []
        if resolvedIssuer.isEmpty, accountName.isEmpty { warnings.append(.missingName) }
        if secretBytes.count < ProvisioningParser.recommendedSecretBytes {
            warnings.append(.shortSecret(bits: secretBytes.count * 8))
        }

        return .draft(ProvisioningDraft(
            issuer: resolvedIssuer,
            accountName: accountName,
            secret: SecretBytes(consuming: &secretBytes),
            parameters: parameters,
            warnings: warnings,
            source: .migration(batch)
        ))
    }

    /// Accepts standard and URL-safe Base64, with or without padding. A literal
    /// space is treated as "+", because some QR readers decode "+" to a space.
    static func decodeBase64(_ text: String) -> Data? {
        var normalized = String(text.map { character -> Character in
            switch character {
            case " ": "+"
            case "-": "+"
            case "_": "/"
            default: character
            }
        })
        let remainder = normalized.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { normalized += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: normalized)
    }
}
