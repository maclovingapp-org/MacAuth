import Foundation

/// One account inside an encrypted backup.
public struct BackupEntry: Sendable {
    public var draft: ProvisioningDraft
    public var groupName: String?
    public var isFavorite: Bool
    public var note: String

    public init(draft: ProvisioningDraft, groupName: String? = nil, isFavorite: Bool = false, note: String = "") {
        self.draft = draft
        self.groupName = groupName
        self.isFavorite = isFavorite
        self.note = note
    }
}

public struct BackupContents: Sendable {
    public var entries: [BackupEntry]
    public var createdAt: Date
    public var creatorVersion: String
}

/// MacAuth's versioned, password-encrypted backup container (`.macauthbackup`).
///
/// Layout (all integers big-endian), documented in Docs/Security.md:
///
/// | Field       | Size     | Notes                                   |
/// |-------------|----------|-----------------------------------------|
/// | magic       | 8        | ASCII `MACAUTHB`                        |
/// | version     | 2        | container version, currently 1          |
/// | kdf         | 1        | 1 = PBKDF2-HMAC-SHA256                  |
/// | iterations  | 4        | 100 000 … 20 000 000 accepted on read   |
/// | saltLength  | 1        | 16 … 64                                 |
/// | salt        | variable | CSPRNG                                   |
/// | nonce       | 12       | CSPRNG, unique per file                 |
/// | sealed      | rest     | AES-256-GCM ciphertext ‖ 16-byte tag    |
///
/// The entire header is authenticated as additional data, so any change to
/// version, KDF parameters, salt, or nonce makes decryption fail. There is no
/// password hint and the password is never stored.
public enum BackupArchive {
    public static let magic: [UInt8] = Array("MACAUTHB".utf8)
    public static let currentVersion: UInt16 = 1
    public static let kdfPBKDF2SHA256: UInt8 = 1
    public static let saltLength = 32
    public static let maximumFileBytes = 32 * 1_024 * 1_024
    public static let fileExtension = "macauthbackup"
    public static let minimumPasswordLength = 10

    public enum ArchiveError: Error, Sendable, Equatable {
        case notABackup
        case unsupportedVersion(UInt16)
        case unsupportedKeyDerivation
        case invalidHeader
        case truncated
        case tooLarge
        /// AES-GCM authentication failed. Indistinguishable by design: either
        /// the password is wrong or the file was modified or damaged.
        case wrongPasswordOrDamaged
        case invalidContents
        case passwordTooShort
        case encryptionFailed

        public var message: String {
            switch self {
            case .notABackup: "This file isn’t a MacAuth backup."
            case let .unsupportedVersion(version): "This backup was made by a newer version of MacAuth (format \(version)). Update MacAuth, then try again."
            case .unsupportedKeyDerivation: "This backup uses an encryption setting MacAuth doesn’t support."
            case .invalidHeader: "The backup’s encryption settings are out of range, so MacAuth didn’t try to open it."
            case .truncated: "The backup file is incomplete. It may not have finished copying."
            case .tooLarge: "The file is much larger than any MacAuth backup."
            case .wrongPasswordOrDamaged: "The password is incorrect, or the backup file has been changed or damaged."
            case .invalidContents: "The backup decrypted, but its contents aren’t valid. No accounts were imported."
            case .passwordTooShort: "Use a backup password of at least \(BackupArchive.minimumPasswordLength) characters."
            case .encryptionFailed: "MacAuth couldn’t encrypt the backup. No file was written."
            }
        }
    }

    // MARK: Seal

