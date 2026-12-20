// swift-tools-version: 6.0
import PackageDescription

// 平台逻辑：adb、IP 计算、macOS 网络接口、setup/down/type-ip 流程。
// 界面在上层的 USBTethering.xcodeproj 里，通过本地包引用这个库。
let package = Package(
    name: "TetheringCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TetheringCore", targets: ["TetheringCore"]),
    ],
    targets: [
        .target(
            name: "TetheringCore",
            linkerSettings: [.linkedFramework("SystemConfiguration")]
        ),
        .testTarget(
            name: "TetheringCoreTests",
            dependencies: ["TetheringCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
