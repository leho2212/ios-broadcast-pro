import XCTest
@testable import BroadcastCore

final class CodecUtilTests: XCTestCase {
    func testSplitAnnexBWithMixedStartCodes() {
        let d: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 9, 9]
        let nals = H264.splitAnnexB(d)
        XCTAssertEqual(nals.map(H264.nalType), [7, 8, 5])
        XCTAssertEqual(nals[0], [0x67, 1, 2])
    }

    func testAvccToAnnexB() {
        let avcc: [UInt8] = [0, 0, 0, 3, 0x65, 1, 2, 0, 0, 0, 2, 0x41, 7]
        let out = avcc.withUnsafeBytes { H264.avccToAnnexB($0) }
        XCTAssertEqual(out, [0, 0, 0, 1, 0x65, 1, 2, 0, 0, 0, 1, 0x41, 7])
    }

    func testAudioSpecificConfigAacLc() {
        // 48 kHz estéreo AAC-LC = 0x11 0x90 (valor de referencia conocido).
        XCTAssertEqual(Aac.audioSpecificConfig(sampleRate: 48000, channels: 2), [0x11, 0x90])
        let p = Aac.parseAudioSpecificConfig([0x11, 0x90])
        XCTAssertEqual(p.sampleRate, 48000); XCTAssertEqual(p.channels, 2)
        XCTAssertEqual(Aac.audioSpecificConfig(sampleRate: 44100, channels: 2), [0x12, 0x10])
    }

    func testCrc32MpegKnownVector() {
        // CRC-32/MPEG-2 de "123456789" = 0x0376E6E7.
        XCTAssertEqual(Crc32Mpeg.compute(Array("123456789".utf8)), 0x0376_E6E7)
    }

    func testRtpTimestampConversion() {
        XCTAssertEqual(usToRtp(1_000_000, clockRate: 90_000), 90_000)
        XCTAssertEqual(usToRtp(1_000_000, clockRate: 48_000), 48_000)
    }

    func testAdtsHeaderMatchesFfmpeg() throws {
        try TestMedia.requireFfmpeg()
        let d = TestMedia.bytes(TestMedia.aacFile)
        let len = (Int(d[3] & 3) << 11) | (Int(d[4]) << 3) | (Int(d[5] & 0xE0) >> 5)
        let ours = Aac.adtsHeader(payloadLength: len - 7, sampleRate: 48000, channels: 2)
        XCTAssertEqual(Array(d[0..<5]), Array(ours[0..<5]))
    }

    func testSpsResolutionFromRealStream() throws {
        try TestMedia.requireFfmpeg()
        let cfg = TestMedia.videoConfig()
        XCTAssertEqual(cfg.width, 1280)
        XCTAssertEqual(cfg.height, 720)
        XCTAssertEqual(H264.profileLevelId(cfg.sps), "64001F")
    }

    func testRtspUriPath() {
        XCTAssertEqual(RtspServer.uriPath("rtsp://10.0.0.5:8554/live/trackID=1"), "live/trackID=1")
        XCTAssertEqual(RtspServer.uriPath("rtsp://10.0.0.5:8554/live?x=1"), "live")
        XCTAssertEqual(RtspServer.uriPath("*"), "")
    }
}
