import Foundation

/// Strict RFC 4648 Base32 (standard alphabet, not "base32hex").
///
/// Normalisation accepted on decode, because setup keys are commonly shown in
/// grouped or lowercase form: ASCII case, spaces/tabs/newlines, and optional
/// trailing `=` padding. Everything else is rejected rather than "fixed".
public enum Base32 {
    public enum DecodingError: Error, Sendable, Equatable {
        case empty
        case tooLong
        case invalidCharacter
        case invalidPadding
        case invalidLength
    }

    /// Upper bound on raw input characters, checked before any processing.
    public static let maximumInputLength = 1_024

    private static let alphabet: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    private static let decodeTable: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for (index, character) in alphabet.enumerated() {
            table[Int(character)] = Int8(index)
            // Lowercase letters map to the same values.
            if character >= UInt8(ascii: "A"), character <= UInt8(ascii: "Z") {
                table[Int(character + 32)] = Int8(index)
            }
        }
        return table
    }()

    /// Decodes into owned secret storage. Intermediate buffers are wiped.
    public static func decode(_ string: String) throws(DecodingError) -> SecretBytes {
        var bytes = try decodeBytes(string.utf8)
        return SecretBytes(consuming: &bytes)
    }

    static func decodeBytes<S: Collection>(_ input: S) throws(DecodingError) -> [UInt8] where S.Element == UInt8 {
        guard input.count <= maximumInputLength else { throw .tooLong }

        var symbols: [UInt8] = []
        symbols.reserveCapacity(input.count)
        defer { SecretBytes.wipe(&symbols) }

        var paddingCount = 0
        for character in input {
            switch character {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                continue
            case UInt8(ascii: "="):
                paddingCount += 1
            default:
                // Data after padding is malformed.
                guard paddingCount == 0 else { throw .invalidPadding }
                let value = decodeTable[Int(character)]
                guard value >= 0 else { throw .invalidCharacter }
                symbols.append(UInt8(value))
            }
        }

        guard !symbols.isEmpty else { throw .empty }

        // Valid unpadded lengths modulo 8 are 0, 2, 4, 5 and 7.
        let remainder = symbols.count % 8
        guard [0, 2, 4, 5, 7].contains(remainder) else { throw .invalidLength }

        if paddingCount > 0 {
            // If padding is present it must complete the final 8-symbol block exactly.
            guard (symbols.count + paddingCount) % 8 == 0, paddingCount < 8 else { throw .invalidPadding }
        }

        var output: [UInt8] = []
        output.reserveCapacity(symbols.count * 5 / 8)
        var accumulator: UInt64 = 0
        var bitCount = 0
        for symbol in symbols {
            accumulator = (accumulator << 5) | UInt64(symbol)
            bitCount += 5
            if bitCount >= 8 {
                bitCount -= 8
                output.append(UInt8(truncatingIfNeeded: accumulator >> UInt64(bitCount)))
            }
            accumulator &= (1 << UInt64(bitCount)) - 1
        }
        accumulator = 0
        return output
    }

    /// Encodes without padding, grouped for readability only when requested.
    /// Used solely for authenticated reveal and encrypted backups.
    public static func encode(_ secret: SecretBytes, grouped: Bool = false) -> String {
        secret.withUnsafeBytes { encode(bytes: $0, grouped: grouped) }
    }

    static func encode<C: Collection>(bytes: C, grouped: Bool = false) -> String where C.Element == UInt8 {
        var output: [UInt8] = []
        output.reserveCapacity((bytes.count * 8 + 4) / 5 + bytes.count / 2)
        var accumulator: UInt32 = 0
        var bitCount = 0
        var symbolCount = 0

        func emit(_ value: UInt32) {
            if grouped, symbolCount > 0, symbolCount % 4 == 0 {
                output.append(UInt8(ascii: " "))
            }
            output.append(alphabet[Int(value & 0x1F)])
            symbolCount += 1
        }

        for byte in bytes {
            accumulator = (accumulator << 8) | UInt32(byte)
            bitCount += 8
            while bitCount >= 5 {
                bitCount -= 5
                emit(accumulator >> UInt32(bitCount))
            }
            accumulator &= (1 << UInt32(bitCount)) - 1
        }
        if bitCount > 0 {
            emit(accumulator << UInt32(5 - bitCount))
        }
        defer { SecretBytes.wipe(&output) }
        return String(decoding: output, as: UTF8.self)
    }
}
