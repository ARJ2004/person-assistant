import AssistantCore
import Foundation
import MeetingKit

/// Decides what a change in microphone use means. Holds no device and no screen, so every case can be tested.
struct CallWatch {
    enum Answer: Equatable {
        case nothing
        case offer(MicApp)
        /// The call ended before the offer was answered.
        case withdraw
        case start(MicApp)
        /// A recording that was started by hand turns out to be of this app's call.
        case adopt(MicApp)
        case ended
        case backAgain
    }

    /// Apps using the microphone now, in the order they started.
    private(set) var using: [MicApp] = []
    /// Calls the user said no to. Forgotten when the app lets go of the microphone.
    private var dismissed: Set<String> = []

    mutating func take(_ event: MicEvent, mode: AppSettings.MeetingOffer, offered: MicApp?, isRecording: Bool, recorded: MicApp?) -> Answer {
        switch event {
        case .started(let app):
            using.removeAll { $0.bundleID == app.bundleID }
            using.append(app)
            if isRecording {
                guard let recorded else { return .adopt(app) }
                return recorded.bundleID == app.bundleID ? .backAgain : .nothing
            }
            guard !dismissed.contains(app.bundleID) else { return .nothing }
            switch mode {
            case .ask: return offered == nil ? .offer(app) : .nothing
            case .automatic: return .start(app)
            case .off: return .nothing
            }
        case .stopped(let app):
            using.removeAll { $0.bundleID == app.bundleID }
            dismissed.remove(app.bundleID)
            if isRecording { return recorded?.bundleID == app.bundleID ? .ended : .nothing }
            guard offered?.bundleID == app.bundleID else { return .nothing }
            // Another call may have been waiting behind this one.
            return unanswered.map { .offer($0) } ?? .withdraw
        }
    }

    mutating func dismiss(_ app: MicApp) { dismissed.insert(app.bundleID) }

    /// A call that is on now and wasn't said no to.
    var unanswered: MicApp? { using.first { !dismissed.contains($0.bundleID) } }

    /// The call a recording by hand is most likely of. Nil when it isn't clear.
    var onlyApp: MicApp? { using.count == 1 ? using.first : nil }
}

/// What to tell the user about the sound of a recording, within seconds of it going wrong.
enum RecordingAdvice: Equatable, Identifiable {
    case microphoneSilent
    /// Not a sound from the call since the start. macOS gives silence and no error when it isn't allowed.
    case callSilent
    case unavailable(RecordingTrack, String)

    var id: String {
        switch self {
        case .microphoneSilent: "microphone"
        case .callSilent: "call"
        case .unavailable(let track, _): "unavailable \(track.rawValue)"
        }
    }

    /// Some headsets give plain silence whenever their owner only listens, so a microphone that worked gets this long.
    static let mutedForLong: TimeInterval = 120

    static func list(for status: RecorderStatus) -> [RecordingAdvice] {
        guard status.phase == .recording else { return [] }
        var result: [RecordingAdvice] = []
        if case .unavailable(let reason) = status.microphone.state { result.append(.unavailable(.microphone, reason)) } else if
            status.microphone.state == .recording, status.silentTracks.contains(.microphone),
            !status.microphone.hasHeardSound || status.microphone.quietFor >= mutedForLong { result.append(.microphoneSilent) }
        if case .unavailable(let reason) = status.call.state { result.append(.unavailable(.call, reason)) } else if
            status.call.state == .recording, status.silentTracks.contains(.call), !status.call.hasHeardSound { result.append(.callSilent) }
        return result
    }

    var text: String {
        switch self {
        case .microphoneSilent: "Your microphone gives no sound. Check that it isn't muted, and that the right one is chosen in System Settings."
        case .callSilent:
            "No sound from the call yet. If others are already talking, allow Personal Assistant in System Settings, under Privacy & Security, Screen & System Audio Recording. The recording picks it up by itself."
        case .unavailable(.microphone, let reason): "Your microphone isn't being recorded. \(reason)"
        case .unavailable(.call, let reason): "The call isn't being recorded. \(reason)"
        }
    }

    /// The page of System Settings where it can be put right.
    var settings: URL? {
        let page = switch self {
        case .microphoneSilent: "com.apple.Sound-Settings.extension"
        case .callSilent, .unavailable(.call, _): "com.apple.preference.security?Privacy_ScreenCapture"
        case .unavailable(.microphone, _): "com.apple.preference.security?Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:\(page)")
    }
}

enum MeetingNames {
    static func title(app: String?) -> String { app.map { $0.isEmpty ? "Meeting" : "Call in \($0)" } ?? "Meeting" }
    static func title(file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        return name.isEmpty ? "Audio file" : name
    }
}
