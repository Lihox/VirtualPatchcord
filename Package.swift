// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VirtualPatchcord",
    platforms: [.macOS(.v13)],
    targets: [
        // Вся логика без UI: модели, валидация, команды ifconfig, протокол helper'а.
        .target(name: "PatchCore"),
        // Привилегированный сторожевой процесс сессии (запускается от root).
        .executableTarget(name: "PatchcordHelper", dependencies: ["PatchCore"]),
        // GUI.
        .executableTarget(name: "VirtualPatchcord", dependencies: ["PatchCore"]),
        .testTarget(name: "PatchCoreTests", dependencies: ["PatchCore"]),
    ]
)
