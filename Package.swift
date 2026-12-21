// swift-tools-version: 6.2
import PackageDescription

// Tamp: держит выбранные папки сжатыми прозрачным сжатием APFS (decmpfs).
// TampSys — тонкая прослойка на C к системным вызовам, которые неудобно звать из Swift
// (getattrlist с упакованными структурами, libproc). TampCore — движок без интерфейса.
// Tamp — приложение: значок в строке меню, окно, командная строка для проверок.
let package = Package(
    name: "Tamp",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "TampSys", path: "Sources/TampSys"),
        .target(
            name: "TampCore",
            dependencies: ["TampSys"],
            path: "Sources/TampCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("compression"), .linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "Tamp",
            dependencies: ["TampCore"],
            path: "Sources/Tamp",
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
