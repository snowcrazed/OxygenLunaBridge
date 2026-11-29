import CoreMIDI
import XCTest
@testable import LUNAOxygenBridge

final class RecordArmFeedbackTests: XCTestCase {
    func testFiltersTrackRecordFeedbackAndKeepsOtherMessagesAndTimestamps() {
        let firstPacket: [UInt8] = [
            0x90, 0x00, 0x7F,  // Track record LED on
            0x90, 0x10, 0x7F,  // Mute LED
            0x90, 0x07, 0x00,  // Track record LED off
            0x91, 0x00, 0x7F,  // Another MIDI channel
            0x80, 0x03, 0x00,  // Track record LED off using Note Off
            0x90, 0x5F, 0x7F   // Transport record LED
        ]
        let sysEx: [UInt8] = [0xF0, 0x00, 0x00, 0x66, 0x14, 0xF7]
        withPackets([(42, firstPacket), (55, sysEx)]) { original in
            var actual: [[UInt8]] = []
            var timestamps: [MIDITimeStamp] = []
            withFilteredRecordArmFeedback(in: original) { filtered in
                forEachPacket(in: filtered) { bytes, time in
                    actual.append(Array(bytes))
                    timestamps.append(time)
                }
            }

            XCTAssertEqual(actual, [[0x90, 0x10, 0x7F, 0x91, 0x00, 0x7F, 0x90, 0x5F, 0x7F], sysEx])
            XCTAssertEqual(timestamps, [42, 55])
        }
    }

    func testSuppressesPacketListContainingOnlyTrackRecordFeedback() {
        withPackets([(42, [0x90, 0x00, 0x7F]), (55, [0x90, 0x00, 0x00])]) { original in
            withFilteredRecordArmFeedback(in: original) { _ in
                XCTFail("Record-arm LED feedback must not be sent to the Oxygen")
            }
        }
    }

    func testPassesThroughOriginalListWhenThereIsNoTrackRecordFeedback() {
        withPackets([(42, [0xE0, 0x00, 0x40])]) { original in
            var didSend = false
            withFilteredRecordArmFeedback(in: original) { outgoing in
                didSend = true
                XCTAssertEqual(outgoing, UnsafePointer(original))
            }
            XCTAssertTrue(didSend)
        }
    }

    private func withPackets(
        _ packets: [(MIDITimeStamp, [UInt8])],
        _ body: (UnsafePointer<MIDIPacketList>) -> Void
    ) {
        let capacity = 1024
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: capacity, alignment: MemoryLayout<MIDIPacketList>.alignment
        )
        defer { storage.deallocate() }
        let list = storage.bindMemory(to: MIDIPacketList.self, capacity: 1)
        var packet = MIDIPacketListInit(list)
        for (timestamp, bytes) in packets {
            bytes.withUnsafeBufferPointer {
                packet = MIDIPacketListAdd(list, capacity, packet, timestamp, $0.count, $0.baseAddress!)
            }
        }
        body(list)
    }
}
