// swift-tools-version: 6.3

import PackageDescription

// The library's tests, as a program: Swift Testing does not run in Embedded Swift.
// Built for Embedded Swift on WebAssembly and run in a Wasm runtime, where `Int`
// has 32 bits and a trap ends the program. See the `embedded-wasm` job in
// .github/workflows/ci.yml.
let package = Package(
    name: "EmbeddedTests",
    platforms: [
        // For `Array.span`, when the program is run on macOS to try it out.
        .macOS(.v26),
    ],
    dependencies: [
        .package(name: "swift-cbor", path: "..", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "EmbeddedTests",
            dependencies: [
                .product(name: "CBOR", package: "swift-cbor"),
            ]
        ),
    ]
)
