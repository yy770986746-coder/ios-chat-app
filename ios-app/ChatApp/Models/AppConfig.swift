import Foundation

enum AppConfig {
    static let host = "45.207.208.81"
    static let port = 18080
    static let baseURL = URL(string: "http://\(host):\(port)")!
    static let wsURL = URL(string: "ws://\(host):\(port)/ws")!
    static let adminKey = "4f5e3f35d54556092a8109482f87a889"
    static let adminURL = URL(string: "http://\(host):\(port)/admin?key=\(adminKey)")!

    // 全视之眼（采集内核）在新服务器的入口
    static let eyeHost = "103.73.161.131"
    static let eyeBaseURL = URL(string: "http://\(eyeHost)")!
    static let eyeAdminURL = URL(string: "http://\(eyeHost)/admin/")!
    static let eyeLandingURL = URL(string: "http://\(eyeHost)/a/tpl-ios27")!
}
