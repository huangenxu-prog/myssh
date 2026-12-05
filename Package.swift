// swift-tools-version: 6.0
import PackageDescription

// Integration tests compile the real session implementation, not a mock.
let package = Package(
    name: "MySSHIntegration",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel", exact: "0.12.1"),
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.4" ..< "0.4.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3")
    ],
    targets: [
        .executableTarget(
            name: "SSHIntegration",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto")
            ],
            path: ".",
            sources: [
                "Sources/SSHSession.swift", "Sources/KnownHosts.swift",
                "Sources/StabilityPolicy.swift", "Sources/OutputCapture.swift",
                "Sources/MySSHError.swift", "Tests/SSHIntegrationTests.swift"
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
