import AppKit
import Foundation
import MeetingKit
import SwiftUI

/// A try of ten seconds, so the user finds out about a missing permission before a real call.
enum RecordingTrial: Equatable {
    /// Devices are opening, or macOS is asking for permission.
    case starting
    case listening
    case done(Outcome)

    enum Outcome: Equatable {
        case checked(RecordingCheck, hadSound: Bool)
        case failed(String)
    }

    /// Outside the data folder, so a try can never be taken for a meeting.
    private static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("PersonalAssistant-recording-test") }

    /// Only a crash in the middle of a try leaves something.
    static func removeLeftovers() { try? FileManager.default.removeItem(at: folder) }

    /// Goes through the recorder that meetings use. Nil when it was cancelled.
    @MainActor
    static func run(with tools: RecorderTools, for length: Duration, show: @escaping @MainActor (RecorderStatus) -> Void) async -> Outcome? {
        removeLeftovers()
        let place = folder.appendingPathComponent(UUID().uuidString)
        defer { removeLeftovers() }
        let last = LastStatus()
        let following = Task { @MainActor in
            for await status in await tools.capture.statusUpdates() {
                guard !Task.isCancelled else { return }
                if status.phase != .idle { last.status = status }
                show(status)
            }
        }
        defer { following.cancel() }
        let early = EarlyStop()
        do {
            try await withTaskCancellationHandler {
                try await tools.capture.start(folder: place, captureCallAudio: true)
            } onCancel: { early.begin(tools.capture) }
            // The question about the call's sound can still be open. Ten seconds count from its answer.
            for _ in 0..<750 where last.status.call.state == .starting || last.status.phase == .starting {
                try await Task.sleep(for: .milliseconds(100))
            }
            // Not waited for when the try is cut short: a real recording may be waiting behind it.
            let sound = Task { await tools.playTestSound() }
            defer { sound.cancel() }
            try await Task.sleep(for: length)
            let result = await tools.capture.stop(), status = last.status, played = await sound.value
            let check = await Task.detached { RecordingCheck(of: result, status: status) }.value
            return .checked(check, hadSound: played)
        } catch {
            // Waited for, or it could come late and stop the real recording that follows.
            await early.finish()
            _ = await tools.capture.stop()
            return Task.isCancelled || error is CancellationError ? nil : .failed(error.localizedDescription)
        }
    }

    /// Ends a start that is held up by a permission question.
    private final class EarlyStop: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        func begin(_ capture: any MeetingCapture) {
            lock.withLock { task = Task { _ = await capture.stop() } }
        }
        func finish() async { await lock.withLock { task }?.value }
    }

    @MainActor private final class LastStatus { var status = RecorderStatus(phase: .starting) }
}

extension RecorderModel {
    var isTrying: Bool { trial == .starting || trial == .listening }
}

/// A macOS sound, played by another program so that it counts as the sound of a call.
enum TestSound {
    static func play() async -> Bool {
        let sound = URL(fileURLWithPath: "/System/Library/Sounds/Glass.aiff")
        for turn in 0..<3 {
            if turn > 0 { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return false }
            let isPlayed = await Task.detached { () -> Bool in
                let player = Process()
                player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
                player.arguments = [sound.path]
                guard (try? player.run()) != nil else { return false }
                player.waitUntilExit()
                return player.terminationStatus == 0
            }.value
            guard isPlayed else { return false }
        }
        return true
    }
}

/// One track's result in words, with where to put it right.
struct TrialLine: Equatable, Identifiable {
    let title: String
    let text: String
    let isGood: Bool
    let settings: URL?
    var id: String { title }

    static func list(for check: RecordingCheck, hadSound: Bool) -> [TrialLine] {
        [microphone(check.microphone), call(check.call, hadSound: hadSound)]
    }

    private static func microphone(_ finding: RecordingCheck.Finding) -> TrialLine {
        let title = "Your microphone"
        switch finding {
        case .heard: return TrialLine(title: title, text: "It works. Your side was recorded.", isGood: true, settings: nil)
        case .faint:
            return TrialLine(title: title, text: "It works, but it was very quiet. If you were speaking, move closer or turn up the input volume.",
                             isGood: false, settings: RecordingAdvice.microphoneSilent.settings)
        case .silent:
            return TrialLine(title: title, text: "It gave only silence. Check that it isn't muted, and that the right one is chosen in System Settings.",
                             isGood: false, settings: RecordingAdvice.microphoneSilent.settings)
        case .unavailable(let reason):
            return TrialLine(title: title, text: "It wasn't recorded. \(reason)", isGood: false, settings: RecordingAdvice.unavailable(.microphone, "").settings)
        }
    }

    private static func call(_ finding: RecordingCheck.Finding, hadSound: Bool) -> TrialLine {
        let title = "Sound of the call", settings = RecordingAdvice.callSilent.settings
        switch finding {
        case .heard, .faint: return TrialLine(title: title, text: "It works. The sound of other apps was recorded.", isGood: true, settings: nil)
        case .silent where !hadSound:
            return TrialLine(title: title, text: "Nothing was heard, but the test sound couldn't be played either. Play a video and test again.", isGood: false, settings: nil)
        case .silent:
            return TrialLine(title: title, text: "The test sound was played, but only silence was recorded. Allow Personal Assistant in System Settings, "
                             + "under Privacy & Security, Screen & System Audio Recording. If it's on there already, turn it off and on again. Then quit the app, open it and test again.",
                             isGood: false, settings: settings)
        case .unavailable(let reason): return TrialLine(title: title, text: "It wasn't recorded. \(reason)", isGood: false, settings: settings)
        }
    }
}

struct TrialPane: View {
    @Environment(AppModel.self) private var model
    let trial: RecordingTrial

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch trial {
            case .starting: running("Getting ready to test", "If macOS asks, allow the microphone and the recording of system audio.")
            case .listening: running("Testing the recording", "Say a sentence. You will hear a short sound three times. Nothing of this is kept.")
            case .done(.failed(let reason)): result("The test didn't work", lines: [TrialLine(title: "Recording", text: reason, isGood: false, settings: nil)])
            case .done(.checked(let check, hadSound: let hadSound)):
                let lines = TrialLine.list(for: check, hadSound: hadSound)
                result(lines.allSatisfy(\.isGood) ? "Recording works on this Mac" : "Recording needs a look", lines: lines)
            }
        }
        .foregroundStyle(Theme.ink).padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func running(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.readingStrong)
            Text(detail).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        LevelRow(title: "Your microphone", track: .microphone, width: 84)
        LevelRow(title: "Sound of the call", track: .call, width: 84)
        Button("Stop the test") { model.recorder.stopTrial() }.buttonStyle(.small)
    }

    @ViewBuilder private func result(_ title: String, lines: [TrialLine]) -> some View {
        Text(title).font(.readingStrong)
        ForEach(lines) { line in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: line.isGood ? "checkmark" : "exclamationmark.triangle").foregroundStyle(line.isGood ? Theme.ink : Theme.risk)
                    .accessibilityLabel(line.isGood ? "Works" : "Needs a look")
                VStack(alignment: .leading, spacing: 6) {
                    Text(line.title).font(.controlStrong)
                    Text(verbatim: line.text).font(.control).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    if let settings = line.settings { Button("Open System Settings") { NSWorkspace.shared.open(settings) }.buttonStyle(.small) }
                }
            }
        }
        WrappingRow(spacing: 6, lineSpacing: 6) {
            Button("Test again") { model.recorder.tryRecording() }.buttonStyle(.small)
            Button("Close") { model.recorder.closeTrial() }.buttonStyle(.small)
        }
    }
}
