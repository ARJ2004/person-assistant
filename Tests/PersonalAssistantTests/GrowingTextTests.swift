import AppKit
import SwiftUI
import XCTest
@testable import PersonalAssistant

@MainActor
final class GrowingTextTests: XCTestCase {
    @Observable final class Box {
        var text = ""
        var sent = 0
        var cancelled = 0
    }
    private struct Host: View {
        @Bindable var box: Box
        let sendsOnReturn: Bool
        var body: some View {
            GrowingText(text: $box.text, label: "Message", minHeight: 38, maxHeight: 200, sendsOnReturn: sendsOnReturn, focusesOnAppear: true,
                        onSend: { box.sent += 1 }, onCancel: { box.cancelled += 1 }).frame(width: 300)
        }
    }

    private func open(_ box: Box, sendsOnReturn: Bool = true) async throws -> (NSWindow, PromptTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(box: box, sendsOnReturn: sendsOnReturn))
        window.orderFrontRegardless()
        func find(_ view: NSView?) -> PromptTextView? {
            (view as? PromptTextView) ?? view?.subviews.lazy.compactMap(find).first
        }
        var found: PromptTextView?
        await eventually("There's no text box") { found = find(window.contentView); return found != nil }
        return (window, try XCTUnwrap(found))
    }

    func testLongTextWrapsAndTheBoxGrows() async throws {
        let box = Box()
        let (window, view) = try await open(box)
        defer { window.close() }
        let low = try XCTUnwrap(view.enclosingScrollView).frame.height
        XCTAssertEqual(low, 38, accuracy: 1)
        box.text = String(repeating: "A message that needs several lines. ", count: 6)
        await eventually("It didn't grow") { (view.enclosingScrollView?.frame.height ?? 0) > low + 30 }
        XCTAssertLessThanOrEqual(view.frame.width, 300)
        box.text = String(repeating: "line\n", count: 60)
        await eventually("It grew past its limit") { abs((view.enclosingScrollView?.frame.height ?? 0) - 200) < 1 }
    }

    func testReturnSendsAndEscapeCloses() async throws {
        let box = Box()
        let (window, view) = try await open(box)
        defer { window.close() }
        view.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(box.text, "Hello")
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(box.sent, 1)
        XCTAssertEqual(box.text, "Hello", "Return adds nothing to the message")
        view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(box.cancelled, 1)
    }

    func testReturnIsANewLineWhereTextIsLonger() async throws {
        let box = Box()
        let (window, view) = try await open(box, sendsOnReturn: false)
        defer { window.close() }
        view.insertText("One", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(box.text, "One\n")
        XCTAssertEqual(box.sent, 0)
    }
}
