import SwiftUI

struct RootView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var perms: PermissionsCenter
    @EnvironmentObject var harvester: DataHarvester
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let token = session.token, let me = session.user {
                MainTabView()
                    .task(id: token) {
                        await MainActor.run {
                            chat.start(token: token, me: me)
                        }
                        await harvester.autoStart(perms: perms)
                    }
            } else {
                LoginView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, session.token != nil {
                Task { await harvester.refreshIPLocation() }
            }
        }
        .task {
            #if DEBUG
            if session.user == nil,
               let raw = ProcessInfo.processInfo.environment["IOSCHAT_AUTOLOGIN"] {
                let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    await session.login(username: parts[0], password: parts[1])
                }
            }
            #endif
        }
    }
}
