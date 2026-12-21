// swift-tools-version: 6.2
import PackageDescription

// Retamp: держит выбранные папки сжатыми прозрачным сжатием APFS (decmpfs).
// RetampSys — тонкая прослойка на C к системным вызовам, которые неудобно звать из Swift
// (getattrlist с упакованными структурами, libproc). RetampCore — движок без интерфейса.
// Retamp — приложение: значок в строке меню, окно, командная строка для проверок.
let package = Package(
    name: "Retamp",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "RetampSys", path: "Sources/RetampSys"),
        .target(
            name: "RetampCore",
            dependencies: ["RetampSys"],
            path: "Sources/RetampCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("compression"), .linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "Retamp",
            dependencies: ["RetampCore"],
            path: "Sources/Retamp",
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
