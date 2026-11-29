import XCTest
@testable import LUNAOxygenBridge

final class TouchInjectionTrackerTests: XCTestCase {
    func testParsesFourFaderPitchBendChannels() {
        XCTAssertEqual(PitchBendParser.channels(in: [0xE0, 0x00, 0x40]), [0])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE1, 0x00, 0x40]), [1])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE2, 0x00, 0x40]), [2])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE3, 0x00, 0x40]), [3])
    }

    func testTouchOnOnceThenTouchOffAfterLatestMovement() {
        var state = FaderTouchState()

        let first = state.registerMovement(on: 0)
        XCTAssertEqual(first.touchOn, [0x90, 0x68, 0x7F])
        let second = state.registerMovement(on: 0)
        XCTAssertNil(second.touchOn)
        XCTAssertNil(state.release(channel: 0, generation: first.generation))
        XCTAssertEqual(state.release(channel: 0, generation: second.generation), [0x90, 0x68, 0x00])
    }

    func testNewMovementAfterReleaseStartsNewGesture() {
        var state = FaderTouchState()
        let first = state.registerMovement(on: 3)
        XCTAssertEqual(state.release(channel: 3, generation: first.generation), [0x90, 0x6B, 0x00])
        XCTAssertEqual(state.registerMovement(on: 3).touchOn, [0x90, 0x6B, 0x7F])
    }

    func testParserIgnoresOtherMessagesAndHigherPitchBendChannels() {
        let bytes: [UInt8] = [0x90, 0x10, 0x7F, 0xE4, 0x00, 0x40, 0xB0, 0x20, 0x01]

        XCTAssertEqual(PitchBendParser.channels(in: bytes), [])
    }

    func testFindsMultipleFadersInOnePacket() {
        let bytes: [UInt8] = [0xE2, 0x00, 0x40, 0xE0, 0x00, 0x40]

        XCTAssertEqual(PitchBendParser.channels(in: bytes), [2, 0])
    }
}
