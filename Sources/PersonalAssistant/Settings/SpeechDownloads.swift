import AssistantCore
import Foundation
import MeetingKit
import Observation

/// Downloads of speech models. Lives as long as the app, so one goes on while the user does something else.
@MainActor @Observable
final class SpeechDownloads {
    private static var shared: [URL: SpeechDownloads] = [:]
    static func of(_ assistant: Assistant) -> SpeechDownloads {
        let folder = assistant.paths.models
        if let known = shared[folder] { return known }
        let made = SpeechDownloads(folder: folder)
        shared[folder] = made
        return made
    }

    private(set) var installed: Set<String> = []
    /// From 0 to 1, for each model on its way.
    private(set) var progress: [String: Double] = [:]
    private(set) var problems: [String: String] = [:]
    @ObservationIgnored private let store: SpeechModelStore
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    /// Called when a model came or went, so a recording that waits for one can go on.
    @ObservationIgnored var changed: () -> Void = {}

    private init(folder: URL) { store = .shared(folder) }

    func look() {
        let store = store
        Task {
            // Counts every file of every model, so it's done away from the main thread.
            installed = await Task.detached { Set((SpeechModel.all + [.speakers]).filter { store.isInstalled($0) }.map(\.id)) }.value
            changed()
        }
    }

    func download(_ model: SpeechModel) {
        guard tasks[model.id] == nil else { return }
        problems[model.id] = nil
        progress[model.id] = 0
        tasks[model.id] = Task {
            do {
                try await store.download(model) { [weak self] now in Task { @MainActor in self?.report(now.fraction, of: model.id) } }
            } catch {
                if !Task.isCancelled { problems[model.id] = error.localizedDescription }
            }
            tasks[model.id] = nil
            progress[model.id] = nil
            look()
        }
    }
    private func report(_ fraction: Double, of id: String) { if tasks[id] != nil { progress[id] = fraction } }

    /// Stops a download. What has arrived is kept, so the next try goes on from there.
    func cancel(_ model: SpeechModel) { tasks[model.id]?.cancel() }

    func delete(_ model: SpeechModel) {
        Task {
            do { try await store.delete(model) } catch { problems[model.id] = error.localizedDescription }
            look()
        }
    }
}

extension SpeechModelStore {
    @MainActor private static var opened: [URL: SpeechModelStore] = [:]
    /// One for each folder, so Settings and a meeting never download the same model at the same time.
    @MainActor static func shared(_ folder: URL) -> SpeechModelStore {
        if let known = opened[folder] { return known }
        let made = SpeechModelStore(folder: folder)
        opened[folder] = made
        return made
    }
}
