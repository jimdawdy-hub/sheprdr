// swift-tools-version: 6.0

import Foundation
import PackageDescription

let linkNativeBridges = ProcessInfo.processInfo.environment["SHEPRDR_NATIVE_SDK"] == "1"
let desktopDependencies: [Target.Dependency] = linkNativeBridges ? ["CSheprdrRDP", "CSheprdrMoonlight"] : []
let desktopTargets: [Target] = linkNativeBridges ? [
    .systemLibrary(name: "CSheprdrRDP", path: "NativeRDP", pkgConfig: "sheprdr-rdp"),
    .systemLibrary(name: "CSheprdrMoonlight", path: "NativeMoonlight", pkgConfig: "sheprdr-moonlight"),
] : []

let package = Package(
    name: "Sheprdr",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5"),
    ],
    targets: [
        .executableTarget(
            name: "SheprdrCompanion",
            dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")] + desktopDependencies,
            path: "Sheprdr",
            resources: [.embedInCode("Config/starter.toml")]
        ),
        .testTarget(name: "SheprdrTests", dependencies: ["SheprdrCompanion"], path: "Tests"),
    ] + desktopTargets,
    swiftLanguageModes: [.v5]
)
