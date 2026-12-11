import Foundation
import UserNotifications

enum SharedStore {
    static var groupID: String {
        Bundle.main.object(forInfoDictionaryKey: "XQAppGroup") as? String
            ?? "group.com.xq.assist"
    }

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    static var fenURL: URL? {
        container?.appendingPathComponent("fen.txt")
    }

    static func writeFEN(_ fen: String) {
        guard let url = fenURL else { return }
        try? fen.write(to: url, atomically: true, encoding: .utf8)
    }

    static func readFEN() -> String? {
        guard let url = fenURL else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

enum DarwinNotify {
    static let name = "com.xq.assist.newfen"
    static let notificationName = CFNotificationName(rawValue: name as CFString)

    private static let callback: CFNotificationCallback = { _, _, _, _, _ in
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .xqNewFEN, object: nil)
        }
    }

    static func start() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            callback,
            notificationName,
            nil,
            .deliverImmediately
        )
    }

    static func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            notificationName,
            nil,
            nil,
            true
        )
    }
}

extension Notification.Name {
    static let xqNewFEN = Notification.Name("XQNewFEN")
}

enum LocalAlert {
    static func push(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
