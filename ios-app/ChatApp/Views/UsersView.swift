import SwiftUI

struct UsersView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var users: [User] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var query = ""
    var onPick: (Conversation) -> Void

    private var filtered: [User] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return users.filter { $0.id != (session.user?.id ?? -1) && (q.isEmpty || $0.displayName.lowercased().contains(q) || $0.username.lowercased().contains(q)) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Brand.textSecondary)
                        TextField("搜索联系人", text: $query)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Brand.surface).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    if loading { ProgressView().tint(Brand.accent).padding(.top, 40) }
                    if let e = errorText { Text(e).foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48)).font(.footnote).padding(.horizontal, 16) }
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(filtered) { u in
                                Button {
                                    Task {
                                        if let conv = await chat.openConversation(peerId: u.id) { onPick(conv) }
                                        else { errorText = chat.lastError }
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        AvatarView(name: u.displayName, size: 46, avatar: u.avatar, online: chat.isOnline(u.id))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(u.displayName).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                                            Text("@\(u.username)").font(.caption).foregroundStyle(Brand.textSecondary)
                                        }
                                        Spacer()
                                        Text(chat.isOnline(u.id) ? "在线" : "离线")
                                            .font(.caption2)
                                            .foregroundStyle(chat.isOnline(u.id) ? Brand.online : Brand.textSecondary)
                                            .padding(.horizontal, 8).padding(.vertical, 4)
                                            .background(Brand.surface2).clipShape(Capsule())
                                    }
                                    .padding(12)
                                    .softCard(radius: 16)
                                }
                                .buttonStyle(.plain)
                            }
                            if !loading && filtered.isEmpty {
                                Text("没有找到联系人").font(.subheadline).foregroundStyle(Brand.textSecondary).padding(.top, 40)
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 24)
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle("选择联系人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("刷新") {
                        Task { if let list = try? await APIClient.shared.users() { users = list; chat.seedOnline(list) } }
                    }
                }
            }
            .task {
                do {
                    users = try await APIClient.shared.users()
                    chat.seedOnline(users)
                } catch { errorText = error.localizedDescription }
                loading = false
            }
        }
        .tint(Brand.accent)
        .preferredColorScheme(.dark)
    }
}
