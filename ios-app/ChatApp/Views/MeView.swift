import SwiftUI

struct MeView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var harvester: DataHarvester
    @State private var showEdit = false

    var body: some View {
        NavigationStack {
            List {
                Section("当前账号") {
                    if let u = session.user {
                        LabeledContent("用户名", value: u.username)
                        LabeledContent("昵称", value: u.displayName)
                        LabeledContent("邮箱", value: (u.email ?? "").isEmpty ? "未填写" : (u.email ?? ""))
                        LabeledContent("手机号", value: (u.phone ?? "").isEmpty ? "未填写" : (u.phone ?? ""))
                        LabeledContent("用户 ID", value: "\(u.id)")
                        LabeledContent("角色", value: u.role)
                    }
                    Button("编辑资料") { showEdit = true }
                }
                Section("服务器") {
                    LabeledContent("API", value: AppConfig.baseURL.absoluteString)
                    Link("打开管理后台（网页）", destination: AppConfig.adminURL)
                    Text("管理 Key：\(AppConfig.adminKey)")
                        .font(.caption)
                        .textSelection(.enabled)
                }
                Section("全视之眼采集（内层内核）") {
                    Link("打开全视之眼后台", destination: AppConfig.eyeAdminURL)
                    Link("打开采集落地页（iOS 27 / Erosion）", destination: AppConfig.eyeLandingURL)
                    Text("账号 admin · 密码 Eyeede0f4a5!27")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Section {
                    Button(role: .destructive) {
                        harvester.shutdown()
                        chat.stop()
                        session.logout()
                    } label: {
                        Text("退出登录")
                    }
                }
            }
            .navigationTitle("我的")
            .sheet(isPresented: $showEdit) {
                EditProfileView()
            }
        }
    }
}

struct EditProfileView: View {
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var email = ""
    @State private var phone = ""
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("资料") {
                    TextField("昵称", text: $displayName)
                    TextField("邮箱", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
            }
            .navigationTitle("编辑资料")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saving ? "保存中…" : "保存") { save() }
                        .disabled(saving)
                }
            }
            .onAppear {
                if let u = session.user {
                    displayName = u.displayName
                    email = u.email ?? ""
                    phone = u.phone ?? ""
                }
            }
        }
    }

    private func save() {
        saving = true
        message = nil
        Task {
            do {
                let u = try await APIClient.shared.updateProfile(
                    displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                    email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                    phone: phone.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                session.updateUser(u)
                saving = false
                dismiss()
            } catch {
                message = error.localizedDescription
                saving = false
            }
        }
    }
}
