import AppKit
import AVFoundation
import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonalAssistant

final class CallWatchTests: XCTestCase {
    private let browser = MicApp(name: "Browser", bundleID: "browser", pid: 1), other = MicApp(name: "Other", bundleID: "other", pid: 2)

    private func take(_ watch: inout CallWatch, _ event: MicEvent, _ mode: AppSettings.MeetingOffer = .ask, offered: MicApp? = nil,
                      isRecording: Bool = false, recorded: MicApp? = nil) -> CallWatch.Answer {
        watch.take(event, mode: mode, offered: offered, isRecording: isRecording, recorded: recorded)
    }

    func testEachSettingDoesWhatItSays() {
        for (mode, answer) in [(AppSettings.MeetingOffer.ask, CallWatch.Answer.offer(browser)), (.automatic, .start(browser)), (.off, .nothing)] {
            var watch = CallWatch()
            XCTAssertEqual(take(&watch, .started(browser), mode), answer)
        }
    }

    func testANoLastsUntilTheCallIsOver() {
        var watch = CallWatch()
        XCTAssertEqual(take(&watch, .started(browser)), .offer(browser))
        watch.dismiss(browser)
        XCTAssertEqual(take(&watch, .started(browser)), .nothing)
        XCTAssertEqual(take(&watch, .stopped(browser)), .nothing)
        XCTAssertEqual(take(&watch, .started(browser)), .offer(browser))
    }

    func testAnUnansweredOfferGoesWithTheCall() {
        var watch = CallWatch()
        _ = take(&watch, .started(browser))
        XCTAssertEqual(take(&watch, .started(other), offered: browser), .nothing, "One offer at a time")
        XCTAssertEqual(take(&watch, .stopped(other), offered: browser), .nothing)
        XCTAssertEqual(take(&watch, .stopped(browser), offered: browser), .withdraw)
        _ = take(&watch, .started(browser))
        _ = take(&watch, .started(other), offered: browser)
        XCTAssertEqual(take(&watch, .stopped(browser), offered: browser), .offer(other), "The call behind it gets its turn")
    }

    func testOnlyTheRecordedCallEndsARecording() {
        var watch = CallWatch()
        XCTAssertEqual(take(&watch, .stopped(other), isRecording: true, recorded: browser), .nothing)
        XCTAssertEqual(take(&watch, .stopped(browser), isRecording: true, recorded: browser), .ended)
        XCTAssertEqual(take(&watch, .started(browser), isRecording: true, recorded: browser), .backAgain)
        XCTAssertEqual(take(&watch, .started(browser), isRecording: true), .adopt(browser))
    }

    func testARecordingByHandKnowsItsAppOnlyWhenItIsClear() {
        var watch = CallWatch()
        XCTAssertNil(watch.onlyApp)
        _ = take(&watch, .started(browser), .off)
        XCTAssertEqual(watch.onlyApp, browser)
        _ = take(&watch, .started(other), .off)
        XCTAssertNil(watch.onlyApp)
    }
}

final class RecordingAdviceTests: XCTestCase {
    private func status(_ phase: RecorderStatus.Phase = .recording, mic: TrackStatus = .init(state: .recording, level: 0.4, hasHeardSound: true),
                        call: TrackStatus = .init(state: .recording, level: 0.4, hasHeardSound: true), silent: Set<RecordingTrack> = []) -> RecorderStatus {
        RecorderStatus(phase: phase, elapsed: 9, microphone: mic, call: call, silentTracks: silent)
    }

    func testAGoodRecordingNeedsNothing() { XCTAssertEqual(RecordingAdvice.list(for: status()), []) }

    func testACallThatNeverGaveSoundPointsToThePermission() {
        let never = TrackStatus(state: .recording, level: 0, hasHeardSound: false)
        XCTAssertEqual(RecordingAdvice.list(for: status(call: never, silent: [.call])), [.callSilent])
        XCTAssertEqual(RecordingAdvice.list(for: status(silent: [.call])), [], "People stop talking now and then")
        XCTAssertEqual(RecordingAdvice.list(for: status(.paused, call: never, silent: [.call])), [])
        XCTAssertTrue(RecordingAdvice.callSilent.text.contains("System Audio"))
        XCTAssertNotNil(RecordingAdvice.callSilent.settings)
    }

    func testAMutedMicrophoneAndALostTrackAreBothTold() {
        let lost = TrackStatus(state: .unavailable("It was unplugged."), level: 0, hasHeardSound: true)
        let never = TrackStatus(state: .recording, level: 0, hasHeardSound: false, quietFor: 6)
        XCTAssertEqual(RecordingAdvice.list(for: status(mic: never, silent: [.microphone])), [.microphoneSilent])
        func worked(quietFor time: Double) -> TrackStatus { TrackStatus(state: .recording, level: 0, hasHeardSound: true, quietFor: time) }
        XCTAssertEqual(RecordingAdvice.list(for: status(mic: worked(quietFor: 30), silent: [.microphone])), [], "Some headsets are silent while one listens")
        XCTAssertEqual(RecordingAdvice.list(for: status(mic: worked(quietFor: 130), silent: [.microphone])), [.microphoneSilent])
        let list = RecordingAdvice.list(for: status(mic: lost, silent: [.microphone]))
        XCTAssertEqual(list, [.unavailable(.microphone, "It was unplugged.")])
        XCTAssertTrue(list[0].text.contains("It was unplugged."))
    }
}

