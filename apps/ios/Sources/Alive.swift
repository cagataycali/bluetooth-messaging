import BackgroundTasks
import UIKit
import UserNotifications

/// A notification planned two hours ahead that says the app may be closed. Every sign of life moves it on, so it only appears if
/// there was none. The user may have swiped the app away, and then iOS does not start it again for Bluetooth. Or nobody was near:
/// then nothing wakes the app either, and it cannot tell one from the other.
enum Alive {
    static let task = "technology.tiny.bluetoothmessaging.alive"
    private static let id = "closed"
    private static var planned = Date.distantPast
    private static var after: TimeInterval {
        let test = UserDefaults.standard.double(forKey: "closedAfter") // for automated tests
        return test > 0 ? test : 2 * 3600
    }

    static func plan(now: Date = Date()) {
        guard now.timeIntervalSince(planned) > 300 else { return } // events can come many times a second
        planned = now
        let n = UNMutableNotificationContent()
        n.title = "Mesh may be closed"
        n.body = "Open it so that others can reach you."
        UNUserNotificationCenter.current().add(.init(identifier: id, content: n, trigger: UNTimeIntervalNotificationTrigger(timeInterval: after, repeats: false)))
    }
    static func cancel() {
        planned = .distantPast
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
    /// Must be called before the app has finished launching. (`backgroundTask` of SwiftUI does the same, but with it
    /// the whole app loses its accent colour in iOS 26.4.)
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: task, using: .main) { t in
            plan()
            askToBeWoken()
            t.setTaskCompleted(success: true)
        }
    }
    /// With nobody around no Bluetooth event wakes us, so ask iOS to do it now and then. It does not for an app
    /// that was swiped away, which is just what we want to know. The time is up to iOS.
    static func askToBeWoken() {
        let r = BGAppRefreshTaskRequest(identifier: task)
        r.earliestBeginDate = Date().addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(r)
    }

    /// What limits us at the moment, in one line.
    @MainActor static func limit(notifications: Bool) -> String? {
        if !notifications { return "Notifications are off. You won't notice messages while Mesh is in the background." }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode is on. iOS gives Mesh less time in the background." }
        if UIApplication.shared.backgroundRefreshStatus != .available { return "Background App Refresh is off for Mesh. Open Mesh now and then." }
        return nil
    }
}
