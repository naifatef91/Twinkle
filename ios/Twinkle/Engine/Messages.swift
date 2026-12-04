import Foundation

// Control messages, field for field the same JSON as the Android app (engine/Messages.kt).

struct Hello: Codable, Equatable {
    var magic: Int32 = WireProtocol.magic
    var version: Int = WireProtocol.version
    var token: String
    var role: Int
    var deviceName: String
    var session: String = ""
}

struct FileEntry: Codable, Equatable {
    var id: Int
    var name: String
    var size: Int64
    var mime: String?
    var modified: Int64 = 0
    /// Folder path relative to the transfer root, "/"-separated, "" for loose files.
    var path: String = ""
    /// Quick content fingerprint; lets the receiver skip files it already has.
    var fp: String?
}

struct TransferManifest: Codable, Equatable {
    var sessionId: String
    var senderName: String
    var files: [FileEntry]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// Receiver's answer to a manifest. `missing` maps a file id to the chunk indexes still needed.
/// Keys are strings because Kotlin writes `Map<Int, …>` as a JSON object with string keys,
/// while Swift would encode `[Int: …]` as a flat array.
struct NeedResponse: Codable, Equatable {
    var accepted: Bool
    var streams: Int = WireProtocol.defaultStreams
    var receiverName: String = ""
    var missing: [String: [Int]] = [:]
    var reason: String?

    func chunks(for fileId: Int) -> [Int]? { missing[String(fileId)] }
}

struct DoneMessage: Codable, Equatable {
    var bytesSent: Int64
}

struct AckMessage: Codable, Equatable {
    var ok: Bool
    var incomplete: [Int] = []
}
