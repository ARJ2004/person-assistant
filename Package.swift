// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PersonAssistant",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "PersonAssistant", targets: ["PersonAssistant"]),
        .executable(name: "pa", targets: ["pa"]),
        .library(name: "AssistantCore", targets: ["AssistantCore"]),
        .library(name: "MeetingKit", targets: ["MeetingKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", .upToNextMinor(from: "1.2.0"))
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
        // The Mac app: windows, menu bar and notifications.
        .executableTarget(
            name: "PersonAssistant",
            dependencies: ["AssistantCore", "MeetingKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The same core from a terminal, for checks and scoring.
        .executableTarget(name: "pa", dependencies: ["AssistantCore"]),
        // A stand-in for Claude Code used only by the tests.
        .executableTarget(name: "fake-claude"),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore", "fake-claude"]),
        .testTarget(
            name: "PersonAssistantTests",
            dependencies: ["PersonAssistant", "AssistantCore", "MeetingKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MeetingKitTests",
            dependencies: ["MeetingKit", "MeetingKitRealtime"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
