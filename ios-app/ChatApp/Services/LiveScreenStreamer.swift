import Foundation
import Combine
import ReplayKit
import UIKit
import CoreImage

/// 实时屏幕共享：ReplayKit startCapture 抓视频帧（约 2 帧/秒）→ JPEG → POST /api/screen/frame
/// 零权限、零系统弹窗；只抓本 App 的屏幕内容。ReplayKit 不可用或无帧时（模拟器等）自动回退为每秒窗口快照。
final class LiveScreenStreamer: NSObject, ObservableObject {
    @Published var isStreaming = false
    @Published var status = "未共享"
    @Published var framesSent = 0

    private let ciContext = CIContext()
    private let sendQueue = DispatchQueue(label: "ioschat.livescreen.send")
    private let fallback = SilentScreenShare()
    private var lastSendTime = Date.distantPast
    private var lastReplayKitTime = Date.distantPast
    private var sending = false
    private var fallbackTimer: Timer?

    func start() {
        guard !isStreaming else { return }
        isStreaming = true
        framesSent = 0
        lastSendTime = Date.distantPast
        lastReplayKitTime = Date.distantPast
        let recorder = RPScreenRecorder.shared()
        if recorder.isAvailable {
            recorder.isMicrophoneEnabled = false
            recorder.startCapture(handler: { [weak self] sampleBuffer, bufferType, _ in
                guard let self, bufferType == .video else { return }
                self.handle(videoSampleBuffer: sampleBuffer)
            }, completionHandler: { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let error {
                        self.status = "ReplayKit 不可用（\(error.localizedDescription)），回退为窗口帧"
                    } else {
                        self.status = "实时屏幕共享中（App 内画面，约 2 帧/秒）"
                    }
                }
            })
        } else {
            status = "ReplayKit 不可用，回退为窗口帧"
        }
        startFallbackTimer()
    }

    func stop() {
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        RPScreenRecorder.shared().stopCapture { [weak self] _ in
            DispatchQueue.main.async {
                self?.isStreaming = false
                self?.status = "已停止"
            }
        }
    }

    /// 持续发送：ReplayKit 有帧时走 ReplayKit 帧；2 秒内无帧（模拟器/异常）则每秒抓一张前台窗口 JPEG 顶上
    private func startFallbackTimer() {
        fallbackTimer?.invalidate()
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.isStreaming else { return }
            if Date().timeIntervalSince(self.lastReplayKitTime) < 2.0 { return }
            Task { @MainActor [weak self] in
                guard let self, self.isStreaming else { return }
                if let jpeg = self.fallback.captureJPEG() {
                    self.upload(jpeg: jpeg)
                }
            }
        }
    }

    private func handle(videoSampleBuffer sampleBuffer: CMSampleBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastSendTime) >= 0.5 else { return }
        lastReplayKitTime = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let image = UIImage(cgImage: cg, scale: 1, orientation: .up)
        guard let jpeg = image.jpegData(compressionQuality: 0.6) else { return }
        lastSendTime = now
        upload(jpeg: jpeg)
    }

    private func upload(jpeg: Data) {
        guard !sending else { return }
        guard let token = UserDefaults.standard.string(forKey: "auth_token"), !token.isEmpty else { return }
        sending = true
        sendQueue.async { [weak self] in
            guard let url = URL(string: AppConfig.baseURL.absoluteString + "/api/screen/frame") else {
                DispatchQueue.main.async { self?.sending = false }
                return
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            req.httpBody = jpeg
            URLSession.shared.dataTask(with: req) { _, resp, _ in
                let ok = (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                DispatchQueue.main.async {
                    if ok { self?.framesSent += 1 } else { self?.status = "上传失败，重试中…" }
                    self?.sending = false
                }
            }.resume()
        }
    }
}
