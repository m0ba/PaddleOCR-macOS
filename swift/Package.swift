// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PaddleOCRMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PaddleOCRMac", targets: ["PaddleOCRMac"]),
        .executable(name: "PaddleOCRUninstaller", targets: ["PaddleOCRUninstaller"]),
    ],
    targets: [
        .target(name: "Shared", path: "Sources/Shared"),
        .executableTarget(name: "PaddleOCRMac", dependencies: ["Shared"], path: "Sources/PaddleOCRMac"),
        .executableTarget(name: "PaddleOCRUninstaller", dependencies: ["Shared"], path: "Sources/PaddleOCRUninstaller"),
    ]
)
