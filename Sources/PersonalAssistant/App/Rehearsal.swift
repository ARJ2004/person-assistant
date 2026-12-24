import AppKit
import SwiftUI

/// `--demo <folder> --rehearse <seconds>` plays a recording with everything that can change on the screen during one,
/// and ends well only if the app is still there afterwards. `--part panel|menu|window` keeps to one kind of window.
@MainActor
struct Rehearsal {
    let length: TimeInterval
    let part: String
    /// Makes what's recorded a part of a point taller. Text on a Retina screen can do the same, and no window can follow.
    static let extraHeight: CGFloat = {
        let list = CommandLine.arguments
        guard list.contains("--rehearse"), let place = list.firstIndex(of: "--extra-height"), list.indices.contains(place + 1) else { return 0 }
        return Double(list[place + 1]).map { CGFloat($0) } ?? 0
    }()

    static func fromArguments() -> Rehearsal? {
        let list = CommandLine.arguments
        func value(_ flag: String) -> String? { list.firstIndex(of: flag).flatMap { list.indices.contains($0 + 1) ? list[$0 + 1] : nil } }
        guard let length = value("--rehearse").flatMap(Double.init) else { return nil }
        return Rehearsal(length: length, part: value("--part") ?? "all")
    }

    private func has(_ name: String) -> Bool { part == "all" || part == name }

    func begin(_ model: AppModel) {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if has("window") { MainWindowOpener.open(); try? await Task.sleep(for: .seconds(1)) }
            let main = NSApp.windows.first { $0.title == "Personal Assistant" }
            if !has("window") { main?.close() }
            print("scale \(NSScreen.main?.backingScaleFactor ?? 0), main window \(main?.isVisible ?? false)")
            let places: [(CGFloat, CGFloat)] = [(0.9, 1), (0.5, 0.5), (0, 0.02), (0.703, 0.301), (1, 0)]
            // One that shows what look-ups brought back.
            let report = model.attention.first { $0.kind == .report }?.requestID
            await model.recorder.rehearse(for: length) { step in
                if has("window"), let main {
                    // A sheet with a table's page behind it, while the window changes its size.
                    if step % 47 == 12, let project = model.projects.first?.id { model.askingDatabase = DatabaseAsk(project: project) }
                    if step % 47 == 34 { model.askingDatabase = nil }
                    if step % 23 == 0 { model.screen = [.home, .meetings, .chat(nil), .history, model.meetings.first.map { .meeting($0.id) } ?? .settings,
                                                      report.map { .request($0) } ?? .home][step / 23 % 6] }
                    if step % 31 == 0 {
                        let size = [NSSize(width: 1280, height: 860), NSSize(width: 900, height: 600), NSSize(width: 1033.5, height: 641.5)][step / 31 % 3]
                        main.setFrame(NSRect(origin: main.frame.origin, size: size), display: true)
                    }
                }
                let panel = NSApp.windows.first { $0.title == "Recording" }
                if !has("panel") { panel?.orderOut(nil) } else if step % 37 == 36, let panel, let area = NSScreen.main?.visibleFrame {
                    let place = places[step / 37 % places.count]
                    panel.setFrameTopLeftPoint(NSPoint(x: area.minX + place.0 * (area.width - panel.frame.width), y: area.minY + place.1 * area.height))
                }
                if has("menu"), step % 41 == 5 { Self.pressMenuBarItem() }
                if step % 50 == 0 { print("rehearsal \(part): \(step / 10) s, " + NSApp.windows.filter(\.isVisible).map { "\($0.className) \(Int($0.frame.width))x\($0.frame.height)" }.joined(separator: ", ")); fflush(stdout) }
            }
            print("rehearsal \(part): done")
            exit(0)
        }
    }

    private static func pressMenuBarItem() {
        func button(in view: NSView?) -> NSStatusBarButton? {
            guard let view else { return nil }
            return view as? NSStatusBarButton ?? view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        NSApp.windows.lazy.compactMap { button(in: $0.contentView?.superview ?? $0.contentView) }.first?.performClick(nil)
    }
}
