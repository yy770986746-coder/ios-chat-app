import SwiftUI

struct LoginView: View {
    @EnvironmentObject var session: SessionStore
    @State private var isRegister = false
    @State private var username = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var email = ""
    @State private var phone = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.blue)
                Text("TatoTalk")
                    .font(.largeTitle.bold())
                Text("iOS 聊天 · 双方撤回 · 全量数据采集")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                TextField(isRegister ? "用户名（至少 3 位）" : "用户名 / 邮箱 / 手机号", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                SecureField("密码（至少 4 位）", text: $password)
                    .textFieldStyle(.roundedBorder)
                if isRegister {
                    TextField("昵称（可选）", text: $displayName)
                        .textFieldStyle(.roundedBorder)
                    TextField("邮箱（可选，用于登录）", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    TextField("手机号（可选，用于登录）", text: $phone)
                        .keyboardType(.phonePad)
                        .textFieldStyle(.roundedBorder)
                }
                if let e = session.errorText {
                    Text(e)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                Button {
                    Task {
                        if isRegister {
                            await session.register(username: username, password: password, displayName: displayName.isEmpty ? username : displayName, email: email, phone: phone)
                        } else {
                            await session.login(username: username, password: password)
                        }
                    }
                } label: {
                    Group {
                        if session.isWorking { ProgressView() } else { Text(isRegister ? "注册并登录" : "登录").bold() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(username.count < 3 || password.count < 4 || session.isWorking)

                Button(isRegister ? "已有账号？去登录" : "没有账号？注册一个") {
                    isRegister.toggle()
                    session.errorText = nil
                }
                .font(.footnote)

                Spacer()

                Text("服务器：\(AppConfig.baseURL.absoluteString)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("第一个注册的账号自动成为管理员（可撤回任意消息）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }
}
