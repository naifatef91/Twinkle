import Darwin
import Foundation
import Network
import Security

/// PC mode: serves the same browser page as the Android app (bundled from app/src/main/assets/pc)
/// so a computer on the same Wi-Fi, or on this iPhone's Personal Hotspot, can download the files
/// shared here and upload files into Twinkle's folder. Every browser signs in with a 6-digit PIN.
final class PcServer: @unchecked Sendable {
    struct SharedFile: Sendable, Equatable {
        let id: Int
        let url: URL
        let name: String
        let size: Int64
    }

    struct Snapshot: Equatable {
        var pin: String?
        var bytesServed: Int64 = 0
        var bytesReceived: Int64 = 0
        var lastSeen: Date?
        var lastClient: String?
        var uploaded: [String] = []
    }

    static let defaultPort: UInt16 = 8080
    static let maxConnections = 32
    static let maxUploadBytes: Int64 = 1 << 40
    static let maxChunkBytes: Int64 = 16 * 1024 * 1024
    static let maxOpenUploads = 64
    static let cookieName = "twinkle_s"
    static let maxSessions = 32
    static let maxFailsPerIP = 5
    static let failWindow: TimeInterval = 10 * 60
    static let maxFailsTotal = 20

    private final class Upload {
        let id: String
        let key: String
        let name: String
        let size: Int64
        let tempURL: URL
        let fd: Int32
        var received: Int64 = 0
        var touched = Date()

        init(id: String, key: String, name: String, size: Int64, tempURL: URL, fd: Int32) {
            self.id = id
            self.key = key
            self.name = name
            self.size = size
            self.tempURL = tempURL
            self.fd = fd
        }
    }

    private struct State {
        var snapshot = Snapshot()
        var sessions: [String] = []
        var failures: [String: (count: Int, since: Date)] = [:]
        var failuresTotal = 0
        var shared: [SharedFile] = []
        var nextId = 1
        var uploads: [String: Upload] = [:]
        var connections = 0
    }

