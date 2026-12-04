import Foundation

/// Wire protocol constants, identical to the Android app (app/src/main/java/app/twinkle/engine/Protocol.kt)
/// so an iPhone can later talk to an Android phone with no protocol change.
///
/// Frame layout (big-endian):
///   type 1B | flags 1B | fileId 4B | offset 8B | length 4B | payload
enum WireProtocol {
    static let port: UInt16 = 48080
    static let magic: Int32 = 0x42525121 // "BRQ!"
    static let version = 1

    static let chunkSize: Int64 = 4 * 1024 * 1024
    static let defaultStreams = 6
    static let maxStreams = 8
    static let maxControlFrame = 4 * 1024 * 1024

    /// Bonjour service type for iPhone-to-iPhone discovery (also listed under NSBonjourServices).
    static let bonjourType = "_twinkle._tcp"

    enum FrameType: UInt8 {
        case hello = 1, manifest, need, data, done, ack, error
    }

    enum Flag {
        static let lastChunk: UInt8 = 1
    }

    enum Role {
        static let control = 0
        static let data = 1
    }

    static func chunkCount(size: Int64) -> Int {
        size == 0 ? 1 : Int((size + chunkSize - 1) / chunkSize)
    }
}

/// Chunk arithmetic in one place, always in 64-bit so files above 4 GiB never wrap.
enum ChunkMath {
    static func offset(of index: Int) -> Int64 { Int64(index) * WireProtocol.chunkSize }

    /// Bytes in chunk `index` of a file of `size`; 0 past the end.
    static func length(size: Int64, index: Int) -> Int {
        Int(max(0, min(WireProtocol.chunkSize, size - offset(of: index))))
    }

    static func index(of offset: Int64) -> Int { Int(offset / WireProtocol.chunkSize) }

    /// A DATA frame may only land on a chunk boundary and may not run past the end of the file.
    static func writeAllowed(size: Int64, offset: Int64, length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset % WireProtocol.chunkSize == 0 && offset <= size - Int64(length)
    }
}

struct FrameHeader: Equatable {
    static let byteCount = 18

    var type: UInt8
    var flags: UInt8
    var fileId: Int32
    var offset: Int64
    var length: Int32

    func encoded() -> Data {
        var d = Data(capacity: Self.byteCount)
        d.append(type)
        d.append(flags)
        d.appendBigEndian(fileId)
        d.appendBigEndian(offset)
        d.appendBigEndian(length)
        return d
    }

    /// Parses the first 18 bytes of `data`; nil when fewer are present.
    static func decode(_ data: Data) -> FrameHeader? {
        guard data.count >= byteCount else { return nil }
        let b = [UInt8](data.prefix(byteCount))
        return FrameHeader(
            type: b[0],
            flags: b[1],
            fileId: Int32(bitPattern: UInt32(bigEndianBytes: b[2..<6])),
            offset: Int64(bitPattern: UInt64(bigEndianBytes: b[6..<14])),
            length: Int32(bitPattern: UInt32(bigEndianBytes: b[14..<18]))
        )
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

extension FixedWidthInteger {
    init<C: Collection>(bigEndianBytes bytes: C) where C.Element == UInt8 {
        self = bytes.reduce(0) { ($0 << 8) | Self($1) }
    }
}
