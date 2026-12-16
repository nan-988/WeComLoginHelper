// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WeComLoginHelper",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "WeComLoginCore", targets: ["WeComLoginCore"]),
        .executable(name: "wecom-login-cli", targets: ["wecom-login-cli"]),
        .executable(name: "WeComLoginApp", targets: ["WeComLoginApp"])
    ],
    targets: [
        .target(
            name: "WeComLoginCore"
        ),
        .executableTarget(
            name: "wecom-login-cli",
            dependencies: ["WeComLoginCore"]
        ),
        .executableTarget(
            name: "WeComLoginApp",
            dependencies: ["WeComLoginCore"]
        ),
        .executableTarget(
            name: "wecom-login-tests",
            dependencies: ["WeComLoginCore"],
            path: "Tests/WeComLoginCoreTests"
        )
    ]
)
