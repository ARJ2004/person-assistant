import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonalAssistant

/// The app's own way from a recorded call to its text, with the real models: the store, the transcriber and the meeting on disk.
/// Takes minutes and downloads up to 1.5 GB, so it only runs when RUN_SPEECH_TESTS is 1.
@MainActor
final class RealSpeechPathTests: AssistantTestCase {
    private func useKeptModels() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_SPEECH_TESTS"] == "1", "Set RUN_SPEECH_TESTS=1 to run this")
        // Models that are here already aren't downloaded once more.
        if let kept = ProcessInfo.processInfo.environment["SPEECH_MODELS_FOLDER"] {
            try FileManager.default.createDirectory(atPath: kept, withIntermediateDirectories: true)
            try FileManager.default.removeItem(at: assistant.paths.models)
            try FileManager.default.createSymbolicLink(at: assistant.paths.models, withDestinationURL: URL(fileURLWithPath: kept, isDirectory: true))
        }
    }

    private func say(_ text: String, voice: String) throws -> [Float] {
        let url = root.appendingPathComponent("\(UUID().uuidString).wav"), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@48000", text]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "say failed for \(voice)")
        return try AudioReader.samples(of: url)
    }

    func testAnOldTextOfACallIsMadeAgain() async throws {
        try useKeptModels()
        // Not inside the app's own data, which no project may be in.
        let code = root.deletingLastPathComponent().appendingPathComponent("code-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: code) }
        let project = try assistant.addProject(name: "Orders Portal", folders: [code])
        try assistant.setSpeechWords(["Orders Portal", "challan"], of: project)
        var meeting = try assistant.beginMeeting(title: "Weekly call", appName: "", projects: [project])
        let folder = assistant.paths.absolute(try XCTUnwrap(meeting.audioFolder))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let own = try say("The new report shows the wrong total for every customer.", voice: "Rishi")
        let caller = try say("मुझे ऑर्डर पेज पर एक एक्सपोर्ट बटन चाहिए। यह काम शुक्रवार तक हो जाना चाहिए।", voice: "Lekha")
        for (samples, track, start) in [(own, RecordingTrack.microphone, 0.0), (caller, .call, 8)] {
            let writer = PieceWriter(folder: folder, track: track)
            try writer.append(samples, endingAt: start + Double(samples.count) / 16_000)
            writer.closePiece()
        }
        meeting.state = .recorded
        try assistant.save(meeting)
        try assistant.setText([Segment(in: meeting.id, start: 0, end: 20, speaker: "Caller", text: "nan")], of: meeting.id, madeWith: TextSetup(model: "hinglish"))

        let model = AppModel(assistant: assistant), speech = model.recorder.speech, id = meeting.id
        XCTAssertTrue(speech.hasOlderText(try XCTUnwrap(try assistant.store.meeting(id))))
        let start = Date()
        speech.textAgain(id, better: true)
        var steps: [String] = []
        while Date().timeIntervalSince(start) < 1_500 {
            if let words = speech.jobs[id]?.words, words != steps.last { steps.append(words) }
            if case .failed(let reason) = speech.download { return XCTFail(reason) }
            if try assistant.store.meeting(id)?.textAgain == nil { break }
            if let problem = try assistant.store.meeting(id)?.textAgain?.problem { return XCTFail(problem) }
            try await Task.sleep(for: .milliseconds(200))
        }
        let after = try XCTUnwrap(try assistant.store.meeting(id)), lines = try assistant.store.segments(of: id)
        print("SPEECH the app's whole way, \(Int(Date().timeIntervalSince(start))) s of work: \(steps)")
        for line in lines { print("SPEECH   \(line.speaker): \(line.text) [\(line.otherText ?? "")]") }
        XCTAssertEqual(after.textSetup, TextSetup(model: "best"))
        XCTAssertFalse(speech.hasOlderText(after))
        let mine = lines.filter { $0.speaker == "You" }.map(\.text).joined(separator: " ").lowercased()
        let theirs = lines.filter { $0.speaker != "You" }
        for word in ["report", "wrong total", "customer"] { XCTAssertTrue(mine.contains(word), mine) }
        XCTAssertTrue(theirs.map(\.text).joined(separator: " ").lowercased().contains("button"), "\(theirs.map(\.text))")
        XCTAssertTrue(theirs.contains { $0.otherText != nil }, "The other version is saved for the correction")
        XCTAssertEqual(theirs.first?.start ?? 0, 8, accuracy: 0.8)
        XCTAssertTrue(steps.contains { $0.hasPrefix("First pass") } && steps.contains { $0.hasPrefix("Second pass") }, "\(steps)")
        await model.recorder.stopForQuit()
    }
}
