import CoreFoundation
import CoreMIDI
import Darwin
import Foundation

private let defaultHardwareMatch = "Oxygen Pro Mini"
private let defaultEndpointMatch = "Mackie/HUI"
private let virtualInputName = "Oxygen Pro Mini LUNA In"
private let virtualOutputName = "Oxygen Pro Mini LUNA Out"
private let virtualInputUniqueID: MIDIUniqueID = 0x4C554E49
private let virtualOutputUniqueID: MIDIUniqueID = 0x4C554E4F
private let processLockPath = "/tmp/luna-oxygen-bridge.lock"

private struct Options {
    var deviceMatch = defaultHardwareMatch
    var sourceMatch = defaultEndpointMatch
    var destinationMatch = defaultEndpointMatch
    var listOnly = false
    var verbose = false
    var releaseDelayMilliseconds = 300

    static func parse() throws -> Options {
        var options = Options()
        var arguments = Array(CommandLine.arguments.dropFirst())

        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            switch argument {
            case "--device":
                guard !arguments.isEmpty else { throw BridgeError.usage("--device requires a value") }
                options.deviceMatch = arguments.removeFirst()
            case "--source":
                guard !arguments.isEmpty else { throw BridgeError.usage("--source requires a value") }
                options.sourceMatch = arguments.removeFirst()
            case "--destination":
                guard !arguments.isEmpty else { throw BridgeError.usage("--destination requires a value") }
                options.destinationMatch = arguments.removeFirst()
            case "--list":
                options.listOnly = true
            case "--verbose":
                options.verbose = true
            case "--daemon":
                break
            case "--release-ms":
                guard !arguments.isEmpty,
                      let value = Int(arguments.removeFirst()),
                      (50...2_000).contains(value) else {
                    throw BridgeError.usage("--release-ms requires a value from 50 through 2000")
                }
                options.releaseDelayMilliseconds = value
            case "--help", "-h":
                throw BridgeError.usage(nil)
            default:
                throw BridgeError.usage("unknown option: \(argument)")
            }
        }

        return options
    }
}

private enum BridgeError: Error, CustomStringConvertible {
    case coreMIDI(String, OSStatus)
    case endpointNotFound(kind: String, query: String, available: [String])
    case endpointAmbiguous(kind: String, query: String, matches: [String])
    case alreadyRunning
    case existingVirtualEndpoints([String])
    case usage(String?)

    var description: String {
        switch self {
        case let .coreMIDI(operation, status):
            return "\(operation) failed (CoreMIDI status \(status))"
        case let .endpointNotFound(kind, query, available):
            let names = available.isEmpty ? "  (none)" : available.map { "  - \($0)" }.joined(separator: "\n")
            return "No hardware MIDI \(kind) matched \"\(query)\". Available \(kind)s:\n\(names)"
        case let .endpointAmbiguous(kind, query, matches):
            return "More than one MIDI \(kind) matched \"\(query)\":\n\(matches.map { "  - \($0)" }.joined(separator: "\n"))\nUse --\(kind) with a more specific name."
        case .alreadyRunning:
            return "Another LUNA Oxygen Bridge instance is already running."
        case let .existingVirtualEndpoints(names):
            return "Existing LUNA Oxygen Bridge MIDI endpoints are already active:\n\(names.map { "  - \($0)" }.joined(separator: "\n"))\nQuit the older bridge process before starting this copy."
        case let .usage(message):
            let prefix = message.map { "Error: \($0)\n\n" } ?? ""
            return prefix + """
            Usage: luna-oxygen-bridge [options]

              --device NAME       Hardware device name (default Oxygen Pro Mini)
              --source NAME       Device source/entity (default Mackie/HUI)
              --destination NAME  Device destination/entity (default Mackie/HUI)
              --list              List MIDI endpoints and exit
              --verbose           Log forwarded packets and touch injection
              --daemon            Run the persistent bridge (the default)
              --release-ms N      Touch release delay in milliseconds (default 300)
              --help              Show this help
            """
        }
    }
}

private struct EndpointInfo {
    let endpoint: MIDIEndpointRef
    let name: String
    let entityName: String
    let deviceName: String

    var diagnosticName: String {
        "\(name) [device: \(deviceName.isEmpty ? "unknown" : deviceName), entity: \(entityName.isEmpty ? "unknown" : entityName)]"
    }
}

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw BridgeError.coreMIDI(operation, status) }
}

