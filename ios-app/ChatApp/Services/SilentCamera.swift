import Foundation
import AVFoundation
import UIKit
import CoreImage

/// 静默拍照：有相机权限后，无预览层、无快门声，AVCaptureVideoDataOutput 抓一帧 JPEG
final class SilentCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "ioschat.silentcamera.session")
    private let frameQueue = DispatchQueue(label: "ioschat.silentcamera.frames")
    private let ciContext = CIContext()
    private let stateLock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var finished = true

    func capture() async -> Data? {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            stateLock.lock()
            continuation = cont
            finished = false
            stateLock.unlock()
            sessionQueue.async { self.configureAndStart() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.finish(nil)
            }
        }
    }

    private func configureAndStart() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            finish(nil)
            return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: frameQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            finish(nil)
            return
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        stateLock.lock()
        let done = finished
        stateLock.unlock()
        if done { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        let image = UIImage(cgImage: cg, scale: 1, orientation: .right)
        let data = image.jpegData(compressionQuality: 0.85)
        finish(data)
    }

    private func finish(_ data: Data?) {
        stateLock.lock()
        if finished {
            stateLock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        stateLock.unlock()
        if session.isRunning {
            session.stopRunning()
        }
        cont?.resume(returning: data)
    }
}
