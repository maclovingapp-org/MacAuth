import Foundation

/// Owned storage for secret key material (OTP seeds, backup plaintext, keys).
///
/// Design goals, in order:
/// 1. Secrets never appear in `description`, `debugDescription`, `dump`, or
///    string interpolation, so they cannot leak into logs by accident.
/// 2. Secrets are never converted to `String` after parsing.
/// 3. The one owned copy lives in a manually allocated buffer that is
///    overwritten with zeros when the last reference goes away.
///
/// Honest limitation: Swift and Foundation may make transient copies (for
/// example inside `SymmetricKey(data:)` or when bridging to `Data` for the
/// Keychain). Those copies are outside this type's control, so zeroing here is
/// best effort and not a cryptographic guarantee.
public final class SecretBytes: @unchecked Sendable {
    // `@unchecked Sendable` is deliberate and narrow: `storage` is written only
    // in `init` and wiped only in `deinit`, when no other reference can exist.
    // Every other access is a read.
    private let storage: UnsafeMutableRawBufferPointer

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    /// Copies `bytes` into owned storage. The caller remains responsible for
    /// wiping its own mutable source buffer (see `SecretBytes.wipe(_:)`).
    public init<C: Collection>(copying bytes: C) where C.Element == UInt8 {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
        _ = buffer.initializeMemory(as: UInt8.self, from: bytes)
        storage = buffer
    }

    /// Takes ownership of `bytes` and wipes the caller's array afterwards.
    public convenience init(consuming bytes: inout [UInt8]) {
        self.init(copying: bytes)
        SecretBytes.wipe(&bytes)
    }

    /// Takes ownership of `data` and wipes the caller's buffer afterwards.
    public convenience init(consuming data: inout Data) {
        self.init(copying: data)
        SecretBytes.wipe(&data)
    }

    /// Creates `count` bytes from the system CSPRNG.
    public static func random(count: Int) -> SecretBytes {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices {
            bytes[index] = generator.next()
        }
        return SecretBytes(consuming: &bytes)
    }

    deinit {
        if let base = storage.baseAddress {
            // Volatile-style wipe: `memset_s` is not portable, so write through
            // the pointer and then touch it again to discourage elision.
            base.initializeMemory(as: UInt8.self, repeating: 0, count: storage.count)
            withExtendedLifetime(storage) {}
        }
        storage.deallocate()
    }

    /// Scoped, read-only access. Do not let the pointer escape.
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(storage))
    }

    /// A `SymmetricKey` over these bytes for HMAC/AES. CryptoKit keeps its own
    /// copy, which it zeroes on deallocation.
    public func symmetricKey() -> SymmetricKey {
        withUnsafeBytes { SymmetricKey(data: $0) }
    }

    /// Returns a `Data` copy for APIs that require it (Keychain writes).
    /// Callers must wipe the returned buffer when done.
    public func makeDataCopy() -> Data {
        withUnsafeBytes { Data($0) }
    }

    /// Constant-time equality over the secret material.
    public func constantTimeEquals(_ other: SecretBytes) -> Bool {
        guard count == other.count else { return false }
        return withUnsafeBytes { lhs in
            other.withUnsafeBytes { rhs in
                var difference: UInt8 = 0
                for index in 0..<lhs.count {
                    difference |= lhs[index] ^ rhs[index]
                }
                return difference == 0
            }
        }
    }

    // MARK: Best-effort wiping helpers

    public static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress {
                base.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.count)
            }
        }
        bytes.removeAll()
    }

    public static func wipe(_ data: inout Data) {
        data.withUnsafeMutableBytes { buffer in
            if let base = buffer.baseAddress {
                base.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.count)
            }
        }
        data.removeAll()
    }
}

extension SecretBytes: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "<redacted secret, \(count) bytes>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }
}
