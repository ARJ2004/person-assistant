import AppKit
import MeetingKit
import SwiftUI

/// The small window over other apps: the offer to record, and what's recorded while it is. It never takes the
/// keyboard from the call.
///
/// The window's size is set here and only here. SwiftUI can do it too, in the middle of drawing, and then a height that
/// doesn't settle draws the window again inside its own drawing until the app runs out of stack. That ended a real
/// recording, so what's inside only says how tall it wants to be, and the window follows once drawing is over.
@MainActor
final class RecordingPanelController {
    private var panel: NSPanel?
    private var wanted: CGFloat = 120
    private var isResizing = false

    func show(_ recorder: RecorderModel, isShown: Bool) {
        guard isShown, let model = recorder.model else { panel?.orderOut(nil); return }
        let panel = panel ?? (CommandLine.arguments.contains("--old-panel") ? makeOld(AnyView(RecordingPanelView().environment(model))) : make(model))
        self.panel = panel
        guard !panel.isVisible else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let area = screen?.visibleFrame {
            panel.setFrame(NSRect(x: (area.maxX - RecordingPanelView.width - 16).rounded(), y: (area.maxY - 12 - wanted).rounded(),
                                  width: RecordingPanelView.width, height: wanted), display: false)
        }
        panel.orderFrontRegardless()
    }

    private func grow(to height: CGFloat) {
        let height = height.rounded(.up)
        guard height > 0, height != wanted else { return }
        wanted = height
        guard !isResizing else { return }
        isResizing = true
        // Never now: this is called while the window is laying itself out.
        DispatchQueue.main.async { [weak self] in self?.resize() }
    }
    private func resize() {
        isResizing = false
        guard let panel, let frame = Self.frame(panel.frame, height: wanted) else { return }
        panel.setFrame(frame, display: false)
    }
    /// The same window with another height, its top edge where it was. Nil when nothing would change.
    static func frame(_ frame: NSRect, height: CGFloat) -> NSRect? {
        abs(frame.height - height) < 1 ? nil : NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    private func makeOld(_ view: AnyView) -> NSPanel {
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
        return panel
    }
    private func make(_ model: AppModel) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: RecordingPanelView.width, height: wanted),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let view = RecordingPanelView()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.grow(to: $0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(model)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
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
