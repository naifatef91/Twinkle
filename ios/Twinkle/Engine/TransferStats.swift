import Foundation

/// Live progress of one session, shared by every stream. The UI reads it on a timer.
final class TransferStats: @unchecked Sendable {
    let files: [FileEntry]
    let skipped: Set<Int>
    let totalBytes: Int64
    let startedAt: Date
    private let state: Locked<(done: Int64, perFile: [Int: Int64])>
    var streams = 0

    /// `prefilled` maps a file id to bytes already present (resume), so progress starts where it left off.
    init(files: [FileEntry], skipped: Set<Int>, prefilled: [Int: Int64], startedAt: Date = Date()) {
        self.startedAt = startedAt
        self.files = files
        self.skipped = skipped
        let wanted = files.filter { !skipped.contains($0.id) }
        totalBytes = wanted.reduce(0) { $0 + $1.size }
        let pre = prefilled.values.reduce(0, +)
        state = Locked((pre, prefilled))
    }

    func add(fileId: Int, bytes: Int) {
        state.withLock {
            $0.done += Int64(bytes)
            $0.perFile[fileId, default: 0] += Int64(bytes)
        }
    }

    var doneBytes: Int64 { state.current.done }

    func doneBytes(fileId: Int) -> Int64 { state.current.perFile[fileId] ?? 0 }

    var fraction: Double { totalBytes == 0 ? 1 : min(1, Double(doneBytes) / Double(totalBytes)) }

    /// Average speed since the session started, in bytes per second.
    var bytesPerSecond: Double {
        let t = Date().timeIntervalSince(startedAt)
        return t > 0 ? Double(doneBytes) / t : 0
    }
}
