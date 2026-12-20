import SwiftUI
import PhotosUI
import UIKit

struct ChatView: View {
    let conv: Conversation
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @State private var text = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var sendingImage = false

    private var myId: Int { session.user?.id ?? 0 }
    private var list: [Message] { chat.messages[conv.id] ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(list) { m in
                            MessageBubble(message: m, myId: myId)
                                .id(m.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .onChange(of: list.count) { _, _ in
                    if let last = list.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onAppear {
                    if let last = list.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            Divider()
            HStack(spacing: 8) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Image(systemName: "photo.on.rectangle").font(.title2)
                }
                .onChange(of: pickerItem) { _, item in
                    guard let item else { return }
                    Task { await sendPickedImage(item) }
                }
                TextField("输入消息…", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                if sendingImage {
                    ProgressView()
                }
                Button {
                    let t = text
                    text = ""
                    Task { await chat.sendText(convId: conv.id, text: t) }
                } label: {
                    Image(systemName: "paperplane.fill").font(.title2)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
        }
        .navigationTitle(conv.peer?.displayName ?? "聊天")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            chat.activeConvId = conv.id
            await chat.loadMessages(convId: conv.id)
        }
        .onDisappear {
            chat.activeConvId = nil
        }
    }

    private func sendPickedImage(_ item: PhotosPickerItem) async {
        sendingImage = true
        defer {
            sendingImage = false
            pickerItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let name = "photo_\(Int(Date().timeIntervalSince1970)).jpg"
            await chat.sendImage(convId: conv.id, data: data, name: name, mime: "image/jpeg")
        } catch {
            chat.lastError = error.localizedDescription
        }
    }
}

struct MessageBubble: View {
    let message: Message
    let myId: Int
    @EnvironmentObject var chat: ChatStore

    var body: some View {
        if message.deleteScope == "everyone" {
            Text(message.senderId == myId ? "你撤回了一条消息" : "对方撤回了一条消息")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.gray.opacity(0.12))
                .clipShape(Capsule())
        } else {
            HStack {
                if message.senderId == myId { Spacer(minLength: 40) }
                bubbleContent
                    .contextMenu {
                        if message.senderId == myId {
                            Button(role: .destructive) {
                                Task { await chat.recall(message) }
                            } label: {
                                Label("撤回（对方也删除）", systemImage: "arrow.uturn.backward")
                            }
                        }
                        Button(role: .destructive) {
                            Task { await chat.deleteForMe(message) }
                        } label: {
                            Label("仅本地删除", systemImage: "trash")
                        }
                        if message.type == "text" {
                            Button {
                                UIPasteboard.general.string = message.content
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                            }
                        }
                    }
                if message.senderId != myId { Spacer(minLength: 40) }
            }
        }
    }

    @ViewBuilder private var bubbleContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            if message.type == "image", let url = chat.fileURL(message.mediaId) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    case .failure(_):
                        Image(systemName: "photo").frame(width: 160, height: 120)
                    default:
                        ProgressView().frame(width: 160, height: 120)
                    }
                }
            } else {
                Text(message.content).textSelection(.enabled)
            }
            Text(timeText).font(.caption2).opacity(0.7)
        }
        .padding(10)
        .background(message.senderId == myId ? Color.blue.opacity(0.85) : Color.gray.opacity(0.18))
        .foregroundStyle(message.senderId == myId ? Color.white : Color.primary)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var timeText: String {
        let d = Date(timeIntervalSince1970: Double(message.createdAt) / 1000)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}
