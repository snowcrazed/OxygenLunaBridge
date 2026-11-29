import Darwin

do {
    try runBridge()
} catch let error as BridgeError {
    fputs("\(error.description)\n", stderr)
    if case .usage(nil) = error { exit(0) }
    exit(1)
} catch {
    fputs("Unexpected error: \(error)\n", stderr)
    exit(1)
}
