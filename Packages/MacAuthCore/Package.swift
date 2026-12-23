// swift-tools-version: 6.0
//
// MacAuthCore holds MacAuth's platform-independent, security-sensitive domain
// code: OTP generation, Base32, provisioning URI parsing, the bounded migration
// importer, the encrypted backup container, and the account repository that
// coordinates metadata with secret storage. It has no UI and no third-party
// runtime dependency on macOS (CryptoKit and CommonCrypto come from the SDK).
//
// On Linux the same sources are compiled against Apple's open-source
// swift-crypto implementation so the standards test vectors can run in CI
// containers that have no macOS SDK. That dependency is declared only when the
// manifest itself is evaluated on Linux, so Xcode never fetches or links it.

import PackageDescription

#if os(Linux)
let cryptoDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")
]
let cryptoProducts: [Target.Dependency] = [
    .product(name: "Crypto", package: "swift-crypto"),
    .product(name: "_CryptoExtras", package: "swift-crypto"),
]
#else
let cryptoDependencies: [Package.Dependency] = []
let cryptoProducts: [Target.Dependency] = []
#endif

let package = Package(
    name: "MacAuthCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MacAuthCore", targets: ["MacAuthCore"])
    ],
    dependencies: cryptoDependencies,
    targets: [
        .target(
            name: "MacAuthCore",
            dependencies: cryptoProducts,
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "MacAuthCoreTests",
            dependencies: ["MacAuthCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
