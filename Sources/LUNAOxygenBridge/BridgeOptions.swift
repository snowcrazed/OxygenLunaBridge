import CoreMIDI

private let defaultHardwareMatch = "Oxygen Pro Mini"
private let defaultEndpointMatch = "Mackie/HUI"

struct BridgeOptions {
    var deviceMatch = defaultHardwareMatch
    var sourceMatch = defaultEndpointMatch
    var destinationMatch = defaultEndpointMatch
    var listOnly = false
    var verbose = false
    var releaseDelayMilliseconds = 300

    static func parse() throws -> BridgeOptions {
        var options = BridgeOptions()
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

enum BridgeError: Error, CustomStringConvertible {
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

            Runs the MIDI bridge independently of LUNA.

              --device NAME       Hardware device name (default Oxygen Pro Mini)
              --source NAME       Device source/entity (default Mackie/HUI)
              --destination NAME  Device destination/entity (default Mackie/HUI)
              --list              List MIDI endpoints and exit
              --verbose           Log forwarded packets and touch injection
              --release-ms N      Touch release delay in milliseconds (default 300)
              --help              Show this help
            """
        }
    }
}
