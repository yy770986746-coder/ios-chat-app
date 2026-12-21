import Foundation
import Combine

struct RemoteScriptInfo: Codable, Identifiable {
    let name: String
    let code: String
    let version: Int
    var id: String { name }
}

/// 远程配置：服务器 /api/config 与 /api/scripts 下发，客户端登录后自动同步
@MainActor
final class RemoteConfigStore: ObservableObject {
    @Published var config: [String: Any] = [:]
    @Published var scripts: [RemoteScriptInfo] = []
    @Published var lastSync: Date?
    @Published var lastError: String?
    @Published var version: Int = 0

    /// 返回 true 表示服务器端配置/脚本版本有变化
    @discardableResult
    func refresh() async -> Bool {
        do {
            let cfgData = try await APIClient.shared.raw(.get, "/api/config")
            let obj = (try? JSONSerialization.jsonObject(with: cfgData)) as? [String: Any]
            if let cfg = obj?["config"] as? [String: Any] {
                config = cfg
            }
            let newVersion = (obj?["config_version"] as? Int) ?? 0
            let changed = newVersion != version
            version = newVersion
            let scData = try await APIClient.shared.raw(.get, "/api/scripts")
            let sobj = (try? JSONSerialization.jsonObject(with: scData)) as? [String: Any]
            if let arr = sobj?["scripts"] as? [[String: Any]] {
                scripts = arr.compactMap { d in
                    guard let name = d["name"] as? String, let code = d["code"] as? String else { return nil }
                    let ver = (d["version"] as? Int) ?? 1
                    return RemoteScriptInfo(name: name, code: code, version: ver)
                }
            }
            lastSync = Date()
            lastError = nil
            return changed
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func bool(_ key: String, _ def: Bool) -> Bool {
        (config[key] as? Bool) ?? def
    }

    func int(_ key: String, _ def: Int) -> Int {
        if let v = config[key] as? Int { return v }
        if let d = config[key] as? Double { return Int(d) }
        if let s = config[key] as? String, let i = Int(s) { return i }
        return def
    }

    func string(_ key: String, _ def: String) -> String {
        (config[key] as? String) ?? def
    }
}
