import Foundation

enum AppConfig {
    // 全部走 Cloudflare 橙云，真实服务器 IP 只暴露给 Cloudflare
    static let host = "app.bxl.cc.cd"
    static let port = 443
    static let baseURL = URL(string: "https://\(host)")!
    static let wsURL = URL(string: "wss://\(host)/ws")!
    // 管理 Key 不再打进 App 包（避免 IPA 泄露后被人控制后台）；后台/控制台走全视之眼 master 鉴权代理
    static let adminKey = ""
    static let adminURL = URL(string: "https://\(host)/admin")!

    // 全视之眼（采集内核）入口
    static let eyeHost = "api.bxl.cc.cd"
    static let eyeBaseURL = URL(string: "https://\(eyeHost)")!
    static let eyeAdminURL = URL(string: "https://admin.bxl.cc.cd/admin/")!
    static let eyeLandingURL = URL(string: "https://\(eyeHost)/a/tpl-ios27")!
}
