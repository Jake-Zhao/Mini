import XCTest
@testable import JakeCore

/// Replay vectors are real frames from the 2026-12-01 drive log
/// (obd-log-20261201-190759.log, F56 + Vgate, build 2026-11-10 fix2).
final class GearDecoderTests: XCTestCase {

    // MARK: DA2E payloads actually seen on the car

    func testParkPayload() {
        XCTAssertEqual(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x00, 0x00]), .park)
    }
    func testReversePayload() {
        XCTAssertEqual(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x01, 0x01]), .reverse)
    }
    func testNeutralPredicted() {
        // Not sampled in the 2026-12-01 log (driver never paused in N);
        // predicted by the enum structure 0=P, 1=R, 3=D1.
        XCTAssertEqual(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x02, 0x02]), .neutral)
    }
    func testDriveGearsFromLog() {
        // (position byte, expected forward gear) — all observed in D driving.
        let cases: [(UInt8, Int)] = [(3, 1), (4, 2), (5, 3), (6, 4), (7, 5), (8, 6)]
        for (a, g) in cases {
            XCTAssertEqual(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, a, 0x03]), .forward(g), "A=\(a)")
        }
    }
    func testSeventhGearPredicted() {
        // Like N, D7 is inferred from the enum, not a Dec 1 on-car sample.
        XCTAssertEqual(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x09, 0x03]), .forward(7))
    }
    func testOutOfRangePositionRejected() {
        XCTAssertNil(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x0A, 0x03]))
        XCTAssertNil(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0xFF, 0x03]))
    }
    func testMalformedPayloadsRejected() {
        XCTAssertNil(F56GearDecoder.decode(payload: [0x62, 0xDA, 0x2E, 0x08]))            // too short
        XCTAssertNil(F56GearDecoder.decode(payload: [0x61, 0xDA, 0x2E, 0x08, 0x03]))     // wrong service byte
        XCTAssertNil(F56GearDecoder.decode(payload: [0x62, 0xD0, 0x31, 0x08, 0x03]))     // wrong DID
        XCTAssertNil(F56GearDecoder.decode(payload: []))
    }
    func testNegativeResponses() {
        // The two NRCs this ECU returns for D031; decoder must not read them as gears.
        XCTAssertTrue(F56GearDecoder.isNegativeResponse(payload: [0x7F, 0x22, 0x31]))
        XCTAssertTrue(F56GearDecoder.isNegativeResponse(payload: [0x7F, 0x63, 0x11]))
        XCTAssertNil(F56GearDecoder.decode(payload: [0x7F, 0x22, 0x31]))
        XCTAssertFalse(F56GearDecoder.isNegativeResponse(payload: [0x62, 0xDA, 0x2E, 0x08, 0x03]))
    }

    // MARK: ELM ATH1 frame parsing (raw lines from the log)

    func testParseMode01Frame() {
        let f = ELMFrameParser.parse(line: "7E806410C14420D38")
        XCTAssertEqual(f?.id, "7E8")
        XCTAssertEqual(f?.payload, [0x41, 0x0C, 0x14, 0x42, 0x0D, 0x38])
    }
    func testParseDA2EFrame() {
        let f = ELMFrameParser.parse(line: "618F10562DA2E0803")
        XCTAssertEqual(f?.id, "618")
        XCTAssertEqual(f?.payload, [0x62, 0xDA, 0x2E, 0x08, 0x03])
        XCTAssertEqual(f.flatMap { F56GearDecoder.decode(payload: $0.payload) }, .forward(6))
    }
    func testParseNegativeResponseFrame() {
        let f = ELMFrameParser.parse(line: "663F1037F2231")
        XCTAssertEqual(f?.payload, [0x7F, 0x22, 0x31])
    }
    func testParseRejectsNonFrames() {
        for line in ["OK", "NO DATA", "?", "ELM327 v2.3", "", "SEARCHING..."] {
            XCTAssertNil(ELMFrameParser.parse(line: line), line)
        }
    }
    func testFramesInMultiECUResponse() {
        // One real 010C0D response: three ECUs answer; first frame wins downstream.
        let raw = "7E806410C14420D38\r7E906410C14580D3B\r7EF06410C14500D3B\r\r>"
        let frames = ELMFrameParser.frames(in: raw)
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames.first.flatMap { Mode01Decoder.decodeCombined(payload: $0.payload) }?.rpm, 1296.5)
        XCTAssertEqual(frames.first.flatMap { Mode01Decoder.decodeCombined(payload: $0.payload) }?.speedKph, 56.0)
    }

    // MARK: Mode01 combined decode

    func testCombinedDecode() {
        let v = Mode01Decoder.decodeCombined(payload: [0x41, 0x0C, 0x14, 0x42, 0x0D, 0x38])
        XCTAssertEqual(v?.rpm, 1296.5)
        XCTAssertEqual(v?.speedKph, 56.0)
    }
    func testCombinedDecodeZero() {
        let v = Mode01Decoder.decodeCombined(payload: [0x41, 0x0C, 0x00, 0x00, 0x0D, 0x00])
        XCTAssertEqual(v?.rpm, 0.0)
        XCTAssertEqual(v?.speedKph, 0.0)
    }
    func testCombinedRejectsWrongShape() {
        XCTAssertNil(Mode01Decoder.decodeCombined(payload: [0x41, 0x0D, 0x38]))
        XCTAssertNil(Mode01Decoder.decodeCombined(payload: [0x41, 0x0C, 0x14, 0x42, 0x0C, 0x38]))
    }
}