private func configureVirtualEndpoint(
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

private final class ProcessLock {
    private let fileDescriptor: Int32

    init() throws {
        fileDescriptor = open(processLockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fileDescriptor >= 0 else { throw BridgeError.coreMIDI("create process lock", OSStatus(errno)) }
        guard flock(fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(fileDescriptor)
            throw BridgeError.alreadyRunning
        }

        let state = "\(getpid()) daemon\n"
        guard ftruncate(fileDescriptor, 0) == 0,
              lseek(fileDescriptor, 0, SEEK_SET) >= 0,
              state.withCString({ write(fileDescriptor, $0, strlen($0)) }) == state.utf8.count else {
            flock(fileDescriptor, LOCK_UN)
            close(fileDescriptor)
            throw BridgeError.coreMIDI("write process lock", OSStatus(errno))
        }
    }

    deinit {
        ftruncate(fileDescriptor, 0)
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }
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

private func allSources() -> [EndpointInfo] {
    (0..<MIDIGetNumberOfSources()).compactMap { index in
        let endpoint = MIDIGetSource(index)
        return endpoint == 0 ? nil : endpointInfo(endpoint)
    }
}

private func allDestinations() -> [EndpointInfo] {
    (0..<MIDIGetNumberOfDestinations()).compactMap { index in
        let endpoint = MIDIGetDestination(index)
        return endpoint == 0 ? nil : endpointInfo(endpoint)
    }
}

private func selectEndpoint(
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

private final class BridgeState: @unchecked Sendable {
    let virtualSource: MIDIEndpointRef
    let outputPort: MIDIPortRef
    let hardwareDestination: MIDIEndpointRef
    let verbose: Bool
    private let stateLock = NSLock()
    private let releaseDelay: DispatchTimeInterval
    private let releaseQueue = DispatchQueue(label: "LUNA Oxygen Bridge fader release")
    private var touchState = FaderTouchState()
    private var acceptingMovement = true

    init(
        virtualSource: MIDIEndpointRef,
        outputPort: MIDIPortRef,
        hardwareDestination: MIDIEndpointRef,
        verbose: Bool,
        releaseDelayMilliseconds: Int
    ) {
        self.virtualSource = virtualSource
        self.outputPort = outputPort
        self.hardwareDestination = hardwareDestination
        self.verbose = verbose
        self.releaseDelay = .milliseconds(releaseDelayMilliseconds)
    }

    func receiveFromHardware(_ packetList: UnsafePointer<MIDIPacketList>) {
        forEachPacket(in: packetList) { packet in
            let bytes = bytes(in: packet)
            for channel in PitchBendParser.channels(in: bytes) {
                registerMovement(on: channel)
            }
            if verbose { logPacket("hardware -> LUNA", bytes) }
        }

        let status = MIDIReceived(virtualSource, packetList)
        if status != noErr { fputs("MIDIReceived failed: \(status)\n", stderr) }
    }

    func receiveFromLUNA(_ packetList: UnsafePointer<MIDIPacketList>) {
        if verbose {
            forEachPacket(in: packetList) { packet in
                logPacket("LUNA -> hardware", bytes(in: packet))
            }
        }

        let status = MIDISend(outputPort, hardwareDestination, packetList)
        if status != noErr { fputs("MIDISend failed: \(status)\n", stderr) }
    }

    func stopTouchInjection() {
        stateLock.lock()
        acceptingMovement = false
        stateLock.unlock()
    }

    private func registerMovement(on channel: UInt8) {
        stateLock.lock()
        guard acceptingMovement else {
            stateLock.unlock()
            return
        }
        let movement = touchState.registerMovement(on: channel)
        stateLock.unlock()

        if let touchOn = movement.touchOn { injectTouch(touchOn) }
        releaseQueue.asyncAfter(deadline: .now() + releaseDelay) { [weak self] in
            self?.releaseIfIdle(channel: channel, generation: movement.generation)
        }
    }

    private func releaseIfIdle(channel: UInt8, generation: UInt64) {
        stateLock.lock()
        let touchOff = acceptingMovement ? touchState.release(channel: channel, generation: generation) : nil
        stateLock.unlock()
        if let touchOff { injectTouch(touchOff) }
    }

    private func injectTouch(_ bytes: [UInt8]) {
        var packetList = MIDIPacketList()
        withUnsafeMutablePointer(to: &packetList) { packetListPointer in
            var packet = MIDIPacketListInit(packetListPointer)
            bytes.withUnsafeBytes { byteBuffer in
                packet = MIDIPacketListAdd(
                    packetListPointer,
                    MemoryLayout<MIDIPacketList>.size,
                    packet,
                    0,
                    bytes.count,
                    byteBuffer.bindMemory(to: UInt8.self).baseAddress!
                )
            }
            let status = MIDIReceived(virtualSource, UnsafePointer(packetListPointer))
            if status != noErr { fputs("Touch injection failed: \(status)\n", stderr) }
        }
        logPacket("injected touch", bytes)
    }
}

struct PitchBendParser {
    static func channels(in bytes: [UInt8]) -> [UInt8] {
        var channels: [UInt8] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte >= 0xE0 && byte <= 0xE3 {
                channels.append(byte & 0x0F)
                index += 3
            } else if byte >= 0x80 && byte <= 0xEF {
                let messageLength = (byte & 0xF0) == 0xC0 || (byte & 0xF0) == 0xD0 ? 2 : 3
                index += messageLength
            } else {
                index += 1
            }
        }
        return channels
    }
}

struct FaderTouchState {
    private var activeFaders = Set<UInt8>()
    private var generations: [UInt8: UInt64] = [:]

    mutating func registerMovement(on channel: UInt8) -> (touchOn: [UInt8]?, generation: UInt64) {
        let generation = generations[channel, default: 0] + 1
        generations[channel] = generation
        let touchOn: [UInt8]? = activeFaders.insert(channel).inserted
            ? [0x90, 0x68 + channel, 0x7F]
            : nil
        return (touchOn, generation)
    }

    mutating func release(channel: UInt8, generation: UInt64) -> [UInt8]? {
        guard generations[channel] == generation, activeFaders.remove(channel) != nil else { return nil }
        return [0x90, 0x68 + channel, 0x00]
    }
}

private func forEachPacket(
    in packetList: UnsafePointer<MIDIPacketList>,
    _ body: (MIDIPacket) -> Void
) {
    let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \MIDIPacketList.packet)!
    var packetPointer = UnsafeRawPointer(packetList)
        .advanced(by: packetOffset)
        .assumingMemoryBound(to: MIDIPacket.self)

    for _ in 0..<packetList.pointee.numPackets {
        body(packetPointer.pointee)
        packetPointer = UnsafePointer(MIDIPacketNext(UnsafeMutablePointer(mutating: packetPointer)))
    }
}

private func bytes(in packet: MIDIPacket) -> [UInt8] {
    withUnsafeBytes(of: packet.data) { data in
        Array(data.prefix(Int(packet.length)))
    }
}

private func logPacket(_ direction: String, _ bytes: [UInt8]) {
    let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    print("\(direction): \(hex)")
    fflush(stdout)
}

private func hardwareReadProc(
    packetList: UnsafePointer<MIDIPacketList>,
    refCon: UnsafeMutableRawPointer?,
    sourceConnectionRefCon: UnsafeMutableRawPointer?
) {
    guard let refCon else { return }
    Unmanaged<BridgeState>.fromOpaque(refCon).takeUnretainedValue().receiveFromHardware(packetList)
}

private func virtualDestinationReadProc(
    packetList: UnsafePointer<MIDIPacketList>,
    refCon: UnsafeMutableRawPointer?,
    sourceConnectionRefCon: UnsafeMutableRawPointer?
) {
    guard let refCon else { return }
    Unmanaged<BridgeState>.fromOpaque(refCon).takeUnretainedValue().receiveFromLUNA(packetList)
}

private func printEndpoints() {
    print("MIDI sources (hardware/app -> bridge):")
    for endpoint in allSources() { print("  - \(endpoint.diagnosticName)") }
    print("\nMIDI destinations (bridge -> hardware/app):")
    for endpoint in allDestinations() { print("  - \(endpoint.diagnosticName)") }
}

private func run() throws {
    let options = try Options.parse()
    if options.listOnly {
        printEndpoints()
        return
    }

    let processLock = try ProcessLock()
    defer { withExtendedLifetime(processLock) {} }

    let existingVirtualEndpoints = (allSources() + allDestinations()).filter {
        $0.name.localizedCaseInsensitiveContains(virtualInputName) ||
            $0.name.localizedCaseInsensitiveContains(virtualOutputName)
    }
    if !existingVirtualEndpoints.isEmpty {
        throw BridgeError.existingVirtualEndpoints(existingVirtualEndpoints.map(\.diagnosticName))
    }

    let hardwareSource = try selectEndpoint(
        kind: "source",
        deviceQuery: options.deviceMatch,
        endpointQuery: options.sourceMatch,
        endpoints: allSources()
    )
    let hardwareDestination = try selectEndpoint(
        kind: "destination",
        deviceQuery: options.deviceMatch,
        endpointQuery: options.destinationMatch,
        endpoints: allDestinations()
    )

    var client = MIDIClientRef()
    var inputPort = MIDIPortRef()
    var outputPort = MIDIPortRef()
    var virtualSource = MIDIEndpointRef()
    var virtualDestination = MIDIEndpointRef()

    try check(MIDIClientCreate("LUNA Oxygen Bridge" as CFString, nil, nil, &client), "MIDIClientCreate")
    try check(MIDIOutputPortCreate(client, "Hardware Output" as CFString, &outputPort), "MIDIOutputPortCreate")
    try check(MIDISourceCreate(client, virtualInputName as CFString, &virtualSource), "MIDISourceCreate")
    try configureVirtualEndpoint(virtualSource, name: virtualInputName, uniqueID: virtualInputUniqueID)

    let state = BridgeState(
        virtualSource: virtualSource,
        outputPort: outputPort,
        hardwareDestination: hardwareDestination.endpoint,
        verbose: options.verbose,
        releaseDelayMilliseconds: options.releaseDelayMilliseconds
    )
    let statePointer = Unmanaged.passRetained(state).toOpaque()
    defer { Unmanaged<BridgeState>.fromOpaque(statePointer).release() }

    try check(
        MIDIDestinationCreate(
            client,
            virtualOutputName as CFString,
            virtualDestinationReadProc,
            statePointer,
            &virtualDestination
        ),
        "MIDIDestinationCreate"
    )
    try configureVirtualEndpoint(virtualDestination, name: virtualOutputName, uniqueID: virtualOutputUniqueID)
    try check(
        MIDIInputPortCreate(client, "Hardware Input" as CFString, hardwareReadProc, statePointer, &inputPort),
        "MIDIInputPortCreate"
    )
    try check(MIDIPortConnectSource(inputPort, hardwareSource.endpoint, nil), "MIDIPortConnectSource")

    print("LUNA Oxygen Bridge is running")
    print("  Process ID: \(getpid())")
    print("  Mode: daemon")
    print("  Hardware input:  \(hardwareSource.name)")
    print("  Hardware output: \(hardwareDestination.name)")
    print("  LUNA MIDI input: \(virtualInputName)")
    print("  LUNA MIDI output: \(virtualOutputName)")
    print("  Fader release delay: \(options.releaseDelayMilliseconds) ms")
    fflush(stdout)

    let runLoop = CFRunLoopGetCurrent()
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let interruptSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    let terminateSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    interruptSource.setEventHandler { CFRunLoopStop(runLoop) }
    terminateSource.setEventHandler { CFRunLoopStop(runLoop) }
    interruptSource.resume()
    terminateSource.resume()

    let hardwareMonitor = DispatchSource.makeTimerSource(queue: .main)
    hardwareMonitor.schedule(deadline: .now() + 2, repeating: 2)
    hardwareMonitor.setEventHandler {
        let sourceIsPresent = allSources().contains { $0.endpoint == hardwareSource.endpoint }
        let destinationIsPresent = allDestinations().contains { $0.endpoint == hardwareDestination.endpoint }
        if !sourceIsPresent || !destinationIsPresent {
            fputs("Oxygen Pro Mini disconnected.\n", stderr)
            CFRunLoopStop(runLoop)
        }
    }
    hardwareMonitor.resume()
    CFRunLoopRun()

    hardwareMonitor.cancel()
    state.stopTouchInjection()
    MIDIPortDisconnectSource(inputPort, hardwareSource.endpoint)
    MIDIEndpointDispose(virtualDestination)
    MIDIEndpointDispose(virtualSource)
    MIDIPortDispose(inputPort)
    MIDIPortDispose(outputPort)
    MIDIClientDispose(client)
}

do {
    try run()
} catch let error as BridgeError {
    fputs("\(error.description)\n", stderr)
    exit(error.description.hasPrefix("Usage:") ? 0 : 1)
} catch {
    fputs("Unexpected error: \(error)\n", stderr)
    exit(1)
}
