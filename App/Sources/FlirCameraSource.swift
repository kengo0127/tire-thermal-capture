import Foundation

#if canImport(ThermalSDK)
import ThermalSDK
import UIKit

// FLIR Thermal SDK for Mobile (iOS, Atlas 2.24) 用。
// 流れ: FLIRDiscovery で FLIR ONE を発見 → FLIRCamera で pair / authenticate / connect
//       → FLIRStream 開始 → FLIRThermalStreamer.update() → withThermalImage で熱画像と可視光画像を取得

private struct FlirSnapshot: ThermalSnapshot {
    let image: FLIRThermalImage

    var stats: ThermalStats? {
        guard let s = image.getImageStatistics() else { return nil }
        return ThermalStats(min: s.getMin().asCelsius().value,
                            max: s.getMax().asCelsius().value,
                            average: s.getAverage().asCelsius().value)
    }

    /// 放射 JPEG（温度データ入り）で保存
    func saveRadiometric(to url: URL) throws {
        try image.saveAs(url.path)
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
    private var warnedNoPhoto = false

    override init() {
        super.init()
        discovery.delegate = self
    }

    func start() {
        onStatus?("FLIR ONE を探しています…（本体の電源を確認）")
        discovery.start(.lightning) // FLIR ONE Pro（有線）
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
        let identity = discoveredCamera.identity
        switch identity.cameraType() {
        case .flirOne, .flirEdge, .flirEdgePro:
            queue.async { self.connect(identity, name: discoveredCamera.displayName) }
        default:
            break
        }
    }

    func discoveryError(_ error: String, netServiceError nsnetserviceserror: Int32,
                        on iface: FLIRCommunicationInterface) {
        onStatus?("FLIR 検索エラー: \(error)")
    }

    func discoveryFinished(_ iface: FLIRCommunicationInterface) {}

    func cameraLost(_ cameraIdentity: FLIRIdentity) {
        onStatus?("FLIR ONE が見つからなくなりました")
    }

    // MARK: - 接続

    private func connect(_ identity: FLIRIdentity, name: String) {
        if camera?.isConnected() == true { return }
        let cam = camera ?? FLIRCamera()
        cam.delegate = self
        camera = cam
        onStatus?("\(name) に接続中…")
        do {
            try cam.pair(identity, code: "")
            _ = cam.authenticate(identity, trustedConnectionName: "TireThermal")
            try cam.connect()
            guard let s = cam.getStreams().first(where: { $0.isThermal }) ?? cam.getStreams().first else {
                onStatus?("FLIR のストリームが見つかりません")
                return
            }
            let st = FLIRThermalStreamer(stream: s)
            st.autoScale = true
            st.renderScale = true
            s.delegate = self
            stream = s
            streamer = st
            try s.start()
            onStatus?("\(name) 接続済み")
        } catch {
            onStatus?("FLIR 接続失敗: \(error.localizedDescription)")
        }
    }

    // MARK: - FLIRDataReceivedDelegate

    func onDisconnected(_ camera: FLIRCamera, withError error: Error?) {
        queue.async {
            self.stream = nil
            self.streamer = nil
        }
        onStatus?("FLIR ONE 切断\(error.map { ": \($0.localizedDescription)" } ?? "")")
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
                // getPhoto: 可視光カメラの生画像（熱画像とは位置合わせされていない）
                let photo = image.getPhoto()?.cgImage
                if photo == nil && !self.warnedNoPhoto {
                    self.warnedNoPhoto = true
                    self.onStatus?("可視光画像が取得できないため、熱画像で判定しています")
                }
                guard let visual = photo ?? preview else { return }
                self.onFrame?(SourceFrame(visual: visual, thermalPreview: preview,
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
