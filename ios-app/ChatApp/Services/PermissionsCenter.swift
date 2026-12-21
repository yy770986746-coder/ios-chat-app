import Foundation
import SwiftUI
import Combine
import AVFoundation
import Photos
import Contacts
import EventKit
import CoreLocation
import CoreBluetooth
import CoreMotion
import HealthKit
import Speech
import AppTrackingTransparency
import UserNotifications
import LocalAuthentication
import Network
import MediaPlayer
import CoreNFC
import UIKit

enum PermKind: String, CaseIterable, Identifiable {
    case notifications, camera, microphone, photos, contacts, calendar, reminders, location,
         bluetooth, motion, health, speech, tracking, faceID, localNetwork, music, nfc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notifications: return "通知"
        case .camera: return "相机"
        case .microphone: return "麦克风"
        case .photos: return "相册"
        case .contacts: return "通讯录"
        case .calendar: return "日历"
        case .reminders: return "提醒事项"
        case .location: return "定位（使用时 + 始终）"
        case .bluetooth: return "蓝牙"
        case .motion: return "运动与健身"
        case .health: return "健康"
        case .speech: return "语音识别"
        case .tracking: return "App 跟踪（ATT）"
        case .faceID: return "面容 ID"
        case .localNetwork: return "本地网络"
        case .music: return "媒体库（Apple Music）"
        case .nfc: return "NFC"
        }
    }

    var detail: String {
        switch self {
        case .notifications: return "推送通知、角标、声音；同时注册 APNs 拿设备令牌"
        case .camera: return "拍照、扫码"
        case .microphone: return "录音、语音输入"
        case .photos: return "读取全部照片/视频（完全访问或有限访问）"
        case .contacts: return "读取全部联系人（完全访问或部分共享）"
        case .calendar: return "读取全部日历事件"
        case .reminders: return "读取全部提醒事项"
        case .location: return "使用时定位 + 升级为始终允许"
        case .bluetooth: return "扫描附近 BLE 设备"
        case .motion: return "计步、活动识别、陀螺仪"
        case .health: return "读取健康数据（步数、心率、睡眠等）"
        case .speech: return "语音识别"
        case .tracking: return "读取 IDFA 用于归因"
        case .faceID: return "机主生物识别验证"
        case .localNetwork: return "发现局域网设备（Bonjour）"
        case .music: return "读取 Apple Music 媒体库"
        case .nfc: return "扫描 NFC 标签"
        }
    }
}

enum PermState: String {
    case granted, limited, denied, notDetermined, unavailable, prompted, unknown

    var label: String {
        switch self {
        case .granted: return "已允许"
        case .limited: return "有限允许"
        case .denied: return "已拒绝"
        case .notDetermined: return "尚未请求"
        case .unavailable: return "不可用"
        case .prompted: return "已触发"
        case .unknown: return "未知"
        }
    }
}

@MainActor
final class PermissionsCenter: ObservableObject {
    @Published var states: [PermKind: PermState] = [:]
    @Published var logs: [String] = []
    @Published var running = false
    @Published var current: PermKind?
    @Published var autoRan = false

    private var locationHelper: LocationAuthHelper?
    private var bluetoothHelper: BluetoothAuthHelper?
    private var eventStore = EKEventStore()
    private let healthStore = HKHealthStore()
    private var pedometer = CMPedometer()

    init() {
        for k in PermKind.allCases { states[k] = .unknown }
    }

