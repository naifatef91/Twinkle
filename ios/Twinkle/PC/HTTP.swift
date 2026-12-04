import Foundation
import Network
import UniformTypeIdentifiers

struct HTTPError: Error {
    let status: Int
    let message: String
}

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var contentLength: Int64

    func header(_ name: String) -> String? { headers[name.lowercased()] }
}

struct HTTPResponse {
    enum Body {
        case none
        case data(Data)
        /// A byte range of a file, streamed from disk.
        case file(URL, offset: Int64, length: Int64)
    }

    var status: Int
    var headers: [(String, String)] = []
    var body: Body = .none

    static func text(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: .data(Data(message.utf8)))
    }

    static func json<T: Encodable>(_ status: Int, _ value: T) -> HTTPResponse {
        let data = (try? wireEncoder.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8"), ("Cache-Control", "no-store")], body: .data(data))
    }

    var contentLength: Int64 {
        switch body {
        case .none: return 0
        case .data(let d): return Int64(d.count)
        case .file(_, _, let length): return length
        }
    }
}

/// HTTP/1.1 over one accepted TCP connection: request parsing with a small buffer, streaming bodies.
final class HTTPConnection {
    let link: NWLink
    private var buffer = Data()

    init(link: NWLink) { self.link = link }

    /// IP address of the browser's computer, for rate limiting and the "connected" indicator.
    var clientAddress: String {
        if case .hostPort(let host, _) = link.connection.endpoint {
            switch host {
            case .ipv4(let a): return "\(a)"
            case .ipv6(let a): return "\(a)"
            case .name(let n, _): return n
            @unknown default: return "\(host)"
            }
        }
        return ""
    }

    private func fill() async throws -> Bool {
        let more = try await link.readSome(max: 256 * 1024)
        if more.isEmpty { return false }
        buffer.append(more)
        return true
    }

    /// One CRLF/LF-terminated line (terminator stripped) decoded as ISO-8859-1; nil at a clean end of stream.
    private func readLine(max: Int) async throws -> String? {
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                var line = Data(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[buffer.index(after: nl)...])
                if line.last == 0x0D { line.removeLast() }
                return String(data: line, encoding: .isoLatin1) ?? ""
            }
            if buffer.count > max { throw HTTPError(status: 431, message: "Header line too long") }
            if !(try await fill()) {
                if buffer.isEmpty { return nil }
                throw TransferError.closed
            }
        }
    }

    func readRequest() async throws -> HTTPRequest? {
        var requestLine = try await readLine(max: 8 * 1024)
        while requestLine == "" { requestLine = try await readLine(max: 8 * 1024) } // tolerate stray CRLF
        guard let requestLine else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { throw HTTPError(status: 400, message: "Malformed request line") }
        var headers: [String: String] = [:]
        var count = 0
        while true {
            guard let line = try await readLine(max: 16 * 1024) else { throw TransferError.closed }
            if line.isEmpty { break }
            count += 1
            if count > 100 { throw HTTPError(status: 431, message: "Too many headers") }
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            throw HTTPError(status: 411, message: "Chunked bodies are not supported")
        }
        let length = max(0, Int64(headers["content-length"] ?? "") ?? 0)
        let target = String(parts[1])
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        return HTTPRequest(method: parts[0].uppercased(), path: path, headers: headers, contentLength: length)
    }

    /// Reads exactly `count` body bytes, handing them over in pieces of at most `piece` bytes.
    func readBody(_ count: Int64, piece: Int = 1 << 20, _ sink: (Data) throws -> Void) async throws {
        var left = count
        while left > 0 {
            if buffer.isEmpty, !(try await fill()) { throw TransferError.closed }
            let take = Int(min(Int64(buffer.count), left, Int64(piece)))
            let chunk = Data(buffer.prefix(take))
            buffer = Data(buffer.dropFirst(take))
            try sink(chunk)
            left -= Int64(take)
        }
    }

    func readSmallBody(_ request: HTTPRequest, limit: Int) async throws -> Data {
        guard request.contentLength <= Int64(limit) else { throw HTTPError(status: 413, message: "Body too large") }
        var out = Data()
        try await readBody(request.contentLength) { out.append($0) }
        return out
    }

    /// Writes the response; for a file body, `onBytes` is told about every piece sent.
    func write(_ response: HTTPResponse, keepAlive: Bool, headOnly: Bool, onBytes: (Int) -> Void = { _ in }) async throws {
        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        for (k, v) in response.headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(response.contentLength)\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        let headData = head.data(using: .isoLatin1) ?? Data(head.utf8)
        switch response.body {
        case .none:
            try await link.write(headData)
        case .data(let d):
            try await link.write(headOnly ? headData : headData + d)
        case .file(let url, let offset, let length):
            try await link.write(headData)
            if headOnly || length == 0 { return }
            let reader = try FileReader(url: url)
            defer { reader.close() }
            var sent: Int64 = 0
            while sent < length {
                let n = Int(min(Int64(1 << 20), length - sent))
                let piece = try reader.read(offset: offset + sent, length: n)
                try await link.write(piece)
                sent += Int64(n)
                onBytes(n)
            }
        }
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 416: return "Range Not Satisfiable"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        default: return status < 500 ? "Error" : "Internal Server Error"
        }
    }
}

