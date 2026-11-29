import CoreMIDI
import Dispatch

private enum MCUFader {
    private static let count: UInt8 = 4
    private static let firstPitchBendStatus = MIDIStatusByte.channelOneStatus(.pitchBend)
    private static let noteOnChannelOne = MIDIStatusByte.channelOneStatus(.noteOn)
    private static let firstTouchNote: UInt8 = 0x68
    static let pitchBendStatuses = firstPitchBendStatus..<(firstPitchBendStatus + count)
    static let touchedVelocity: UInt8 = 0x7F
    static let releasedVelocity: UInt8 = 0x00

    static func touchMessage(for channel: UInt8, velocity: UInt8) -> [UInt8] {
        [noteOnChannelOne, firstTouchNote + channel, velocity]
    }
}

struct PitchBendParser {
    static func channels(in bytes: some Collection<UInt8>) -> [UInt8] {
        // CoreMIDI supplies complete messages without running status. A SysEx
        // packet can instead contain a continuation starting with a data byte.
        guard let first = bytes.first, MIDIStatusByte.startsNonSysExPacket(first) else { return [] }
        let statuses = MCUFader.pitchBendStatuses
        return bytes.compactMap { statuses.contains($0) ? $0 - statuses.lowerBound : nil }
    }
}

struct FaderTouchState {
    private var releaseDeadlines: [UInt8: DispatchTime] = [:]

    var nextRelease: DispatchTime? { releaseDeadlines.values.min() }

    mutating func registerMovement(on channel: UInt8, releaseAt deadline: DispatchTime) -> [UInt8]? {
        let previousDeadline = releaseDeadlines.updateValue(deadline, forKey: channel)
        guard previousDeadline == nil else { return nil }
        return MCUFader.touchMessage(for: channel, velocity: MCUFader.touchedVelocity)
    }

    mutating func release(through deadline: DispatchTime) -> [[UInt8]] {
        let idleFaders = releaseDeadlines.compactMap { channel, releaseAt in
            releaseAt <= deadline ? channel : nil
        }
        return idleFaders.sorted().map { channel in
            releaseDeadlines.removeValue(forKey: channel)
            return MCUFader.touchMessage(for: channel, velocity: MCUFader.releasedVelocity)
        }
    }
}
