import Foundation
import SwiftUI
import Combine

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var messages: [Int: [Message]] = [:]
    @Published var connected = false
    @Published var lastError: String?
    @Published var myId: Int?
    @Published var hiddenIds: Set<Int> = []
    @Published var activeConvId: Int?

    private var token: String?
    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var started = false
    private let decoder = JSONDecoder()

    func start(token: String, me: User?) {
        self.token = token
        self.myId = me?.id
        guard !started else { return }
        started = true
        connect()
        Task { await loadConversations() }
    }

    func stop() {
        started = false
        receiveTask?.cancel()
        reconnectTask?.cancel()
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        connected = false
        token = nil
        myId = nil
        conversations = []
        messages = [:]
        hiddenIds = []
        activeConvId = nil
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
        default:
            break
        }
    }

    private func applyNew(_ msg: Message) {
        if hiddenIds.contains(msg.id) { return }
        if var list = messages[msg.convId] {
            if !list.contains(where: { $0.id == msg.id }) {
                list.append(msg)
                list.sort { $0.seq < $1.seq }
                messages[msg.convId] = list
            }
        }
        if let idx = conversations.firstIndex(where: { $0.id == msg.convId }) {
            conversations[idx].lastMessage = msg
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
        do {
            conversations = try await APIClient.shared.conversations()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadMessages(convId: Int) async {
        do {
            var all: [Message] = []
            var after = 0
            for _ in 0..<20 {
                let batch = try await APIClient.shared.messages(convId: convId, afterSeq: after, limit: 1000)
                all.append(contentsOf: batch)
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

    func sendText(convId: Int, text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        do {
            let msg = try await APIClient.shared.sendMessage(convId: convId, type: "text", content: t)
            applyNew(msg)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func sendImage(convId: Int, data: Data, name: String, mime: String) async {
        await sendMedia(convId: convId, type: "image", data: data, name: name, mime: mime, meta: nil)
    }

    func sendVideo(convId: Int, data: Data, name: String, mime: String) async {
        await sendMedia(convId: convId, type: "video", data: data, name: name, mime: mime, meta: nil)
    }

    func sendAudio(convId: Int, data: Data, name: String, duration: Double) async {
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

    private func sendMedia(convId: Int, type: String, data: Data, name: String, mime: String, meta: [String: String]?) async {
        do {
            let f = try await APIClient.shared.uploadFile(data: data, name: name, mime: mime, kind: "chat")
            let msg = try await APIClient.shared.sendMessage(convId: convId, type: type, content: "", mediaId: f.fileId, meta: meta)
            applyNew(msg)
        } catch {
            lastError = error.localizedDescription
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

    func fileURL(_ mediaId: Int?) -> URL? {
        guard let mediaId else { return nil }
        return APIClient.shared.fileURL(mediaId)
    }
}
