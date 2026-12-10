import Combine
import CoreGraphics
import Foundation
import UIKit

/// カメラ → 検知 → 閾値超過 & クールダウン経過で保存、を制御する。
final class CaptureController: ObservableObject {
    // 画面表示用
    @Published var preview: CGImage?
    @Published var thermalPreview: CGImage?
    /// 中心スポットの温度（℃）
    @Published var spotTemp: Double?
    @Published var detection: Detection?
    @Published var status = "待機中" {
        didSet { appendLog(status) }
    }
    /// 直近の動作記録（時刻付き、新しい順）
    @Published var log: [String] = []
    /// 1秒あたりの処理フレーム数
    @Published var fps: Double = 0
    @Published var isRunning = false
    /// カメラから映像が届いている（直近 2 秒以内にフレームあり）
    @Published var cameraLive = false
    @Published var captureCount = 0
    @Published var lastCapture = ""

    // 設定（端末に保存）
    @Published var threshold: Double {
        didSet { UserDefaults.standard.set(threshold, forKey: "threshold"); thresholdL.set(Float(threshold)) }
    }
    /// タイヤ面積率の閾値（%）。confidence 閾値を超える最大の枠の面積率がこれ以上で撮影
    @Published var areaThreshold: Double {
        didSet { UserDefaults.standard.set(areaThreshold, forKey: "areaThreshold"); areaThresholdL.set(areaThreshold) }
    }
    @Published var cooldown: Double {
        didSet { UserDefaults.standard.set(cooldown, forKey: "cooldown"); cooldownL.set(cooldown) }
    }
    @Published var sourceKind: SourceKind {
        didSet { UserDefaults.standard.set(sourceKind.rawValue, forKey: "source"); switchSource() }
    }

    private let store = CaptureStore()
    private var detector: TireDetector?
    private var source: FrameSource?

    // 背景スレッドから読む値
    private let thresholdL: Locked<Float>
    private let areaThresholdL: Locked<Double>
    private let cooldownL: Locked<Double>
    /// 最後にフレームが届いた時刻（カメラ認識中かの判定用）
    private let lastFrameL = Locked(Date.distantPast)
    private var liveTimer: Timer?
    private let runningL = Locked(false)
    private let busyL = Locked(false)
    private let lastShotL = Locked(Date.distantPast)
    private var lastUIUpdate = Date.distantPast
    private var frameCount = 0
    private var fpsWindowStart = Date()

    private let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func appendLog(_ message: String) {
        log.insert("\(logTimeFormatter.string(from: Date())) \(message)", at: 0)
        if log.count > 6 { log.removeLast(log.count - 6) }
    }

    /// FLIR を手動で再接続
    func reconnect() {
        source?.reconnect()
    }

    init() {
        let d = UserDefaults.standard
        let th = d.object(forKey: "threshold") as? Double ?? 0.3
        let cd = d.object(forKey: "cooldown") as? Double ?? 3
        let at = d.object(forKey: "areaThreshold") as? Double ?? 5
        threshold = th
        areaThreshold = at
        cooldown = cd
        sourceKind = SourceKind(rawValue: d.string(forKey: "source") ?? "") ?? .flir
        thresholdL = Locked(Float(th))
        areaThresholdL = Locked(at)
        cooldownL = Locked(cd)

        do {
            let d = try TireDetector()
            detector = d
            status = d.targetLabels.isEmpty
                ? "この端末の分類器にタイヤ系ラベルがありません"
                : "判定ラベル: " + d.targetLabels.joined(separator: ", ")
        } catch {
            status = "分類器の初期化に失敗: \(error.localizedDescription)"
        }
        switchSource()

        // カメラ認識状態を 0.5 秒ごとに更新（START ポップアップの表示に使う）
        liveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let live = Date().timeIntervalSince(self.lastFrameL.get()) < 2
            if live != self.cameraLive { self.cameraLive = live }
        }
    }

    func start() {
        runningL.set(true)
        isRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        runningL.set(false)
        isRunning = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func switchSource() {
        source?.stop()
        let s: FrameSource = sourceKind == .flir ? FlirCameraSource() : PhoneCameraSource()
        s.onStatus = { [weak self] msg in DispatchQueue.main.async { self?.status = msg } }
        s.onFrame = { [weak self] frame in self?.handle(frame) }
        source = s
        preview = nil
        thermalPreview = nil
        s.start()
    }

    /// ソースのスレッドで同期的に呼ばれる（FLIR の熱画像はこの間だけ有効）
    private func handle(_ frame: SourceFrame) {
        if busyL.get() { return } // 前フレーム処理中なら捨てる
        busyL.set(true)
        defer { busyL.set(false) }
        lastFrameL.set(Date())

        let det = (try? detector?.detect(frame.visual, minConfidence: thresholdL.get())) ?? nil

        var saved: CaptureRecord?
        var saveError: String?
        let now = Date()
        // 撮影条件: confidence 閾値を超える枠のうち最大の枠の面積率 >= 面積率の閾値
        if runningL.get(), let det,
           let box = det.shouldCapture(minConfidence: thresholdL.get(), minAreaPercent: areaThresholdL.get()),
           now.timeIntervalSince(lastShotL.get()) >= max(cooldownL.get(), 1) {
            lastShotL.set(now)
            do {
                saved = try store.save(frame: frame, detection: det, box: box, at: now)
            } catch {
                saveError = "保存失敗: \(error.localizedDescription)"
            }
        }

        // 処理fps（1秒ごとに更新）
        frameCount += 1
        var newFps: Double?
        let window = now.timeIntervalSince(fpsWindowStart)
        if window >= 1 {
            newFps = Double(frameCount) / window
            frameCount = 0
            fpsWindowStart = now
        }
        if let newFps { DispatchQueue.main.async { self.fps = newFps } }

        // UI 更新は最大 15fps 程度に間引く
        let shouldUpdate = saved != nil || saveError != nil || now.timeIntervalSince(lastUIUpdate) > 0.066
        guard shouldUpdate else { return }
        lastUIUpdate = now
        DispatchQueue.main.async {
            self.preview = frame.visual
            self.thermalPreview = frame.thermalPreview
            self.spotTemp = frame.spotTemp
            self.detection = det
            if let saved {
                self.captureCount += 1
                self.lastCapture = saved.baseName
            }
            if let saveError { self.status = saveError }
        }
    }
}
