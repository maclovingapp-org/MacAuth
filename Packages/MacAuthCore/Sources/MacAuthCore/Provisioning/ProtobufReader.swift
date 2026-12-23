import Foundation

/// A deliberately tiny, bounded protocol-buffers wire-format reader.
///
/// It supports only what the transfer importer needs (varints, 64/32-bit
/// fixed values, and length-delimited fields), enforces explicit limits on
/// every length it reads, never recurses implicitly, and rejects deprecated
/// group wire types. It is not a general protobuf implementation.
struct ProtobufReader {
    enum WireType: UInt8 {
        case varint = 0
        case fixed64 = 1
        case lengthDelimited = 2
        case fixed32 = 5
    }

    enum Field {
        case varint(UInt64)
        case fixed64(UInt64)
        case bytes(ArraySlice<UInt8>)
        case fixed32(UInt32)
    }

    enum ReadError: Error, Equatable {
        case truncated
        case malformedVarint
        case unsupportedWireType
        case invalidFieldNumber
        case lengthOutOfBounds
    }

    private let bytes: ArraySlice<UInt8>
    private var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        self.position = bytes.startIndex
    }

    var isAtEnd: Bool { position >= bytes.endIndex }

    /// Reads the next `(fieldNumber, value)` pair.
    mutating func next() throws(ReadError) -> (number: Int, field: Field) {
        let key = try readVarint()
        let number = key >> 3
        guard number > 0, number <= 536_870_911 else { throw .invalidFieldNumber }
        guard let wireType = WireType(rawValue: UInt8(key & 0x7)) else { throw .unsupportedWireType }

        switch wireType {
        case .varint:
            return (Int(number), .varint(try readVarint()))
        case .fixed64:
            return (Int(number), .fixed64(try readFixed(8)))
        case .fixed32:
            return (Int(number), .fixed32(UInt32(truncatingIfNeeded: try readFixed(4))))
        case .lengthDelimited:
            let length = try readVarint()
            guard length <= UInt64(bytes.endIndex - position) else { throw .lengthOutOfBounds }
            let end = position + Int(length)
            let slice = bytes[position..<end]
            position = end
            return (Int(number), .bytes(slice))
        }
    }

    private mutating func readVarint() throws(ReadError) -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        for _ in 0..<10 {
            guard position < bytes.endIndex else { throw .truncated }
            let byte = bytes[position]
            position += 1
            // The 10th byte may only contribute the final bit.
            if shift == 63, byte > 1 { throw .malformedVarint }
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw .malformedVarint
    }

    private mutating func readFixed(_ count: Int) throws(ReadError) -> UInt64 {
        guard bytes.endIndex - position >= count else { throw .truncated }
        var value: UInt64 = 0
        for index in 0..<count {
            value |= UInt64(bytes[position + index]) << UInt64(8 * index)
        }
        position += count
        return value
    }
}
