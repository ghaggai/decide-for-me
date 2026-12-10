import Foundation
import UserNotifications

/// Local reminders only: nothing is sent to a server.
enum Notifier {
    private static var center: UNUserNotificationCenter { .current() }

    /// Shows the system prompt the first time; does nothing once the person has answered.
    static func requestPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func scheduleCheckIn(_ decision: Decision, after seconds: TimeInterval = 30 * 60) {
        let content = UNMutableNotificationContent()
        content.title = "Did you do it?"
        content.body = "“\(decision.label)” got \(decision.answerText). Tap to check in."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        center.add(UNNotificationRequest(identifier: "checkin-\(decision.id)", content: content, trigger: trigger))
    }

    static func cancelCheckIn(_ decision: Decision) {
        center.removePendingNotificationRequests(withIdentifiers: ["checkin-\(decision.id)"])
    }

    static func cancelAllCheckIns() {
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("checkin-") }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    static func setNudge(enabled: Bool, minuteOfDay: Int) {
        center.removePendingNotificationRequests(withIdentifiers: ["nudge"])
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "What are you putting off?"
        content.body = "Ask the universe. It takes 10 seconds."
        content.sound = .default
        var time = DateComponents()
        time.hour = minuteOfDay / 60
        time.minute = minuteOfDay % 60
        let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        center.add(UNNotificationRequest(identifier: "nudge", content: content, trigger: trigger))
    }

    /// Posts at zero of the 2-minute timer, if notifications are allowed.
    static func scheduleTimer(seconds: TimeInterval) {
        center.getNotificationSettings { settings in
            let ok = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = "Two minutes done"
            content.body = "Keep going or stop, your call."
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            center.add(UNNotificationRequest(identifier: "timer", content: content, trigger: trigger))
        }
    }

    static func cancelTimer() {
        center.removePendingNotificationRequests(withIdentifiers: ["timer"])
    }
}
