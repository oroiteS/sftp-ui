// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SFTPUI",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "SFTPUI", targets: ["SFTPUI"])
    ],
    targets: [
        .executableTarget(
            name: "SFTPUI",
            path: "Sources/SFTPUI"
        ),
        .testTarget(
            name: "SFTPUITests",
            dependencies: ["SFTPUI"],
            path: "Tests/SFTPUITests"
        )
    ]
)
