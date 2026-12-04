import XCTest
@testable import Twinkle

final class ProtocolTests: XCTestCase {
    func testHeaderRoundTripIsBigEndian() {
        let h = FrameHeader(type: WireProtocol.FrameType.data.rawValue, flags: WireProtocol.Flag.lastChunk,
                            fileId: 7, offset: 5 * WireProtocol.chunkSize, length: 1234)
        let bytes = h.encoded()
        XCTAssertEqual(bytes.count, FrameHeader.byteCount)
        XCTAssertEqual(Array(bytes.prefix(6)), [4, 1, 0, 0, 0, 7])
        XCTAssertEqual(FrameHeader.decode(bytes), h)
    }

    func testShortHeaderIsRejected() {
        XCTAssertNil(FrameHeader.decode(Data(repeating: 0, count: 17)))
    }

    func testOffsetsAbove4GiBDoNotWrap() {
        let index = 2_000 // 8,000 MiB
        let off = ChunkMath.offset(of: index)
        XCTAssertEqual(off, 8_388_608_000)
        XCTAssertEqual(ChunkMath.index(of: off), index)
        let h = FrameHeader(type: 4, flags: 0, fileId: 1, offset: off, length: 0)
        XCTAssertEqual(FrameHeader.decode(h.encoded())?.offset, off)
    }

    func testChunkCountAndLastChunkLength() {
        let size = WireProtocol.chunkSize * 2 + 10
        XCTAssertEqual(WireProtocol.chunkCount(size: 0), 1)
        XCTAssertEqual(WireProtocol.chunkCount(size: size), 3)
        XCTAssertEqual(ChunkMath.length(size: size, index: 2), 10)
        XCTAssertEqual(ChunkMath.length(size: size, index: 3), 0)
    }

    func testWriteAllowedOnlyOnBoundaryInsideFile() {
        let size = WireProtocol.chunkSize + 100
        XCTAssertTrue(ChunkMath.writeAllowed(size: size, offset: WireProtocol.chunkSize, length: 100))
        XCTAssertFalse(ChunkMath.writeAllowed(size: size, offset: 1, length: 10))
        XCTAssertFalse(ChunkMath.writeAllowed(size: size, offset: WireProtocol.chunkSize, length: 101))
        XCTAssertFalse(ChunkMath.writeAllowed(size: size, offset: -WireProtocol.chunkSize, length: 0))
    }

    /// The Android app sends `missing` as {"3":[0,1]}; it must decode here.
    func testNeedResponseDecodesAndroidJson() throws {
        let json = #"{"accepted":true,"streams":6,"receiverName":"Pixel","missing":{"3":[0,1]},"reason":null}"#
        let need = try JSONDecoder().decode(NeedResponse.self, from: Data(json.utf8))
        XCTAssertEqual(need.chunks(for: 3), [0, 1])
        XCTAssertNil(need.chunks(for: 4))
    }

    func testPcPageIsBundled() {
        // Unit tests run hosted in the app, so Bundle.main is the app bundle.
        XCTAssertNotNil(Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "pc"))
    }
}
