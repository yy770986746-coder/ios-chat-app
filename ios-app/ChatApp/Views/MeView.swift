import SwiftUI

struct MeView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var chat: ChatStore

    var body: some View {
        NavigationStack {
            List {
                Section("当前账号") {
                    if let u = session.user {
                        LabeledContent("用户名", value: u.username)
                        LabeledContent("昵称", value: u.displayName)
                        LabeledContent("用户 ID", value: "\(u.id)")
                        LabeledContent("角色", value: u.role)
                    }
                }
                Section("服务器") {
                    LabeledContent("API", value: AppConfig.baseURL.absoluteString)
                    Link("打开管理后台（网页）", destination: AppConfig.adminURL)
                    Text("管理 Key：\(AppConfig.adminKey)")
                        .font(.caption)
                        .textSelection(.enabled)
                }
                Section {
                    Button(role: .destructive) {
                        chat.stop()
                        session.logout()
                    } label: {
                        Text("退出登录")
                    }
                }
            }
            .navigationTitle("我的")
        }
    }
}
