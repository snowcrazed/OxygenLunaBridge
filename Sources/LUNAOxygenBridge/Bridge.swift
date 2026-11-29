import CoreFoundation
import CoreMIDI
import Darwin
import Foundation

private let virtualInputName = "Oxygen Pro Mini LUNA In"
private let virtualOutputName = "Oxygen Pro Mini LUNA Out"
// Stable CoreMIDI IDs encode the four-character tags LUNI and LUNO.
private let virtualInputUniqueID: MIDIUniqueID = 0x4C554E49
private let virtualOutputUniqueID: MIDIUniqueID = 0x4C554E4F
private let processLockPath = "/tmp/luna-oxygen-bridge.lock"

private final class ProcessLock {
    private let fileDescriptor: Int32

    init() throws {
        fileDescriptor = open(processLockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fileDescriptor >= 0 else { throw BridgeError.coreMIDI("open process lock", OSStatus(errno)) }
        guard flock(fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            let status = errno
            close(fileDescriptor)
            if status == EWOULDBLOCK { throw BridgeError.alreadyRunning }
            throw BridgeError.coreMIDI("acquire process lock", OSStatus(status))
        }
    }

    deinit {
        close(fileDescriptor)
    }
}

private final class BridgeState: @unchecked Sendable {
    let virtualSource: MIDIEndpointRef
    let outputPort: MIDIPortRef
    let hardwareDestination: MIDIEndpointRef
    let verbose: Bool
    private let stateLock = NSLock()
    private let releaseDelay: DispatchTimeInterval
    private let releaseTimer = DispatchSource.makeTimerSource(
        queue: DispatchQueue(label: "LUNA Oxygen Bridge fader release")
    )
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
        releaseTimer.setEventHandler { [weak self] in self?.releaseIdleFaders() }
        releaseTimer.resume()
    }

    func receiveFromHardware(_ packetList: UnsafePointer<MIDIPacketList>) {
        // Keep touch transitions and the pitch bends they apply to in send order.
        stateLock.withLock {
            guard acceptingMovement else { return }
            let now = DispatchTime.now()
            sendReleases(through: now)

            forEachPacket(in: packetList) { bytes, timestamp in
                for channel in PitchBendParser.channels(in: bytes) {
                    if let touchOn = touchState.registerMovement(on: channel, releaseAt: now + releaseDelay) {
                        injectTouch(touchOn, at: timestamp == 0 ? mach_absolute_time() : timestamp)
                    }
                }
                if verbose { logPacket("hardware -> LUNA", bytes) }
            }

            let status = MIDIReceived(virtualSource, packetList)
            if status != noErr { fputs("MIDIReceived failed: \(status)\n", stderr) }
            scheduleRelease()
        }
    }

    func receiveFromLUNA(_ packetList: UnsafePointer<MIDIPacketList>) {
        withFilteredRecordArmFeedback(in: packetList) { outgoing in
            if verbose {
                forEachPacket(in: outgoing) { bytes, _ in
                    logPacket("LUNA -> hardware", bytes)
                }
            }

            let status = MIDISend(outputPort, hardwareDestination, outgoing)
            if status != noErr { fputs("MIDISend failed: \(status)\n", stderr) }
        }
    }

    func stopTouchInjection() {
        stateLock.withLock {
            acceptingMovement = false
            releaseTimer.cancel()
            sendReleases(through: .distantFuture)
        }
    }

    private func releaseIdleFaders() {
        stateLock.withLock {
            guard acceptingMovement else { return }
            sendReleases(through: .now())
            scheduleRelease()
        }
    }

    private func sendReleases(through deadline: DispatchTime) {
        for touchOff in touchState.release(through: deadline) {
            injectTouch(touchOff, at: mach_absolute_time())
        }
    }

    private func scheduleRelease() {
        releaseTimer.schedule(deadline: touchState.nextRelease ?? .distantFuture)
    }

    private func injectTouch(_ bytes: [UInt8], at timestamp: MIDITimeStamp) {
        var packetList = MIDIPacketList()
        withUnsafeMutablePointer(to: &packetList) { packetListPointer in
            let packet = MIDIPacketListInit(packetListPointer)
            bytes.withUnsafeBufferPointer { byteBuffer in
                _ = MIDIPacketListAdd(
                    packetListPointer,
                    MemoryLayout<MIDIPacketList>.size,
                    packet,
                    timestamp,
                    byteBuffer.count,
                    byteBuffer.baseAddress!
                )
            }
            let status = MIDIReceived(virtualSource, packetListPointer)
            if status != noErr { fputs("Touch injection failed: \(status)\n", stderr) }
        }
        if verbose { logPacket("injected touch", bytes) }
    }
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

func runBridge() throws {
    let options = try BridgeOptions.parse()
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
    var callbackState: BridgeState?
    defer {
        callbackState?.stopTouchInjection()
        if virtualDestination != 0 { MIDIEndpointDispose(virtualDestination) }
        if virtualSource != 0 { MIDIEndpointDispose(virtualSource) }
        MIDIClientDispose(client)
        withExtendedLifetime(callbackState) {}
    }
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
    callbackState = state
    let statePointer = Unmanaged.passUnretained(state).toOpaque()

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
    terminateSource.cancel()
    interruptSource.cancel()
}
