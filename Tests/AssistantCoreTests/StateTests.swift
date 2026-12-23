@testable import AssistantCore
import XCTest

final class StateTests: XCTestCase {
    /// Written out by hand from the diagram in the architecture, so a change in the code has to be meant.
    private let allowed: [RequestState: Set<RequestState>] = [
        .draft: [.preparing, .cancelled],
        .preparing: [.draft, .preparing, .needsAnswers, .investigating, .stuck, .cancelled],
        .needsAnswers: [.preparing, .investigating, .cancelled],
        .investigating: [.preparing, .needsAnswers, .reportReady, .stuck, .cancelled],
        .reportReady: [.investigating, .approved, .declined, .cancelled],
        .approved: [.reportReady, .changing, .done, .cancelled],
        .changing: [.approved, .changeReady, .stuck, .cancelled],
        .changeReady: [.changing, .approved, .done, .cancelled],
        .stuck: [.preparing, .investigating, .changing, .cancelled],
        .done: [], .declined: [], .cancelled: []
    ]

    func testEveryMoveIsAllowedOrRefusedAsWritten() {
        for from in RequestState.allCases {
            for to in RequestState.allCases {
                XCTAssertEqual(from.canMove(to: to), allowed[from]?.contains(to), "\(from.rawValue) to \(to.rawValue)")
            }
        }
    }

    func testARefusedMoveChangesNothingAndSaysWhy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try Store(url: nil), flow = RequestFlow(store: store, paths: try AppPaths(root: folder))
        let id = newID()
        try store.insert(Request(id: id, title: "", state: .draft, sender: "", channel: "", createdAt: Date(), updatedAt: Date()))
        XCTAssertThrowsError(try flow.move(id, to: .approved)) {
            XCTAssertEqual($0.localizedDescription, "This request is draft, so that can't be done now.")
        }
        XCTAssertEqual(try store.request(id)?.state, .draft)
        XCTAssertTrue(try store.timeline(of: id).isEmpty)
        XCTAssertThrowsError(try flow.move("nobody", to: .preparing))
    }
}