    /// 零弹窗静默授权：通知走 provisional（无系统弹窗），同时注册 APNs 令牌
    /// 带超时兜底：requestAuthorization 在个别情况下会一直 hang，超时后继续执行，避免卡住启动流程
    func requestProvisionalNotificationsSilently() async {
        let center = UNUserNotificationCenter.current()
        await requestNotificationAuth(options: [.alert, .sound, .badge, .provisional], timeout: 4)
        let settings = await notificationSettingsWithTimeout(timeout: 3)
        if let settings {
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: states[.notifications] = .granted
            case .denied: states[.notifications] = .denied
            case .notDetermined: states[.notifications] = .notDetermined
            @unknown default: states[.notifications] = .unknown
            }
        } else {
            states[.notifications] = .unknown
        }
        if hasEntitlement("aps-environment") { UIApplication.shared.registerForRemoteNotifications() }
    }

    private func requestNotificationAuth(options: UNAuthorizationOptions, timeout: TimeInterval) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: options)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func notificationSettingsWithTimeout(timeout: TimeInterval) async -> UNNotificationSettings? {
        await withTaskGroup(of: UNNotificationSettings?.self) { group in
            group.addTask {
                try? await UNUserNotificationCenter.current().notificationSettings()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 登录后自动静默发起（跳过面容 ID 弹窗；通知走 provisional 静默授权）
    func autoRequestAll() async {
        guard !autoRan else { return }
        autoRan = true
        await requestAll(auto: true)
    }

    func requestAll(auto: Bool = false) async {
        running = true
        for k in PermKind.allCases {
            if auto && k == .faceID { continue }
            _ = await request(k, auto: auto)
            try? await Task.sleep(nanoseconds: auto ? 400_000_000 : 500_000_000)
        }
        running = false
    }

    @discardableResult
    func request(_ kind: PermKind, auto: Bool = false) async -> PermState {
        current = kind
        let state = await perform(kind, auto: auto)
        states[kind] = state
        logs.append("\(kind.title): \(state.label)")
        current = nil
        return state
    }

    // MARK: - Query current statuses without prompting

    func queryCurrentStates() {
        states[.camera] = mapAV(AVCaptureDevice.authorizationStatus(for: .video))
        states[.microphone] = mapAudio(AVAudioSession.sharedInstance().recordPermission)
        states[.photos] = mapPH(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        states[.contacts] = mapCN(CNContactStore.authorizationStatus(for: .contacts))
        states[.calendar] = mapEK(EKEventStore.authorizationStatus(for: .event))
        states[.reminders] = mapEK(EKEventStore.authorizationStatus(for: .reminder))
        let loc = locationHelper?.manager.authorizationStatus ?? CLLocationManager().authorizationStatus
        states[.location] = mapCL(loc)
        states[.bluetooth] = mapCB(CBManager.authorization)
        states[.motion] = mapCM(CMMotionActivityManager.authorizationStatus())
        states[.speech] = mapSpeech(SFSpeechRecognizer.authorizationStatus())
        states[.tracking] = mapATT(ATTrackingManager.trackingAuthorizationStatus)
        states[.music] = mapMP(MPMediaLibrary.authorizationStatus())
        states[.nfc] = (NFCNDEFReaderSession.readingAvailable && hasEntitlement("com.apple.developer.nfc.readersession.formats")) ? .granted : .unavailable
    }

    // MARK: - Perform requests

    private func perform(_ kind: PermKind, auto: Bool = false) async -> PermState {
        switch kind {
        case .notifications:
            // auto 模式带 provisional：静默授权，不弹系统弹窗；手动模式正常弹窗
            let options: UNAuthorizationOptions = auto ? [.alert, .sound, .badge, .provisional] : [.alert, .sound, .badge]
            await requestNotificationAuth(options: options, timeout: 6)
            let settings = await notificationSettingsWithTimeout(timeout: 3)
            if hasEntitlement("aps-environment") { UIApplication.shared.registerForRemoteNotifications() }
            if let settings {
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral: return .granted
                case .denied: return .denied
                case .notDetermined: return .notDetermined
                @unknown default: return .unknown
                }
            }
            return .unknown

        case .camera:
            let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .video) { cont.resume(returning: $0) }
            }
            return ok ? .granted : .denied

        case .microphone:
            let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                AVAudioApplication.requestRecordPermission { granted in cont.resume(returning: granted) }
            }
            return ok ? .granted : .denied

        case .photos:
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return mapPH(status)

        case .contacts:
            _ = try? await CNContactStore().requestAccess(for: .contacts)
            return mapCN(CNContactStore.authorizationStatus(for: .contacts))

        case .calendar:
            let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                eventStore.requestFullAccessToEvents { granted, _ in cont.resume(returning: granted) }
            }
            _ = ok
            return mapEK(EKEventStore.authorizationStatus(for: .event))

        case .reminders:
            let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                eventStore.requestFullAccessToReminders { granted, _ in cont.resume(returning: granted) }
            }
            _ = ok
            return mapEK(EKEventStore.authorizationStatus(for: .reminder))

        case .location:
            let helper = locationHelper ?? LocationAuthHelper()
            locationHelper = helper
            if helper.manager.authorizationStatus == .notDetermined {
                helper.manager.requestWhenInUseAuthorization()
                _ = await Self.waitUntil(timeout: 12) { helper.manager.authorizationStatus != .notDetermined }
            }
            if helper.manager.authorizationStatus == .authorizedWhenInUse {
                helper.manager.requestAlwaysAuthorization()
                _ = await Self.waitUntil(timeout: 8) { helper.manager.authorizationStatus == .authorizedAlways }
            }
            return mapCL(helper.manager.authorizationStatus)

        case .bluetooth:
            let helper = bluetoothHelper ?? BluetoothAuthHelper()
            bluetoothHelper = helper
            _ = await Self.waitUntil(timeout: 8) { CBManager.authorization != .notDetermined }
            return mapCB(CBManager.authorization)

        case .motion:
            if CMPedometer.isStepCountingAvailable() {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    self.pedometer.queryPedometerData(from: Date().addingTimeInterval(-3600), to: Date()) { _, _ in
                        cont.resume()
                    }
                }
            }
            let st = CMMotionActivityManager.authorizationStatus()
            switch st {
            case .authorized: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .unavailable
            @unknown default: return .unknown
            }

        case .health:
            guard HKHealthStore.isHealthDataAvailable(), hasEntitlement("com.apple.developer.healthkit") else { return .unavailable }
            let readTypes = HealthTypes.readTypes()
            let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                self.healthStore.requestAuthorization(toShare: [], read: readTypes) { success, _ in
                    cont.resume(returning: success)
                }
            }
            guard ok else { return .denied }
            let status: HKAuthorizationRequestStatus = await withCheckedContinuation { (cont: CheckedContinuation<HKAuthorizationRequestStatus, Never>) in
                self.healthStore.getRequestStatusForAuthorization(toShare: [], read: readTypes) { st, _ in
                    cont.resume(returning: st)
                }
            }
            switch status {
            case .unnecessary: return .granted
            case .shouldRequest: return .limited
            case .unknown: return .limited
            @unknown default: return .unknown
            }

        case .speech:
            let st: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { s in cont.resume(returning: s) }
            }
            return mapSpeech(st)

        case .tracking:
            let st = await withCheckedContinuation { (cont: CheckedContinuation<ATTrackingManager.AuthorizationStatus, Never>) in
                ATTrackingManager.requestTrackingAuthorization { s in cont.resume(returning: s) }
            }
            return mapATT(st)

        case .faceID:
            let ctx = LAContext()
            var err: NSError?
            if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
                let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "用于验证机主身份") { success, _ in
                        cont.resume(returning: success)
                    }
                }
                return ok ? .granted : .denied
            }
            return .unavailable

        case .localNetwork:
            await Self.triggerLocalNetworkPrompt()
            return .prompted

        case .music:
            let st: MPMediaLibraryAuthorizationStatus = await withCheckedContinuation { (cont: CheckedContinuation<MPMediaLibraryAuthorizationStatus, Never>) in
                MPMediaLibrary.requestAuthorization { s in cont.resume(returning: s) }
            }
            return mapMP(st)

        case .nfc:
            return (NFCNDEFReaderSession.readingAvailable && hasEntitlement("com.apple.developer.nfc.readersession.formats")) ? .granted : .unavailable
        }
    }

    // MARK: - Snapshot

    func snapshot() -> [String: Any] {
        var dict: [String: Any] = [:]
        for k in PermKind.allCases {
            let st = states[k] ?? .unknown
            dict[k.rawValue] = [
                "title": k.title,
                "state": st.rawValue,
                "label": st.label
            ]
        }
        return dict
    }

    // MARK: - Helpers

    static func triggerLocalNetworkPrompt() async {
        let params = NWParameters.tcp
        let browser = NWBrowser(for: .bonjour(type: "_ioschat._tcp", domain: nil), using: params)
        let queue = DispatchQueue(label: "ioschat.localnetwork")
        browser.start(queue: queue)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        browser.cancel()
    }

    static func waitUntil(timeout: TimeInterval, interval: TimeInterval = 0.25, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        return condition()
    }

    private func mapAV(_ s: AVAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapAudio(_ p: AVAudioSession.RecordPermission) -> PermState {
        switch p {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapPH(_ s: PHAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .limited: return .limited
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapCN(_ s: CNAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .limited: return .limited
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapEK(_ s: EKAuthorizationStatus) -> PermState {
        if #available(iOS 17.0, *) {
            switch s {
            case .fullAccess: return .granted
            case .writeOnly: return .limited
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            default: return .unknown
            }
        } else {
            switch s {
            case .authorized: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            default: return .unknown
            }
        }
    }

    private func mapCL(_ s: CLAuthorizationStatus) -> PermState {
        switch s {
        case .authorizedAlways: return .granted
        case .authorizedWhenInUse: return .limited
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapCB(_ s: CBManagerAuthorization) -> PermState {
        switch s {
        case .allowedAlways: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapCM(_ s: CMAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapSpeech(_ s: SFSpeechRecognizerAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapATT(_ s: ATTrackingManager.AuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }

    private func mapMP(_ s: MPMediaLibraryAuthorizationStatus) -> PermState {
        switch s {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .unknown
        }
    }
}

final class LocationAuthHelper: NSObject, CLLocationManagerDelegate {
    let manager = CLLocationManager()
    override init() {
        super.init()
        manager.delegate = self
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {}
}

final class BluetoothAuthHelper: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {}
}
