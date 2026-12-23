import Foundation

/// Which side of the conversation a piece of audio or text came from.
public enum RecordingTrack: String, Codable, Sendable, CaseIterable {
    case microphone
    case call

    var filePrefix: String {
        switch self {
        case .microphone: "mic"
        case .call: "call"
        }
    }
}

/// One audio file of a recording.
public struct RecordingPiece: Codable, Sendable, Equatable {
    public let url: URL
    /// Seconds from the start of the recording, not counting pauses.
    public let startOffset: TimeInterval
    public let duration: TimeInterval

    public init(url: URL, startOffset: TimeInterval, duration: TimeInterval) {
        self.url = url
        self.startOffset = startOffset
        self.duration = duration
    }

    public var end: TimeInterval { startOffset + duration }
}

/// A finished recording: the files of each track, in order.
public struct RecordingResult: Codable, Sendable, Equatable {
    public var micPieces: [RecordingPiece]
    public var callPieces: [RecordingPiece]
    public var duration: TimeInterval

    public init(micPieces: [RecordingPiece], callPieces: [RecordingPiece], duration: TimeInterval) {
        self.micPieces = micPieces
        self.callPieces = callPieces
        self.duration = duration
    }

    public var isEmpty: Bool { micPieces.isEmpty && callPieces.isEmpty }

    public func pieces(of track: RecordingTrack) -> [RecordingPiece] {
        track == .microphone ? micPieces : callPieces
    }

    /// Rebuilds a recording from its folder, for when the app stopped before it could finish one.
    /// The place of each piece is in its file name, so no other file is needed. A piece that was
    /// being written is kept up to its last whole block.
    public static func recover(from folder: URL) throws -> RecordingResult {
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        var found: [RecordingTrack: [RecordingPiece]] = [:]
        for url in files {
            guard let name = PieceName(fileName: url.lastPathComponent),
                  let duration = try? AudioReader.pieceDuration(of: url), duration > 0
            else { continue }
            found[name.track, default: []].append(
                RecordingPiece(url: url, startOffset: name.startOffset, duration: duration)
            )
        }
        let mic = (found[.microphone] ?? []).sorted { $0.startOffset < $1.startOffset }
        let call = (found[.call] ?? []).sorted { $0.startOffset < $1.startOffset }
        return RecordingResult(
            micPieces: mic, callPieces: call, duration: (mic + call).map(\.end).max() ?? 0
        )
    }
}

/// The name of a piece, such as `mic-0003-000120050.aac`: track, number, start in milliseconds.
struct PieceName: Equatable {
    static let fileExtension = "aac"

    let track: RecordingTrack
    let number: Int
    let startMilliseconds: Int

    var startOffset: TimeInterval { Double(startMilliseconds) / 1_000 }

    init(track: RecordingTrack, number: Int, startOffset: TimeInterval) {
        self.track = track
        self.number = number
        startMilliseconds = Int((max(0, startOffset) * 1_000).rounded())
    }

    init?(fileName: String) {
        guard fileName.hasSuffix("." + Self.fileExtension) else { return nil }
        let parts = fileName.dropLast(Self.fileExtension.count + 1)
            .split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let track = RecordingTrack.allCases.first(where: { $0.filePrefix == parts[0] }),
              let number = Int(parts[1]), let start = Int(parts[2]), number > 0, start >= 0
        else { return nil }
        self.track = track
        self.number = number
        startMilliseconds = start
    }

    var fileName: String {
        String(format: "%@-%04d-%09d.%@", track.filePrefix, number, startMilliseconds, Self.fileExtension)
    }
}
