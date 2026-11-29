import CoreMIDI
import XCTest
@testable import LUNAOxygenBridge

final class CoreMIDIIOTests: XCTestCase {
    func testReadsEntireVariableLengthPacket() {
        let message: [UInt8] = [0x90, 0x20, 0x7F]
        let bytes = Array(Array(repeating: message, count: 100).joined()) + [0xE3, 0x00, 0x40]
        let bufferSize = 512
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: bufferSize, alignment: MemoryLayout<MIDIPacketList>.alignment
        )
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let first = MIDIPacketListInit(list)
        bytes.withUnsafeBufferPointer { buffer in
            _ = MIDIPacketListAdd(list, bufferSize, first, 42, buffer.count, buffer.baseAddress!)
        }

        var packetCount = 0
        forEachPacket(in: list) { packetBytes, timestamp in
            packetCount += 1
            XCTAssertEqual(Array(packetBytes), bytes)
            XCTAssertEqual(timestamp, 42)
            XCTAssertEqual(PitchBendParser.channels(in: packetBytes), [3])
        }
        XCTAssertEqual(packetCount, 1)
    }
}
