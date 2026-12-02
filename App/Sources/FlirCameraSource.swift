import Foundation

#if canImport(ThermalSDK)
import ThermalSDK
import UIKit

// FLIR Thermal SDK for Mobile (iOS, Atlas 2.24) 用。
// 流れ: FLIRDiscovery で FLIR ONE を発見 → FLIRCamera で pair / authenticate / connect
//       → FLIRStream 開始 → FLIRThermalStreamer.update() → withThermalImage で熱画像と可視光画像を取得
//
// 安定動作のための方針:
// - 接続処理（connQueue）とフレーム処理（renderQueue）を分ける（公式サンプルと同じ構成）
//   → フレーム処理が SDK 内で止まっても、再接続処理は動ける
// - フレーム処理中に届いた onImageReceived は捨てる（溜めない）
// - withThermalImage の中は軽い処理だけ。判定はブロック外、保存時のみ同じフレームを再参照
// - 映像が一定時間止まったら（ウォッチドッグ）切断して自動で再接続

/// 中心スポットと測定枠（ROI）を熱画像に登録する（未登録なら追加）。
/// FLIR の測定機能を使うので、値は SDK 側で補正され、放射 JPEG にも測定が記録される。
private func ensureMeasurements(_ image: FLIRThermalImage) -> (FLIRMeasurementSpot?, FLIRMeasurementRectangle?) {
    guard let m = image.measurements else { return (nil, nil) }
    let w = CGFloat(image.getWidth()), h = CGFloat(image.getHeight())
    guard w > 0, h > 0 else { return (nil, nil) }

    var spot = m.getAllSpots().first
    if spot == nil {
        spot = try? m.addSpot(CGPoint(x: (w / 2).rounded(), y: (h / 2).rounded()))
    }
    var rect = m.getAllRectangles().first
    if rect == nil {
        rect = try? m.addRectangle(MeasurementROI.pixelRect(width: w, height: h))
        rect?.isAverageEnabled = true
        rect?.isHotSpotEnabled = true
        rect?.isColdSpotEnabled = true
    }
    return (spot, rect)
}

/// streamer の「現在のフレーム」への参照。次の update() までは同じフレームを指す。
private struct FlirSnapshot: ThermalSnapshot {
    let streamer: FLIRThermalStreamer