final class TrialLineTests: XCTestCase {
    func testEachResultSaysWhatToDo() {
        let good = TrialLine.list(for: RecordingCheck(microphone: .heard, call: .heard), hadSound: true)
        XCTAssertTrue(good.allSatisfy { $0.isGood && $0.settings == nil })
        let refused = TrialLine.list(for: RecordingCheck(microphone: .silent, call: .silent), hadSound: true)
        XCTAssertTrue(refused.allSatisfy { !$0.isGood && $0.settings != nil })
        XCTAssertTrue(refused[1].text.contains("Screen & System Audio Recording"))
        XCTAssertFalse(TrialLine.list(for: RecordingCheck(microphone: .heard, call: .silent), hadSound: false)[1].text.contains("Allow"),
                       "Silence proves nothing when nothing was played")
        XCTAssertTrue(TrialLine.list(for: RecordingCheck(microphone: .unavailable("Unplugged."), call: .heard), hadSound: true)[0].text.contains("Unplugged."))
    }
}

/// SwiftUI resizing this window in the middle of drawing it once ended a real recording.
@MainActor
final class RecordingPanelTests: XCTestCase {
    func testTheTopStaysWhereItIs() throws {
        let now = NSRect(x: 100, y: 500, width: 348, height: 180)
        XCTAssertEqual(RecordingPanelController.frame(now, height: 260), NSRect(x: 100, y: 420, width: 348, height: 260))
        XCTAssertEqual(RecordingPanelController.frame(now, height: 116)?.maxY, 680)
    }
    func testAHeightThatIsAlreadyRightChangesNothing() {
        let now = NSRect(x: 0, y: 0, width: 348, height: 181)
        for height in [181, 180.3, 181.5] as [CGFloat] { XCTAssertNil(RecordingPanelController.frame(now, height: height)) }
    }
}

final class TranscriptWorkTests: XCTestCase {
    private func line(_ id: String, _ start: Double, _ text: String = "Okay", speaker: String = "Caller", confirmed: Bool = false) -> Segment {
        Segment(id: id, meetingID: "meeting", start: start, end: start + 5, speaker: speaker, text: text, projectID: nil, confirmed: confirmed)
    }

    func testMarkingFromHereOn() {
        let lines = [line("a", 0), line("b", 5), line("c", 10), line("d", 15)]
        var marked = TranscriptMarks.assign("one", from: "a", in: lines)
        marked = TranscriptMarks.assign("two", from: "c", in: marked)
        XCTAssertEqual(marked.map(\.projectID), ["one", "one", "two", "two"])
        marked = TranscriptMarks.assign(nil, to: ["b"], in: marked)
        XCTAssertEqual(TranscriptMarks.unmarked(marked, projects: ["one", "two"]), 1)
        XCTAssertEqual(TranscriptMarks.unmarked(marked, projects: ["two"]), 2, "A project that was taken off counts as none")
        XCTAssertEqual(TranscriptMarks.assign("one", from: "gone", in: lines), lines)
    }

    func testAShiftClickWorksBothWays() {
        let lines = [line("a", 0), line("b", 5), line("c", 10), line("d", 15)]
        XCTAssertEqual(TranscriptMarks.between("d", "b", in: lines), ["b", "c", "d"])
        XCTAssertEqual(TranscriptMarks.between("b", "d", in: lines), ["b", "c", "d"])
    }

    func testLinesOfRequestsAreCheckedFirst() {
        let lines = [line("a", 0, "It was 2 lakh"), line("b", 5, "Okay"), line("c", 10, "Move 12 orders to 15 January"), line("d", 15, "Send 40", confirmed: true)]
        let heard = HeardRequest(id: "h", meetingID: "meeting", projectID: "p", title: "", summary: "", quote: "Move 12 orders", speaker: "Caller", start: 10, state: .open)
        let found = LineToCheck.list(lines, heard: [heard])
        XCTAssertEqual(found.map(\.id), ["c", "a"])
        XCTAssertTrue(found[0].words.contains("15 January"))
    }
}

