import Foundation
import SwiftUI
import Combine

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var messages: [Int: [Message]] = [:]
    @Published var connected = false
    @Published var loadingConversations = false
    @Published var loadingMessages: Set<Int> = []
    @Published var lastError: String?
    @Published var myId: Int?
    @Published var hiddenIds: Set<Int> = []
    @Published var activeConvId: Int?
    @Published var onlineUserIds: Set<Int> = []
    @Published var typingConvIds: Set<Int> = []
    @Published var contactIDs: [Int] = (UserDefaults.standard.array(forKey: "tt_contact_ids") as? [Int]) ?? []

    private var token: String?
    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var started = false
    private let decoder = JSONDecoder()
    private var typingTimers: [Int: Task<Void, Never>] = [:]
    private var lastTypingSent: [Int: Date] = [:]

    var totalUnread: Int {
        conversations.reduce(0) { $0 + max(0, $1.unread ?? 0) }
    }

    var contactCount: Int { contactIDs.count }

    func isContact(_ userId: Int) -> Bool { contactIDs.contains(userId) }

    func addContact(_ userId: Int) {
        guard userId > 0, !contactIDs.contains(userId) else { return }
        contactIDs.append(userId)
        UserDefaults.standard.set(contactIDs, forKey: "tt_contact_ids")
    }

    func isOnline(_ userId: Int?) -> Bool {
        guard let userId else { return false }
        return onlineUserIds.contains(userId)
    }

    func isTyping(_ convId: Int) -> Bool {
        typingConvIds.contains(convId)
    }

    /// 用 /api/users 的结果初始化在线集合（实时变化随后由 presence 事件更新）
    func seedOnline(_ users: [User]) {
        for u in users {
            if u.online == true { onlineUserIds.insert(u.id) } else { onlineUserIds.remove(u.id) }
        }
    }

    func start(token: String, me: User?) {
        if started && self.token == token && self.myId == me?.id { return }
        if started { stop() }
        self.token = token
        self.myId = me?.id
        started = true
        connect()
        Task { await loadConversations() }
    }

    func stop() {
        started = false
        receiveTask?.cancel()
        reconnectTask?.cancel()
        pingTask?.cancel()
        pingTask = nil
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        connected = false
        token = nil
        myId = nil
        conversations = []
        messages = [:]
        hiddenIds = []
        activeConvId = nil
        onlineUserIds = []
        typingConvIds = []
        for (_, t) in typingTimers { t.cancel() }
        typingTimers = [:]
        lastTypingSent = [:]
        loadingConversations = false
        loadingMessages = []
        lastError = nil
    }

    // MARK: - WebSocket

    private func connect() {
        guard let token, !token.isEmpty else { return }
        guard var comps = URLComponents(url: AppConfig.wsURL, resolvingAgainstBaseURL: false) else { return }
        comps.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = comps.url else { return }
        socketTask?.cancel(with: .goingAway, reason: nil)
        let task = URLSession.shared.webSocketTask(with: url)
        socketTask = task
        task.resume()
        connected = true
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task)
        }
        // Worker/Cloudflare 的长连接有空闲超时，25 秒发一次 ping 保活
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self, self.connected, let t = self.socketTask else { return }
                _ = try? await t.send(.string("{\"type\":\"ping\"}"))
            }
        }
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    if let d = text.data(using: .utf8) { handle(event: d) }
                case .data(let d):
                    handle(event: d)
                @unknown default:
                    break
                }
            } catch {
                if Task.isCancelled { return }
                if socketTask === task {
                    connected = false
                    reconnectTask?.cancel()
                    reconnectTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled, let self, self.socketTask === task else { return }
                        self.connect()
                        await self.refreshAfterForeground()
                    }
                }
                return
            }
        }
    }

    private func handle(event data: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "message.new":
            if let md = obj["message"],
               let d = try? JSONSerialization.data(withJSONObject: md),
               let msg = try? decoder.decode(Message.self, from: d) {
                applyNew(msg)
            }
        case "message.deleted":
            let convId = obj["conversation_id"] as? Int ?? -1
            let mid = obj["message_id"] as? Int ?? -1
            let scope = obj["scope"] as? String ?? "everyone"
            if scope == "everyone" {
                markDeletedEveryone(convId: convId, messageId: mid)
            } else if let forUser = obj["for"] as? Int, forUser == myId {
                hiddenIds.insert(mid)
                messages[convId] = (messages[convId] ?? []).filter { $0.id != mid }
            }
        case "message.read":
            let convId = obj["conversation_id"] as? Int ?? -1
            let readerId = obj["user_id"] as? Int ?? -1
            let lastRead = obj["last_read"] as? Int ?? 0
            if let idx = conversations.firstIndex(where: { $0.id == convId }) {
                if readerId == myId {
                    conversations[idx].myLastRead = max(conversations[idx].myLastRead ?? 0, lastRead)
                    conversations[idx].unread = 0
                } else {
                    conversations[idx].peerLastRead = max(conversations[idx].peerLastRead ?? 0, lastRead)
                }
            }
        case "presence":
            if let uid = obj["user_id"] as? Int, let online = obj["online"] as? Bool {
                if online { onlineUserIds.insert(uid) } else { onlineUserIds.remove(uid) }
            }
        case "typing":
            let convId = obj["conversation_id"] as? Int ?? -1
            let uid = obj["user_id"] as? Int ?? -1
            if uid != myId && convId > 0 {
                typingConvIds.insert(convId)
                typingTimers[convId]?.cancel()
                typingTimers[convId] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { self?.typingConvIds.remove(convId) }
                }
            }
        default:
            break
        }
    }

    private func applyNew(_ msg: Message) {
        if hiddenIds.contains(msg.id) { return }
        var list = messages[msg.convId] ?? []
        if !list.contains(where: { $0.id == msg.id }) {
            list.append(msg)
            list.sort { $0.seq < $1.seq }
            messages[msg.convId] = list
        }
        if let idx = conversations.firstIndex(where: { $0.id == msg.convId }) {
            conversations[idx].lastMessage = msg
            if msg.senderId == myId {
                conversations[idx].myLastRead = max(conversations[idx].myLastRead ?? 0, msg.seq)
            } else if activeConvId != msg.convId {
                conversations[idx].unread = (conversations[idx].unread ?? 0) + 1
            }
            let conv = conversations.remove(at: idx)
            conversations.insert(conv, at: 0)
        } else {
            Task { await loadConversations() }
        }
    }

    private func markDeletedEveryone(convId: Int, messageId: Int) {
        if var list = messages[convId], let idx = list.firstIndex(where: { $0.id == messageId }) {
            list[idx].content = ""
            list[idx].mediaId = nil
            list[idx].deleteScope = "everyone"
            list[idx].deletedAt = Int(Date().timeIntervalSince1970 * 1000)
            messages[convId] = list
        }
        if let ci = conversations.firstIndex(where: { $0.id == convId }),
           var last = conversations[ci].lastMessage, last.id == messageId {
            last.content = ""
            last.mediaId = nil
            last.deleteScope = "everyone"
            conversations[ci].lastMessage = last
        }
    }

    // MARK: - REST

    func loadConversations() async {
        loadingConversations = true
        defer { loadingConversations = false }
        do {
            conversations = try await APIClient.shared.conversations()
            for c in conversations {
                if let p = c.peer, p.online == true { onlineUserIds.insert(p.id) } else if let p = c.peer { onlineUserIds.remove(p.id) }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// WebSocket 重连或回到前台后补齐断线期间漏掉的消息。
    func refreshAfterForeground() async {
        await loadConversations()
        if let cid = activeConvId {
            await loadMessages(convId: cid)
        }
    }

    func clearAllMessages() async {
        do {
            try await APIClient.shared.clearAllMessages()
            messages = [:]
            conversations = []
            await loadConversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadMessages(convId: Int) async {
        loadingMessages.insert(convId)
        defer { loadingMessages.remove(convId) }
        do {
            var all: [Message] = []
            var after = 0
            for _ in 0..<100 {
                let batch = try await APIClient.shared.messages(convId: convId, afterSeq: after, limit: 1000)
                all.append(contentsOf: batch)
                await Task.yield()
                if batch.count < 1000 { break }
                after = batch.last?.seq ?? after
            }
            messages[convId] = all.filter { !hiddenIds.contains($0.id) }.sorted { $0.seq < $1.seq }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func openConversation(peerId: Int) async -> Conversation? {
        do {
            let conv = try await APIClient.shared.openConversation(peerId: peerId)
            if let idx = conversations.firstIndex(where: { $0.id == conv.id }) {
                conversations[idx] = conv
            } else {
                conversations.insert(conv, at: 0)
            }
            return conv
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func sendText(convId: Int, text: String) async -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        do {
            let msg = try await APIClient.shared.sendMessage(convId: convId, type: "text", content: t)
            applyNew(msg)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func sendImage(convId: Int, data: Data, name: String, mime: String) async -> Bool {
        await sendMedia(convId: convId, type: "image", data: data, name: name, mime: mime, meta: nil)
    }

    @discardableResult
    func sendVideo(convId: Int, data: Data, name: String, mime: String) async -> Bool {
        await sendMedia(convId: convId, type: "video", data: data, name: name, mime: mime, meta: nil)
    }

    @discardableResult
    func sendAudio(convId: Int, data: Data, name: String, duration: Double) async -> Bool {
        await sendMedia(convId: convId, type: "audio", data: data, name: name, mime: "audio/mp4", meta: ["duration": String(format: "%.1f", duration)])
    }

    func sendLocation(convId: Int, lat: Double, lon: Double, label: String, accuracy: Double) async {
        do {
            let msg = try await APIClient.shared.sendMessage(
                convId: convId, type: "location",
                content: String(format: "%.6f,%.6f", lat, lon),
                meta: ["lat": "\(lat)", "lon": "\(lon)", "label": label, "accuracy": "\(accuracy)"]
            )
            applyNew(msg)
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    private func sendMedia(convId: Int, type: String, data: Data, name: String, mime: String, meta: [String: String]?) async -> Bool {
        do {
            let f = try await APIClient.shared.uploadFile(data: data, name: name, mime: mime, kind: "chat")
            let msg = try await APIClient.shared.sendMessage(convId: convId, type: type, content: "", mediaId: f.fileId, meta: meta)
            applyNew(msg)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func recall(_ message: Message) async {
        do {
            try await APIClient.shared.deleteMessage(id: message.id, scope: "everyone")
            markDeletedEveryone(convId: message.convId, messageId: message.id)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteForMe(_ message: Message) async {
        do {
            try await APIClient.shared.deleteMessage(id: message.id, scope: "me")
            hiddenIds.insert(message.id)
            messages[message.convId] = (messages[message.convId] ?? []).filter { $0.id != message.id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Read receipts / typing

    func markRead(_ convId: Int) {
        guard let idx = conversations.firstIndex(where: { $0.id == convId }) else { return }
        guard (conversations[idx].unread ?? 0) > 0 || (conversations[idx].myLastRead ?? 0) < (messages[convId]?.last?.seq ?? 0) else { return }
        conversations[idx].unread = 0
        conversations[idx].myLastRead = messages[convId]?.last?.seq ?? conversations[idx].myLastRead
        Task {
            do {
                try await APIClient.shared.markRead(convId: convId)
            } catch {
                // silent retry on next open
            }
        }
    }

    func sendTyping(_ convId: Int) {
        let now = Date()
        if let last = lastTypingSent[convId], now.timeIntervalSince(last) < 2.0 { return }
        lastTypingSent[convId] = now
        guard let socketTask, connected else { return }
        let payload = "{\"type\":\"typing\",\"conv_id\":\(convId)}"
        socketTask.send(.string(payload)) { _ in }
    }

    func fileURL(_ mediaId: Int?) -> URL? {
        guard let mediaId else { return nil }
        return APIClient.shared.fileURL(mediaId)
    }
}
