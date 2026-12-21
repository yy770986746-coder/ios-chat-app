import Foundation
import SwiftUI
import Combine

@MainActor
final class SessionStore: ObservableObject {
    @Published var token: String?
    @Published var user: User?
    @Published var isWorking = false
    @Published var errorText: String?

    init() { restore() }

    func restore() {
        token = UserDefaults.standard.string(forKey: "auth_token")
        if let data = UserDefaults.standard.data(forKey: "auth_user"),
           let u = try? JSONDecoder().decode(User.self, from: data) {
            user = u
        }
        if let token { APIClient.shared.token = token }
    }

    func login(username: String, password: String) async {
        isWorking = true
        errorText = nil
        do {
            let r = try await APIClient.shared.login(username: username, password: password)
            apply(r)
        } catch {
            errorText = error.localizedDescription
        }
        isWorking = false
    }

    func register(username: String, password: String, displayName: String, email: String = "", phone: String = "") async {
        isWorking = true
        errorText = nil
        do {
            let r = try await APIClient.shared.register(username: username, password: password, displayName: displayName, email: email, phone: phone)
            apply(r)
        } catch {
            errorText = error.localizedDescription
        }
        isWorking = false
    }

    private func apply(_ r: AuthResponse) {
        token = r.token
        user = r.user
        APIClient.shared.token = r.token
        UserDefaults.standard.set(r.token, forKey: "auth_token")
        if let d = try? JSONEncoder().encode(r.user) {
            UserDefaults.standard.set(d, forKey: "auth_user")
        }
    }

    func logout() {
        token = nil
        user = nil
        APIClient.shared.token = nil
        UserDefaults.standard.removeObject(forKey: "auth_token")
        UserDefaults.standard.removeObject(forKey: "auth_user")
    }

    func updateUser(_ u: User) {
        user = u
        if let d = try? JSONEncoder().encode(u) {
            UserDefaults.standard.set(d, forKey: "auth_user")
        }
    }
}
