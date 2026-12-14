// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShowAllBatteries",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ShowAllBatteriesCore",
            targets: ["ShowAllBatteriesCore"]
        ),
        .executable(
            name: "ShowAllBatteries",
            targets: ["ShowAllBatteriesApp"]
        )
    ],
    targets: [
        .target(
            name: "ShowAllBatteriesCore",
            path: "Sources/ShowAllBatteriesCore",
            resources: [
                .copy("Resources/app_icon.png"),
                .copy("Resources/Devices")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AppKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "ShowAllBatteriesApp",
            dependencies: ["ShowAllBatteriesCore"],
            path: "Sources/ShowAllBatteriesApp",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "ShowAllBatteriesCoreTests",
            dependencies: ["ShowAllBatteriesCore"],
            path: "Tests/ShowAllBatteriesCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
