import CoreGraphics
import Foundation

/// 検知結果（rect は 0〜1 正規化・原点左上。画像分類では nil）
struct Detection {
    let label: String
    let confidence: Float
    let rect: CGRect?
    /// 分類結果の上位（調整用に画面表示）
    var topLabels: [(String, Float)] = []
}

struct ThermalStats {
    let min: Double
    let max: Double
    let average: Double
    /// 最高温度の位置（0〜1 正規化、原点左上）
    var hotSpot: CGPoint? = nil
    /// カラーバーの下端・上端の温度（℃）
    var scaleMin: Double? = nil
    var scaleMax: Double? = nil
}

/// FLIR の 1 フレーム分の熱画像。onFrame コールバック中だけ有効。
protocol ThermalSnapshot {
    var stats: ThermalStats? { get }
    /// 放射 JPEG（後から画素ごとの温度を読み出せる FLIR 形式）で保存
    func saveRadiometric(to url: URL) throws
}

struct SourceFrame {
    /// 可視光画像（検知と RGB 保存に使う）
    let visual: CGImage
    /// 色付き熱画像（プレビューと確認用 JPG）
    let thermalPreview: CGImage?
    let thermal: ThermalSnapshot?
    /// カラーバー画像（色と温度の対応）
    var scaleImage: CGImage? = nil
}

protocol FrameSource: AnyObject {
    /// フレームごとに同期的に呼ばれる（thermal はこの呼び出し中のみ有効）
    var onFrame: ((SourceFrame) -> Void)? { get set }
    var onStatus: ((String) -> Void)? { get set }
    func start()
    func stop()
    func reconnect()
}

extension FrameSource {
    func reconnect() { stop(); start() }
}

enum SourceKind: String, CaseIterable, Identifiable {
    case flir
    case phone

    var id: String { rawValue }
    var label: String {
        switch self {
        case .flir: return "FLIR ONE"
        case .phone: return "iPhoneカメラ(テスト)"
        }
    }
}

/// スレッド間で共有する値の簡易ロック
final class Locked<T> {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
}
