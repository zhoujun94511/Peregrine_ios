// swift-tools-version: 5.7
import PackageDescription

let package = Package(
    name: "PeregrineStub",
    platforms: [
        .iOS(.v12)
    ],
    products: [
        .library(
            name: "PeregrineStub",
            targets: ["PeregrineStub"]
        )
    ],
    targets: [
        .target(
            name: "PeregrineStub",
            path: "Peregrine/peregrine-stub",
            publicHeadersPath: ".",
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("screen"),
                .headerSearchPath("transport"),
                .headerSearchPath("network")
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("QuartzCore")
            ]
        )
    ]
)