    var stats: ThermalStats? {
        var result: ThermalStats?
        streamer.withThermalImage { image in
            guard let s = image.getStatistics() else { return }
            var r = ThermalStats(min: s.getMin().asCelsius().value,
                                 max: s.getMax().asCelsius().value,
                                 average: s.getAverage().asCelsius().value)
            let w = CGFloat(image.getWidth()), h = CGFloat(image.getHeight())
            r.imageSize = CGSize(width: w, height: h)

            // 中心スポット・測定枠
            let (spot, rect) = ensureMeasurements(image)
            if let spot { r.spot = spot.getValue().asCelsius().value }
            if let rect {
                r.roiMax = rect.max.asCelsius().value
                r.roiAvg = rect.average.asCelsius().value
                r.roiMin = rect.min.asCelsius().value
                r.roiHotSpotPx = rect.hotSpot
            }
            // カラーバーの温度範囲
            if let scale = image.getScale() {
                r.scaleMin = scale.getRangeMin().asCelsius().value
                r.scaleMax = scale.getRangeMax().asCelsius().value
            }
            result = r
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
    private let connQueue = DispatchQueue(label: "flir.conn")     // 検索・接続・切断（直列）
    private let renderQueue = DispatchQueue(label: "flir.render") // フレーム処理（直列）

    // connQueue 上でのみ触る
    private var camera: FLIRCamera?
    private var stream: FLIRStream?
    private var connecting = false
    private var active = false
    private var watchdog: DispatchSourceTimer?

    // スレッド間で共有
    private let streamerL = Locked<FLIRThermalStreamer?>(nil)
    private let frameBusy = Locked(false)
    private let lastFrameAt = Locked(Date.distantPast)
    private var warnedNoPhoto = false

    override init() {
        super.init()
        discovery.delegate = self
    }

    func start() {
        connQueue.async {
            self.active = true
            self.startDiscovery()
            self.startWatchdog()
        }
    }

    func stop() {
        connQueue.async {
            self.active = false
            self.watchdog?.cancel()
            self.watchdog = nil
            self.discovery.stop()
            self.teardown()
        }
    }

    /// 手動の再接続
    func reconnect() {
        connQueue.async {
            self.onStatus?("手動で再接続します")
            self.teardown()
            self.restartDiscovery()
        }
    }

    // MARK: - connQueue 上の処理

    private func startDiscovery() {
        guard active else { return }
        onStatus?("FLIR ONE を探しています…")
        discovery.start(.lightning) // FLIR ONE Pro（有線）
    }

    private func restartDiscovery() {
        discovery.stop()
        startDiscovery()
    }

    private func teardown() {
        streamerL.set(nil)
        stream?.delegate = nil
        stream?.stop()
        camera?.disconnect()
        stream = nil
        camera = nil
        connecting = false
    }

    private func scheduleReconnect(after seconds: Double = 2) {
        connQueue.asyncAfter(deadline: .now() + seconds) {
            guard self.active, self.camera == nil, !self.connecting else { return }
            self.restartDiscovery()
        }
    }

    /// 接続中なのに映像が 3 秒以上来なければ、切断して再接続
    private func startWatchdog() {
        watchdog?.cancel()
        let t = DispatchSource.makeTimerSource(queue: connQueue)
        t.schedule(deadline: .now() + 2, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self, self.active, self.camera != nil, !self.connecting else { return }
            let gap = Date().timeIntervalSince(self.lastFrameAt.get())
            if gap > 3 {
                self.onStatus?(String(format: "映像が %.0f 秒止まったため再接続します", gap))
                self.teardown()
                self.scheduleReconnect(after: 1)
            }
        }
        t.resume()
        watchdog = t
    }

    private func connect(_ identity: FLIRIdentity, name: String) {
        guard active, !connecting, camera == nil else { return } // 二重接続を防ぐ
        connecting = true
        discovery.stop()
        onStatus?("\(name) に接続中…")

        let cam = FLIRCamera()
        cam.delegate = self
        camera = cam
        do {
            try cam.pair(identity, code: "")
            _ = cam.authenticate(identity, trustedConnectionName: "TireThermal")
            try cam.connect()
            onStatus?("接続OK、ストリーム開始中…")
            guard let s = cam.getStreams().first(where: { $0.isThermal }) ?? cam.getStreams().first else {
                throw NSError(domain: "TireThermal", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "ストリームが見つかりません"])
            }
            let st = FLIRThermalStreamer(stream: s)
            st.autoScale = false // カラーバーは ThermalColorScale の固定範囲（毎フレーム設定）
            st.renderScale = true
            s.delegate = self
            stream = s
            streamerL.set(st)
            lastFrameAt.set(Date()) // ウォッチドッグの起点
            try s.start()
            connecting = false
            onStatus?("\(name) 接続済み")
        } catch {
            onStatus?("FLIR 接続失敗: \(error.localizedDescription)（再接続します）")
            teardown()
            scheduleReconnect()
        }
    }

    // MARK: - FLIRDiscoveryEventDelegate

    func cameraDiscovered(_ discoveredCamera: FLIRDiscoveredCamera) {
        let identity = discoveredCamera.identity
        switch identity.cameraType() {
        case .flirOne, .flirEdge, .flirEdgePro:
            onStatus?("発見: \(discoveredCamera.displayName)")
            connQueue.async { self.connect(identity, name: discoveredCamera.displayName) }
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

    // MARK: - FLIRDataReceivedDelegate

    func onDisconnected(_ camera: FLIRCamera, withError error: Error?) {
        onStatus?("FLIR ONE 切断\(error.map { ": \($0.localizedDescription)" } ?? "")")
        connQueue.async {
            guard self.camera === camera else { return } // 古い接続の通知は無視
            self.teardown()
            self.scheduleReconnect()
        }
    }

    // MARK: - FLIRStreamDelegate

    func onError(_ error: Error) {
        onStatus?("FLIR ストリームエラー: \(error.localizedDescription)")
    }

    func onImageReceived() {
        lastFrameAt.set(Date())
        // 前のフレームを処理中なら捨てる（溜めない）
        if frameBusy.get() { return }
        guard let st = streamerL.get() else { return }
        frameBusy.set(true)
        renderQueue.async {
            defer { self.frameBusy.set(false) }
            do { try st.update() } catch { return }

            // ブロック内は可視光画像の取り出しとパレット設定だけ（軽く）
            var photo: CGImage?
            var spotTemp: Double?
            st.withThermalImage { image in
                image.setTemperatureUnit(.CELSIUS)
                // 色付け: アイアン（既定のグレーだと白黒写真のように見えるため）
                if let iron = image.paletteManager?.iron, image.palette?.name != iron.name {
                    image.palette = iron
                }
                // カラーバーの範囲を固定（このあとの getImage() で、この範囲で色付けされる）
                image.getScale()?.setRangeWithMin(
                    FLIRThermalValue(value: ThermalColorScale.minC, andUnit: .CELSIUS),
                    andMax: FLIRThermalValue(value: ThermalColorScale.maxC, andUnit: .CELSIUS))
                // 中心スポットの温度（ライブ表示用）
                let (spot, _) = ensureMeasurements(image)
                spotTemp = spot?.getValue().asCelsius().value
                photo = image.getPhoto()?.cgImage // 熱画像とは位置合わせされていない生の可視光画像
            }
            let preview = st.getImage()?.cgImage   // パレット適用後に描画
            let scaleImage = st.getScaleImage()?.cgImage
            if photo == nil && !self.warnedNoPhoto {
                self.warnedNoPhoto = true
                self.onStatus?("可視光画像が取得できないため、熱画像で判定しています")
            }
            guard let visual = photo ?? preview else { return }
            guard self.streamerL.get() === st else { return } // 処理中に切断されていたら捨てる

            // 判定・保存（保存時は FlirSnapshot が同じフレームを再度参照する）
            self.onFrame?(SourceFrame(visual: visual, thermalPreview: preview,
                                      thermal: FlirSnapshot(streamer: st), scaleImage: scaleImage,
                                      spotTemp: spotTemp))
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
    func reconnect() { start() }
}

#endif
