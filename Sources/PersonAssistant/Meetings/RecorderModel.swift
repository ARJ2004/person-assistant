import AssistantCore
import Foundation
import MeetingKit
import Observation

/// Stub. The meetings screens replace this file.
@MainActor @Observable
final class RecorderModel {
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let assistant: Assistant
    init(assistant: Assistant) { self.assistant = assistant }

    /// True while something is being recorded, so quitting asks first.
    var isBusy: Bool { false }
    /// Called once, after the core is open.
    func launch() {}
    func stopForQuit() async {}
    /// For the voice note button in the paste window: turns an audio file into text on this Mac.
    func text(fromVoiceNote file: URL) async throws -> String { "" }
}
