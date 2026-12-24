import AppKit
import SwiftUI

/// `--demo <folder> --rehearse <seconds>` plays a recording with everything that can change on the screen during one,
/// and ends well only if the app is still there afterwards. `--part panel|menu|window` keeps to one kind of window.
@MainActor
struct Rehearsal {
    let length: TimeInterval
    let part: String
    static let fraction: CGFloat = {
        let list = CommandLine.arguments
        return list.firstIndex(of: "--fraction").flatMap { Double(list[$0 + 1]) }.map { CGFloat($0) } ?? 0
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
            let main = NSApp.windows.first { $0.title == "Person Assistant" }
            if !has("window") { main?.close() }
            print("scale \(NSScreen.main?.backingScaleFactor ?? 0), main window \(main?.isVisible ?? false)")
            let places: [(CGFloat, CGFloat)] = [(0.9, 1), (0.5, 0.5), (0, 0.02), (0.703, 0.301), (1, 0)]
            let limit = CommandLine.arguments.firstIndex(of: "--limit").map { CommandLine.arguments[$0 + 1] }
            if limit == "narrow" { main?.maxSize = NSSize(width: 735, height: 900); main?.setFrame(NSRect(x: 0, y: 0, width: 735, height: 800), display: true) }
            if limit == "full" { main?.toggleFullScreen(nil); try? await Task.sleep(for: .seconds(2)) }
            await model.recorder.rehearse(for: length) { step in
                if has("window"), let main {
                    if step % 23 == 0 { model.screen = [.home, .meetings, .chat(nil), .history, model.meetings.first.map { .meeting($0.id) } ?? .settings][step / 23 % 5] }
                    if limit == nil, step % 31 == 0 {
                        let size = [NSSize(width: 1280, height: 860), NSSize(width: 900, height: 600), NSSize(width: 1033.5, height: 641.5)][step / 31 % 3]
                        main.setFrame(NSRect(origin: main.frame.origin, size: size), display: true)
                    }
                }
                let panel = NSApp.windows.first { $0.title == "Recording" }
                if limit == "low" { panel?.maxSize = NSSize(width: 348, height: 300) }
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
