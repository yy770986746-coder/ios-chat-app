import SwiftUI

struct MomentsView: View {
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @State private var moments: [Moment] = []
    @State private var draft = ""
    @State private var loading = true
    @State private var posting = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        composer
                        if let e = errorText {
                            Text(e).font(.footnote).foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.48))
                        }
                        if loading {
                            ProgressView().tint(Brand.accent).padding(.top, 24)
                        } else if moments.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle.angled")
                                    .font(.system(size: 32)).foregroundStyle(Brand.textSecondary.opacity(0.7))
                                Text("还没有动态").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                Text("发一条，让朋友看见你的此刻").font(.caption).foregroundStyle(Brand.textSecondary)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 30).softCard(radius: 18)
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(moments) { m in momentCard(m) }
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 28)
                }
            }
            .navigationTitle("动态")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Brand.bg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task { await load() }
            .refreshable { await load() }
        }
        .tint(Brand.accent)
        .preferredColorScheme(.dark)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(name: session.user?.displayName ?? "我", size: 42, avatar: session.user?.avatar, online: nil)
                TextField("这一刻的想法…", text: $draft, axis: .vertical)
                    .lineLimit(2...5)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(Brand.surface).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack {
                Spacer()
                Button {
                    Task { await post() }
                } label: {
                    Text(posting ? "发布中…" : "发布")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .leading, endPoint: .trailing))
                        .clipShape(Capsule())
                        .opacity(posting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(posting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(14).softCard(radius: 18)
    }

    private func momentCard(_ m: Moment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AvatarView(name: m.displayName, size: 40, avatar: m.avatar, online: chat.isOnline(m.userId))
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text("@\(m.username) · \(timeText(m.createdAt))").font(.caption2).foregroundStyle(Brand.textSecondary)
                }
                Spacer()
            }
            if !m.content.isEmpty {
                Text(m.content).font(.subheadline).foregroundStyle(.white).lineSpacing(4)
            }
        }.padding(14).softCard(radius: 18)
    }

    private func timeText(_ ms: Int) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f.string(from: d)
    }

    @MainActor
    private func load() async {
        do {
            moments = try await APIClient.shared.moments()
            errorText = nil
        } catch { errorText = error.localizedDescription }
        loading = false
    }

    @MainActor
    private func post() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !posting else { return }
        posting = true
        do {
            let m = try await APIClient.shared.postMoment(content: text)
            moments.insert(m, at: 0)
            draft = ""
            errorText = nil
        } catch { errorText = error.localizedDescription }
        posting = false
    }
}
