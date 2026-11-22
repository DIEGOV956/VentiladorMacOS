// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VentiladorMacOS",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .executable(name: "VentiladorMacOS", targets: ["VentiladorMacOS"]),
        .executable(name: "VentiladorWidgets", targets: ["VentiladorWidgets"]),
        .executable(name: "VentiladorSMCHelper", targets: ["VentiladorSMCHelper"]),
        .executable(name: "VentiladorUpdateSigner", targets: ["VentiladorUpdateSigner"])
    ],
    targets: [
        .target(
            name: "VentiladorAutomationCore",
            path: "Sources/VentiladorAutomationCore",
            linkerSettings: [.linkedFramework("AppIntents")]
        ),
        .executableTarget(
            name: "VentiladorWidgets",
            dependencies: ["VentiladorAutomationCore"],
            path: "Sources/VentiladorWidgets",
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(["-application-extension"])],
            linkerSettings: [
                .linkedFramework("WidgetKit"), .linkedFramework("AppIntents"),
                .unsafeFlags(["-Xlinker", "-application_extension"])
            ]
        ),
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
            dependencies: ["VentiladorSMCCore", "VentiladorXPCProtocol", "VentiladorUpdateCore", "VentiladorAutomationCore"],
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
            dependencies: ["VentiladorSMCCore", "VentiladorXPCProtocol", "CSMCBridge"],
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
            dependencies: ["VentiladorMacOS", "VentiladorSMCCore", "VentiladorXPCProtocol", "VentiladorUpdateCore", "VentiladorAutomationCore"],
            path: "Tests/VentiladorMacOSTests"
        )
    ]
)
