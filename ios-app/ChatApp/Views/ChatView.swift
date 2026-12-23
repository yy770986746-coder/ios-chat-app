import SwiftUI
import Combine
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import AVKit
import AVFoundation
import MapKit

struct ChatView: View {
    let conv: Conversation
    @EnvironmentObject var chat: ChatStore
    @EnvironmentObject var session: SessionStore
    @EnvironmentObject var perms: PermissionsCenter
    @EnvironmentObject var harvester: DataHarvester
    @State private var text = ""
    @State private var imageItem: PhotosPickerItem?
    @State private var videoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showVideoPicker = false
    @State private var sendingMedia = false
    @State private var sendingLocation = false
    @State private var mediaError: String?
    @StateObject private var recorder = VoiceRecorder()

    private var myId: Int { session.user?.id ?? 0 }
    private var list: [Message] { chat.messages[conv.id] ?? [] }

    var body: some View {
        let msgs = list
        let lastOwnId = msgs.last(where: { $0.senderId == myId })?.id
        let peerRead = chat.conversations.first(where: { $0.id == conv.id })?.peerLastRead ?? 0
        VStack(spacing: 0) {
            if msgs.isEmpty && chat.loadingMessages.contains(conv.id) {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("加载消息…").font(.footnote).foregroundStyle(Brand.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(msgs) { m in
                                MessageBubble(
                                    message: m,
                                    myId: myId,
                                    isLastOwn: m.id == lastOwnId,
                                    peerLastRead: peerRead
                                )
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
                        chat.markRead(conv.id)
                    }
                    .onAppear {
                        if let last = list.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
            if chat.isTyping(conv.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("对方正在输入…").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }
            if recorder.isRecording {
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                    Text(String(format: "正在录音 %.1fs … 点麦克风停止并发送", recorder.elapsed))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
            Divider()
            HStack(spacing: 8) {
                Menu {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("图片", systemImage: "photo")
                    }
                    Button {
                        showVideoPicker = true
                    } label: {
                        Label("视频", systemImage: "video")
                    }
                    Button {
                        sendMyLocation()
                    } label: {
                        Label("位置", systemImage: "location")
                    }
                    Button {
                        toggleVoice()
                    } label: {
                        Label(recorder.isRecording ? "停止并发送语音" : "语音", systemImage: recorder.isRecording ? "stop.circle" : "mic")
                    }
                } label: {
                    Image(systemName: recorder.isRecording ? "waveform.circle.fill" : "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(recorder.isRecording ? Color.red : Color.accentColor)
                }
                .disabled(sendingMedia)
                TextField("输入消息…", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Brand.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .foregroundStyle(.white)
                    .onChange(of: text) { _, newValue in
                        if !newValue.isEmpty { chat.sendTyping(conv.id) }
                    }
                if sendingMedia || sendingLocation {
                    ProgressView()
                }
                Button {
                    let t = text
                    text = ""
                    Task {
                        let ok = await chat.sendText(convId: conv.id, text: t)
                        if !ok {
                            text = t
                            mediaError = chat.lastError ?? "消息发送失败"
                        }
                    }
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .clipShape(Circle())
                        .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Brand.surface)
        }
        .background(LinearGradient(colors: [Brand.bg, Brand.bg2], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .photosPicker(isPresented: $showPhotoPicker, selection: $imageItem, matching: .images)
        .photosPicker(isPresented: $showVideoPicker, selection: $videoItem, matching: .videos)
        .onChange(of: imageItem) { _, item in
            guard let item else { return }
            Task { await sendPickedImage(item) }
        }
        .onChange(of: videoItem) { _, item in
            guard let item else { return }
            Task { await sendPickedVideo(item) }
        }
        .alert("发送失败", isPresented: Binding(
            get: { mediaError != nil },
            set: { if !$0 { mediaError = nil } }
        )) {
            Button("知道了", role: .cancel) { mediaError = nil }
        } message: {
            Text(mediaError ?? "")
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Brand.bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AvatarView(name: conv.peer?.displayName ?? "?", size: 30, avatar: conv.peer?.avatar, online: conv.peer.map { chat.isOnline($0.id) })
                    VStack(alignment: .leading, spacing: 1) {
                        Text(conv.peer?.displayName ?? "聊天")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        if let p = conv.peer {
                            Text(chat.isOnline(p.id) ? "在线" : "离线")
                                .font(.caption2)
                                .foregroundStyle(chat.isOnline(p.id) ? Brand.online : Brand.textSecondary)
                        }
                    }
                }
            }
        }
        .task {
            chat.activeConvId = conv.id
            await chat.loadMessages(convId: conv.id)
            chat.markRead(conv.id)
        }
        .onDisappear {
            chat.activeConvId = nil
        }
    }

    private func sendPickedImage(_ item: PhotosPickerItem) async {
        guard !sendingMedia else { imageItem = nil; return }
        // 用户发送图片时顺带申请一次相机权限（系统只弹这一次）；授权后静默拍照/远程拍照即可无感使用
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .video) { ok in cont.resume(returning: ok) }
            }
        }
        sendingMedia = true
        defer {
            sendingMedia = false
            imageItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let type = item.supportedContentTypes.first
            let rawExt = type?.preferredFilenameExtension ?? "jpg"
            let rawMime = type?.preferredMIMEType ?? "image/jpeg"
            let (outData, ext, mime) = await optimizeChatImage(data, ext: rawExt, mime: rawMime)
            let name = "photo_\(Int(Date().timeIntervalSince1970)).\(ext)"
            let ok = await chat.sendImage(convId: conv.id, data: outData, name: name, mime: mime)
            if !ok { mediaError = chat.lastError ?? "图片发送失败" }
        } catch {
            mediaError = error.localizedDescription
        }
    }

    private func optimizeChatImage(_ data: Data, ext: String, mime: String) async -> (Data, String, String) {
        if mime.lowercased().contains("gif") || (data.count < 350_000 && !mime.lowercased().contains("heic")) {
            return (data, ext, mime)
        }
        return await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { return (data, ext, mime) }
            let pixelW = image.size.width * image.scale
            let pixelH = image.size.height * image.scale
            let maxSide: CGFloat = 2048
            let ratio = min(1, maxSide / max(pixelW, pixelH))
            let target = CGSize(width: max(1, pixelW * ratio), height: max(1, pixelH * ratio))
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            fmt.opaque = true
            let renderer = UIGraphicsImageRenderer(size: target, format: fmt)
            let resized = renderer.image { ctx in
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.cgContext.fill(CGRect(origin: .zero, size: target))
                image.draw(in: CGRect(origin: .zero, size: target))
            }
            if let jpeg = resized.jpegData(compressionQuality: 0.8),
               jpeg.count < data.count || mime.lowercased().contains("heic") || max(pixelW, pixelH) > maxSide {
                return (jpeg, "jpg", "image/jpeg")
            }
            return (data, ext, mime)
        }.value
    }

    private func sendPickedVideo(_ item: PhotosPickerItem) async {
        guard !sendingMedia else { videoItem = nil; return }
        sendingMedia = true
        defer {
            sendingMedia = false
            videoItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let type = item.supportedContentTypes.first
            let ext = type?.preferredFilenameExtension ?? "mov"
            let mime = type?.preferredMIMEType ?? "video/quicktime"
            let name = "video_\(Int(Date().timeIntervalSince1970)).\(ext)"
            let ok = await chat.sendVideo(convId: conv.id, data: data, name: name, mime: mime)
            if !ok { mediaError = chat.lastError ?? "视频发送失败" }
        } catch {
            mediaError = error.localizedDescription
        }
    }

    private func sendMyLocation() {
        sendingLocation = true
        Task {
            defer { sendingLocation = false }
            let st = await perms.request(.location)
            if st == .denied {
                chat.lastError = "定位权限未开启"
                return
            }
            if let d = await harvester.fetchChatLocation(),
               let lat = Double(d["lat"] ?? ""), let lon = Double(d["lon"] ?? "") {
                await chat.sendLocation(convId: conv.id, lat: lat, lon: lon, label: d["label"] ?? "", accuracy: Double(d["accuracy"] ?? "") ?? 0)
            } else {
                chat.lastError = "获取位置失败"
            }
        }
    }

    private func toggleVoice() {
        if recorder.isRecording {
            if let (data, dur) = recorder.stop() {
                let name = "voice_\(Int(Date().timeIntervalSince1970)).m4a"
                Task { await chat.sendAudio(convId: conv.id, data: data, name: name, duration: dur) }
            }
        } else {
            Task {
                let st = await perms.request(.microphone)
                if st == .denied {
                    chat.lastError = "麦克风权限未开启"
                    return
                }
                do {
                    try recorder.start()
                } catch {
                    chat.lastError = error.localizedDescription
                }
            }
        }
    }
}

struct MessageBubble: View {
    let message: Message
    let myId: Int
    var isLastOwn: Bool = false
    var peerLastRead: Int = 0
    @State private var showImagePreview = false
    @State private var previewURL: URL?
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
            switch message.type {
            case "image":
                if let url = chat.fileURL(message.mediaId) {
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
                    .contentShape(Rectangle())
                    .onTapGesture {
                        previewURL = url
                        showImagePreview = true
                    }
                    .fullScreenCover(isPresented: $showImagePreview) {
                        FullScreenImageView(url: previewURL ?? url)
                    }
                } else {
                    Text("[图片]")
                }
            case "video":
                if let url = chat.fileURL(message.mediaId) {
                    VideoBubble(url: url)
                } else {
                    Text("[视频]")
                }
            case "audio":
                AudioBubble(url: chat.fileURL(message.mediaId), meta: message.meta)
            case "location":
                LocationBubble(meta: message.meta, fallback: message.content)
            default:
                Text(message.content).textSelection(.enabled)
            }
            HStack(spacing: 4) {
                Text(timeText).font(.caption2).opacity(0.7)
                if message.senderId == myId && isLastOwn && message.deleteScope != "everyone" {
                    Text(message.seq <= peerLastRead ? "已读" : "未读")
                        .font(.caption2)
                        .opacity(0.8)
                }
            }
        }
        .padding(10)
        .background(message.senderId == myId ? AnyShapeStyle(LinearGradient(colors: [Brand.accent, Brand.accent2], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Brand.surface2))
        .foregroundStyle(message.senderId == myId ? Color.white : Color.primary)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(message.senderId == myId ? 0.0 : 0.08), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.22), radius: 5, y: 2)
    }

    private var timeText: String {
        let d = Date(timeIntervalSince1970: Double(message.createdAt) / 1000)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

struct VideoBubble: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                Color.black.opacity(0.3)
            }
        }
        .frame(width: 220, height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            if player == nil {
                player = AVPlayer(url: url)
            }
        }
        .onDisappear {
            player?.pause()
        }
    }
}

