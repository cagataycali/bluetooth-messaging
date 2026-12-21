// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BluetoothMessaging",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "BluetoothMessaging", targets: ["BluetoothMessaging"])],
    targets: [
        .target(name: "CBluetoothMessaging", path: "core", exclude: ["tests", "Makefile", "src/monocypher/LICENCE.md"],
                // Only compile the C sources. A local build can also leave object files next to them.
                sources: ["src/btm.c", "src/btm_noise.c", "src/btm_find.c", "src/btm_stream.c",
                          "src/monocypher/monocypher.c", "src/monocypher/monocypher-ed25519.c"],
                publicHeadersPath: "include"),
        .target(name: "BluetoothMessaging", dependencies: ["CBluetoothMessaging"],
                path: "swift/Sources/BluetoothMessaging"),
        .testTarget(name: "BluetoothMessagingTests", dependencies: ["BluetoothMessaging"],
                    path: "swift/Tests/BluetoothMessagingTests"),
    ]
)
