import Dispatch
import XCTest
@testable import LUNAOxygenBridge

final class FaderTouchTests: XCTestCase {
    func testParsesFourFaderPitchBendChannels() {
        XCTAssertEqual(PitchBendParser.channels(in: [0xE0, 0x00, 0x40]), [0])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE1, 0x00, 0x40]), [1])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE2, 0x00, 0x40]), [2])
        XCTAssertEqual(PitchBendParser.channels(in: [0xE3, 0x00, 0x40]), [3])
    }

    func testTouchOnOnceThenTouchOffAfterLatestMovement() {
        var state = FaderTouchState()

        let originalDeadline = DispatchTime(uptimeNanoseconds: 100)
        let laterDeadline = DispatchTime(uptimeNanoseconds: 200)
        XCTAssertEqual(state.registerMovement(on: 0, releaseAt: originalDeadline), [0x90, 0x68, 0x7F])
        XCTAssertNil(state.registerMovement(on: 0, releaseAt: laterDeadline))
        XCTAssertEqual(state.nextRelease, laterDeadline)
        XCTAssertEqual(state.release(through: originalDeadline), [])
        XCTAssertEqual(state.release(through: laterDeadline), [[0x90, 0x68, 0x00]])
        XCTAssertNil(state.nextRelease)
    }

    func testNewMovementAfterReleaseStartsNewGesture() {
        var state = FaderTouchState()
        let deadline = DispatchTime(uptimeNanoseconds: 100)
        _ = state.registerMovement(on: 3, releaseAt: deadline)
        XCTAssertEqual(state.release(through: deadline), [[0x90, 0x6B, 0x00]])
        XCTAssertEqual(state.registerMovement(on: 3, releaseAt: deadline + 1), [0x90, 0x6B, 0x7F])
    }

    func testFadersReleaseIndependently() {
        var state = FaderTouchState()
        let first = DispatchTime(uptimeNanoseconds: 100)
        let second = DispatchTime(uptimeNanoseconds: 200)
        _ = state.registerMovement(on: 1, releaseAt: first)
        _ = state.registerMovement(on: 2, releaseAt: second)

        XCTAssertEqual(state.nextRelease, first)
        XCTAssertEqual(state.release(through: first), [[0x90, 0x69, 0x00]])
        XCTAssertEqual(state.nextRelease, second)
        XCTAssertEqual(state.release(through: .distantFuture), [[0x90, 0x6A, 0x00]])
        XCTAssertNil(state.nextRelease)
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
