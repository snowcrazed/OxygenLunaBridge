// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "LUNAOxygenBridge",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "luna-oxygen-bridge", targets: ["LUNAOxygenBridge"])
    ],
    targets: [
        .executableTarget(
            name: "LUNAOxygenBridge",
            linkerSettings: [.linkedFramework("CoreMIDI")]
        ),
        .testTarget(
            name: "LUNAOxygenBridgeTests",
            dependencies: ["LUNAOxygenBridge"]
        )
    ]
)
