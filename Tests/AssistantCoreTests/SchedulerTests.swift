@testable import AssistantCore
import XCTest

final class SchedulerTests: AppTestCase {
    private func setLimit(_ limit: Int) async throws {
        var settings = AppSettings()
        settings.runsAtOnce = limit
        try await app.assistant.save(settings)
    }

    func testTheLimitHoldsAndSeveralRunInOneProject() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.sortTask, answer: Answers.sort(), waitFor: app.gate("a"))]))
        let project = try await app.addProject()
        var ids: [RowID] = []
        for number in 0..<7 { ids.append(try await app.start("Request \(number)", in: project)) }
        try await app.wait("three runs") { app.sent.count == 3 }
        XCTAssertEqual(try app.store.runs(states: [.running]).count, 3)
        XCTAssertEqual(try app.store.runs(states: [.queued]).count, 4)
        XCTAssertEqual(Set(app.sent.compactMap { sent in ids.firstIndex { id in sent.prompt.contains("Request \(ids.firstIndex(of: id) ?? 9)") } }), [0, 1, 2], "The oldest first")
        // A higher limit counts at once.
        try await setLimit(5)
        try await app.wait("five runs") { app.sent.count == 5 }
        XCTAssertEqual(try app.store.runs(states: [.running]).count, 5)

        let most = Peak(), store = app.store
        store.database.observe { most.note((try? store.runs(states: [.starting, .running, .stopping]).count) ?? 0) }
        app.open(gate: "a")
        for id in ids { try await app.waitForItem(.brief, of: id) }
        XCTAssertLessThanOrEqual(most.value, 5)
        XCTAssertGreaterThan(most.value, 1)
    }

    func testAnswersGoFirst() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let project = try await app.addProject(), asked = try await app.start("asked", in: project)
        try await app.waitForItem(.question, of: asked)
        try await setLimit(1)
        try app.play(Answers.steps(first: [.init(when: "blocker", answer: Answers.sort(), waitFor: app.gate("a"), once: true)]))
        let blocker = try await app.start("blocker", in: project)
        try await app.waitForRun(.sort, of: blocker)
        for number in 0..<3 { _ = try await app.start("waiting \(number)", in: project) }
        try await app.answerAll(asked)
        let chat = try app.assistant.newChat(in: project.id)
        let count = app.sent.count
        app.open(gate: "a")
        try await app.waitForItem(.brief, of: asked)
        XCTAssertTrue(app.sent[count].prompt.contains(Answers.briefTask), "The answered request goes before those that came earlier")
        _ = chat
    }

    func testAChatDoesntWaitBehindRequests() async throws {
        try await setLimit(1)
        try app.play([.init(when: "blocker", answer: Answers.sort(), waitFor: app.gate("a"), once: true), .init(when: "Hello", answer: "Hi")] + Answers.steps())
        let project = try await app.addProject(), blocker = try await app.start("blocker", in: project)
        try await app.waitForRun(.sort, of: blocker)
        _ = try await app.start("waiting", in: project)
        let chat = try app.assistant.newChat(in: project.id)
        try await app.assistant.send("Hello", in: chat)
        app.open(gate: "a")
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 2 }
        XCTAssertTrue(app.sent[1].prompt.contains("Hello"))
    }

    /// Everything at once, to shake out races: starts, stops, tries again, cancels and deletes.
    func testManyThingsAtOnce() async throws {
        try await setLimit(6)
        let project = try await app.addProject(), assistant = app.assistant
        var ids: [RowID] = []
        for number in 0..<18 { ids.append(try app.draft("Request \(number)", in: project)) }
        await withTaskGroup(of: Void.self) { group in
            for (number, id) in ids.enumerated() {
                group.addTask {
                    try? await assistant.start(id)
                    try? await Task.sleep(for: .milliseconds(number * 7 % 60))
                    switch number % 6 {
                    case 1: try? await assistant.cancel(id)
                    case 2: try? await assistant.stop(id); try? await assistant.retry(id)
                    case 3: try? await assistant.deleteRequest(id)
                    case 4: try? await assistant.stop(id)
                    default: break
                    }
                }
            }
        }
        for (number, id) in ids.enumerated() {
            switch number % 6 {
            case 1: XCTAssertEqual(try app.state(of: id), .cancelled)
            case 3: XCTAssertNil(try app.store.request(id))
            case 2, 4:
                if try app.state(of: id) == .stuck {
                    try await app.wait("the old run to end") { try app.store.openRun(of: id) == nil }
                    XCTAssertEqual(try app.item(.stuck, of: id)?.need, "You stopped it. Everything found so far is saved.")
                    try await app.assistant.retry(id)
                }
                try await app.waitForItem(.brief, of: id)
            default: try await app.waitForItem(.brief, of: id)
            }
        }
        try await app.waitUntilIdle()
        XCTAssertEqual(try app.store.runs(states: [.queued, .starting, .running, .stopping, .interrupted]).count, 0)
        XCTAssertFalse(try app.store.attention().contains { $0.kind == .stuck })
        for sent in app.sent { XCTAssertFalse(TestApp.isAlive(sent.pid)) }
    }
}

final class Peak: @unchecked Sendable {
    private let lock = NSLock()
    private var most = 0
    var value: Int { lock.withLock { most } }
    func note(_ number: Int) { lock.withLock { most = max(most, number) } }
}
