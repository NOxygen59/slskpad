import XCTest
@testable import SoulseekKit

final class WireTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        let digits = s.split(whereSeparator: \.isWhitespace)
        return Data(digits.compactMap { UInt8($0, radix: 16) })
    }

    /// The login example of the protocol documentation, byte for byte (major version 177).
    func testLoginMatchesTheDocumentation() {
        let expected = hex("""
            48 00 00 00 01 00 00 00 08 00 00 00 75 73 65 72 6e 61 6d 65 08 00 00 00 70 61 73 73 77 6f 72 64 b1 00 00 00 20 00
            00 00 64 35 31 63 39 61 37 65 39 33 35 33 37 34 36 61 36 30 32 30 66 39 36 30 32 64 34 35 32 39 32 39 01 00 00 00
            """)
        XCTAssertEqual(ServerRequest.login(username: "username", password: "password").encoded(), expected)
    }

    func testIntegersAreLittleEndian() throws {
        var w = MessageWriter()
        w.u32(0x0102_0304)
        w.u64(0x0102_0304_0506_0708)
        w.i32(-2)
        XCTAssertEqual(Array(w.data), [4, 3, 2, 1, 8, 7, 6, 5, 4, 3, 2, 1, 0xfe, 0xff, 0xff, 0xff])
        var r = MessageReader(w.data)
        XCTAssertEqual(try r.u32(), 0x0102_0304)
        XCTAssertEqual(try r.u64(), 0x0102_0304_0506_0708)
        XCTAssertEqual(try r.i32(), -2)
        XCTAssertThrowsError(try r.u8())
    }

    func testStringsReadUTF8ElseLatin1() throws {
        var w = MessageWriter()
        w.string("Beyoncé – Déjà vu")
        w.bytes(Data([0x43, 0x61, 0x66, 0xe9]))  // "Café" in Latin-1, invalid UTF-8
        var r = MessageReader(w.data)
        XCTAssertEqual(try r.string(), "Beyoncé – Déjà vu")
        XCTAssertEqual(try r.string(), "Café")
    }

    func testHostileLengthsAreRefused() {
        var w = MessageWriter()
        w.u32(UInt32.max)
        var r = MessageReader(w.data)
        XCTAssertThrowsError(try r.string())
        var short = MessageReader(Data([5, 0, 0, 0, 0x41]))
        XCTAssertThrowsError(try short.string())
    }

    func testZlibRoundTripAndLimits() throws {
        let text = Data(String(repeating: "Soulseek ", count: 10_000).utf8)
        let packed = Zlib.compress(text)
        XCTAssertLessThan(packed.count, text.count / 10)
        XCTAssertEqual(try Zlib.decompress(packed), text)
        XCTAssertThrowsError(try Zlib.decompress(packed, limit: 1000))
        XCTAssertThrowsError(try Zlib.decompress(Data([1, 2, 3, 4, 5])))
        XCTAssertThrowsError(try Zlib.decompress(packed.prefix(packed.count / 2)))
    }

    func testIPAddressesComeMostSignificantByteFirst() {
        XCTAssertEqual(ipString(0x7f00_0001), "127.0.0.1")
        XCTAssertEqual(ipString(0xc0a8_0102), "192.168.1.2")
    }

    func testSearchResponseRoundTrip() throws {
        let response = SearchResponse(
            username: "alice", token: 42,
            files: [
                SharedFileEntry(path: "@@music\\Artist\\Album\\01 Song.flac", size: 31_337_000, attributes: FileAttributes(duration: 215, sampleRate: 44100, bitDepth: 16)),
                SharedFileEntry(path: "@@music\\Artist\\Album\\02 Song.mp3", size: 7_000_000, fileExtension: "mp3", attributes: FileAttributes(bitrate: 320, duration: 180, vbr: false)),
            ],
            slotFree: true, averageSpeed: 1_000_000, queueLength: 3)
        let frame = PeerMessage.fileSearchResponse(response).encoded()
        var outer = MessageReader(frame)
        XCTAssertEqual(Int(try outer.u32()), frame.count - 4)
        guard case let .fileSearchResponse(decoded) = try PeerMessage.decode(outer.rest()) else {
            return XCTFail("not a search response")
        }
        XCTAssertEqual(decoded, response)
        XCTAssertEqual(decoded.files[0].name, "01 Song.flac")
        XCTAssertEqual(decoded.files[0].folder, "@@music\\Artist\\Album")
        XCTAssertTrue(decoded.files[0].isLossless)
        XCTAssertFalse(decoded.files[1].isLossless)
    }

    func testShareListRoundTripMakesFullPaths() throws {
        let dirs = [SharedDirectory(path: "@@music\\A", files: [SharedFileEntry(path: "@@music\\A\\x.mp3", size: 1)])]
        var outer = MessageReader(PeerMessage.sharedFileListResponse(public: dirs, private: []).encoded())
        _ = try outer.u32()
        guard case let .sharedFileListResponse(pub, priv) = try PeerMessage.decode(outer.rest()) else {
            return XCTFail("not a share list")
        }
        XCTAssertEqual(pub, dirs)
        XCTAssertTrue(priv.isEmpty)
    }

    func testTransferMessages() throws {
        func roundTrip(_ m: PeerMessage) throws -> PeerMessage {
            var r = MessageReader(m.encoded())
            _ = try r.u32()
            return try PeerMessage.decode(r.rest())
        }
        guard case let .transferRequest(direction, token, filename, size) = try roundTrip(.transferRequest(direction: 1, token: 7, filename: "a\\b.flac", size: 123)) else {
            return XCTFail()
        }
        XCTAssertEqual(direction, 1)
        XCTAssertEqual(token, 7)
        XCTAssertEqual(filename, "a\\b.flac")
        XCTAssertEqual(size, 123)
        guard case let .transferResponse(_, allowed, _, reason) = try roundTrip(.transferResponse(token: 7, allowed: false, size: nil, reason: "Queued")) else {
            return XCTFail()
        }
        XCTAssertFalse(allowed)
        XCTAssertEqual(reason, "Queued")
    }

    func testServerEventsDecode() throws {
        var w = MessageWriter()
        w.u32(18)
        w.string("bob")
        w.string("F")
        w.u32(0x0a00_0005)
        w.u32(2234)
        w.u32(99)
        w.bool(false)
        XCTAssertEqual(try ServerEvent.decode(w.data), .connectToPeer(username: "bob", type: "F", ip: "10.0.0.5", port: 2234, token: 99))
        var fail = MessageWriter()
        fail.u32(1)
        fail.bool(false)
        fail.string("INVALIDUSERNAME")
        fail.string("Nick too long.")
        XCTAssertEqual(try ServerEvent.decode(fail.data), .loginFailed(reason: "INVALIDUSERNAME", detail: "Nick too long."))
    }

    func testDistributedSearch() throws {
        var w = MessageWriter()
        w.u8(3)
        w.u32(49)
        w.string("carol")
        w.u32(5)
        w.string("aphex twin")
        XCTAssertEqual(try DistributedMessage.decode(w.data), .search(username: "carol", token: 5, query: "aphex twin"))
    }

    func testSafeLocalNames() {
        XCTAssertEqual(SoulseekPath.safeLocalName("../../etc/passwd"), "_.._etc_passwd")
        XCTAssertEqual(SoulseekPath.safeLocalName(".."), "fichier")
        XCTAssertEqual(SoulseekPath.safeLocalName("01 Intro.flac"), "01 Intro.flac")
        XCTAssertEqual(SoulseekPath.safeLocalName("a\u{0}b"), "a_b")
    }
}
