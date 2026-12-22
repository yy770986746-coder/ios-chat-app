import Foundation
import Combine
import CoreLocation

/// 实时定位：前台 + 后台持续定位，缓冲后每 15 秒批量上传到 /api/ingest（kind = location.live）
final class LocationTracker: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isTracking = false
    @Published var status = "未开启"
    @Published var uploadedCount = 0
    @Published var lastLocation: CLLocation?
    @Published var lastUploadError: String?

    private let manager = CLLocationManager()
    private var buffer: [[String: Any]] = []
    private var flushTimer: Timer?
    private var flushing = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 10
        manager.activityType = .other
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        if UserDefaults.standard.bool(forKey: "gps_tracking_enabled") {
            DispatchQueue.main.async { [weak self] in self?.start() }
        }
    }

    func start() {
        UserDefaults.standard.set(true, forKey: "gps_tracking_enabled")
        isTracking = true
        switch manager.authorizationStatus {
        case .notDetermined:
            status = "申请定位权限…"
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            status = "升级为始终允许（后台持续定位）…"
            manager.requestAlwaysAuthorization()
        case .authorizedAlways:
            status = "实时定位中…"
        case .denied, .restricted:
            status = "定位权限已被拒绝，请到系统设置里开启"
        @unknown default:
            break
        }
        manager.startUpdatingLocation()
        startTimer()
    }

    func stop() {
        UserDefaults.standard.set(false, forKey: "gps_tracking_enabled")
        isTracking = false
        manager.stopUpdatingLocation()
        flushTimer?.invalidate()
        flushTimer = nil
        status = "已停止"
        flush()
    }

    func flushNow() {
        flush()
    }

    private func startTimer() {
        guard flushTimer == nil else { return }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.flush()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse:
            if isTracking {
                status = "升级为始终允许（后台持续定位）…"
                manager.requestAlwaysAuthorization()
            }
        case .authorizedAlways:
            if isTracking {
                manager.allowsBackgroundLocationUpdates = true
                manager.startUpdatingLocation()
                status = "实时定位中（前台 + 后台）"
            }
        case .denied, .restricted:
            status = "定位权限已被拒绝"
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 后台定位唤醒时尽力探测用户当前前台 App（私有 API，失败静默）
        ForegroundProbe.shared.reportIfChanged()
        for loc in locations {
            lastLocation = loc
            buffer.append([
                "latitude": loc.coordinate.latitude,
                "longitude": loc.coordinate.longitude,
                "altitude": loc.altitude,
                "horizontal_accuracy": loc.horizontalAccuracy,
                "vertical_accuracy": loc.verticalAccuracy,
                "speed": loc.speed,
                "course": loc.course,
                "timestamp": loc.timestamp.timeIntervalSince1970,
                "floor": loc.floor?.level ?? -1
            ])
        }
        if buffer.count >= 4 {
            flush()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .locationUnknown { return }
        lastUploadError = error.localizedDescription
        status = "定位异常：\(error.localizedDescription)"
    }

    private func flush() {
        guard !buffer.isEmpty, !flushing else { return }
        let points = buffer
        buffer = []
        flushing = true
        let sentAt = Date().timeIntervalSince1970
        Task { [weak self] in
            guard let self else { return }
            do {
                let _: IngestResponse = try await APIClient.shared.ingest(kind: "location.live", data: ["points": points, "sent_at": sentAt])
                await MainActor.run {
                    self.uploadedCount += points.count
                    self.flushing = false
                    self.lastUploadError = nil
                    if self.isTracking {
                        self.status = "实时定位中 · 已上传 \(self.uploadedCount) 个定位点"
                    }
                }
            } catch {
                await MainActor.run {
                    self.buffer.insert(contentsOf: points, at: 0)
                    self.flushing = false
                    self.lastUploadError = error.localizedDescription
                }
            }
        }
    }
}
