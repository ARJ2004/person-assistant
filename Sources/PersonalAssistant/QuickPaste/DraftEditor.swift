import AppKit
import AssistantCore
import Observation
import UniformTypeIdentifiers

/// One request being typed. Saves half a second after typing stops, so closing or quitting loses nothing.
@MainActor @Observable
final class DraftEditor {
    struct VoiceNote: Identifiable {
        let id = UUID()
        let url: URL
        var problem: String?
        var name: String { url.lastPathComponent }
    }
    static let channels = ["WhatsApp", "Email", "Call", "In person", "Other"]
    static let audioEndings: Set<String> = ["ogg", "oga", "opus", "m4a", "mp3", "wav", "aac", "caf", "aif", "aiff", "amr", "flac"]

    @ObservationIgnored let model: AppModel

    var text = "" { didSet { if text != oldValue { edited() } } }
    /// Only ever set by the user. What the app thinks goes in `suggestion`.
    var projectID: RowID? { didSet { if projectID != oldValue { edited() } } }
    var sender = "" { didSet { if sender != oldValue { edited() } } }
    var channel = "" { didSet { if channel != oldValue { edited() } } }
    var receivedAt = Date() { didSet { if receivedAt != oldValue { edited() } } }
    /// Set while the user marks where one message holds more than one request.
    var cut: MessageCut?
    var problem: String?

    private(set) var id: RowID?
    private(set) var files: [Source] = []
    private(set) var voiceNotes: [VoiceNote] = []
    private(set) var filesComing = 0
    private(set) var suggestion: RowID?
    private(set) var isStarting = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var listening: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private let startProject: RowID?
    /// Told each time the draft being edited changes, so the paste window can find it again after a restart.
    @ObservationIgnored var onChangeOfDraft: (RowID?) -> Void = { _ in }

    /// Every editor that's open, so quitting in the middle of a word loses nothing.
    private static let open = NSHashTable<DraftEditor>.weakObjects()
    static func saveAll() { for editor in open.allObjects where editor.saving != nil { editor.save() } }

    init(model: AppModel, project: RowID? = nil) {
        self.model = model
        defer { Self.open.add(self) }
        startProject = project
        isLoading = true
        projectID = project
        isLoading = false
        suggest()
    }

