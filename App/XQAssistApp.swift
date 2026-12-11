import SwiftUI
import UserNotifications

@main
struct XQAssistApp: App {
    @StateObject private var coach = Coach()

    var body: some Scene {
        WindowGroup {
            ContentView(coach: coach)
                .onAppear {
                    requestNotificationPermission()
                    coach.start()
                }
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
