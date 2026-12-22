import SwiftUI

struct ContactsView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var users: [User] = []
    @State private var loading = true
    @State private var errorText: String?
    @State private var query = ""
    var onPick: (Conversation) -> Void

    private var me: Int { session.user?.id ?? -1 }

    private var contacts: [User] {
        let ids = Set(chat.conversations.compactMap { $0.peer?.id }).union(chat.contactIDs)
        return users.filter { ids.contains($0.id) }
    }

    private var searchResults: [User] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let existingIds = Set(contacts.map { $0.id })
        return users.filter { $0.id != me && !existingIds.contains($0.id) && !chat.isContact($0.id) && ($0.username.lowercased().contains(q) || $0.displayName.lowercased().contains(q)) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 通讯录人数
                        HStack(spacing: 12) {
                            ZStack {
                                Circle().fill(LinearGradient(colors: [Brand.accent.opacity(0.25), Brand.accent2.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 52, height: 52)
                                Image(systemName: "person.2.fill").font(.system(size: 20)).foregroundStyle(Brand.accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("我的联系人").font(.headline).foregroundStyle(.white)
                                Text("\(contacts.count) 位联系人").font(.caption).foregroundStyle(Brand.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .softCard(radius: 20)

                        // 搜索添加联系人
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "person.badge.plus").foregroundStyle(Brand.accent)
                                TextField("输入用户名或昵称搜索并添加联系人", text: $query)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(.white)
                                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Brand.textSecondary) } }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 11)
                            .background(Brand.surface).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Brand.stroke, lineWidth: 1))

                            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                if searchResults.isEmpty {
                                    Text("没有找到可添加的用户").font(.caption).foregroundStyle(Brand.textSecondary).padding(.vertical, 4)
                                } else {
                                    ForEach(searchResults) { u in
                                        HStack(spacing: 12) {
                                            AvatarView(name: u.displayName, size: 42, avatar: u.avatar, online: chat.isOnline(u.id))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(u.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                                Text("@\(u.username)").font(.caption).foregroundStyle(Brand.textSecondary)
                                            }
                                            Spacer()
                                            Button {
                                                chat.addContact(u.id)
                                                query = ""
                                            } label: {
                                                Text("添加").font(.caption.weight(.semibold)).foregroundStyle(.white)
                                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                                    .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                                                    .clipShape(Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(10)
                                        .softCard(radius: 14)
                                    }
                                }
                            }
                        }

                        if loading { ProgressView().tint(Brand.accent).frame(maxWidth: .infinity).padding(.top, 20) }
                        if let e = errorText { Text(e).font(.footnote).foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48)) }

                        // 联系人列表
                        Text("联系人列表").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.textSecondary)
                        if contacts.isEmpty && !loading {
                            VStack(spacing: 8) {
                                Image(systemName: "person.2").font(.system(size: 30)).foregroundStyle(Brand.textSecondary.opacity(0.7))
                                Text("还没有联系人").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                Text("在上方搜索用户名或昵称，点「添加」即可添加联系人").font(.caption).foregroundStyle(Brand.textSecondary).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 26).softCard(radius: 18)
                        }
                        ForEach(contacts) { u in
                            HStack(spacing: 12) {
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
                                        Text("发消息").font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Brand.textSecondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                            .softCard(radius: 16)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("联系人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .task {
                do { users = try await APIClient.shared.users(); chat.seedOnline(users) }
                catch { errorText = error.localizedDescription }
                loading = false
            }
            .refreshable {
                if let list = try? await APIClient.shared.users() { users = list; chat.seedOnline(list) }
            }
        }
        .tint(Brand.accent)
        .preferredColorScheme(.dark)
    }
}
