import SwiftUI

struct UsersView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var users: [User] = []
    @State private var loading = true
    @State private var errorText: String?
    var onPick: (Conversation) -> Void

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView() }
                if let e = errorText {
                    Text(e).foregroundStyle(.red).font(.footnote)
                }
                ForEach(users.filter { $0.id != (session.user?.id ?? -1) }) { u in
                    Button {
                        Task {
                            if let conv = await chat.openConversation(peerId: u.id) {
                                onPick(conv)
                            } else {
                                errorText = chat.lastError
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color.blue.opacity(0.2))
                                .frame(width: 36, height: 36)
                                .overlay(Text(String(u.displayName.prefix(1))).bold())
                            VStack(alignment: .leading) {
                                HStack(spacing: 5) {
                                    Text(u.displayName).bold()
                                    Circle()
                                        .fill(chat.isOnline(u.id) ? Color.green : Color.gray.opacity(0.4))
                                        .frame(width: 7, height: 7)
                                    Text(chat.isOnline(u.id) ? "在线" : "离线")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text("@\(u.username) · id=\(u.id) · \(u.role)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择联系人")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("刷新") {
                        Task {
                            if let list = try? await APIClient.shared.users() { users = list; chat.seedOnline(list) }
                        }
                    }
                }
            }
            .task {
                do {
                    users = try await APIClient.shared.users()
                    chat.seedOnline(users)
                } catch {
                    errorText = error.localizedDescription
                }
                loading = false
            }
        }
    }
}
