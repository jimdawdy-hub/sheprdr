// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Sheprdr",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder.git", exact: "0.4.5"),
    ],
    targets: [
        .executableTarget(
            name: "SheprdrCompanion",
            dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")],
            path: "Sheprdr"
        ),
        .testTarget(name: "SheprdrTests", dependencies: ["SheprdrCompanion"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
