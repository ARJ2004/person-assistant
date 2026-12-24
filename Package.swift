// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PersonalAssistant",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "PersonalAssistant", targets: ["PersonalAssistant"]),
        .executable(name: "pa", targets: ["pa"]),
        .library(name: "AssistantCore", targets: ["AssistantCore"]),
        .library(name: "MeetingKit", targets: ["MeetingKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", .upToNextMinor(from: "1.2.0")),
        // Only to read a project's own database, when the user has connected one.
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.33.0"),
        .package(url: "https://github.com/vapor/mysql-nio.git", from: "1.10.0")
    ],
    targets: [
        // Everything the app knows and does, with no UI and no third-party code.
        .target(name: "AssistantCore"),
        // The part of recording that runs on the audio thread, in C so it never allocates or locks.
        .target(name: "MeetingKitRealtime", linkerSettings: [.linkedFramework("CoreAudio")]),
        // Noticing calls, recording them and turning speech into text on this Mac.
        .target(
            name: "MeetingKit",
            dependencies: [
                "MeetingKitRealtime",
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "SpeakerKit", package: "WhisperKit")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Reads a project's database, and only reads.
        .target(
            name: "DatabaseKit",
            dependencies: [
                "AssistantCore",
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "MySQLNIO", package: "mysql-nio")
            ]
        ),
        // The Mac app: windows, menu bar and notifications.
        .executableTarget(
            name: "PersonalAssistant",
            dependencies: ["AssistantCore", "MeetingKit", "DatabaseKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The same core from a terminal, for checks and scoring.
        .executableTarget(name: "pa", dependencies: ["AssistantCore", "DatabaseKit"]),
        // A stand-in for Claude Code used only by the tests.
        .executableTarget(name: "fake-claude"),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore", "fake-claude"]),
        .testTarget(name: "DatabaseKitTests", dependencies: ["DatabaseKit", "AssistantCore"]),
        .testTarget(name: "PersonalAssistantTests", dependencies: ["PersonalAssistant", "AssistantCore", "DatabaseKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "MeetingKitTests",
            dependencies: ["MeetingKit", "MeetingKitRealtime"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
