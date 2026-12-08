// swift-tools-version:6.0
import PackageDescription

// 命令行构建 Mac 菜单栏 App（build_app.sh / swift build --dump 调试用）；正式构建用 LimitRing.xcodeproj（xcodegen 生成）。
// Sources/LimitRing/Shared 里是指向仓库根 Shared/ 的符号链接，Xcode 工程不使用它们，直接引用 Shared/。
let package = Package(
    name: "LimitRing",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "LimitRing",
            path: "Sources/LimitRing",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "LimitRingTests", dependencies: ["LimitRing"], path: "Tests/LimitRingTests"),
    ]
)
