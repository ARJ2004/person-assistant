import AssistantCore
import Foundation
import MeetingKit
import Observation

/// Downloads of speech models. Lives as long as the app, so one goes on while the user does something else, and Settings and the
/// Meetings page show the same one.
@MainActor @Observable
final class SpeechDownloads {
    typealias Fetch = @Sendable (SpeechModel, @escaping @Sendable (ModelDownloadProgress) -> Void) async throws -> Void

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
    /// The tests put stand-ins here.
    @ObservationIgnored var isInstalled: @Sendable (SpeechModel) -> Bool
    @ObservationIgnored var fetch: Fetch

    /// Called when a model came or went, so a recording that waits for one can go on.
    @ObservationIgnored var changed: () -> Void = {}

    private init(folder: URL) {
        let store = SpeechModelStore.shared(folder)
        self.store = store
        isInstalled = { store.isInstalled($0) }
        fetch = { try await store.download($0, progress: $1) }
    }

    /// For the pictures of the demo.
    func pretend(installed ids: Set<String>) {
        isInstalled = { ids.contains($0.id) }
        installed = ids
    }

    func look() {
        Task {
            let isInstalled = isInstalled
            // Counts every file of every model, so it's done away from the main thread.
            installed = await Task.detached {
                let parts = Set((SpeechModel.all + [.speakers]).flatMap(\.parts).filter(isInstalled))
                // One that's made of two is here when both of them are.
                return Set((SpeechModel.all + [.speakers]).filter { $0.parts.allSatisfy(parts.contains) }.map(\.id)).union(parts.map(\.id))
            }.value
            changed()
        }
    }

    /// - Parameter withSpeakers: also gets the small model that tells speakers apart, when it isn't here.
    func download(_ model: SpeechModel, withSpeakers: Bool = false) {
        guard tasks[model.id] == nil else { return }
        problems[model.id] = nil
        progress[model.id] = 0
        let fetch = fetch, needsSpeakers = withSpeakers && !isInstalled(.speakers)
        let size = Double(Self.size(of: model, without: isInstalled)), total = size + (needsSpeakers ? Double(SpeechModel.speakers.downloadSize) : 0)
        tasks[model.id] = Task {
            do {
                try await fetch(model) { now in Task { @MainActor [weak self] in self?.report(size * now.fraction / total, of: model.id) } }
                // Without it everyone in the call is "Caller", which is still useful. So a problem here stops nothing.
                if needsSpeakers { try? await fetch(.speakers) { _ in } }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { problems[model.id] = error.localizedDescription }
            }
            tasks[model.id] = nil
            progress[model.id] = nil
            look()
        }
    }
    private func report(_ fraction: Double, of id: String) { if tasks[id] != nil { progress[id] = max(progress[id] ?? 0, fraction) } }

    /// Another download that brings this model, or a part of it, along.
    func carrier(of model: SpeechModel) -> SpeechModel? {
        SpeechModel.all.first { $0 != model && progress[$0.id] != nil && !Set($0.parts).isDisjoint(with: model.parts) }
    }

    /// The bytes that are still to come.
    func sizeLeft(of model: SpeechModel) -> Int64 {
        Self.size(of: model) { installed.contains($0.id) }
    }
    private static func size(of model: SpeechModel, without isHere: (SpeechModel) -> Bool) -> Int64 {
        let left = model.parts.filter { !isHere($0) }
        return (left.isEmpty ? model.parts : left).reduce(0) { $0 + $1.downloadSize }
    }

    /// Stops a download. What has arrived is kept, so the next try goes on from there.
    func cancel(_ model: SpeechModel) { tasks[model.id]?.cancel() }
    func cancelAll() async {
        let running = Array(tasks.values)
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    func delete(_ model: SpeechModel) {
        problems[model.id] = nil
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
