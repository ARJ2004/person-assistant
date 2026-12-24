import AppKit
import AssistantCore
import SwiftUI

/// The main window: the sidebar and the screen that's open, or the first start.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        Group {
            if model.settings.finishedFirstStart { MainWindow() } else {
                FirstStartView().frame(maxWidth: 880, maxHeight: 700).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.window)
        .foregroundStyle(Theme.ink)
        .background(WindowLook())
        .onAppear { MainWindowOpener.open = { openWindow(id: "main") } }
        .sheet(isPresented: $model.isAddingProject) { AddProjectView().frame(width: 720, height: 600) }
        .background { Color.clear.sheet(item: $model.askingDatabase) { ConnectDatabaseSheet(ask: $0) } }
        .alert("That didn't work", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } }),
               presenting: model.problem) { _ in Button("OK") {} } message: { Text($0) }
    }
}

/// Brings the main window back after it was closed. SwiftUI owns the window, so only it can do that reliably.
@MainActor
enum MainWindowOpener { static var open: () -> Void = {} }

private struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var earlier: [Screen] = []
    @State private var isGoingBack = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            FillsPlace { Sidebar() }.navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 320)
        } detail: {
            FillsPlace { ScreenView(screen: model.screen) }
                // Nothing typed for one request may show up in the next one.
                .id(place)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Keeps what scrolls from showing through the title bar.
                .padding(.top, 1)
                .background(Theme.window)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.left", action: goBack)
                            .disabled(earlier.isEmpty).help("Back (⌘[)").keyboardShortcut("[")
                    }
                }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .modifier(NoWindowTitle())
        .onChange(of: model.screen) { old, _ in
            if isGoingBack { isGoingBack = false } else { earlier = (earlier + [old]).suffix(30) }
        }
    }

    /// Chats share one place, so the list stays where it is. The conversation beside it starts fresh by itself.
    private var place: Screen { if case .chat = model.screen { .chat(nil) } else { model.screen } }

    private func goBack() {
        // What was deleted in the meantime is passed over.
        while let last = earlier.popLast() {
            guard last != model.screen, model.exists(last) else { continue }
            isGoingBack = true
            model.screen = last
            return
        }
    }
}

/// Takes the room it's given and never asks for more. Without it the split view asks how tall a screen is at no width
/// at all, gets thousands of points because every word wraps, and pushes the whole window's content out of sight.
private struct FillsPlace: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

private struct ScreenView: View {
    let screen: Screen
    var body: some View {
        switch screen {
        case .home: HomeView(projectID: nil)
        case .project(let id): HomeView(projectID: id)
        case .projectSettings(let id): ProjectSettingsView(projectID: id)
        case .request(let id): RequestView(requestID: id)
        case .history: PastRequestsView()
        case .chat(let id): ChatView(chatID: id)
        case .meetings: MeetingsView()
        case .meeting(let id): MeetingView(meetingID: id)
        case .settings: SettingsView()
        }
    }
}

/// The sidebar already says which app this is, so the title bar doesn't.
private struct WindowLook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        private var watcher: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watcher { NotificationCenter.default.removeObserver(watcher) }
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            Self.hideTitle(of: window)
            // SwiftUI shows the title again when it rebuilds the toolbar.
            watcher = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { note in
                MainActor.assumeIsolated { (note.object as? NSWindow).map(Self.hideTitle) }
            }
        }
        private static func hideTitle(of window: NSWindow) {
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        }
    }
}

private struct NoWindowTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.toolbar(removing: .title) } else { content }
    }
}
