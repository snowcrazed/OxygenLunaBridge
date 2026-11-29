import CoreMIDI
import Darwin
import Foundation

enum MIDIStatusByte {
    static let statusBit: UInt8 = 0x80
    private static let startOfExclusive = UInt8(MIDISystemStatus.statusStartOfExclusive.rawValue)
    private static let endOfExclusive = UInt8(MIDISystemStatus.statusEndOfExclusive.rawValue)
    private static let channelBitCount = 4

    static func startsNonSysExPacket(_ byte: UInt8) -> Bool {
        byte & statusBit != 0 && byte != startOfExclusive && byte != endOfExclusive
    }

    static func channelOneStatus(_ status: MIDICVStatus) -> UInt8 {
        UInt8(status.rawValue) << channelBitCount
    }
}

struct EndpointInfo {
    let endpoint: MIDIEndpointRef
    let name: String
    let entityName: String
    let deviceName: String

    var diagnosticName: String {
        "\(name) [device: \(deviceName.isEmpty ? "unknown" : deviceName), entity: \(entityName.isEmpty ? "unknown" : entityName)]"
    }
}

func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw BridgeError.coreMIDI(operation, status) }
}

func configureVirtualEndpoint(
    _ endpoint: MIDIEndpointRef,
    name: String,
    uniqueID: MIDIUniqueID
) throws {
    try check(
        MIDIObjectSetIntegerProperty(endpoint, kMIDIPropertyUniqueID, uniqueID),
        "set \(name) unique ID"
    )
    try check(
        MIDIObjectSetStringProperty(endpoint, kMIDIPropertyName, name as CFString),
        "set \(name) endpoint name"
    )
}

private func midiObjectName(_ object: MIDIObjectRef, property: CFString) -> String {
    var value: Unmanaged<CFString>?
    guard MIDIObjectGetStringProperty(object, property, &value) == noErr,
          let name = value?.takeRetainedValue() else {
        return ""
    }
    return name as String
}

private func endpointInfo(_ endpoint: MIDIEndpointRef) -> EndpointInfo {
    var entity = MIDIEntityRef()
    var device = MIDIDeviceRef()
    MIDIEndpointGetEntity(endpoint, &entity)
    if entity != 0 { MIDIEntityGetDevice(entity, &device) }

    let displayName = midiObjectName(endpoint, property: kMIDIPropertyDisplayName)
    let endpointName = midiObjectName(endpoint, property: kMIDIPropertyName)
    return EndpointInfo(
        endpoint: endpoint,
        name: displayName.isEmpty ? (endpointName.isEmpty ? "Unnamed endpoint" : endpointName) : displayName,
        entityName: entity == 0 ? "" : midiObjectName(entity, property: kMIDIPropertyName),
        deviceName: device == 0 ? "" : midiObjectName(device, property: kMIDIPropertyName)
    )
}

func allSources() -> [EndpointInfo] {
    (0..<MIDIGetNumberOfSources()).compactMap { index in
        let endpoint = MIDIGetSource(index)
        return endpoint == 0 ? nil : endpointInfo(endpoint)
    }
}

func allDestinations() -> [EndpointInfo] {
    (0..<MIDIGetNumberOfDestinations()).compactMap { index in
        let endpoint = MIDIGetDestination(index)
        return endpoint == 0 ? nil : endpointInfo(endpoint)
    }
}

func selectEndpoint(
    kind: String,
    deviceQuery: String,
    endpointQuery: String,
    endpoints: [EndpointInfo]
) throws -> EndpointInfo {
    let deviceEndpoints = endpoints.filter {
        $0.deviceName.localizedCaseInsensitiveContains(deviceQuery) ||
            $0.name.localizedCaseInsensitiveContains(deviceQuery)
    }
    guard !deviceEndpoints.isEmpty else {
        throw BridgeError.endpointNotFound(
            kind: kind,
            query: "\(deviceQuery) / \(endpointQuery)",
            available: endpoints.map(\.diagnosticName)
        )
    }

    let exactMatches = deviceEndpoints.filter {
        $0.name.caseInsensitiveCompare(endpointQuery) == .orderedSame ||
            $0.entityName.caseInsensitiveCompare(endpointQuery) == .orderedSame
    }
    if exactMatches.count == 1 { return exactMatches[0] }

    let matches = deviceEndpoints.filter {
        $0.name.localizedCaseInsensitiveContains(endpointQuery) ||
            $0.entityName.localizedCaseInsensitiveContains(endpointQuery)
    }
    if matches.isEmpty {
        throw BridgeError.endpointNotFound(
            kind: kind,
            query: "\(deviceQuery) / \(endpointQuery)",
            available: deviceEndpoints.map(\.diagnosticName)
        )
    }
    if matches.count > 1 {
        throw BridgeError.endpointAmbiguous(
            kind: kind,
            query: "\(deviceQuery) / \(endpointQuery)",
            matches: matches.map(\.diagnosticName)
        )
    }
    return matches[0]
}

func forEachPacket(
    in packetList: UnsafePointer<MIDIPacketList>,
    _ body: (UnsafeBufferPointer<UInt8>, MIDITimeStamp) -> Void
) {
    let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \MIDIPacketList.packet)!
    let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \MIDIPacket.data)!
    var packet = UnsafeRawPointer(packetList)
        .advanced(by: packetOffset)
        .assumingMemoryBound(to: MIDIPacket.self)

    for _ in 0..<packetList.pointee.numPackets {
        let data = UnsafeRawPointer(packet).advanced(by: dataOffset).assumingMemoryBound(to: UInt8.self)
        let bytes = UnsafeBufferPointer(start: data, count: Int(packet.pointee.length))
        body(bytes, packet.pointee.timeStamp)
        packet = UnsafePointer(MIDIPacketNext(UnsafeMutablePointer(mutating: packet)))
    }
}

func logPacket(_ direction: String, _ bytes: some Collection<UInt8>) {
    let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    print("\(direction): \(hex)")
    fflush(stdout)
}

func printEndpoints() {
    print("MIDI sources (hardware/app -> bridge):")
    for endpoint in allSources() { print("  - \(endpoint.diagnosticName)") }
    print("\nMIDI destinations (bridge -> hardware/app):")
    for endpoint in allDestinations() { print("  - \(endpoint.diagnosticName)") }
}
