// swift-tools-version: 5.10
// SoulseekKit: the Soulseek protocol; LibraryKit: the music library (tags, playlists, the play
// queue). Both are compiled into the Slskpad iPad app (App/) and tested here.
// MockSoulseekServer and slskpad-testserver: a stand-in server on localhost, for tests and for
// trying the app in the iOS Simulator without touching the real network.
import PackageDescription

let package = Package(
    name: "Slskpad",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "SoulseekKit", targets: ["SoulseekKit"]),
        .library(name: "LibraryKit", targets: ["LibraryKit"]),
        .executable(name: "slskpad-testserver", targets: ["slskpad-testserver"]),
    ],
    targets: [
        .target(name: "SoulseekKit", linkerSettings: [.linkedLibrary("z")]),
        .target(name: "LibraryKit"),
        .target(name: "MockSoulseekServer", dependencies: ["SoulseekKit"]),
        .executableTarget(name: "slskpad-testserver", dependencies: ["SoulseekKit", "MockSoulseekServer"]),
        .testTarget(name: "SoulseekKitTests", dependencies: ["SoulseekKit", "MockSoulseekServer"]),
        .testTarget(name: "LibraryKitTests", dependencies: ["LibraryKit"]),
    ]
)
