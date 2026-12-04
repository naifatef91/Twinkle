import Network
import XCTest
@testable import Twinkle

/// PC mode over real HTTP on loopback, driving the same endpoints the browser page uses.
final class PcServerTests: XCTestCase {
    private var dir: URL!
    private var server: PcServer!
    private var base: String!
    private var session: URLSession!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        server = try PcServer(phoneName: "Test iPhone", uploadsDir: dir.appendingPathComponent("uploads"))
        let port = try await server.start(port: 0)
        base = "http://127.0.0.1:\(port)"
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        session = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        server.stop()
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Helpers

    private func request(_ method: String, _ path: String, body: Data? = nil, headers: [String: String] = [:],
                         cookie: String? = nil, gate: Bool = true) async throws -> (Int, Data, HTTPURLResponse) {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        req.httpBody = body
        if gate { req.setValue("1", forHTTPHeaderField: "X-Twinkle-Upload") }
        if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: req)
        let http = response as! HTTPURLResponse
        return (http.statusCode, data, http)
    }

    private func signIn() async throws -> String {
        let pin = server.snapshot.pin!
        let (status, _, response) = try await request("POST", "/api/login", body: Data(#"{"pin":"\#(pin)"}"#.utf8))
        XCTAssertEqual(status, 200)
        let setCookie = try XCTUnwrap(response.value(forHTTPHeaderField: "Set-Cookie"))
        return String(setCookie.split(separator: ";")[0])
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Tests

    func testPageIsPublicButApiNeedsPin() async throws {
        let (pageStatus, page, _) = try await request("GET", "/", gate: false)
        XCTAssertEqual(pageStatus, 200)
        XCTAssertTrue(String(decoding: page, as: UTF8.self).contains("<html"))

        let (filesStatus, _, _) = try await request("GET", "/api/files", gate: false)
        XCTAssertEqual(filesStatus, 401)
    }

    /// Raw socket, because URLSession does not let a test choose the Host header.
    func testDnsNameInHostIsRefused() async throws {
        let port = try XCTUnwrap(UInt16(base.split(separator: ":").last!))
        let link = NWLink(connection: NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp))
        try await link.start(timeout: 5)
        defer { link.close() }
        try await link.write(Data("GET / HTTP/1.1\r\nHost: evil.example:8080\r\nConnection: close\r\n\r\n".utf8))
        let reply = try await link.readSome(max: 4096)
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).hasPrefix("HTTP/1.1 400"))
    }

    func testWrongPinIsRejectedAndRightPinSignsIn() async throws {
        let wrongPin = server.snapshot.pin == "000000" ? "111111" : "000000"
        let (bad, _, _) = try await request("POST", "/api/login", body: Data(#"{"pin":"\#(wrongPin)"}"#.utf8))
        XCTAssertEqual(bad, 403)

        let cookie = try await signIn()
        let (status, data, _) = try await request("GET", "/api/status", cookie: cookie, gate: false)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(try json(data)["phone"] as? String, "Test iPhone")
        XCTAssertNotNil(server.snapshot.lastSeen)
    }

    func testLoginWithoutUploadHeaderIsRefused() async throws {
        let pin = server.snapshot.pin!
        let (status, _, _) = try await request("POST", "/api/login", body: Data(#"{"pin":"\#(pin)"}"#.utf8), gate: false)
        XCTAssertEqual(status, 400)
    }

    func testDownloadWholeFileAndRange() async throws {
        let file = dir.appendingPathComponent("photo.jpg")
        let content = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try content.write(to: file)
        server.share([file])
        let cookie = try await signIn()

        let (listStatus, list, _) = try await request("GET", "/api/files", cookie: cookie, gate: false)
        XCTAssertEqual(listStatus, 200)
        let files = try XCTUnwrap(try json(list)["files"] as? [[String: Any]])
        XCTAssertEqual(files.first?["name"] as? String, "photo.jpg")
        let id = try XCTUnwrap(files.first?["id"] as? Int)

        let (whole, body, response) = try await request("GET", "/d/\(id)", cookie: cookie, gate: false)
        XCTAssertEqual(whole, 200)
        XCTAssertEqual(body, content)
        XCTAssertTrue(response.value(forHTTPHeaderField: "Content-Disposition")?.contains("photo.jpg") ?? false)

        let (partial, slice, _) = try await request("GET", "/d/\(id)", headers: ["Range": "bytes=100-199"], cookie: cookie, gate: false)
        XCTAssertEqual(partial, 206)
        XCTAssertEqual(slice, content.subdata(in: 100..<200))
        XCTAssertGreaterThan(server.snapshot.bytesServed, 0)
    }

    func testResumableUpload() async throws {
        let cookie = try await signIn()
        let content = Data((0..<(9 * 1024 * 1024 + 17)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let initBody = Data(#"{"name":"تقرير.pdf","size":\#(content.count),"mime":"application/pdf","key":"k1"}"#.utf8)
        let (initStatus, initData, _) = try await request("POST", "/upload/init", body: initBody, cookie: cookie)
        XCTAssertEqual(initStatus, 200)
        let id = try XCTUnwrap(try json(initData)["id"] as? String)

        let chunk = 8 * 1024 * 1024
        let (c1, _, _) = try await request("POST", "/upload/chunk/\(id)/0", body: content.prefix(chunk), cookie: cookie)
        XCTAssertEqual(c1, 200)

        // A retry at a stale offset is told where to continue.
        let (stale, staleData, _) = try await request("POST", "/upload/chunk/\(id)/0", body: content.prefix(10), cookie: cookie)
        XCTAssertEqual(stale, 409)
        XCTAssertEqual(try json(staleData)["offset"] as? Int, chunk)

        // Same file again (page reloaded): init finds the unfinished upload.
        let (_, again, _) = try await request("POST", "/upload/init", body: initBody, cookie: cookie)
        XCTAssertEqual(try json(again)["offset"] as? Int, chunk)

        let (c2, _, _) = try await request("POST", "/upload/chunk/\(id)/\(chunk)", body: content.suffix(from: chunk), cookie: cookie)
        XCTAssertEqual(c2, 200)
        let (fin, finData, _) = try await request("POST", "/upload/finish/\(id)", body: Data("{}".utf8), cookie: cookie)
        XCTAssertEqual(fin, 200)
        XCTAssertEqual(try json(finData)["saved"] as? [String], ["تقرير.pdf"])

        let saved = dir.appendingPathComponent("uploads").appendingPathComponent("تقرير.pdf")
        XCTAssertEqual(try Data(contentsOf: saved), content)
        XCTAssertEqual(server.snapshot.uploaded, ["تقرير.pdf"])
    }

    func testUploadNeedsSignIn() async throws {
        let (status, _, _) = try await request("POST", "/upload/init", body: Data(#"{"name":"a","size":1}"#.utf8))
        XCTAssertEqual(status, 401)
    }

    func testHostChecks() {
        XCTAssertTrue(HTTPUtil.isIPLiteral("192.168.1.20"))
        XCTAssertTrue(HTTPUtil.isIPLiteral("[fe80::1]"))
        XCTAssertFalse(HTTPUtil.isIPLiteral("evil.example"))
        XCTAssertFalse(HTTPUtil.isIPLiteral("1.2.3.999"))
        XCTAssertEqual(HTTPUtil.hostOf("http://172.20.10.1:8080/x"), "172.20.10.1")
        XCTAssertEqual(PcServer.newPin().count, 6)
    }
}
