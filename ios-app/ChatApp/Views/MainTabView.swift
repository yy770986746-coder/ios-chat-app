import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var chat: ChatStore

    var body: some View {
        TabView {
            ChatListView()
                .tabItem { Label("对话", systemImage: "message.fill") }
                .badge(chat.totalUnread > 0 ? chat.totalUnread : 0)
            MomentsView()
                .tabItem { Label("动态", systemImage: "photo.on.rectangle.angled") }
            MeView()
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
        }
        .tint(Brand.accent)
        .preferredColorScheme(.dark)
    }
}
