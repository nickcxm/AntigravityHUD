// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AntigravityHUD",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "AntigravityHUD",
            targets: ["AntigravityHUD"]
        )
    ],
    targets: [
        .executableTarget(
            name: "AntigravityHUD",
            path: "Sources",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
