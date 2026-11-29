import CoreMIDI

private enum RecordArmFeedback {
    private static let noteOn = MIDIStatusByte.channelOneStatus(.noteOn)
    private static let noteOff = MIDIStatusByte.channelOneStatus(.noteOff)
    private static let trackNotes: ClosedRange<UInt8> = 0...7
    private static let noteMessageLength = 3

    static func removing(from bytes: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
        guard let first = bytes.first, MIDIStatusByte.startsNonSysExPacket(first) else { return nil }

        // CoreMIDI supplies complete messages without running status. Match a
        // channel-one note status followed by the two data bytes of a track LED.
        var retained: [UInt8]?
        var start = 0
        var index = 0
        while index + noteMessageLength <= bytes.count {
            let status = bytes[index]
            if (status == noteOn || status == noteOff),
               trackNotes.contains(bytes[index + 1]),
               bytes[index + 2] & MIDIStatusByte.statusBit == 0 {
                if retained == nil { retained = [] }
                retained?.append(contentsOf: bytes[start..<index])
                index += noteMessageLength
                start = index
            } else {
                index += 1
            }
        }
        retained?.append(contentsOf: bytes[start...])
        return retained
    }
}

func withFilteredRecordArmFeedback(
    in list: UnsafePointer<MIDIPacketList>,
    _ send: (UnsafePointer<MIDIPacketList>) -> Void
) {
    var edits: [Int: [UInt8]] = [:]
    var index = 0
    forEachPacket(in: list) { bytes, _ in
        edits[index] = RecordArmFeedback.removing(from: bytes)
        index += 1
    }
    guard !edits.isEmpty else {
        send(list)
        return
    }

    // Removing bytes cannot grow the list beyond CoreMIDI's packet list limit.
    let capacity = 65_536
    let storage = UnsafeMutableRawPointer.allocate(
        byteCount: capacity, alignment: MemoryLayout<MIDIPacketList>.alignment
    )
    defer { storage.deallocate() }
    let filtered = storage.bindMemory(to: MIDIPacketList.self, capacity: 1)
    var current = MIDIPacketListInit(filtered)
    index = 0
    forEachPacket(in: list) { bytes, timestamp in
        func append(_ bytes: UnsafeBufferPointer<UInt8>) {
            guard let start = bytes.baseAddress, !bytes.isEmpty else { return }
            current = MIDIPacketListAdd(filtered, capacity, current, timestamp, bytes.count, start)
        }
        if let retained = edits[index] {
            retained.withUnsafeBufferPointer(append)
        } else {
            append(bytes)
        }
        index += 1
    }

    if filtered.pointee.numPackets > 0 { send(filtered) }
}
