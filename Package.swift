// swift-tools-version: 6.0
import PackageDescription

// Sparkle is the pinned download from packaging/sparkle/fetch.sh (run it before
// `swift build`); packaging/bundle.sh copies the same framework into the app.
let sparkle = Context.packageDirectory + "/packaging/sparkle/dist"

let package = Package(
    name: "Ambience",
    platforms: [.macOS("14.2")],
    targets: [
        .executableTarget(
            name: "Ambience",
            swiftSettings: [.unsafeFlags(["-F", sparkle])],
            linkerSettings: [
                .unsafeFlags([
                    "-F", sparkle,
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
                // Unbundled debug runs (`swift run`, tests) load Sparkle from the download.
                .unsafeFlags(
                    ["-Xlinker", "-rpath", "-Xlinker", sparkle],
                    .when(configuration: .debug)),
            ]
        ),
        .testTarget(
            name: "AmbienceTests",
            dependencies: ["Ambience"],
            swiftSettings: [.unsafeFlags(["-F", sparkle])]
        ),
    ],
    swiftLanguageModes: [.v6]
)
