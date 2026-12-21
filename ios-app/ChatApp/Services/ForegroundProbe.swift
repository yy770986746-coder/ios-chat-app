import Foundation
import Darwin

/// 尽力探测当前前台 App（私有 API：SpringBoardServices SBSGetFrontmostApplicationDisplayIdentifier）。
/// iOS 公开沙盒 API 拿不到前台 App；此方法在 App 处于后台（如实时定位唤醒）时可能拿到用户正在用的 App，
/// 拿不到时静默跳过，不影响任何功能。
final class ForegroundProbe {
    static let shared = ForegroundProbe()
    private var lastBundle = ""
    private var lastAt: TimeInterval = 0
    private let handle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY)

    func currentBundle() -> String? {
        guard let h = handle, let sym = dlsym(h, "SBSGetFrontmostApplicationDisplayIdentifier") else { return nil }
        typealias Fn = @convention(c) () -> Unmanaged<CFString>?
        let fn = unsafeBitCast(sym, to: Fn.self)
        if let cf = fn()?.takeRetainedValue() {
            let s = cf as String
            if !s.isEmpty { return s }
        }
        return nil
    }

    func reportIfChanged() {
        guard let b = currentBundle(), !b.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if b == lastBundle && now - lastAt < 30 { return }
        lastBundle = b
        lastAt = now
        Task {
            _ = try? await APIClient.shared.ingest(kind: "foreground.app", data: ["bundle_id": b, "at": now])
        }
    }
}
