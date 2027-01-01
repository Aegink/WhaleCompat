// swift-tools-version:5.5
//
// 可选 SwiftPM 入口。SwiftPM 不允许 target path 直接逃出 package 根目录，
// 因此这里通过 Tests/swift/Engine 符号链接指向 ../../Sources/Engine。
//
// 主 CI/本机验证仍推荐：./run_tests.sh
// 该脚本使用 swiftc 直接编译所有 Engine 源文件与 main.swift，避免测试目标模块导入差异。

import PackageDescription

let package = Package(
    name: "WhaleEngineCoreTests",
    products: [
        .library(name: "WhaleEngineCore", targets: ["WhaleEngineCore"]),
        .executable(name: "WhaleEngineTests", targets: ["WhaleEngineTests"])
    ],
    targets: [
        .target(
            name: "WhaleEngineCore",
            path: "Engine"
        ),
        .executableTarget(
            name: "WhaleEngineTests",
            dependencies: ["WhaleEngineCore"],
            path: ".",
            exclude: ["Engine", "run_tests.sh"]
        )
    ]
)