    public static func seal(
        _ entries: [BackupEntry],
        password: SecretBytes,
        iterations: UInt32,
        creatorVersion: String,
        now: Date = Date()
    ) throws(ArchiveError) -> Data {
        guard password.count >= minimumPasswordLength else { throw .passwordTooShort }
        guard iterations >= PasswordKDF.minimumIterations, iterations <= PasswordKDF.maximumIterations else {
            throw .invalidHeader
        }

        var plaintext = try encodePayload(entries, creatorVersion: creatorVersion, now: now)
        defer { SecretBytes.wipe(&plaintext) }

        var salt = [UInt8](repeating: 0, count: saltLength)
        var generator = SystemRandomNumberGenerator()
        for index in salt.indices { salt[index] = generator.next() }
        let nonce = AES.GCM.Nonce()

        var header = Data(magic)
        header.appendBigEndian(currentVersion)
        header.append(kdfPBKDF2SHA256)
        header.appendBigEndian(iterations)
        header.append(UInt8(salt.count))
        header.append(contentsOf: salt)
        header.append(contentsOf: nonce)

        let key: SymmetricKey
        do {
            key = try PasswordKDF.deriveKey(password: password, salt: salt, iterations: iterations)
        } catch {
            throw .encryptionFailed
        }

        do {
            let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: header)
            var output = header
            output.append(sealed.ciphertext)
            output.append(sealed.tag)
            return output
        } catch {
            throw .encryptionFailed
        }
    }

    // MARK: Open

    public static func open(_ input: Data, password: SecretBytes) throws(ArchiveError) -> BackupContents {
        guard input.count <= maximumFileBytes else { throw .tooLarge }
        // Re-base slices so header offsets index from zero.
        let data = input.startIndex == 0 ? input : Data(input)
        let header = try parseHeader(data)

        let key: SymmetricKey
        do {
            key = try PasswordKDF.deriveKey(password: password, salt: header.salt, iterations: header.iterations)
        } catch {
            throw .invalidHeader
        }

        let body = data[header.length...]
        guard body.count >= 16 else { throw .truncated }
        let ciphertext = body.dropLast(16)
        let tag = body.suffix(16)

        var plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: header.nonce, ciphertext: ciphertext, tag: tag)
            plaintext = try AES.GCM.open(box, using: key, authenticating: data[..<header.length])
        } catch {
            throw .wrongPasswordOrDamaged
        }
        defer { SecretBytes.wipe(&plaintext) }
        return try decodePayload(plaintext)
    }

    struct Header {
        var version: UInt16
        var iterations: UInt32
        var salt: [UInt8]
        var nonce: AES.GCM.Nonce
        var length: Int
    }

    static func parseHeader(_ data: Data) throws(ArchiveError) -> Header {
        let bytes = [UInt8](data.prefix(8 + 2 + 1 + 4 + 1 + 64 + 12))
        guard bytes.count >= magic.count else {
            throw bytes.isEmpty || !magic.starts(with: bytes) ? .notABackup : .truncated
        }
        guard Array(bytes[0..<8]) == magic else { throw .notABackup }
        guard bytes.count >= 16 else { throw .truncated }

        let version = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        guard version == currentVersion else {
            throw version > currentVersion ? .unsupportedVersion(version) : .invalidHeader
        }
        guard bytes[10] == kdfPBKDF2SHA256 else { throw .unsupportedKeyDerivation }
        let iterations = UInt32(bytes[11]) << 24 | UInt32(bytes[12]) << 16 | UInt32(bytes[13]) << 8 | UInt32(bytes[14])
        guard iterations >= PasswordKDF.minimumIterations, iterations <= PasswordKDF.maximumIterations else {
            throw .invalidHeader
        }
        let saltLength = Int(bytes[15])
        guard (16...64).contains(saltLength) else { throw .invalidHeader }
        let nonceStart = 16 + saltLength
        let headerLength = nonceStart + 12
        guard bytes.count >= headerLength else { throw .truncated }
        let salt = Array(bytes[16..<nonceStart])
        guard let nonce = try? AES.GCM.Nonce(data: bytes[nonceStart..<headerLength]) else { throw .invalidHeader }
        return Header(version: version, iterations: iterations, salt: salt, nonce: nonce, length: headerLength)
    }

    // MARK: Payload

    struct Payload: Codable {
        var format: Int
        var createdAt: Date
        var creatorVersion: String
        var accounts: [Account]

        struct Account: Codable {
            var issuer: String
            var accountName: String
            var secret: Data
            var type: OTPType
            var algorithm: OTPAlgorithm
            var digits: Int
            var period: Int
            var counter: UInt64
            var groupName: String?
            var isFavorite: Bool
            var note: String
        }
    }

    static func encodePayload(_ entries: [BackupEntry], creatorVersion: String, now: Date) throws(ArchiveError) -> Data {
        let accounts = entries.map { entry in
            Payload.Account(
                issuer: entry.draft.issuer,
                accountName: entry.draft.accountName,
                secret: entry.draft.secret.makeDataCopy(),
                type: entry.draft.parameters.type,
                algorithm: entry.draft.parameters.algorithm,
                digits: entry.draft.parameters.digits.rawValue,
                period: entry.draft.parameters.period,
                counter: entry.draft.parameters.counter,
                groupName: entry.groupName,
                isFavorite: entry.isFavorite,
                note: entry.note
            )
        }
        var payload = Payload(format: 1, createdAt: now, creatorVersion: creatorVersion, accounts: accounts)
        defer {
            for index in payload.accounts.indices { SecretBytes.wipe(&payload.accounts[index].secret) }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(payload)
        } catch {
            throw .encryptionFailed
        }
    }

    static func decodePayload(_ data: Data) throws(ArchiveError) -> BackupContents {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var payload = try? decoder.decode(Payload.self, from: data), payload.format == 1 else {
            throw .invalidContents
        }
        defer {
            for index in payload.accounts.indices { SecretBytes.wipe(&payload.accounts[index].secret) }
        }
        var entries: [BackupEntry] = []
        entries.reserveCapacity(payload.accounts.count)
        for index in payload.accounts.indices {
            // Read fields individually so no second reference to the secret
            // buffer exists when it is consumed and wiped below.
            let type = payload.accounts[index].type
            let period = payload.accounts[index].period
            guard let digits = OTPDigits(rawValue: payload.accounts[index].digits),
                  type == .hotp || OTPParameters.periodRange.contains(period),
                  (ProvisioningParser.minimumSecretBytes...ProvisioningParser.maximumSecretBytes)
                    .contains(payload.accounts[index].secret.count)
            else {
                throw .invalidContents
            }
            let parameters = OTPParameters(
                type: type,
                algorithm: payload.accounts[index].algorithm,
                digits: digits,
                period: type == .totp ? period : OTPParameters.defaultPeriod,
                counter: type == .hotp ? payload.accounts[index].counter : 0
            )
            let draft = ProvisioningDraft(
                issuer: payload.accounts[index].issuer,
                accountName: payload.accounts[index].accountName,
                secret: SecretBytes(consuming: &payload.accounts[index].secret),
                parameters: parameters,
                source: .backup
            )
            entries.append(BackupEntry(
                draft: draft,
                groupName: payload.accounts[index].groupName,
                isFavorite: payload.accounts[index].isFavorite,
                note: payload.accounts[index].note
            ))
        }
        return BackupContents(entries: entries, createdAt: payload.createdAt, creatorVersion: payload.creatorVersion)
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
