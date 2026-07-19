// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Splice",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Splice",
            path: "Sources/Splice"
        ),
    ]
)