    private let state = Locked(State())
    private let pageRoot: URL
    private let uploadsDir: URL
    private let tempDir: URL
    private let phoneName: String
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "app.twinkle.pc")
    /// Called (off the main thread) whenever the PIN changes, a browser connects or a file arrives.
    var onChange: @Sendable () -> Void = {}

    init(phoneName: String, uploadsDir: URL, pageRoot: URL? = nil) throws {
        self.phoneName = phoneName
        self.uploadsDir = uploadsDir
        guard let root = pageRoot ?? Bundle.main.url(forResource: "pc", withExtension: nil) else {
            throw HTTPError(status: 500, message: "PC page is missing from the app bundle")
        }
        self.pageRoot = root
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-uploads", isDirectory: true)
        try FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        state.withLock { $0.snapshot.pin = Self.newPin() }
    }

    var snapshot: Snapshot { state.current.snapshot }
    var sharedFiles: [SharedFile] { state.current.shared }

    // MARK: - Lifecycle

    /// Starts listening on `port` (falls back to any free port); returns the bound port.
    func start(port: UInt16 = PcServer.defaultPort) async throws -> UInt16 {
        do {
            return try await listen(on: NWEndpoint.Port(rawValue: port) ?? .any)
        } catch {
            return try await listen(on: .any)
        }
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: port)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let link = NWLink(connection: connection)
            Task { await self.serve(link) }
        }
        let once = Locked(false)
        let bound: UInt16 = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let finish: @Sendable (Result<UInt16, Error>) -> Void = { r in
                if once.withLock({ done -> Bool in defer { done = true }; return !done }) { cont.resume(with: r) }
            }
            listener.stateUpdateHandler = { [listener] st in
                switch st {
                case .ready: finish(.success(listener.port?.rawValue ?? 0))
                case .failed(let e): finish(.failure(e)); listener.cancel()
                case .cancelled: finish(.failure(TransferError.closed))
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        return bound
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let uploads = state.withLock { s -> [Upload] in
            let all = Array(s.uploads.values)
            s.uploads.removeAll()
            return all
        }
        for up in uploads {
            close(up.fd)
            try? FileManager.default.removeItem(at: up.tempURL)
        }
    }

    // MARK: - Shared files

    func share(_ urls: [URL]) {
        state.withLock { s in
            for url in urls where !s.shared.contains(where: { $0.url == url }) {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                s.shared.append(SharedFile(id: s.nextId, url: url, name: url.lastPathComponent, size: Int64(size)))
                s.nextId += 1
            }
        }
        onChange()
    }

    func unshare(id: Int) {
        state.withLock { $0.shared.removeAll { $0.id == id } }
        onChange()
    }

    /// Replaces the PIN; browsers already signed in stay signed in.
    func renewPin() {
        state.withLock {
            $0.snapshot.pin = Self.newPin()
            $0.failures.removeAll()
            $0.failuresTotal = 0
        }
        onChange()
    }

    static func newPin() -> String {
        var n: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &n)
        return String(format: "%06u", n % 1_000_000)
    }

    // MARK: - Connections

    private func serve(_ link: NWLink) async {
        let admitted = state.withLock { s -> Bool in
            guard s.connections < Self.maxConnections else { return false }
            s.connections += 1
            return true
        }
        guard admitted else { link.close(); return }
        defer {
            state.withLock { $0.connections -= 1 }
            link.close()
        }
        do {
            try await link.start(timeout: 15)
        } catch {
            return
        }
        let http = HTTPConnection(link: link)
        let client = http.clientAddress
        while true {
            let request: HTTPRequest
            do {
                guard let r = try await http.readRequest() else { return }
                request = r
            } catch let e as HTTPError {
                try? await http.write(.text(e.status, e.message), keepAlive: false, headOnly: false)
                return
            } catch {
                return
            }
            var keepAlive = request.header("connection")?.lowercased() != "close"
            var response: HTTPResponse
            do {
                response = try await route(request, http: http, client: client)
            } catch let e as HTTPError {
                response = .text(e.status, e.message)
                keepAlive = false // the unread body, if any, is still on the wire
            } catch {
                response = .text(500, "Server error")
                keepAlive = false
            }
            do {
                try await http.write(response, keepAlive: keepAlive, headOnly: request.method == "HEAD") { [weak self] n in
                    self?.countServed(n, client: client)
                }
            } catch {
                return
            }
            if !keepAlive { return }
        }
    }

    private func countServed(_ n: Int, client: String) {
        state.withLock {
            $0.snapshot.bytesServed += Int64(n)
            $0.snapshot.lastSeen = Date()
            $0.snapshot.lastClient = client
        }
    }

    // MARK: - Routes

    private func route(_ req: HTTPRequest, http: HTTPConnection, client: String) async throws -> HTTPResponse {
        let get = req.method == "GET" || req.method == "HEAD"
        let path = req.path
        guard let host = HTTPUtil.hostOf(req.header("host")), HTTPUtil.isIPLiteral(host) else {
            return .text(400, "Bad host")
        }
        let isPublic = get && (path == "/" || path == "/index.html" || path.hasPrefix("/pc/"))
        if req.method == "POST" && path == "/api/login" { return try await login(req, http: http, client: client) }
        if !isPublic && !signedIn(req) { return .json(401, ["error": "auth"]) }
        if path == "/api/status" {
            state.withLock {
                $0.snapshot.lastSeen = Date()
                $0.snapshot.lastClient = client
            }
            onChange()
        }

        switch (get, req.method, path) {
        case (true, _, "/"), (true, _, "/index.html"):
            return asset("index.html")
        case (true, _, _) where path.hasPrefix("/pc/"):
            return asset(String(path.dropFirst(4)))
        case (true, _, "/api/files"):
            return apiFiles()
        case (true, _, "/api/status"):
            return apiStatus()
        case (true, _, _) where path.hasPrefix("/d/"):
            return download(req, id: String(path.dropFirst(3)))
        case (_, "POST", "/upload/init"):
            return try await uploadInit(req, http: http)
        case (_, "POST", _) where path.hasPrefix("/upload/chunk/"):
            return try await uploadChunk(req, http: http, rest: String(path.dropFirst("/upload/chunk/".count)))
        case (_, "POST", _) where path.hasPrefix("/upload/finish/"):
            return try await uploadFinish(req, http: http, id: String(path.dropFirst("/upload/finish/".count)))
        case (true, _, _) where path.hasPrefix("/upload/status/"):
            return try uploadStatus(req, id: String(path.dropFirst("/upload/status/".count)))
        case (_, "OPTIONS", _):
            return HTTPResponse(status: 204, headers: [("Allow", "GET, HEAD, POST, OPTIONS")])
        default:
            return .text(404, "Not found")
        }
    }

    private func asset(_ name: String) -> HTTPResponse {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !name.isEmpty, name.count <= 64, !name.hasPrefix("."),
              name.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let data = try? Data(contentsOf: pageRoot.appendingPathComponent(name)) else {
            return .text(404, "Not found")
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", HTTPUtil.mime(for: name)), ("Cache-Control", "no-cache")], body: .data(data))
    }

    private struct FileJSON: Encodable { let id: Int; let name: String; let size: Int64; let mime: String }
    private struct FilesJSON: Encodable { let files: [FileJSON] }
    private struct StatusJSON: Encodable {
        let phone: String; let shared: Int; let uploaded: [String]; let bytesServed: Int64; let bytesReceived: Int64; let dl: Int
    }

    private func apiFiles() -> HTTPResponse {
        let files = state.current.shared.map { FileJSON(id: $0.id, name: $0.name, size: $0.size, mime: HTTPUtil.mime(for: $0.name)) }
        return .json(200, FilesJSON(files: files))
    }

    private func apiStatus() -> HTTPResponse {
        let s = state.current
        return .json(200, StatusJSON(phone: phoneName, shared: s.shared.count, uploaded: Array(s.snapshot.uploaded.suffix(20)),
                                     bytesServed: s.snapshot.bytesServed, bytesReceived: s.snapshot.bytesReceived, dl: 0))
    }

    private func download(_ req: HTTPRequest, id: String) -> HTTPResponse {
        guard let n = Int(id), let file = state.current.shared.first(where: { $0.id == n }) else { return .text(404, "Not found") }
        let total = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? file.size
        var headers: [(String, String)] = [
            ("Content-Type", HTTPUtil.mime(for: file.name)),
            ("Accept-Ranges", "bytes"),
            ("Content-Disposition", HTTPUtil.contentDisposition(file.name)),
            ("Cache-Control", "no-store"),
        ]
        switch HTTPUtil.range(req.header("range"), total: total) {
        case nil:
            return HTTPResponse(status: 200, headers: headers, body: .file(file.url, offset: 0, length: total))
        case .failure:
            return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(total)")], body: .data(Data("Range not satisfiable".utf8)))
        case .success(let r):
            headers.append(("Content-Range", "bytes \(r.lowerBound)-\(r.upperBound)/\(total)"))
            return HTTPResponse(status: 206, headers: headers, body: .file(file.url, offset: r.lowerBound, length: r.upperBound - r.lowerBound + 1))
        }
    }

    // MARK: - Sign-in

    private func cookie(_ req: HTTPRequest) -> String? {
        req.header("cookie")?.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix(Self.cookieName + "=") }
            .map { String($0.dropFirst(Self.cookieName.count + 1)) }
    }

    private func signedIn(_ req: HTTPRequest) -> Bool {
        guard let c = cookie(req), c.count == 64 else { return false }
        return state.withLock { s in s.sessions.contains { constantTimeEqual($0, c) } }
    }

    private struct LoginJSON: Decodable { var pin: String = "" }

    private func login(_ req: HTTPRequest, http: HTTPConnection, client: String) async throws -> HTTPResponse {
        try requireUploadGate(req)
        let body = try await http.readSmallBody(req, limit: 1024)
        guard let pin = try? wireDecoder.decode(LoginJSON.self, from: body).pin else { throw HTTPError(status: 400, message: "Bad login body") }
        let now = Date()
        enum Outcome { case ok(String), wrong, wait, burnt }
        let outcome: Outcome = state.withLock { s in
            guard let expected = s.snapshot.pin else { return .wait }
            var entry = s.failures[client] ?? (0, now)
            if now.timeIntervalSince(entry.since) > Self.failWindow { entry = (0, now) }
            if entry.count >= Self.maxFailsPerIP { return .wait }
            if constantTimeEqual(pin, expected) {
                s.failures[client] = nil
                var bytes = [UInt8](repeating: 0, count: 32)
                _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
                let token = bytes.map { String(format: "%02x", $0) }.joined()
                if s.sessions.count >= Self.maxSessions { s.sessions.removeFirst() }
                s.sessions.append(token)
                return .ok(token)
            }
            s.failures[client] = (entry.count + 1, entry.since)
            s.failuresTotal += 1
            if s.failuresTotal >= Self.maxFailsTotal {
                s.snapshot.pin = nil
                return .burnt
            }
            return .wrong
        }
        switch outcome {
        case .ok(let token):
            var r = HTTPResponse.json(200, ["ok": true])
            r.headers.append(("Set-Cookie", "\(Self.cookieName)=\(token); Path=/; HttpOnly; SameSite=Strict; Max-Age=43200"))
            return r
        case .wrong:
            return .json(403, ["error": "pin"])
        case .wait:
            return .json(429, ["error": "wait"])
        case .burnt:
            // Too many guesses in total: this PIN is burnt; a fresh one appears on the phone.
            renewPin()
            return .json(403, ["error": "pin"])
        }
    }

    /// CSRF: a plain cross-site form cannot set this custom header, and a foreign Origin is refused.
    private func requireUploadGate(_ req: HTTPRequest) throws {
        guard req.header("x-twinkle-upload") == "1" else { throw HTTPError(status: 400, message: "Missing upload header") }
        if let origin = req.header("origin"), origin != "null" {
            guard let o = HTTPUtil.hostOf(origin), o == HTTPUtil.hostOf(req.header("host")) else {
                throw HTTPError(status: 400, message: "Cross-origin upload refused")
            }
        }
    }

    // MARK: - Uploads (resumable, 8 MiB chunks from the page)

    private struct InitJSON: Decodable {
        var name: String
        var size: Int64
        var mime: String?
        var key: String?
    }
    private struct InitReply: Encodable { let id: String; let offset: Int64; let size: Int64 }
    private struct OffsetReply: Encodable { let offset: Int64; let size: Int64 }
    private struct SavedReply: Encodable { let saved: [String] }

    private func uploadInit(_ req: HTTPRequest, http: HTTPConnection) async throws -> HTTPResponse {
        try requireUploadGate(req)
        let body = try await http.readSmallBody(req, limit: 8 * 1024)
        guard let initBody = try? wireDecoder.decode(InitJSON.self, from: body) else { throw HTTPError(status: 400, message: "Bad init body") }
        guard initBody.size >= 0, initBody.size <= Self.maxUploadBytes else { throw HTTPError(status: 400, message: "Bad size") }
        let name = NameSanitizer.fileName(initBody.name)
        let key = String((initBody.key?.isEmpty == false ? initBody.key! : "\(initBody.name)|\(initBody.size)").prefix(300))

        if let existing = state.withLock({ s in s.uploads.values.first { $0.key == key && $0.size == initBody.size } }) {
            existing.touched = Date()
            return .json(200, InitReply(id: existing.id, offset: existing.received, size: existing.size))
        }
        guard state.current.uploads.count < Self.maxOpenUploads else { throw HTTPError(status: 400, message: "Too many unfinished uploads") }
        let id = UUID().uuidString
        let temp = tempDir.appendingPathComponent(id)
        let fd = open(temp.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw HTTPError(status: 500, message: "Cannot create file") }
        let up = Upload(id: id, key: key, name: name, size: initBody.size, tempURL: temp, fd: fd)
        state.withLock { $0.uploads[id] = up }
        return .json(200, InitReply(id: id, offset: 0, size: up.size))
    }

    private func upload(_ id: String) -> Upload? {
        let up = state.withLock { $0.uploads[id] }
        up?.touched = Date()
        return up
    }

    private func uploadStatus(_ req: HTTPRequest, id: String) throws -> HTTPResponse {
        try requireUploadGate(req)
        guard let up = upload(id) else { return .text(404, "Unknown upload") }
        return .json(200, OffsetReply(offset: up.received, size: up.size))
    }

    /// Appends one chunk at "<id>/<offset>". The offset must be exactly what the phone already has.
    private func uploadChunk(_ req: HTTPRequest, http: HTTPConnection, rest: String) async throws -> HTTPResponse {
        try requireUploadGate(req)
        let parts = rest.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let offset = Int64(parts[1]) else { throw HTTPError(status: 400, message: "Bad offset") }
        guard let up = upload(String(parts[0])) else { throw HTTPError(status: 404, message: "Unknown upload") }
        let len = req.contentLength
        guard len > 0, len <= Self.maxChunkBytes, offset >= 0, offset <= up.size - len else {
            throw HTTPError(status: 400, message: "Bad chunk range")
        }
        if offset != up.received {
            try await http.readBody(len) { _ in } // keep the connection usable
            return .json(409, OffsetReply(offset: up.received, size: up.size))
        }
        var pos = offset
        try await http.readBody(len) { piece in
            try piece.withUnsafeBytes { p in
                var done = 0
                while done < piece.count {
                    let n = pwrite(up.fd, p.baseAddress! + done, piece.count - done, off_t(pos) + off_t(done))
                    if n < 0 { throw HTTPError(status: 500, message: "Write failed") }
                    done += n
                }
            }
            pos += Int64(piece.count)
        }
        up.received = offset + len
        state.withLock { $0.snapshot.bytesReceived += len }
        return .json(200, OffsetReply(offset: up.received, size: up.size))
    }

    private func uploadFinish(_ req: HTTPRequest, http: HTTPConnection, id: String) async throws -> HTTPResponse {
        try requireUploadGate(req)
        _ = try await http.readSmallBody(req, limit: 1024)
        guard let up = upload(id) else { return .text(404, "Unknown upload") }
        guard up.received == up.size else { return .json(409, OffsetReply(offset: up.received, size: up.size)) }
        close(up.fd)
        let dest = Self.uniqueURL(in: uploadsDir, name: up.name)
        try FileManager.default.moveItem(at: up.tempURL, to: dest)
        state.withLock {
            $0.uploads[up.id] = nil
            $0.snapshot.uploaded.append(dest.lastPathComponent)
        }
        onChange()
        return .json(200, SavedReply(saved: [dest.lastPathComponent]))
    }

    static func uniqueURL(in folder: URL, name: String) -> URL {
        var dest = folder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return dest
    }

    // MARK: - Addresses

    struct Address: Hashable {
        /// "wifi" (en0) or "hotspot" (bridge100, the Personal Hotspot network).
        let kind: String
        let ip: String
    }

    /// The IPv4 addresses a computer can reach this iPhone on.
    static func addresses() -> [Address] {
        var result: [Address] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (Int32(truncatingIfNeeded: ifa.pointee.ifa_flags) & IFF_UP) != 0 else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            let kind: String
            if name == "en0" { kind = "wifi" } else if name.hasPrefix("bridge") { kind = "hotspot" } else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254.") { result.append(Address(kind: kind, ip: ip)) }
            }
        }
        return Array(Set(result)).sorted { ($0.kind, $0.ip) < ($1.kind, $1.ip) }
    }
}
