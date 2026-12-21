import Foundation
import Combine
import ReplayKit
import UIKit
import CoreImage

/// 实时屏幕共享（App 内画面）：ReplayKit startCapture 抓 CMSampleBuffer 视频帧，节流约 2 帧/秒 → JPEG → POST /api/screen/frame
/// 零权限、零系统弹窗；只抓本 App 的屏幕内容。系统级全屏（切到别的 App）需要 Broadcast Upload Extension + 用户点一次开始广播。
final class LiveScreenStreamer: NSObject, ObservableObject {
    @Published var isStreaming = false
    @Published var status = "未共享"
    @Published var framesSent = 0

    private let ciContext = CIContext()
    private let sendQueue = DispatchQueue(label: "ioschat.livescreen.send")
    private var lastSendTime = Date.distantPast
    private var sending = false

    func start() {
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            status = "ReplayKit 不可用"
            return
        }
        recorder.isMicrophoneEnabled = false
        recorder.startCapture(handler: { [weak self] sampleBuffer, bufferType, _ in
            guard let self, bufferType == .video else { return }
            self.handle(videoSampleBuffer: sampleBuffer)
        }, completionHandler: { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.status = "启动失败：\(error.localizedDescription)"
                    self.isStreaming = false
                } else {
                    self.isStreaming = true
                    self.status = "实时屏幕共享中（App 内画面，约 2 帧/秒）"
                }
            }
        })
    }

    func stop() {
        RPScreenRecorder.shared().stopCapture { [weak self] _ in
            DispatchQueue.main.async {
                self?.isStreaming = false
                self?.status = "已停止"
            }
        }
    }

    private func handle(videoSampleBuffer sampleBuffer: CMSampleBuffer) {
        let now = Date()
        guard now.timeIntervalSince(lastSendTime) >= 0.5 else { return }
        guard !sending else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let token = UserDefaults.standard.string(forKey: "auth_token"), !token.isEmpty else { return }
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let image = UIImage(cgImage: cg, scale: 1, orientation: .up)
        guard let jpeg = image.jpegData(compressionQuality: 0.6) else { return }
        lastSendTime = now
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
