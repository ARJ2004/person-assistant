import AppKit
import AssistantCore
import SwiftUI

/// The ruled page and how many things wait on the user.
struct MenuBarLabel: View {
    let count: Int
    var isRecording = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 4) {
            if isRecording { Image(systemName: "record.circle") } else { Image(nsImage: Self.icon) }
            if count > 0 { Text("\(count)") }
        }
        // The label is always there, also when the app starts with its window closed.
        .onAppear { MainWindowOpener.open = { openWindow(id: "main") } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Personal Assistant\(isRecording ? ", recording a meeting" : ""), \(count == 0 ? "nothing needs you" : "\(count) need your attention")")
    }

    /// A template image, so macOS colours it for the menu bar.
    private static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            NSRect(x: 2, y: 3, width: 14, height: 1.6).fill()
            NSRect(x: 2, y: 7, width: 14, height: 4).fill()
            NSRect(x: 2, y: 13.4, width: 9, height: 1.6).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

struct MenuBarContent: View {
    let delegate: AppDelegate
    @Environment(AppModel.self) private var model
    @State private var window: NSWindow?
    @State private var titles: [RowID: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.attention.isEmpty ? "Nothing needs you" : "Needs your attention").font(.smallStrong).foregroundStyle(Theme.third)
                .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(model.attention.prefix(6)) { item in
                MenuItemRow(item: item, title: titles[item.id] ?? item.need) { go { model.open(item) } }
            }
            if model.attention.count > 6 {
                MenuButton(title: "\(model.attention.count - 6) more", detail: "Show all") { go { model.screen = .home } }
            }
            line
            RecordingStrip().padding(.horizontal, 6)
            if !model.working.isEmpty {
                MenuButton(title: Counted.of(model.working.count, "request") + " working", detail: "Show") { go { model.screen = .home } }
                line
            }
            MenuButton(title: "New request", detail: model.settings.shortcut.label) { close(); delegate.quickPaste.show() }
            MenuButton(title: "Open Personal Assistant") { go {} }
            MenuButton(title: "Settings", detail: "⌘,") { go { model.screen = .settings } }
            line
            if delegate.isFinishing {
                Text("Quits by itself when the running work is done.").font(.small).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.bottom, 4)
            }
            MenuButton(title: delegate.isFinishing ? "Quit now" : "Quit", detail: "⌘Q") { close(); NSApp.terminate(nil) }
        }
        .padding(6).frame(width: 340).background(Theme.panel).foregroundStyle(Theme.ink)
        .background(WindowFinder(window: $window))
        .onChange(of: model.revision, initial: true) {
            titles = Dictionary(uniqueKeysWithValues: model.attention.prefix(6).map { ($0.id, model.title(of: $0)) })
        }
    }

    private var line: some View { Rule().padding(.horizontal, 10).padding(.vertical, 5) }

    private func go(_ change: () -> Void) {
        change()
        close()
        delegate.showMainWindow()
    }
    private func close() { window?.close() }
}

private struct MenuItemRow: View {
    let item: AttentionItem
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.onMarker)
                    .frame(width: 18, height: 18).background(Theme.marker, in: RoundedRectangle(cornerRadius: 3))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.controlStrong).lineLimit(2).multilineTextAlignment(.leading)
                    Waited(since: item.createdAt, prefix: "\(item.shortLabel), waiting").font(.small).foregroundStyle(Theme.second)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(isHovered ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { isHovered = $0 }
    }
}

private struct MenuButton: View {
    let title: String
    var detail = ""
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.control)
                Spacer()
                Text(detail).font(.control).foregroundStyle(Theme.second)
            }
            .padding(.horizontal, 10).frame(minHeight: 28)
            .background(isHovered ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { isHovered = $0 }
    }
}

/// Finds the window a view is in.
struct WindowFinder: NSViewRepresentable {
    @Binding var window: NSWindow?
    func makeNSView(context: Context) -> NSView { Finder { found in Task { @MainActor in window = found } } }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) { self.found = found; super.init(frame: .zero) }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); found(window) }
    }
}
