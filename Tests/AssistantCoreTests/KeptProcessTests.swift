@testable import AssistantCore
import XCTest

final class KeptProcessTests: XCTestCase {
    private var notes: URL!
    override func setUp() { notes = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(newID())", isDirectory: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: notes) }

    private var saved: [String] { (try? FileManager.default.contentsOfDirectory(atPath: notes.path)) ?? [] }
    private func start(_ script: String) throws -> KeptProcess { try KeptProcess("/bin/sh", ["-c", script], environment: ["PATH": "/usr/bin:/bin"], notes: notes) }
    private func eventually(_ what: String, line: UInt = #line, _ isTrue: () -> Bool) async throws {
        for _ in 0..<200 { if isTrue() { return }; try await Task.sleep(for: .milliseconds(25)) }
        XCTFail(what, line: line)
    }

    func testItsNoteIsThereForAsLongAsItRuns() async throws {
        let kept = try start("exec sleep 30")
        XCTAssertEqual(saved.count, 1)
        XCTAssertNil(kept.lastWords)
        kept.stop()
        try await eventually("It's still running") { kept.lastWords != nil }
        try await eventually("The note stayed") { saved.isEmpty }
    }

    func testItsLastWordsAreKept() async throws {
        let kept = try start("echo gone >&2; exit 3")
        try await eventually("It's still running") { kept.lastWords != nil }
        XCTAssertEqual(kept.lastWords, "gone\n")
    }

    func testAProgramThatIsntThereLeavesNothing() {
        XCTAssertThrowsError(try KeptProcess("/no/such/program", [], environment: [:], notes: notes))
        XCTAssertEqual(saved, [])
    }

    func testLeftoversEndAtTheNextLaunch() async throws {
        let kept = try start("exec sleep 30"), note = notes.appendingPathComponent(try XCTUnwrap(saved.first))
        let mark = try XCTUnwrap(ChildProcess.mark(from: note))
        // The same number with another start is another program by now.
        let stranger = notes.appendingPathComponent("stranger"), odd = notes.appendingPathComponent("odd")
        try FileManager.default.removeItem(at: note)
        try Data("\(mark.pid) \(mark.startedAt - 5)".utf8).write(to: stranger)
        try Data("not a note".utf8).write(to: odd)
        KeptProcess.endLeftovers(in: notes)
        XCTAssertEqual(saved, [])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(ChildProcess.isRunning(mark), "It belongs to someone else")
        try Data("\(mark.pid) \(mark.startedAt)".utf8).write(to: note)
        KeptProcess.endLeftovers(in: notes)
        try await eventually("It's still running") { !ChildProcess.isRunning(mark) }
        XCTAssertEqual(saved, [])
        await kept.waitForExit()
    }

    func testAnEmptyOrMissingFolderIsFine() { KeptProcess.endLeftovers(in: notes) }
}
