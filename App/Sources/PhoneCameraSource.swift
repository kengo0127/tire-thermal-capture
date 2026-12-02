import AVFoundation
import CoreImage

/// iPhone 内蔵カメラ（テスト用）。FLIR なしで検知と保存の流れを確認するために使う。
/// 熱画像は保存されない。
final class PhoneCameraSource: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate {
    var onFrame: ((SourceFrame) -> Void)?
    var onStatus: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "phone.camera")
    private let ciContext = CIContext()
    private var configured = false

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            guard granted else { self.onStatus?("カメラへのアクセスが許可されていません"); return }
            self.queue.async {
                if !self.configured { self.configure() }
                self.session.startRunning()
                self.onStatus?("iPhoneカメラ 起動中（熱画像なし）")
            }
        }
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            onStatus?("カメラを開けません")
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        if let conn = output.connection(with: .video), conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90 // 縦向き
        }
        session.commitConfiguration()
        configured = true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        onFrame?(SourceFrame(visual: cg, thermalPreview: nil, thermal: nil))
    }
}
