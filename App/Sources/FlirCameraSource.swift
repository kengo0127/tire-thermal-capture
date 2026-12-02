import Foundation

#if canImport(ThermalSDK)
import ThermalSDK
import UIKit

// NOTE: FLIR Thermal SDK for Mobile (iOS) の API 名は SDK 付属のヘッダ／サンプルと照合して調整すること。
// 流れ: FLIRDiscovery で FLIR ONE を発見 → FLIRCamera で接続 → FLIRStream 開始
//       → FLIRThermalStreamer でフレーム更新 → withThermalImage で熱画像・可視光画像を取得

private struct FlirSnapshot: ThermalSnapshot {
    let image: FLIRThermalImage

    var stats: ThermalStats? {
        guard let s = image.getStatistics() else { return nil }
        return ThermalStats(min: s.getMin().value, max: s.getMax().value, average: s.getAverage().value)
    }

    func saveRadiometric(to url: URL) throws {
        try image.save(as: url.path)
    }
}

final class FlirCameraSource: NSObject, FrameSource,
    FLIRDiscoveryEventDelegate, FLIRDataReceivedDelegate, FLIRStreamDelegate {

    var onFrame: ((SourceFrame) -> Void)?
    var onStatus: ((String) -> Void)?

    private let discovery = FLIRDiscovery()
    private var camera: FLIRCamera?
    private var stream: FLIRStream?
    private var streamer: FLIRThermalStreamer?
    private let queue = DispatchQueue(label: "flir.camera")

    override init() {
        super.init()
        discovery.delegate = self
    }

    func start() {
        onStatus?("FLIR ONE を探しています…（本体の電源を確認）")
        discovery.start(.lightning)
    }

    func stop() {
        discovery.stop()
        queue.async {
            self.stream?.stop()
            self.camera?.disconnect()
            self.stream = nil
            self.streamer = nil
            self.camera = nil
        }
    }

    // MARK: - FLIRDiscoveryEventDelegate

    func cameraDiscovered(_ discoveredCamera: FLIRDiscoveredCamera) {
        queue.async { self.connect(discoveredCamera.identity) }
    }

    func discoveryError(_ error: String, netServiceError nsnetserviceserror: Int32,
                        on iface: FLIRCommunicationInterface) {
        onStatus?("FLIR 検索エラー: \(error)")
    }

    func cameraLost(_ cameraIdentity: FLIRIdentity) {
        onStatus?("FLIR ONE が切断されました")
    }

    // MARK: - 接続

    private func connect(_ identity: FLIRIdentity) {
        guard camera == nil else { return }
        let cam = FLIRCamera()
        cam.delegate = self
        do {
            try cam.connect(identity)
            guard let s = cam.getStreams().first else {
                onStatus?("FLIR のストリームが見つかりません")
                return
            }
            s.delegate = self
            let st = FLIRThermalStreamer(stream: s)
            st.autoScale = true
            st.renderScale = true
            try s.start()
            camera = cam
            stream = s
            streamer = st
            onStatus?("FLIR ONE 接続済み")
        } catch {
            onStatus?("FLIR 接続失敗: \(error.localizedDescription)")
        }
    }

    // MARK: - FLIRDataReceivedDelegate

    func onDisconnected(_ camera: FLIRCamera, withError error: Error?) {
        queue.async {
            self.camera = nil
            self.stream = nil
            self.streamer = nil
        }
        onStatus?("FLIR ONE 切断: \(error?.localizedDescription ?? "")")
    }

    // MARK: - FLIRStreamDelegate

    func onError(_ error: Error) {
        onStatus?("FLIR ストリームエラー: \(error.localizedDescription)")
    }

    func onImageReceived() {
        queue.async {
            guard let st = self.streamer else { return }
            do { try st.update() } catch { return }
            let preview = st.getImage()?.cgImage
            st.withThermalImage { image in
                image.setTemperatureUnit(.CELSIUS)
                guard let photo = image.getPhoto()?.cgImage else { return }
                self.onFrame?(SourceFrame(visual: photo, thermalPreview: preview,
                                          thermal: FlirSnapshot(image: image)))
            }
        }
    }
}

#else

/// FLIR SDK が組み込まれていないビルド用のスタブ（iPhoneカメラでのテストは可能）
final class FlirCameraSource: FrameSource {
    var onFrame: ((SourceFrame) -> Void)?
    var onStatus: ((String) -> Void)?
    func start() { onStatus?("このビルドには FLIR SDK が含まれていません（iPhoneカメラでテストしてください）") }
    func stop() {}
}

#endif
