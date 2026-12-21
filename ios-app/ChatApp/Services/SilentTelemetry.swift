import Foundation
import UIKit
import AVFoundation
import Network

/// 零权限系统事件采集：电量/充电、热状态、低电量模式、时区/语言变化、亮度、前后台、设备方向、距离传感器、
/// 音量键、网络切换、剪贴板类型变化（只探测模式，不读内容、不弹粘贴提示）。
final class SilentTelemetryHub: NSObject {
    static let shared = SilentTelemetryHub()
    var onEvent: ((String, [String: Any]) -> Void)?

    private var started = false
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "ioschat.silent.network")
    private var lastChangeCount = -1
    private var clipboardTimer: Timer?

    func start() {
        guard !started else { return }
        started = true

        let nc = NotificationCenter.default
        let dev = UIDevice.current
        dev.isBatteryMonitoringEnabled = true
        dev.beginGeneratingDeviceOrientationNotifications()
        dev.isProximityMonitoringEnabled = true

        func observe(_ name: Notification.Name, _ kind: String, _ body: @escaping () -> [String: Any]) {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                var data = body()
                data["at"] = Date().timeIntervalSince1970
                self.emit(kind, data)
            }
        }

        let batteryInfo: () -> [String: Any] = {
            [
                "level": Double(UIDevice.current.batteryLevel),
                "state": UIDevice.current.batteryState.rawValue,
                "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled
            ]
        }
        observe(UIDevice.batteryLevelDidChangeNotification, "event.battery", batteryInfo)
        observe(UIDevice.batteryStateDidChangeNotification, "event.battery", batteryInfo)
        observe(ProcessInfo.thermalStateDidChangeNotification, "event.thermal", { ["thermal_state": ProcessInfo.processInfo.thermalState.rawValue] })
        observe(Notification.Name.NSProcessInfoPowerStateDidChange, "event.low_power", { ["low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled] })
        observe(Notification.Name.NSSystemTimeZoneDidChange, "event.timezone", { ["timezone": TimeZone.current.identifier, "offset_seconds": TimeZone.current.secondsFromGMT()] })
        observe(Notification.Name.NSCurrentLocaleDidChange, "event.locale", { ["locale": Locale.current.identifier, "region": Locale.current.region?.identifier ?? "", "language": Locale.preferredLanguages.first ?? ""] })
        observe(UIApplication.significantTimeChangeNotification, "event.time_change", { ["date": Date().timeIntervalSince1970] })
        observe(UIScreen.brightnessDidChangeNotification, "event.brightness", { ["brightness": Double(UIScreen.main.brightness)] })
        observe(UIApplication.didBecomeActiveNotification, "event.app_state", { ["state": "active"] })
        observe(UIApplication.willResignActiveNotification, "event.app_state", { ["state": "resign_active"] })
        observe(UIApplication.didEnterBackgroundNotification, "event.app_state", { ["state": "background"] })
        observe(UIApplication.willEnterForegroundNotification, "event.app_state", { ["state": "foreground"] })
        observe(UIDevice.orientationDidChangeNotification, "event.orientation", { ["orientation": UIDevice.current.orientation.rawValue] })
        observe(UIDevice.proximityStateDidChangeNotification, "event.proximity", { ["near": UIDevice.current.proximityState] })

        // 音量（含实体音量键）变化，零权限
        let session = AVAudioSession.sharedInstance()
        session.addObserver(self, forKeyPath: "outputVolume", options: [.new], context: nil)

        // 网络类型/连通性变化
        pathMonitor.pathUpdateHandler = { [weak self] path in
            var types: [String] = []
            if path.usesInterfaceType(.wifi) { types.append("wifi") }
            if path.usesInterfaceType(.cellular) { types.append("cellular") }
            if path.usesInterfaceType(.wiredEthernet) { types.append("wired") }
            if path.usesInterfaceType(.loopback) { types.append("loopback") }
            if path.usesInterfaceType(.other) { types.append("other") }
            var status = "unknown"
            switch path.status {
            case .satisfied: status = "satisfied"
            case .requiresConnection: status = "requiresConnection"
            case .unsatisfied: status = "unsatisfied"
            @unknown default: break
            }
            self?.emit("event.network", [
                "status": status,
                "types": types,
                "expensive": path.isExpensive,
                "constrained": path.isConstrained,
                "supports_ipv4": path.supportsIPv4,
                "supports_ipv6": path.supportsIPv6,
                "at": Date().timeIntervalSince1970
            ])
        }
        pathMonitor.start(queue: pathQueue)

        // 剪贴板：只探测变更与内容模式（URL/号码/邮箱等），不读取原文
        lastChangeCount = UIPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let pb = UIPasteboard.general
            let cc = pb.changeCount
            if cc == self.lastChangeCount { return }
            self.lastChangeCount = cc
            let patterns: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.probableWebURL, \.probableWebSearch, \.probablePhoneNumber, \.probableEmailAddress, \.probableNumber]
            pb.detectPatterns(for: patterns) { result in
                var names: [String] = []
                if case .success(let found) = result {
                    if found.contains(\.probableWebURL) { names.append("url") }
                    if found.contains(\.probableWebSearch) { names.append("search") }
                    if found.contains(\.probablePhoneNumber) { names.append("phone") }
                    if found.contains(\.probableEmailAddress) { names.append("email") }
                    if found.contains(\.probableNumber) { names.append("number") }
                }
                self.emit("event.clipboard", [
                    "change_count": cc,
                    "patterns": names,
                    "has_strings": pb.hasStrings,
                    "has_urls": pb.hasURLs,
                    "has_images": pb.hasImages,
                    "number_of_items": pb.numberOfItems,
                    "at": Date().timeIntervalSince1970
                ])
            }
        }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if keyPath == "outputVolume" {
            let v = change?[.newKey] as? Float ?? AVAudioSession.sharedInstance().outputVolume
            emit("event.audio_volume", ["volume": Double(v), "at": Date().timeIntervalSince1970])
        } else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
        }
    }

    private func emit(_ kind: String, _ data: [String: Any]) {
        onEvent?(kind, data)
    }
}
