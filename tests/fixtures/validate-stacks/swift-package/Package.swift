// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Greeting",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "Greeting", targets: ["Greeting"])
    ],
    targets: [
        .target(name: "Greeting"),
        .testTarget(name: "GreetingTests", dependencies: ["Greeting"]),
    ]
)
