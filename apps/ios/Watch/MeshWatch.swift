import SwiftUI
import UserNotifications

@main
struct MeshWatch: App {
    @State private var link: WristLink
    @Environment(\.scenePhase) private var phase

    init() {
        let connection = WristLink()
        _link = State(initialValue: connection)
        UNUserNotificationCenter.current().delegate = connection
    }

    var body: some Scene {
        WindowGroup {
            RecentChats()
                .environment(link)
                .tint(Color.sea)
                .onChange(of: phase, initial: true) { _, newPhase in
                    if newPhase == .active { link.appear() }
                    if newPhase == .background { link.background() }
                }
        }
    }
}
