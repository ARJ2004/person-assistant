import Foundation
import XCTest
@testable import AssistantCore

/// The app had another name for a day. Nothing saved under it may be lost.
final class NewNameTests: XCTestCase {
    private var base: URL!
    private var old: URL { base.appendingPathComponent("Person Assistant", isDirectory: true) }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func testDataMovesOnceAndTheOldPathStillWorks() throws {
        let before = try AppPaths(root: old)
        let sound = before.meeting("m1").appendingPathComponent("mic-0001-000000000.aac")
        try AppPaths.writePrivate(Data("sound".utf8), to: sound)
        do { try Store(url: before.database).save(Project(id: "p1", name: "Orders Portal")) }

        let moved = try AppPaths(root: AppPaths.moveOldData(in: base))
        XCTAssertEqual(moved.root.lastPathComponent, "Personal Assistant")
        XCTAssertEqual(text(moved.meeting("m1").appendingPathComponent("mic-0001-000000000.aac")), "sound")
        XCTAssertEqual(try Store(url: moved.database).projects().map(\.name), ["Orders Portal"])
        XCTAssertEqual(text(sound), "sound", "Working copies and waiting runs know their files by the old path")

        // Again, as at every launch: the link is not taken for data.
        XCTAssertEqual(try AppPaths.moveOldData(in: base).path, moved.root.path)
        XCTAssertEqual(text(sound), "sound")
    }

    func testNothingMovesUnderAnAppThatIsStillOpen() throws {
        let before = try AppPaths(root: old)
        try AppPaths.writePrivate(Data("sound".utf8), to: before.meeting("m1").appendingPathComponent("a.aac"))
        do {
            let lock = try before.claim()
            XCTAssertThrowsError(try AppPaths.moveOldData(in: base)) { XCTAssertTrue($0.localizedDescription.contains("still open")) }
            XCTAssertEqual(text(before.meeting("m1").appendingPathComponent("a.aac")), "sound")
            XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("Personal Assistant").path))
            _ = lock
        }
        XCTAssertNoThrow(try AppPaths.moveOldData(in: base))
    }

    func testAFreshMacAndNewDataAreLeftAlone() throws {
        XCTAssertEqual(try AppPaths.moveOldData(in: base).lastPathComponent, "Personal Assistant")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: base.path), [])
        let new = try AppPaths(root: base.appendingPathComponent("Personal Assistant", isDirectory: true))
        try AppPaths.writePrivate(Data("new".utf8), to: new.guides.appendingPathComponent("g.md"))
        _ = try AppPaths(root: old)
        _ = try AppPaths.moveOldData(in: base)
        XCTAssertEqual(text(new.guides.appendingPathComponent("g.md")), "new")
    }
}
