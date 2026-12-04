import CryptoKit
import Foundation

/// Cheap content fingerprint for skipping files the receiver already has. Same algorithm and
/// output as the Android app's QuickHash ("q2:"), so the two can compare fingerprints later.
///
/// Up to 128 KiB the whole file is hashed; larger files hash three 64 KiB windows (start, middle, end).
/// The size is always mixed in.
enum QuickHash {
    static let wholeFileMax: Int64 = 128 * 1024
    static let sample = 64 * 1024
    private static let version = "q2:"

    static func of(url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw POSIXError(.EIO) }
        return of(fd: fd, size: Int64(st.st_size))
    }

    static func of(fd: Int32, size: Int64) -> String {
        var hasher = SHA256()
        var be = size.bigEndian
        withUnsafeBytes(of: &be) { hasher.update(bufferPointer: $0) }
        if size <= wholeFileMax {
            hashRange(fd, &hasher, 0, Int(size))
        } else {
            hashRange(fd, &hasher, 0, sample)
            hashRange(fd, &hasher, (size - Int64(sample)) / 2, sample)
            hashRange(fd, &hasher, size - Int64(sample), sample)
        }
        return version + Data(hasher.finalize()).base64urlEncoded
    }

    private static func hashRange(_ fd: Int32, _ hasher: inout SHA256, _ offset: Int64, _ length: Int) {
        guard length > 0 else { return }
        var buf = [UInt8](repeating: 0, count: length)
        var got = 0
        while got < length {
            let n = buf.withUnsafeMutableBytes { p in pread(fd, p.baseAddress! + got, length - got, off_t(offset) + off_t(got)) }
            if n <= 0 { break }
            got += n
        }
        buf.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
    }
}