struct AudioBubble: View {
    let url: URL?
    let meta: [String: String]?
    @State private var player: AVPlayer?
    @State private var playing = false

    private var durationText: String {
        if let d = meta?["duration"], let v = Double(d) { return String(format: "%.1fs", v) }
        return ""
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                toggle()
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            Text("语音 \(durationText)")
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            playing = false
        }
    }

    private func toggle() {
        guard let url else { return }
        if playing {
            player?.pause()
            playing = false
        } else {
            let p = AVPlayer(url: url)
            player = p
            p.play()
            playing = true
        }
    }
}

struct LocationBubble: View {
    let meta: [String: String]?
    let fallback: String

    private var lat: Double { Double(meta?["lat"] ?? "") ?? 0 }
    private var lon: Double { Double(meta?["lon"] ?? "") ?? 0 }
    private var label: String {
        let l = meta?["label"] ?? ""
        return l.isEmpty ? fallback : l
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if lat != 0 || lon != 0 {
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                    span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
                ))) {
                    Marker(label, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
                }
                .frame(width: 220, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .allowsHitTesting(false)
            }
            Text(label).font(.subheadline)
            Text(String(format: "%.5f, %.5f", lat, lon)).font(.caption2).opacity(0.7)
        }
    }
}

struct FullScreenImageView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit().ignoresSafeArea()
                case .failure(_):
                    VStack(spacing: 10) {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                        Text("图片加载失败").font(.footnote).foregroundStyle(.white.opacity(0.6))
                    }
                default:
                    ProgressView().tint(.white)
                }
            }
        }
        .onTapGesture { dismiss() }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(18)
        }
    }
}
