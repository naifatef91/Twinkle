import XCTest
@testable import Twinkle

final class NameSanitizerTests: XCTestCase {
    func testTraversalAndSeparatorsAreRemoved() {
        XCTAssertEqual(NameSanitizer.fileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(NameSanitizer.fileName(".."), "file")
        XCTAssertEqual(NameSanitizer.relativePath("/../a/./b\\..\\c"), "a/b/c")
    }

    func testBidiOverrideIsStripped() {
        XCTAssertEqual(NameSanitizer.fileName("photo\u{202E}gpj.exe"), "photogpj.exe")
    }

    func testArabicIsKept() {
        XCTAssertEqual(NameSanitizer.fileName("صورة العائلة.jpg"), "صورة العائلة.jpg")
        XCTAssertEqual(NameSanitizer.relativePath("رحلة/يوم 1"), "رحلة/يوم 1")
    }

    func testReservedCharactersBecomeUnderscore() {
        XCTAssertEqual(NameSanitizer.fileName("a:b*c?.txt"), "a_b_c_.txt")
    }

    func testLongNameKeepsExtension() {
        let name = NameSanitizer.fileName(String(repeating: "ع", count: 300) + ".pdf")
        XCTAssertTrue(name.hasSuffix(".pdf"))
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
    }
}

final class PairingTests: XCTestCase {
    func testPairingInfoRoundTrip() throws {
        let info = PairingInfo(service: "Twinkle-1234", key: SessionSecret.random().base64url, token: Net.randomToken(), name: "iPhone")
        XCTAssertEqual(PairingInfo.decode(try info.encoded()), info)
    }

    func testRejectsForeignOrBrokenPayloads() {
        XCTAssertNil(PairingInfo.decode("not json"))
        XCTAssertNil(PairingInfo.decode(#"{"v":1,"kind":"ios","service":"s","key":"short","token":"t","name":"n"}"#))
        XCTAssertNil(PairingInfo.decode(#"{"v":1,"ssid":"DIRECT-xy","pass":"p","ip":"192.168.49.1","port":48080,"token":"t","name":"n"}"#))
    }

    func testSecretBase64urlRoundTrip() {
        let s = SessionSecret.random()
        XCTAssertEqual(SessionSecret(base64url: s.base64url), s)
        XCTAssertFalse(s.base64url.contains("="))
    }
}

final class QuickHashTests: XCTestCase {
    func testSmallAndLargeFilesHashAndDiffer() throws {
        let dir = FileManager.default.temporaryDirectory
        let a = dir.appendingPathComponent("qh-a-\(UUID().uuidString)")
        let b = dir.appendingPathComponent("qh-b-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try Data(repeating: 1, count: 500_000).write(to: a)
        var other = Data(repeating: 1, count: 500_000)
        other[250_000] = 2 // inside the middle sample window
        try other.write(to: b)

        let ha = try QuickHash.of(url: a)
        XCTAssertTrue(ha.hasPrefix("q2:"))
        XCTAssertEqual(ha, try QuickHash.of(url: a))
        XCTAssertNotEqual(ha, try QuickHash.of(url: b))
    }
}
