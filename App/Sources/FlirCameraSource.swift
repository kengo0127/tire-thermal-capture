import Foundation

#if canImport(ThermalSDK)
import ThermalSDK
import UIKit

// FLIR Thermal SDK for Mobile (iOS, Atlas 2.24) 用。
// 流れ: FLIRDiscovery で FLIR ONE を発見 → FLIRCamera で pair / authenticate / connect
//       → FLIRStream 開始 → FLIRThermalStreamer.update() → withThermalImage で熱画像と可視光画像を取得
//
// 安定動作のための方針:
// - フレーム処理中に届いた onImageReceived は捨てる（キューに溜めない）
// - withThermalImage の中では軽い処理だけ。判定(Vision)はブロック外で行い、
//   保存が必要なときだけ同じフレーム（次の update() 前）に再度 withThermalImage で保存する
// - 接続できたら検索を止める。切断・失敗時は自動で検索をやり直す

/// streamer の「現在のフレーム」への参照。次の update() までは同じフレームを指す。
private struct FlirSnapshot: ThermalSnapshot {
    let streamer: FLIRThermalStreamer

    var stats: ThermalStats? {
        var result: ThermalStats?
        streamer.withThermalImage { image in
            guard let s = image.getStatistics() else { return }
            result = ThermalStats(min: s.getMin().asCelsius().value,
                                  max: s.getMax().asCelsius().value,
                                  average: s.getAverage().asCelsius().value)
        }
        return result
    }

    /// 放射 JPEG（温度データ入り）で保存
    func saveRadiometric(to url: URL) throws {
        var saveError: Error?
        streamer.withThermalImage { image in
            do { try image.save(as: url.path) } catch { saveError = error }
        }
        if let saveError { throw saveError }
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
    private let queue = DispatchQueue(label: "flir.camera")      // 接続・フレーム処理（直列）
    private let frameBusy = Locked(false)
    private var connecting = false
    private var active = false
    private var warnedNoPhoto = false

    override init() {
        super.init()
        discovery.delegate = self
    }

    func start() {
        queue.async {
            self.active = true
            self.startDiscovery()
        }
    }

    func stop() {
        queue.async {
            self.active = false
            self.discovery.stop()
            self.teardown()
        }
    }

    private func startDiscovery() {
        guard active else { return }
        onStatus?("FLIR ONE を探しています…（本体の電源を確認）")
        discovery.start(.lightning) // FLIR ONE Pro（有線）
    }

    private func teardown() {
        stream?.stop()
        camera?.disconnect()
        stream = nil
        streamer = nil
        camera = nil
        connecting = false
    }

    /// 切断・失敗後に少し待って検索からやり直す
    private func scheduleReconnect(after seconds: Double = 2) {
        queue.asyncAfter(deadline: .now() + seconds) {
            guard self.active, self.camera == nil else { return }
            self.startDiscovery()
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
        guard active, !connecting, camera == nil else { return } // 二重接続を防ぐ
        connecting = true
        discovery.stop()
        onStatus?("\(name) に接続中…")

        let cam = FLIRCamera()
        cam.delegate = self
        do {
            try cam.pair(identity, code: "")
            _ = cam.authenticate(identity, trustedConnectionName: "TireThermal")
            try cam.connect()
            guard let s = cam.getStreams().first(where: { $0.isThermal }) ?? cam.getStreams().first else {
                throw NSError(domain: "TireThermal", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "ストリームが見つかりません"])
            }
            let st = FLIRThermalStreamer(stream: s)
            st.autoScale = true
            st.renderScale = true
            s.delegate = self
            camera = cam
            stream = s
            streamer = st
            try s.start()
            connecting = false
            onStatus?("\(name) 接続済み")
        } catch {
            cam.disconnect()
            teardown()
            onStatus?("FLIR 接続失敗: \(error.localizedDescription)（再接続します）")
            scheduleReconnect()
        }
    }

    // MARK: - FLIRDataReceivedDelegate

    func onDisconnected(_ camera: FLIRCamera, withError error: Error?) {
        queue.async {
            self.teardown()
            self.onStatus?("FLIR ONE 切断\(error.map { ": \($0.localizedDescription)" } ?? "")（再接続します）")
            self.scheduleReconnect()
        }
    }

    // MARK: - FLIRStreamDelegate

    func onError(_ error: Error) {
        onStatus?("FLIR ストリームエラー: \(error.localizedDescription)")
    }

    func onImageReceived() {
        // 前のフレームを処理中なら捨てる（溜めない）
        if frameBusy.get() { return }
        frameBusy.set(true)
        queue.async {
            defer { self.frameBusy.set(false) }
            guard let st = self.streamer else { return }
            do { try st.update() } catch { return }

            let preview = st.getImage()?.cgImage
            // ブロック内は可視光画像の取り出しだけ（軽く）
            var photo: CGImage?
            st.withThermalImage { image in
                image.setTemperatureUnit(.CELSIUS)
                photo = image.getPhoto()?.cgImage // 熱画像とは位置合わせされていない生の可視光画像
            }
            if photo == nil && !self.warnedNoPhoto {
                self.warnedNoPhoto = true
                self.onStatus?("可視光画像が取得できないため、熱画像で判定しています")
            }
            guard let visual = photo ?? preview else { return }

            // 判定・保存（保存時は FlirSnapshot が同じフレームを再度参照する）
            self.onFrame?(SourceFrame(visual: visual, thermalPreview: preview,
                                      thermal: FlirSnapshot(streamer: st)))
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
