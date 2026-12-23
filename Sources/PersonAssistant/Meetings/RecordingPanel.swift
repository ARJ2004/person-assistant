import AppKit
import MeetingKit
import SwiftUI

/// The small window over other apps: the offer to record, and what's recorded while it is. It never takes the
/// keyboard from the call.
@MainActor
final class RecordingPanelController {
    private var panel: NSPanel?

    func show(_ recorder: RecorderModel, isShown: Bool) {
        guard isShown, let model = recorder.model else { panel?.orderOut(nil); return }
        let panel = panel ?? make(AnyView(RecordingPanelView().environment(model)))
        self.panel = panel
        guard !panel.isVisible else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let area = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - RecordingPanelView.width - 16, y: area.maxY - 12))
        }
        panel.orderFrontRegardless()
    }

    private func make(_ view: AnyView) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: RecordingPanelView.width, height: 120),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.title = "Recording"
        panel.setAccessibilityLabel("Meeting recording")
        return panel
    }
}

struct RecordingPanelView: View {
    @Environment(AppModel.self) private var model
    static let width: CGFloat = 348

    var body: some View {
        Group {
            if model.recorder.isBusy { RecordingPane(isFloating: true) } else if let app = model.recorder.offered { OfferPane(app: app, isFloating: true) }
        }
        .frame(width: Self.width).background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.control, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }
}
