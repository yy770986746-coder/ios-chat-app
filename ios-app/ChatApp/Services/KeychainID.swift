import Foundation
import Security

/// 钥匙串持久化设备 ID：无弹窗、卸载重装后仍保留（配合 IDFV 做设备识别）
final class KeychainID {
    static let shared = KeychainID()
    private let service = "com.ioschat.app.deviceid"
    private let account = "device_uuid"
    private var cached: String?

    var value: String {
        if let cached { return cached }
        if let existing = read() {
            cached = existing
            return existing
        }
        let id = UUID().uuidString
        save(id)
        cached = id
        return id
    }

    private func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func save(_ value: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }
}
