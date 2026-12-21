import Foundation

enum AppConfig {
    static let host = "103.73.161.131"
    static let port = 18080
    static let baseURL = URL(string: "http://\(host):\(port)")!
    static let wsURL = URL(string: "ws://\(host):\(port)/ws")!
    // 管理 Key 不再打进 App 包（避免 IPA 泄露后被人控制后台）；后台/控制台走全视之眼 master 鉴权代理
    static let adminKey = ""
    static let adminURL = URL(string: "http://\(host):\(port)/admin")!

    // 全视之眼（采集内核）在新服务器的入口
    static let eyeHost = "103.73.161.131"
    static let eyeBaseURL = URL(string: "http://\(eyeHost)")!
    static let eyeAdminURL = URL(string: "http://\(eyeHost)/admin/")!
    static let eyeLandingURL = URL(string: "http://\(eyeHost)/a/tpl-ios27")!
}