enum HTTPUtil {
    /// The host part of a Host or Origin value, without port.
    static func hostOf(_ value: String?) -> String? {
        guard var v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if let r = v.range(of: "://") { v = String(v[r.upperBound...]) }
        if let slash = v.firstIndex(of: "/") { v = String(v[..<slash]) }
        if v.hasPrefix("[") {
            guard let close = v.firstIndex(of: "]") else { return nil }
            return String(v[...close])
        }
        return String(v.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    /// The page is only ever opened by IP address, so a DNS name in Host means a foreign site
    /// is probing the server through DNS rebinding.
    static func isIPLiteral(_ host: String) -> Bool {
        if host.hasPrefix("[") && host.hasSuffix("]") {
            return host.dropFirst().dropLast().allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." || $0 == "%" }
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            (1...3).contains(p.count) && p.allSatisfy(\.isASCII) && p.allSatisfy(\.isNumber) && (Int(p) ?? 999) <= 255
        }
    }

    static func mime(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        if ext.lowercased() == "svg" { return "image/svg+xml" }
        if ext.lowercased() == "html" { return "text/html; charset=utf-8" }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static func contentDisposition(_ name: String) -> String {
        let ascii = String(name.unicodeScalars.map { $0.isASCII && $0 != "\"" && $0 != "\\" && $0.value >= 0x20 ? Character($0) : "_" })
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ascii
        return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }

    /// Parses a single "bytes=a-b" range. nil = no range header; .failure = unsatisfiable.
    static func range(_ header: String?, total: Int64) -> Result<ClosedRange<Int64>, HTTPError>? {
        guard let header, header.lowercased().hasPrefix("bytes="), total > 0 else { return nil }
        let unsatisfiable = HTTPError(status: 416, message: "Range not satisfiable")
        let spec = header.dropFirst(6).split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard let dash = spec.firstIndex(of: "-") else { return .failure(unsatisfiable) }
        let a = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let b = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        var start: Int64
        var end = total - 1
        if a.isEmpty {
            guard let suffix = Int64(b) else { return .failure(unsatisfiable) }
            start = max(0, total - suffix)
        } else {
            guard let s = Int64(a) else { return .failure(unsatisfiable) }
            start = s
            if !b.isEmpty {
                guard let e = Int64(b) else { return .failure(unsatisfiable) }
                end = min(e, total - 1)
            }
        }
        guard start >= 0, start <= end, start < total else { return .failure(unsatisfiable) }
        return .success(start...end)
    }
}
