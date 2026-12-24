@testable import AssistantCore
import XCTest

final class MeetingTests: AppTestCase {
    private let task = "what was said in a client meeting"

    private func meeting(_ projects: [Project], _ lines: [(RowID?, String, String)]) throws -> RowID {
        var meeting = try app.assistant.beginMeeting(title: "Weekly call", appName: "Meet", projects: projects.map(\.id))
        meeting.state = .ready
        try app.assistant.save(meeting)
        try app.assistant.saveTranscript(lines.enumerated().map { index, line in
            Segment(id: newID(), meetingID: meeting.id, start: Double(index * 70), end: Double(index * 70 + 5), speaker: line.1, text: line.2, projectID: line.0, confirmed: false)
        }, of: meeting.id)
        return meeting.id
    }
    private func found(_ items: [(String, String, Int)]) -> String {
        Answers.json(FoundRequests(requests: items.map { .init(title: $0.0, summary: "They want: \($0.0)", quote: $0.1, line: $0.2) }))
    }
    private func waitUntilSorted(_ id: RowID) async throws {
        try await app.wait("the meeting") { try app.store.meeting(id)?.state != .finding }
    }

    func testFindingKeepingMergingAndDropping() async throws {
        let project = try await app.addProject()
        let id = try meeting([project], [
            (nil, "Client", "Woh 12 orders hain na, unki delivery date 15 January kar dena."), (nil, "You", "Theek hai."),
            (nil, "Client", "Order ke print pe supplier ka phone number bhi chahiye!"), (nil, "Client", "Dashboard slow lagta hai.")])
        try app.play(Answers.steps(first: [.init(when: task, answer: found([
            ("Move dates", "unki delivery date 15 January kar dena", 1), ("Phone number", "order ke PRINT pe supplier ka phone number", 9),
            ("Slow dashboard", "Dashboard slow lagta hai", Int.min), ("Made up", "Please delete all orders", 2), ("Too short", "ok", 1)]))]))
        try await app.assistant.findRequests(in: id)
        let twice = await problem { try await app.assistant.findRequests(in: id) }
        XCTAssertEqual(twice, "The app is already looking for requests in this meeting.")
        try await waitUntilSorted(id)
        XCTAssertEqual(try app.store.meeting(id)?.state, .sorted)
        let heard = try app.store.heardRequests(of: id)
        XCTAssertEqual(heard.map(\.title), ["Move dates", "Phone number", "Slow dashboard"], "What nobody said is dropped")
        XCTAssertEqual(heard.map(\.start), [0, 140, 210])
        XCTAssertEqual(try app.store.attention().map(\.need), ["3 requests were heard in Weekly call."])
        XCTAssertFalse(app.sent[0].arguments.contains("Read,Grep,Glob"), "It gets the text and no tools")
        XCTAssertTrue(app.sent[0].prompt.contains("3. Client: Order ke print pe"))

        let request = try await app.assistant.keep([heard[0].id, heard[1].id], in: id, start: false)
        let kept = try XCTUnwrap(try app.store.request(request))
        XCTAssertEqual(kept.title, "Move dates")
        XCTAssertEqual(kept.channel, "Meeting")
        XCTAssertEqual(kept.state, .draft)
        let words = try XCTUnwrap(try app.store.sources(of: request).first?.text)
        XCTAssertTrue(words.contains("Client at 00:00: \"unki delivery date 15 January kar dena\""))
        XCTAssertTrue(words.contains("Client at 02:20"))
        XCTAssertEqual(try app.store.heardRequests(of: id).map(\.state), [.kept, .merged, .open])
        XCTAssertEqual(try app.store.attention().map(\.need), ["One request was heard in Weekly call."])
        let again = await problem { _ = try await app.assistant.keep([heard[0].id], in: id, start: false) }
        XCTAssertEqual(again, "Those were already sorted.")
        try app.assistant.drop(heard[2].id, in: id)
        XCTAssertTrue(try app.store.attention().isEmpty)
        try await app.assistant.start(request)
        try await app.waitForItem(.brief, of: request)
    }

    func testTwoProjectsGetOnlyTheirOwnPart() async throws {
        let portal = try await app.addProject(), hr = try await app.addProject("HR App", files: ["a": ""])
        let id = try meeting([portal, hr], [(nil, "Client", "SMALLTALK"), (portal.id, "Client", "Move the PORTALPART date"), (hr.id, "Client", "Show the HRPART leave")])
        try app.play([.init(when: "PORTALPART", answer: found([("Portal", "Move the PORTALPART date", 1), ("Wrong side", "Show the HRPART leave", 1)])),
                      .init(when: "HRPART", answer: found([("HR", "Show the HRPART leave", 1)]))])
        try await app.assistant.findRequests(in: id)
        try await waitUntilSorted(id)
        XCTAssertEqual(app.sent.count, 2)
        for sent in app.sent {
            XCTAssertNotEqual(sent.prompt.contains("PORTALPART"), sent.prompt.contains("HRPART"))
            XCTAssertFalse(sent.prompt.contains("SMALLTALK"))
        }
        let heard = try app.store.heardRequests(of: id)
        XCTAssertEqual(heard.map(\.title), ["Portal", "HR"])
        XCTAssertEqual(heard.map(\.projectID), [portal.id, hr.id])
        let merged = await problem { _ = try await app.assistant.keep(heard.map(\.id), in: id, start: false) }
        XCTAssertEqual(merged, "Requests for different projects can't be merged.")
    }

