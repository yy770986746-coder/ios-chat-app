import SwiftUI

struct ChatListView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @State private var path: [Conversation] = []
    @State private var showContacts = false
    @State private var query = ""
    @State private var showClearConfirm = false

    private var filtered: [Conversation] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return chat.conversations }
        return chat.conversations.filter { c in
            let name = (c.peer?.displayName ?? "").lowercased()
            let uname = (c.peer?.username ?? "").lowercased()
            let last = (c.lastMessage?.content ?? "").lowercased()
            return name.contains(q) || uname.contains(q) || last.contains(q)
        }
    }

    private var contactDisplayCount: Int {
        Set(chat.contactIDs).union(chat.conversations.compactMap { $0.peer?.id }).count
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        searchBar
                        HStack(spacing: 10) {
                            Image(systemName: "person.2.fill").foregroundStyle(Brand.accent)
                            Text("联系人 \(contactDisplayCount)").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            Spacer()
                            Button { showContacts = true } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "person.badge.plus")
                                    Text("添加联系人")
                                }
                                .font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(Brand.accent.opacity(0.14)).clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .softCard(radius: 16)
                        if chat.conversations.isEmpty {
                            if chat.loadingConversations {
                                VStack(spacing: 12) {
                                    ProgressView()
                                    Text("加载对话…").font(.subheadline).foregroundStyle(Brand.textSecondary)
                                }
                                .padding(.top, 60)
                            } else {
                                emptyState
                            }
                        } else if filtered.isEmpty {
                            Text("没有找到相关对话")
                                .font(.subheadline)
                                .foregroundStyle(Brand.textSecondary)
                                .padding(.top, 60)
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(filtered) { conv in
                                    Button { path.append(conv) } label: {
                                        ConversationRow(conv: conv, myId: session.user?.id ?? 0)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("TatoTalk")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Brand.accent)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showClearConfirm = true } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.red.opacity(0.75))
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("清空全部聊天记录")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showContacts = true } label: {
                        Image(systemName: "person.badge.plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("添加联系人")
                }
            }
            .navigationDestination(for: Conversation.self) { conv in
                ChatView(conv: conv)
            }
            .sheet(isPresented: $showContacts) {
                ContactsView { conv in
                    showContacts = false
                    path.append(conv)
                }
            }
            .confirmationDialog("清空全部聊天记录？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空全部聊天", role: .destructive) {
                    Task {
                        await chat.clearAllMessages()
                        path = []
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会清空服务器和所有手机上的 TatoTalk 聊天消息，不能恢复。")
            }
            .task { await chat.loadConversations() }
            .refreshable { await chat.loadConversations() }
        }
        .tint(Brand.accent)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Brand.textSecondary)
            TextField("搜索联系人或消息", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.white)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.textSecondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Brand.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Brand.stroke, lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Brand.accent.opacity(0.22), Brand.accent2.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 96, height: 96)
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Brand.accent)
            }
            Text("还没有对话").font(.title3.bold())
            Text("点右上角按钮，选择联系人开始聊天")
                .font(.subheadline).foregroundStyle(Brand.textSecondary)
            Button { showContacts = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text("添加联系人").bold()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                .clipShape(Capsule())
            }
        }
        .padding(.vertical, 50)
        .frame(maxWidth: .infinity)
        .softCard(radius: 24)
        .padding(.top, 10)
    }
}

struct ConversationRow: View {
    let conv: Conversation
    let myId: Int
    @EnvironmentObject var chat: ChatStore

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: conv.peer?.displayName ?? "?", size: 54, avatar: conv.peer?.avatar, online: conv.peer.map { chat.isOnline($0.id) })
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(conv.peer?.displayName ?? "未知用户")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let u = conv.peer?.username, !u.isEmpty {
                        Text("@\(u)")
                            .font(.caption2)
                            .foregroundStyle(Brand.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let m = conv.lastMessage {
                        Text(formatChatTime(m.createdAt))
                            .font(.caption2)
                            .foregroundStyle(Brand.textSecondary)
                    }
                }
                HStack(spacing: 6) {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle((conv.unread ?? 0) > 0 ? Color.white.opacity(0.92) : Brand.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if (conv.unread ?? 0) > 0 {
                        Text("\((conv.unread ?? 0) > 99 ? "99+" : "\(conv.unread ?? 0)")")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(12)
        .softCard(radius: 18)
    }

    private var preview: String {
        guard let m = conv.lastMessage else { return "打个招呼吧 👋" }
        if m.deleteScope == "everyone" {
            return m.senderId == myId ? "你撤回了一条消息" : "对方撤回了一条消息"
        }
        switch m.type {
        case "image": return "[图片]"
        case "video": return "[视频]"
        case "audio": return "[语音]"
        case "location": return "[位置]"
        default: return m.content
        }
    }
}
