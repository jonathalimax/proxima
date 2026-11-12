// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Proxima",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Proxima", targets: ["Proxima"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.70.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.27.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.5.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "ProximaCore",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Proxima",
            dependencies: ["ProximaCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // stdio ↔ HTTP bridge shipped inside the app bundle as Contents/MacOS/proxima-mcp
        .executableTarget(
            name: "proxima-mcp",
            path: "Sources/ProximaMCP",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
