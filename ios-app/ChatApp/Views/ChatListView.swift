import SwiftUI

struct ChatListView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @State private var path: [Conversation] = []
    @State private var showUsers = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if chat.conversations.isEmpty {
                    Text("还没有对话，点右上角「+」选择联系人开始聊天")
                        .foregroundStyle(.secondary)
                }
                ForEach(chat.conversations) { conv in
                    Button {
                        path.append(conv)
                    } label: {
                        ConversationRow(conv: conv, myId: session.user?.id ?? 0)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("对话")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Circle()
                        .fill(chat.connected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel(chat.connected ? "已连接" : "连接中")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showUsers = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .navigationDestination(for: Conversation.self) { conv in
                ChatView(conv: conv)
            }
            .sheet(isPresented: $showUsers) {
                UsersView { conv in
                    showUsers = false
                    path.append(conv)
                }
            }
            .task { await chat.loadConversations() }
            .refreshable { await chat.loadConversations() }
        }
    }
}

struct ConversationRow: View {
    let conv: Conversation
    let myId: Int
    @EnvironmentObject var chat: ChatStore

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.blue.opacity(0.2))
                .frame(width: 44, height: 44)
                .overlay(Text(String((conv.peer?.displayName ?? "?").prefix(1))).bold().foregroundStyle(.blue))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(conv.peer?.displayName ?? "未知用户").font(.headline)
                    if let p = conv.peer {
                        Circle()
                            .fill(chat.isOnline(p.id) ? Color.green : Color.gray.opacity(0.4))
                            .frame(width: 7, height: 7)
                    }
                }
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle((conv.unread ?? 0) > 0 ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if (conv.unread ?? 0) > 0 {
                Text("\((conv.unread ?? 0) > 99 ? "99+" : "\(conv.unread ?? 0)")")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red)
                    .clipShape(Capsule())
            }
        }
    }

    private var preview: String {
        guard let m = conv.lastMessage else { return "暂无消息" }
        if m.deleteScope == "everyone" {
            return m.senderId == myId ? "你撤回了一条消息" : "对方撤回了一条消息"
        }
        if m.type == "image" { return "[图片]" }
        if m.type == "video" { return "[视频]" }
        if m.type == "audio" { return "[语音]" }
        if m.type == "location" { return "[位置]" }
        return m.content
    }
}
