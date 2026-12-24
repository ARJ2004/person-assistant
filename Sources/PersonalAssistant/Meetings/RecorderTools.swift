import AssistantCore
import Foundation
import MeetingKit

/// What records a meeting. The app uses `MeetingRecorder`; the tests use one without devices.
protocol MeetingCapture: Sendable {
    func start(folder: URL, captureCallAudio: Bool) async throws
    func stop() async -> RecordingResult
    func pause() async
    func resume() async
    func statusUpdates() async -> AsyncStream<RecorderStatus>
}
extension MeetingRecorder: MeetingCapture {}

/// The sound of a meeting on disk: what this app recorded, or one file that was added.
enum MeetingAudio: Sendable, Equatable {
    case tracks(RecordingResult)
    case file(URL)

    static let importedName = "imported"

    /// Looks through the folder itself, so it also finds what was recorded before a crash.
    static func find(in folder: URL) async -> MeetingAudio? {
        await Task.detached(priority: .userInitiated) {
            if let recorded = try? RecordingResult.recover(from: folder), !recorded.isEmpty { return .tracks(recorded) }
            let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return names.first { $0.deletingPathExtension().lastPathComponent == importedName }.map { .file($0) }
        }.value
    }
}

/// Everything about sound and speech that touches a device, the network or a large model.
struct RecorderTools: Sendable {
    var capture: any MeetingCapture
    /// Tells when other apps use the microphone. The object keeps the watching alive.
    var watch: @Sendable (_ ignored: Set<String>) -> (events: AsyncStream<MicEvent>, keeper: AnyObject)
    var isInstalled: @Sendable (SpeechModel) -> Bool
    /// What can do a model's work now: its parts that are here, and an older model in the place of one that isn't.
    var ready: @Sendable (SpeechModel) -> [SpeechModel]
    /// True when part of a model has arrived, but not all of it.
    var hasStarted: @Sendable (SpeechModel) -> Bool = { _ in false }
    var download: @Sendable (SpeechModel, @escaping @Sendable (ModelDownloadProgress) -> Void) async throws -> Void
    /// The words are names and terms that may be said.
    var transcribe: @Sendable (MeetingAudio, SpeechModel, _ words: [String], @escaping @Sendable (SpeechProgress) -> Void) async throws -> [SpokenSegment]
    var unload: @Sendable () async -> Void
    /// Plays a short sound from outside this app, whose own sounds are never recorded. False when it couldn't.
    var playTestSound: @Sendable () async -> Bool = { await TestSound.play() }
    /// Shows or hides the small window over other apps.
    var showPanel: @MainActor @Sendable (RecorderModel, Bool) -> Void

    @MainActor
    static func live(models folder: URL) -> RecorderTools {
        let store = SpeechModelStore.shared(folder)
        let transcriber = Transcriber(store: store)
        let panel = RecordingPanelController()
        return RecorderTools(
            capture: MeetingRecorder(),
            watch: { ignored in
                let watcher = MicWatcher(ignoring: ignored)
                return (watcher.start(), watcher)
            },
            isInstalled: { store.isInstalled($0) },
            ready: { store.ready(for: $0) },
            hasStarted: { store.hasStarted($0) },
            download: { try await store.download($0, progress: $1) },
            transcribe: { audio, model, words, progress in
                let options = TranscriptionOptions(words: words)
                switch audio {
                case .tracks(let recording): return try await transcriber.transcribe(recording, model: model, options: options, progress: progress)
                case .file(let url): return try await transcriber.transcribe(file: url, model: model, options: options, progress: progress)
                }
            },
            unload: { await transcriber.unload() },
            showPanel: { panel.show($0, isShown: $1) })
    }
}

/// Runs jobs one after the other. One speech model at a time is all a small Mac can hold.
@MainActor
final class OneAtATime {
    private var last: Task<Void, Never>?

    func run<Result: Sendable>(_ body: @escaping @MainActor () async throws -> Result) async throws -> Result {
        let before = last
        let task = Task { () async throws -> Result in
            await before?.value
            try Task.checkCancellation()
            return try await body()
        }
        last = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
