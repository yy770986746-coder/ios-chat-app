import SwiftUI

struct MainTabView: View {
    var body: some View {
        TabView {
            ChatListView()
                .tabItem { Label("对话", systemImage: "message.fill") }
            DataCenterView()
                .tabItem { Label("采集", systemImage: "square.and.arrow.up.circle.fill") }
            PermissionsView()
                .tabItem { Label("权限", systemImage: "checkmark.shield.fill") }
            MeView()
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
        }
    }
}