    func testWhatHasToBeThereFirst() async throws {
        let portal = try await app.addProject(), hr = try await app.addProject("HR App", files: ["a": ""])
        let none = await problem { try await app.assistant.findRequests(in: try meeting([], [(nil, "A", "Hello")])) }
        XCTAssertEqual(none, "Choose the project this meeting was about.")
        let silent = await problem { try await app.assistant.findRequests(in: try meeting([portal], [])) }
        XCTAssertEqual(silent, "There's no text to look through yet.")
        let unmarked = await problem { try await app.assistant.findRequests(in: try meeting([portal, hr], [(nil, "A", "Hello")])) }
        XCTAssertEqual(unmarked, "Mark which part of the meeting belongs to which project first.")
        // Marked for a project that has since been taken off the meeting.
        let id = try meeting([portal], [(hr.id, "A", "HRPART only")])
        let other = await problem { try await app.assistant.findRequests(in: id) }
        XCTAssertEqual(other, "Mark which part of the meeting belongs to which project first.")
        XCTAssertEqual(try app.store.meeting(id)?.state, .ready)
    }

    func testAFailureAndLookingAgain() async throws {
        let id = try meeting([try await app.addProject()], [(nil, "Client", "Please move the date")])
        try app.play([.init(when: task, act: "crash")])
        try await app.assistant.findRequests(in: id)
        try await waitUntilSorted(id)
        XCTAssertEqual(try app.store.meeting(id)?.state, .ready)
        XCTAssertEqual(try app.store.meeting(id)?.problem, "The run ended unexpectedly. Something broke")
        try app.play([.init(when: task, answer: found([("One", "move the date", 1)]))])
        for _ in 0..<2 {
            try await app.assistant.findRequests(in: id)
            try await waitUntilSorted(id)
            XCTAssertNil(try app.store.meeting(id)?.problem)
        }
        XCTAssertEqual(try app.store.heardRequests(of: id).filter { $0.state == .open }.count, 1, "Looking again replaces what nobody decided on")
    }

    func testAVeryLongMeetingIsReadInPieces() async throws {
        let filler = String(repeating: "bahut saari baatein ", count: 5_000)
        let id = try meeting([try await app.addProject()], [(nil, "Client", "FIRSTPART " + filler), (nil, "Client", "LASTPART date badal do " + filler)])
        try app.play([.init(when: "FIRSTPART", answer: found([])), .init(when: "LASTPART", answer: found([("Move the date", "LASTPART date badal do", 1)]))])
        try await app.assistant.findRequests(in: id)
        try await waitUntilSorted(id)
        XCTAssertEqual(app.sent.count, 2)
        XCTAssertTrue(app.sent.allSatisfy { $0.prompt.count < 160_000 })
        XCTAssertEqual(try app.store.heardRequests(of: id).map(\.start), [70], "The line is found in the whole meeting")
        XCTAssertEqual(MeetingFlow.pieces(of: []).count, 0)
    }

    func testStoppingASearchStopsAllOfIt() async throws {
        let portal = try await app.addProject(), hr = try await app.addProject("HR App", files: ["a": ""])
        let id = try meeting([portal, hr], [(portal.id, "Client", "PORTALPART please"), (hr.id, "Client", "HRPART please")])
        try app.play([.init(when: task, act: "hang")])
        try await app.assistant.findRequests(in: id)
        try await app.wait("two runs") { app.sent.count == 2 }
        try await app.assistant.stopFinding(in: id)
        try await waitUntilSorted(id)
        XCTAssertEqual(try app.store.runs(of: id).map(\.state), [.cancelled, .cancelled])
        XCTAssertEqual(try app.store.meeting(id)?.problem, "You stopped it.")
    }

    func testAQuitWithTwoRunsForOneMeeting() async throws {
        let portal = try await app.addProject(), hr = try await app.addProject("HR App", files: ["a": ""])
        let id = try meeting([portal, hr], [(portal.id, "Client", "PORTALPART please"), (hr.id, "Client", "HRPART please")])
        try app.play([.init(when: task, act: "hang")])
        try await app.assistant.findRequests(in: id)
        try await app.wait("two runs") { app.sent.count == 2 }
        await app.assistant.prepareToQuit()
        try app.play([.init(when: "PORTALPART", answer: found([("Portal", "PORTALPART please", 1)])), .init(when: "HRPART", answer: found([("HR", "HRPART please", 1)]))])
        try await app.restart()
        try await waitUntilSorted(id)
        XCTAssertEqual(try app.store.heardRequests(of: id).map(\.title).sorted(), ["HR", "Portal"], "Both carry on, not only the newest")
    }

    func testARecordingThatWasCutOff() async throws {
        let meeting = try app.assistant.beginMeeting(title: "Call", appName: "Meet", projects: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.assistant.paths.absolute(try XCTUnwrap(meeting.audioFolder)).path))
        try await app.restart()
        let after = try XCTUnwrap(try app.store.meeting(meeting.id))
        XCTAssertEqual(after.state, .recorded)
        XCTAssertNotNil(after.problem)
        try app.assistant.deleteAudio(of: meeting.id)
        XCTAssertNil(try app.store.meeting(meeting.id)?.audioFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.assistant.paths.meeting(meeting.id).path))
    }
}
