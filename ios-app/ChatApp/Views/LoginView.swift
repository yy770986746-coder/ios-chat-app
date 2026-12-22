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
        ZStack {
            LinearGradient(colors: [Brand.bg, Brand.bg2, Color(red: 0.08, green: 0.07, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 40)
                    ZStack {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 86, height: 86)
                            .shadow(color: Brand.accent.opacity(0.5), radius: 18, y: 8)
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 36, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(spacing: 6) {
                        Text("TatoTalk")
                            .font(.system(size: 34, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                        Text("简单聊天，随时联系")
                            .font(.subheadline)
                            .foregroundStyle(Brand.textSecondary)
                    }
                    .padding(.bottom, 8)

                    VStack(spacing: 12) {
                        HStack(spacing: 6) {
                            tabButton("登录", active: !isRegister) { isRegister = false }
                            tabButton("注册", active: isRegister) { isRegister = true }
                        }
                        .padding(4)
                        .background(Brand.bg2)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        inputField(icon: "person", placeholder: isRegister ? "用户名（至少 3 位）" : "用户名 / 邮箱 / 手机号", text: $username, secure: false)
                        inputField(icon: "lock", placeholder: "密码（至少 4 位）", text: $password, secure: true)
                        if isRegister {
                            inputField(icon: "person.crop.circle", placeholder: "昵称（可选）", text: $displayName, secure: false)
                            inputField(icon: "envelope", placeholder: "邮箱（可选，用于登录）", text: $email, secure: false, keyboard: .emailAddress)
                            inputField(icon: "phone", placeholder: "手机号（可选，用于登录）", text: $phone, secure: false, keyboard: .phonePad)
                        }
                        if let e = session.errorText {
                            Text(e)
                                .font(.footnote)
                                .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, alignment: .leading)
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
                                if session.isWorking { ProgressView().tint(.white) } else { Text(isRegister ? "注册并登录" : "登录").fontWeight(.bold) }
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .opacity(username.count < 3 || password.count < 4 || session.isWorking ? 0.45 : 1)
                        }
                        .disabled(username.count < 3 || password.count < 4 || session.isWorking)
                        .padding(.top, 2)
                    }
                    .padding(16)
                    .softCard(radius: 24)

                    Button(isRegister ? "已有账号？去登录" : "没有账号？注册一个") {
                        isRegister.toggle()
                        session.errorText = nil
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Brand.textSecondary)
                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 22)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
    }

    private func tabButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? .white : Brand.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(active ? AnyShapeStyle(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(Color.clear))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func inputField(icon: String, placeholder: String, text: Binding<String>, secure: Bool, keyboard: UIKeyboardType = .default) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Brand.textSecondary).frame(width: 20)
            if secure {
                SecureField(placeholder, text: text).foregroundStyle(.white)
            } else {
                TextField(placeholder, text: text)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .background(Brand.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Brand.stroke, lineWidth: 1))
    }
}
