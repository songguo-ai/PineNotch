// swift-tools-version: 5.9
import Foundation
import PackageDescription

// CommandLineTools-only 环境（无完整 Xcode.app）下 Swift Testing 位于 CLT Frameworks/usr/lib，按需补齐搜索与运行时路径
let cltFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltUsrLib = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let useCLTSwiftTesting = FileManager.default.fileExists(atPath: "\(cltFrameworks)/Testing.framework")

let testSwiftSettings: [SwiftSetting] = useCLTSwiftTesting
    ? [.unsafeFlags(["-F", cltFrameworks])]
    : []
let testLinkerSettings: [LinkerSetting] = useCLTSwiftTesting
    ? [.unsafeFlags(["-F", cltFrameworks, "-Xlinker", "-rpath", "-Xlinker", cltFrameworks, "-Xlinker", "-rpath", "-Xlinker", cltUsrLib])]
    : []

let package = Package(
    name: "PineNotch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PineNotch", targets: ["PineNotch"])
    ],
    targets: [
        .executableTarget(
            name: "PineNotch",
            path: "Sources/PineNotch"
        ),
        .testTarget(
            name: "PineNotchTests",
            dependencies: ["PineNotch"],
            path: "Tests/PineNotchTests",
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        )
    ]
)
