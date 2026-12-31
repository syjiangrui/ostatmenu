// swift-tools-version: 5.9

import Foundation
import PackageDescription

let rust = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
    "ui/target/release")
let package = Package(
    name: "oStatMenu", platforms: [.macOS(.v13)],
    products: [.executable(name: "oStatMenu", targets: ["oStatMenu"])],
    targets: [
        .target(name: "MonitorCore", path: "MonitorKit/Sources/MonitorCore"),
        .target(name: "MacSensors", dependencies: ["MonitorCore"], path: "MonitorKit/Sources/MacSensors"),
        .systemLibrary(name: "PanelBridge", path: "ui/include"),
        .executableTarget(
            name: "oStatMenu", dependencies: ["MonitorCore", "MacSensors", "PanelBridge"],
            path: "app", exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags(["-L", rust.path]), .linkedLibrary("ostatmenu_ui"), .linkedLibrary("iconv"),
                .linkedFramework("AppKit"), .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"), .linkedFramework("CoreVideo"), .linkedFramework("CoreText"),
                .linkedFramework("QuartzCore"), .linkedFramework("IOSurface"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]),
        .testTarget(
            name: "MonitorCoreTests", dependencies: ["MonitorCore", "MacSensors"],
            path: "MonitorKit/Tests/MonitorCoreTests"),
        .testTarget(
            name: "MenuBarTests", dependencies: ["oStatMenu", "MonitorCore", "MacSensors"],
            path: "Tests/MenuBarTests"),
    ])
