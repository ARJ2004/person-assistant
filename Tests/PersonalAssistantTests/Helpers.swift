import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonalAssistant

/// An assistant with its own empty data folder and no engine.
@MainActor
class AssistantTestCase: XCTestCase {
    private(set) var root: URL!
    private(set) var assistant: Assistant!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PersonalAssistant-\(UUID().uuidString)", isDirectory: true)
        assistant = try Assistant(paths: AppPaths(root: root), engines: [], secrets: MemorySecrets())
    }
    override func tearDown() async throws {
        assistant = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Real sound files with the names and places a recording has.
    func writeRecording(to folder: URL, pieces: [(RecordingTrack, at: Double, seconds: Double)]) throws -> RecordingResult {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = RecordingResult(micPieces: [], callPieces: [], duration: 0)
        for track in RecordingTrack.allCases {
            let writer = PieceWriter(folder: folder, track: track)
            for piece in pieces where piece.0 == track {
                let samples = (0..<Int(piece.seconds * 16_000)).map { 0.3 * Float(sin(2 * .pi * 440 * Double($0) / 16_000)) }
                try writer.append(samples, endingAt: piece.at + piece.seconds)
                writer.closePiece()
            }
            if track == .microphone { result.micPieces = writer.pieces } else { result.callPieces = writer.pieces }
        }
        result.duration = (result.micPieces + result.callPieces).map(\.end).max() ?? 0
        return result
    }
}

/// Waits for something that happens in another task.
@MainActor
func eventually(_ message: String = "This never became true", within seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line,
                _ condition: () throws -> Bool) async rethrows {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if try condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail(message, file: file, line: line)
}
