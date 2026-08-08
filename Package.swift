// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VentiladorMacOS",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "VentiladorMacOS", targets: ["VentiladorMacOS"]),
        .executable(name: "VentiladorSMCHelper", targets: ["VentiladorSMCHelper"]),
        .executable(name: "VentiladorUpdateSigner", targets: ["VentiladorUpdateSigner"])
    ],
    targets: [
        // C module providing SMC data structures for IOKit communication
        .target(
            name: "CSMCBridge",
            path: "Sources/CSMCBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "VentiladorSMCCore",
            dependencies: ["CSMCBridge"],
            path: "Sources/VentiladorSMCCore",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "VentiladorXPCProtocol",
            path: "Sources/VentiladorXPCProtocol"
        ),
        .target(
            name: "VentiladorUpdateCore",
            path: "Sources/VentiladorUpdateCore"
        ),
        // Main SwiftUI application
        .executableTarget(
            name: "VentiladorMacOS",
            dependencies: ["VentiladorSMCCore", "VentiladorXPCProtocol", "VentiladorUpdateCore"],
            path: "Sources/VentiladorMacOS",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "VentiladorSMCHelper",
            dependencies: ["VentiladorSMCCore", "VentiladorXPCProtocol"],
            path: "Sources/VentiladorSMCHelper",
            swiftSettings: [.swiftLanguageMode(.v6)],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .executableTarget(
            name: "VentiladorUpdateSigner",
            dependencies: ["VentiladorUpdateCore"],
            path: "Sources/VentiladorUpdateSigner",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "VentiladorMacOSTests",
            dependencies: ["VentiladorMacOS", "VentiladorSMCCore", "VentiladorXPCProtocol", "VentiladorUpdateCore"],
            path: "Tests/VentiladorMacOSTests"
        )
    ]
)
