// swift-tools-version:5.7
import PackageDescription
let package = Package(
    name: "AudioInspector",
    platforms: [.macOS(.v13)],
    targets: [ .executableTarget(name: "AudioInspector", path: "Sources/AudioInspector") ]
)
