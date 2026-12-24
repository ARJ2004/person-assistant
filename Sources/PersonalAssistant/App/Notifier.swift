import AppKit
import AssistantCore
import UserNotifications

/// Tells the user once about each thing that blocks work (ATT-9). Everything else only adds to the count.
@MainActor
final class Notifier: NSObject {
    private weak var model: AppModel?
    private var show: () -> Void = {}
    private var center: UNUserNotificationCenter?
    /// Items dealt with in this session, so a slow save can't cause a second notification.
    private var handled: Set<RowID> = []
    private var delivered: Set<RowID> = []

    func start(model: AppModel, show: @escaping () -> Void) {
        self.model = model
        self.show = show
        // Outside an .app bundle, as with `swift run`, asking for the center ends the program.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        center = .current()
        center?.delegate = self
        model.onAttention = { [weak self] in self?.handle($0) }
        handle(model.attention)
    }

    private func handle(_ items: [AttentionItem]) {
        guard let model, let center else { return }
        withdraw(items, from: center)
        let isLooking = NSApp.isActive && model.screen == .home && NSApp.mainWindow?.isVisible == true
        for item in items where item.blocksWork && item.notifiedAt == nil && !handled.contains(item.id) {
            handled.insert(item.id)
            // Also marked when nothing is sent. Otherwise turning notifications on later would send all the old ones.
            try? model.store.markNotified(item.id)
            guard model.settings.notifies, !isLooking else { continue }
            let content = Self.content(for: item, model: model)
            Task { await send(content, for: item.id, through: center) }
        }
    }

    /// Takes back what no longer waits, so Notification Center doesn't list things already done.
    private func withdraw(_ open: [AttentionItem], from center: UNUserNotificationCenter) {
        let gone = delivered.subtracting(open.map(\.id))
        guard !gone.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: Array(gone))
        delivered.subtract(gone)
    }

    private static func content(for item: AttentionItem, model: AppModel) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let title = model.request(item.requestID)?.title ?? ""
        content.title = title.isEmpty ? item.kind.label : title
        content.subtitle = [title.isEmpty ? nil : item.kind.label, model.project(model.projectID(of: item))?.name]
            .compactMap { $0 }.joined(separator: ", ")
        content.body = item.need
        content.sound = .default
        content.userInfo = ["item": item.id, "request": item.requestID ?? ""]
        content.threadIdentifier = item.requestID ?? "app"
        return content
    }

    private func send(_ content: UNNotificationContent, for id: RowID, through center: UNUserNotificationCenter) async {
        // Asked for here and not at launch, so the user sees why.
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        delivered.insert(id)
    }

    private func open(item id: RowID, request: RowID) {
        guard let model else { return }
        if let item = model.attention.first(where: { $0.id == id }) {
            model.open(item)
        } else {
            model.screen = request.isEmpty ? .home : .request(request)
        }
        show()
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let item = info["item"] as? String ?? "", request = info["request"] as? String ?? ""
        Task { @MainActor in self.open(item: item, request: request) }
        done()
    }

    /// Shown in front of the app too: the user may be reading something else in it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
