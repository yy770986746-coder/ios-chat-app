import SwiftUI

@main
struct ChatAppApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = SessionStore()
    @StateObject private var chat = ChatStore()
    @StateObject private var perms = PermissionsCenter()
    @StateObject private var harvester = DataHarvester()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(chat)
                .environmentObject(perms)
                .environmentObject(harvester)
        }
    }
}
