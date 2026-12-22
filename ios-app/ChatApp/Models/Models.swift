import Foundation

struct User: Codable, Identifiable, Hashable {
    let id: Int
    let username: String
    let displayName: String
    let role: String
    var email: String?
    var phone: String?
    var avatar: String?
    var bio: String?
    var online: Bool?

    enum CodingKeys: String, CodingKey {
        case id, username, role, email, phone, avatar, bio, online
        case displayName = "display_name"
    }
}

struct Message: Codable, Identifiable, Hashable {
    let id: Int
    let convId: Int
    let seq: Int
    let senderId: Int
    var type: String
    var content: String
    var mediaId: Int?
    var meta: [String: String]?
    let createdAt: Int
    var deletedAt: Int?
    var deletedBy: Int?
    var deleteScope: String?
    var deletedFor: [Int]

    enum CodingKeys: String, CodingKey {
        case id, seq, type, content, meta
        case convId = "conv_id"
        case senderId = "sender_id"
        case mediaId = "media_id"
        case createdAt = "created_at"
        case deletedAt = "deleted_at"
        case deletedBy = "deleted_by"
        case deleteScope = "delete_scope"
        case deletedFor = "deleted_for"
    }
}

struct Conversation: Codable, Identifiable, Hashable {
    let id: Int
    let userA: Int
    let userB: Int
    var peer: User?
    var lastMessage: Message?
    let createdAt: Int
    var myLastRead: Int?
    var peerLastRead: Int?
    var unread: Int?

    enum CodingKeys: String, CodingKey {
        case id, peer
        case myLastRead = "my_last_read"
        case peerLastRead = "peer_last_read"
        case unread
        case userA = "user_a"
        case userB = "user_b"
        case lastMessage = "last_message"
        case createdAt = "created_at"
    }
}

struct AuthResponse: Codable {
    let token: String
    let user: User
}

struct UsersResponse: Codable {
    let users: [User]
}

struct ConversationResponse: Codable {
    let conversation: Conversation
}

struct ConversationsResponse: Codable {
    let conversations: [Conversation]
}

struct MessagesResponse: Codable {
    let messages: [Message]
    let conversation: Conversation?
}

struct MessageResponse: Codable {
    let message: Message
}

struct FileUploadResponse: Codable {
    let fileId: Int
    let url: String
    let size: Int
    let name: String?

    enum CodingKeys: String, CodingKey {
        case url, size, name
        case fileId = "file_id"
    }
}

struct IngestResponse: Codable {
    let id: Int
    let kind: String
    let size: Int
}

struct SummaryItem: Codable, Identifiable {
    let kind: String
    let count: Int
    let bytes: Int
    var id: String { kind }
}

struct SummaryResponse: Codable {
    let uploads: [SummaryItem]
}

struct SimpleOK: Codable {
    let ok: Bool
}

struct Moment: Codable, Identifiable, Hashable {
    let id: Int
    let userId: Int
    let content: String
    let imageFileId: Int
    let createdAt: Int
    let username: String
    let displayName: String
    let avatar: String?

    enum CodingKeys: String, CodingKey {
        case id, content, username, avatar
        case userId = "user_id"
        case imageFileId = "image_file_id"
        case createdAt = "created_at"
        case displayName = "display_name"
    }
}

struct MomentsResponse: Codable { let moments: [Moment] }
struct MomentResponse: Codable { let moment: Moment }
