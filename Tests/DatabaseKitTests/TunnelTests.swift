import AssistantCore
@testable import DatabaseKit
import XCTest

/// The process that stands for ssh here never lets anything through.
final class TunnelTests: XCTestCase {
    private var folder: URL!
    private var notes: URL { folder.appendingPathComponent("notes") }
    private let mark = "71.\(Int.random(in: 100_000...999_999))"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tunnel-\(newID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func program(_ script: String) throws -> String {
        let file = folder.appendingPathComponent("ssh")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file.path
    }
    private func isRunning() async throws -> Bool { try await Command.run("/bin/ps", ["-axww", "-o", "command"]).output.contains("sleep \(mark)") }
    private func eventually(_ what: String, line: UInt = #line, _ isTrue: () async throws -> Bool) async throws {
        for _ in 0..<100 { if try await isTrue() { return }; try await Task.sleep(for: .milliseconds(50)) }
        XCTFail(what, line: line)
    }
    private var saved: [String] { (try? FileManager.default.contentsOfDirectory(atPath: notes.path)) ?? [] }
    private var target: DatabaseTarget { DatabaseTarget(kind: .postgres, host: "db.example.com", port: 5432, database: "a", user: "b", password: "c", sshHost: "bastion") }

    /// As when the app is quit while a connection is still being made.
    func testClosingEndsATunnelThatIsStillOpening() async throws {
        let reader = DatabaseReader(idleSeconds: 60, ssh: try program("exec sleep \(mark)")), target = target
        reader.keepNotes(in: notes)
        let work = Task { try await reader.check(target, key: "p") }
        try await eventually("ssh never started") { try await self.isRunning() }
        XCTAssertEqual(saved.count, 1)
        let began = Date()
        await reader.closeAll()
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        try await eventually("ssh is still there") { try await !self.isRunning() }
        try await eventually("Its note is still there") { saved.isEmpty }
        let result = await work.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "Nobody is told of a fault: \($0)") }
    }

    func testStoppingEndsItToo() async throws {
        let reader = DatabaseReader(idleSeconds: 60, ssh: try program("exec sleep \(mark)")), target = target
        let work = Task { try await reader.check(target, key: "p") }
        try await eventually("ssh never started") { try await self.isRunning() }
        work.cancel()
        _ = await work.result
        try await eventually("ssh is still there") { try await !self.isRunning() }
    }

    func testItsOwnWordsAreUsed() async throws {
        let reader = DatabaseReader(idleSeconds: 60, ssh: try program("echo 'me@bastion: Permission denied (publickey).' >&2; exit 255"))
        do { _ = try await reader.check(target, key: "p"); XCTFail("It worked") } catch { XCTAssertTrue(error.localizedDescription.contains("needs a password or a key"), error.localizedDescription) }
        let missing = DatabaseReader(idleSeconds: 60, ssh: "/no/such/ssh")
        do { _ = try await missing.check(target, key: "p"); XCTFail("It worked") } catch { XCTAssertTrue(error.localizedDescription.contains("ssh couldn't be started"), error.localizedDescription) }
    }
}