    // MARK: What can be done now

    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty || !voiceNotes.isEmpty || filesComing > 0
    }
    var isListening: Bool { voiceNotes.contains { $0.problem == nil } }
    var canStart: Bool { hasContent && projectID != nil && !isStarting && filesComing == 0 && voiceNotes.isEmpty }
    var whyNotStart: String? {
        if !hasContent { return "Paste a message or add a file first" }
        if isListening { return "Wait until the voice note is turned into text" }
        if !voiceNotes.isEmpty { return "Remove the voice note that couldn't be read, or try it again" }
        if projectID == nil { return "Choose a project first. Nothing starts without one." }
        return nil
    }

    // MARK: Loading and saving

    /// Opens a saved draft. False when it was started or deleted in the meantime.
    @discardableResult
    func load(_ draft: RowID) -> Bool {
        guard let request = model.request(draft), request.state == .draft else { return false }
        isLoading = true
        defer { isLoading = false }
        clear()
        id = draft
        projectID = request.projectID
        sender = request.sender
        channel = request.channel
        receivedAt = request.receivedAt ?? request.createdAt
        text = ((try? model.store.sources(of: draft)) ?? []).filter { $0.kind == .text }.compactMap(\.text).joined(separator: "\n\n")
        readFiles()
        suggest()
        onChangeOfDraft(id)
        return true
    }

    private func edited() {
        guard !isLoading else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.save()
            self?.suggest()
        }
    }

    @discardableResult
    func save() -> RowID? { save(evenEmpty: false) }

    private func save(evenEmpty: Bool) -> RowID? {
        saving?.cancel()
        saving = nil
        // Started or deleted from another screen: what's typed from here on is a new draft.
        if let id, model.request(id)?.state != .draft { self.id = nil; files = [] }
        guard evenEmpty || hasContent || id != nil else { return nil }
        do {
            let saved = try model.assistant.saveDraft(id, text: text, project: projectID, sender: sender.trimmingCharacters(in: .whitespaces),
                                                      channel: channel, receivedAt: receivedAt)
            if id != saved { id = saved; onChangeOfDraft(saved) }
            return saved
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// Saves what's there. A draft with nothing left in it is deleted.
    func close() {
        guard hasContent else { return discard() }
        save()
    }

    func discard() {
        let old = id
        reset()
        if let old { model.perform { [model] in try await model.assistant.deleteRequest(old) } }
    }

    /// Ready for the next message.
    func reset() {
        isLoading = true
        defer { isLoading = false }
        clear()
        projectID = startProject
        suggest()
        onChangeOfDraft(nil)
    }
    private func clear() {
        saving?.cancel()
        saving = nil
        listening.values.forEach { $0.cancel() }
        listening = [:]
        id = nil; text = ""; projectID = nil; sender = ""; channel = ""; receivedAt = Date()
        files = []; voiceNotes = []; cut = nil; problem = nil; suggestion = nil
    }

    private func suggest() {
        guard projectID == nil else { suggestion = nil; return }
        // With one project there's nothing to guess, but the user still says yes (PRJ-3).
        if model.projects.count == 1 { suggestion = model.projects[0].id; return }
        let words = ([text] + files.compactMap(\.text) + files.compactMap(\.originalName)).joined(separator: "\n")
        suggestion = model.assistant.suggestProject(for: words)
    }

    // MARK: Files

    func chooseFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose pictures, Excel or CSV files, or voice notes"
        panel.prompt = "Add"
        panel.level = .modalPanel
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        problem = nil
        for url in urls {
            if Self.audioEndings.contains(url.pathExtension.lowercased()) { listen(to: url) } else {
                addSource { assistant, draft in try assistant.addFile(url, to: draft) }
            }
        }
    }
    func add(picture: Data) {
        problem = nil
        addSource { assistant, draft in try assistant.addImage(picture, to: draft) }
    }

    /// Reading a large sheet takes a moment, so it's done away from the main thread.
    private func addSource(_ add: @escaping @Sendable (Assistant, RowID) throws -> Void) {
        guard let draft = save(evenEmpty: true) else { return }
        filesComing += 1
        let assistant = model.assistant
        Task {
            do { try await Task.detached(priority: .userInitiated) { try add(assistant, draft) }.value } catch {
                problem = error.localizedDescription
            }
            filesComing -= 1
            if id == draft { readFiles(); suggest() }
        }
    }

    func remove(_ file: Source) {
        guard let id else { return }
        do { try model.assistant.removeSource(file, from: id) } catch { problem = error.localizedDescription }
        readFiles()
        suggest()
    }

    private func readFiles() {
        guard let id else { files = []; return }
        files = ((try? model.store.sources(of: id)) ?? []).filter { $0.kind != .text }
    }

    // MARK: Voice notes

    private func listen(to url: URL) {
        guard let draft = save(evenEmpty: true) else { return }
        let note = VoiceNote(url: url)
        voiceNotes.append(note)
        listening[note.id] = Task { await turnIntoText(note, for: draft) }
    }

    private func turnIntoText(_ note: VoiceNote, for draft: RowID) async {
        do {
            let words = try await model.recorder.text(fromVoiceNote: note.url, project: projectID ?? suggestion).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !words.isEmpty else { throw AssistantError("No speech was heard in it.") }
            try model.assistant.addVoiceNote(note.url, text: words, to: draft)
            forget(note)
            if id == draft { readFiles(); suggest() }
        } catch {
            if Task.isCancelled { return }
            listening[note.id] = nil
            if let index = voiceNotes.firstIndex(where: { $0.id == note.id }) { voiceNotes[index].problem = error.localizedDescription }
        }
    }
    func listenAgain(to note: VoiceNote) {
        forget(note)
        listen(to: note.url)
    }
    /// Stops working on a voice note and takes it out. The file itself stays where it is.
    func forget(_ note: VoiceNote) {
        listening.removeValue(forKey: note.id)?.cancel()
        voiceNotes.removeAll { $0.id == note.id }
    }

    // MARK: Starting

    /// Starts the request. False when it couldn't, with the reason in `problem`.
    @discardableResult
    func start() async -> Bool {
        guard canStart, let id = save() else { return false }
        return await starting { [model] in try await model.assistant.start(id) }
    }

    /// Makes one request from each marked part. They all keep the sender, the project and the files.
    @discardableResult
    func split(start: Bool) async -> Bool {
        guard let parts = cut?.parts, parts.count > 1, let id = save() else { return false }
        var failure: String?
        let isSplit = await starting { [model] in
            let made = try model.assistant.split(id, into: parts)
            guard start else { return }
            // From here on the parts are saved as drafts. One that can't start stays one, and the others go on.
            for request in made {
                do { try await model.assistant.start(request) } catch { failure = error.localizedDescription }
            }
        }
        if let failure { problem = "The parts are saved as drafts, but not all of them could start. \(failure)" }
        return isSplit && failure == nil
    }

    private func starting(_ action: () async throws -> Void) async -> Bool {
        isStarting = true
        defer { isStarting = false }
        problem = nil
        do {
            try await action()
            rememberSender()
            reset()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func rememberSender() {
        let name = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, model.settings.senders.first != name else { return }
        model.update { settings in
            settings.senders = Array(([name] + settings.senders.filter { $0.caseInsensitiveCompare(name) != .orderedSame }).prefix(12))
        }
    }
}