final class CorrectionSummaryTests: XCTestCase {
    private let portal = Project(id: "p", name: "Orders Portal", speechWords: ["GRN"]), hr = Project(id: "h", name: "HR App")
    private func meeting(_ note: CorrectionNote?) -> Meeting {
        var meeting = Meeting(id: "m", title: "Call", appName: "", state: .sorted, projectIDs: ["p"], duration: 0, startedAt: Date())
        meeting.correction = note
        return meeting
    }
    private func line(_ fix: Segment.Fix? = nil, unclear: String? = nil) -> Segment {
        var line = Segment(in: "m", start: 0, end: 1, speaker: "You", text: "x")
        line.fix = fix
        line.unclear = unclear
        return line
    }

    func testWhatIsSaidAboveATranscript() {
        XCTAssertNil(CorrectionSummary(meeting(nil), [line()], projects: [portal]))
        let done = CorrectionNote(engine: .claudeCode, parts: [.init(project: "p")])
        XCTAssertEqual(CorrectionSummary(meeting(done), [line(.assistant), line(.assistant), line(.user), line(unclear: "")], projects: [portal])?.text,
                       "Claude corrected 2 lines using Orders Portal's words.")
        XCTAssertEqual(CorrectionSummary(meeting(done), [line(unclear: "")], projects: [hr])?.unclear, 1)
        XCTAssertEqual(CorrectionSummary(meeting(done), [line()], projects: [hr])?.text, "Claude read the text and changed nothing.")
        let failed = CorrectionNote(engine: .codex, parts: [.init(project: "p", next: "x", problem: "No internet.")])
        XCTAssertEqual(CorrectionSummary(meeting(failed), [line()], projects: [portal])?.text, "")
        XCTAssertEqual(CorrectionSummary(meeting(failed), [line()], projects: [portal])?.problem, "The text wasn't corrected, so it's as it was heard. No internet.")
        XCTAssertEqual(CorrectionSummary(meeting(failed), [line(.assistant)], projects: [portal])?.text, "ChatGPT corrected one line using Orders Portal's words.")
    }

    func testOnlyTheUsersOwnWorkIsAskedAbout() {
        var checked = line()
        checked.confirmed = true
        XCTAssertEqual(TranscriptMarks.byUser([line(.assistant), line(.user), checked, line(.putBack), line()]), 2)
        XCTAssertEqual([line(.assistant), line(unclear: "x"), line()].filter(TranscriptFilter.unclear.shows).count, 1)
    }
}

@MainActor
final class MeetingCorrectionTests: AssistantTestCase {
    func testAFixedNumberIsFixedInTheRequestToo() throws {
        let ids = try DemoData.fill(assistant)
        var line = try XCTUnwrap(assistant.store.segments(of: ids.meeting).first)
        line.text = "Woh jo 20 orders hain na, unki date 16 January kar dena."
        line.confirmed = true
        try assistant.correct(line)
        let heard = try XCTUnwrap(assistant.store.heardRequests(of: ids.meeting).first)
        XCTAssertEqual(heard.quote, line.text)
        XCTAssertEqual(try assistant.store.heardRequests(of: ids.meeting).filter { $0.quote == line.text }.count, 1)
    }

    func testAHeardRequestMovesToAnotherProject() throws {
        let ids = try DemoData.fill(assistant)
        let heard = try XCTUnwrap(assistant.store.heardRequests(of: ids.meeting).last)
        try assistant.setProject(ids.hr, ofHeard: heard.id, in: ids.meeting)
        XCTAssertEqual(try assistant.store.heardRequests(of: ids.meeting).last?.projectID, ids.hr)
        try assistant.drop(heard.id, in: ids.meeting)
        XCTAssertThrowsError(try assistant.setProject(ids.portal, ofHeard: heard.id, in: ids.meeting))
    }
}

@MainActor
final class RecordingCompositionTests: AssistantTestCase {
    func testPiecesKeepTheirPlaceInTime() async throws {
        let recording = try writeRecording(to: root.appendingPathComponent("sound"),
                                           pieces: [(.microphone, at: 0, seconds: 2), (.microphone, at: 2, seconds: 2), (.microphone, at: 10, seconds: 1), (.call, at: 5, seconds: 1)])
        XCTAssertEqual(recording.micPieces.count, 3)
        let composition = try await RecordingComposition.make(recording)
        XCTAssertEqual(composition.duration.seconds, 11, accuracy: 0.2)
        let tracks = try await composition.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        let places = tracks[0].segments.filter { !$0.isEmpty }.map(\.timeMapping.target.start.seconds)
        XCTAssertEqual(places.count, 3)
        for (place, wanted) in zip(places, [0.0, 2, 10]) { XCTAssertEqual(place, wanted, accuracy: 0.1) }
        let call = try XCTUnwrap(tracks[1].segments.first { !$0.isEmpty })
        XCTAssertEqual(call.timeMapping.target.start.seconds, 5, accuracy: 0.1)
    }

    func testAFolderWithNothingToPlaySaysSo() async throws {
        do {
            _ = try await RecordingComposition.make(RecordingResult(micPieces: [], callPieces: [], duration: 0))
            XCTFail("It should have thrown")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }
}
