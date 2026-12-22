import SwiftUI
import PhotosUI
import UIKit

struct MeView: View {
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var harvester: DataHarvester
    @State private var showEdit = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        profileCard
                        infoCard
                        actionCard
                        Button(role: .destructive) {
                            harvester.shutdown()
                            chat.stop()
                            session.logout()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                Text("退出登录").fontWeight(.semibold)
                            }
                            .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.red.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.red.opacity(0.25), lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                }
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showEdit) { EditProfileView() }
        }
        .tint(Brand.accent)
    }

    private var profileCard: some View {
        HStack(alignment: .top, spacing: 16) {
            AvatarView(name: session.user?.displayName ?? "?", size: 76, avatar: session.user?.avatar)
            VStack(alignment: .leading, spacing: 6) {
                Text(session.user?.displayName ?? "未登录")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                if let u = session.user {
                    Text("@\(u.username)")
                        .font(.subheadline)
                        .foregroundStyle(Brand.textSecondary)
                    Text((u.bio ?? "").isEmpty ? "这个人很懒，还没有写简介～" : (u.bio ?? ""))
                        .font(.footnote)
                        .foregroundStyle((u.bio ?? "").isEmpty ? Brand.textSecondary.opacity(0.8) : Color.white.opacity(0.85))
                        .lineLimit(2)
                        .padding(.top, 2)
                    HStack(spacing: 5) {
                        Circle().fill(Brand.online).frame(width: 7, height: 7)
                        Text("在线").font(.caption2).foregroundStyle(Brand.textSecondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .softCard(radius: 22)
    }

    private var infoCard: some View {
        VStack(spacing: 0) {
            if let u = session.user {
                infoRow(icon: "person.text.rectangle", title: "用户名", value: u.username)
                Divider().overlay(Color.white.opacity(0.06))
                infoRow(icon: "envelope", title: "邮箱", value: (u.email ?? "").isEmpty ? "未填写" : (u.email ?? ""))
                Divider().overlay(Color.white.opacity(0.06))
                infoRow(icon: "phone", title: "手机号", value: (u.phone ?? "").isEmpty ? "未填写" : (u.phone ?? ""))
            }
        }
        .softCard(radius: 20)
    }

    private func infoRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Brand.accent)
                .frame(width: 28)
            Text(title).font(.subheadline).foregroundStyle(Brand.textSecondary)
            Spacer()
            Text(value).font(.subheadline).foregroundStyle(.white).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var actionCard: some View {
        VStack(spacing: 0) {
            Button { showEdit = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Brand.accent).frame(width: 28)
                    Text("编辑资料（头像 / 简介 / 用户名）").font(.subheadline).foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Brand.textSecondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .buttonStyle(.plain)
            Divider().overlay(Color.white.opacity(0.06))
            HStack(spacing: 12) {
                Image(systemName: "info.circle")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Brand.accent).frame(width: 28)
                Text("关于 TatoTalk").font(.subheadline).foregroundStyle(.white)
                Spacer()
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")").font(.caption).foregroundStyle(Brand.textSecondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .softCard(radius: 20)
    }
}

struct EditProfileView: View {
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var displayName = ""
    @State private var email = ""
    @State private var phone = ""
    @State private var bio = ""
    @State private var avatar = ""
    @State private var pickedAvatar: PhotosPickerItem?
    @State private var avatarPreview: UIImage?
    @State private var avatarData: Data?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Brand.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        // 头像
                        VStack(spacing: 12) {
                            ZStack(alignment: .bottomTrailing) {
                                if let preview = avatarPreview {
                                    Image(uiImage: preview)
                                        .resizable().scaledToFill()
                                        .frame(width: 96, height: 96)
                                        .clipShape(Circle())
                                        .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
                                } else {
                                    AvatarView(name: displayName.isEmpty ? "?" : displayName, size: 96, avatar: avatar)
                                }
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 30)
                                    .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Brand.bg, lineWidth: 2))
                            }
                            PhotosPicker(selection: $pickedAvatar, matching: .images) {
                                Text("更换头像").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.accent)
                            }
                            Text("点击头像右侧相机图标下方选择相册图片")
                                .font(.caption2).foregroundStyle(Brand.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .softCard(radius: 22)

                        // 账号资料
                        VStack(alignment: .leading, spacing: 12) {
                            Text("账号资料").font(.caption).foregroundStyle(Brand.textSecondary)
                            field("用户名（@，至少 3 位）", text: $username)
                            field("昵称", text: $displayName)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("个人简介").font(.caption).foregroundStyle(Brand.textSecondary)
                                TextField("介绍一下自己吧…", text: $bio, axis: .vertical)
                                    .lineLimit(1...3)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12).padding(.vertical, 11)
                                    .background(Brand.surface2)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            field("邮箱（可选）", text: $email, keyboard: .emailAddress)
                            field("手机号（可选）", text: $phone, keyboard: .phonePad)
                        }
                        .padding(16)
                        .softCard(radius: 22)

                        if let message {
                            Text(message).font(.footnote).foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48))
                        }
                        Button {
                            save()
                        } label: {
                            Group {
                                if saving { ProgressView().tint(.white) } else { Text("保存资料").fontWeight(.bold) }
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .opacity(saving ? 0.5 : 1)
                        }
                        .disabled(saving)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
            }
            .onChange(of: pickedAvatar) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        if let img = UIImage(data: data) {
                            avatarPreview = img
                            avatarData = img.jpegData(compressionQuality: 0.82) ?? data
                        }
                    }
                }
            }
            .onAppear {
                if let u = session.user {
                    username = u.username
                    displayName = u.displayName
                    email = u.email ?? ""
                    phone = u.phone ?? ""
                    bio = u.bio ?? ""
                    avatar = u.avatar ?? ""
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func field(_ title: String, text: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Brand.textSecondary)
            TextField(title, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 11)
                .background(Brand.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func save() {
        saving = true
        message = nil
        Task {
            do {
                var finalAvatar = avatar
                if let data = avatarData {
                    let mime = "image/jpeg"
                    let name = "avatar_\(Int(Date().timeIntervalSince1970)).jpg"
                    let upload = try await APIClient.shared.uploadFile(data: data, name: name, mime: mime, kind: "avatar")
                    finalAvatar = "/files/\(upload.fileId)"
                }
                let u = try await APIClient.shared.updateProfile(
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                    displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                    email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                    phone: phone.trimmingCharacters(in: .whitespacesAndNewlines),
                    bio: bio.trimmingCharacters(in: .whitespacesAndNewlines),
                    avatar: finalAvatar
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
