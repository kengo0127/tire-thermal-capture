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

/// 温度（℃）。画面全体の値と、中心スポット・測定枠（ROI）の値。
struct ThermalStats {
    // 画面全体
    let min: Double
    let max: Double
    let average: Double
    // 中心スポット
    var spot: Double? = nil
    // 測定枠（タイヤを合わせる中央の四角）
    var roiMax: Double? = nil
    var roiAvg: Double? = nil
    var roiMin: Double? = nil
    /// 枠内の最高温度の位置（熱画像の画素座標）
    var roiHotSpotPx: CGPoint? = nil
    /// 熱画像の画素サイズ
    var imageSize: CGSize? = nil
    /// カラーバーの下端・上端の温度（℃）
    var scaleMin: Double? = nil
    var scaleMax: Double? = nil

    /// 枠内最高温度の位置（0〜1 正規化）
    var roiHotSpot: CGPoint? {
        guard let p = roiHotSpotPx, let s = imageSize, s.width > 0, s.height > 0 else { return nil }
        return CGPoint(x: p.x / s.width, y: p.y / s.height)
    }
}

/// カラーバー（色付け）の温度範囲を固定する。画像間で同じ色＝同じ温度になる。
/// 範囲外は端の色で表示されるが、放射 JPEG の温度データ自体は範囲の影響を受けない。
enum ThermalColorScale {
    static let minC = 0.0
    static let maxC = 80.0
}

/// 測定枠（ROI）の定義：画面中央、熱画像の幅の 40% の正方形
enum MeasurementROI {
    static let widthFraction: CGFloat = 0.4

    /// 熱画像の画素座標での枠
    static func pixelRect(width w: CGFloat, height h: CGFloat) -> CGRect {
        let side = (w * widthFraction).rounded()
        return CGRect(x: ((w - side) / 2).rounded(), y: ((h - side) / 2).rounded(), width: side, height: side)
    }

    /// 0〜1 正規化の枠（画像の縦横比が必要）
    static func normalizedRect(aspect wOverH: CGFloat) -> CGRect {
        let wN = widthFraction
        let hN = widthFraction * wOverH
        return CGRect(x: (1 - wN) / 2, y: (1 - hN) / 2, width: wN, height: hN)
    }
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
    /// 中心スポットの温度（℃、ライブ表示用）
    var spotTemp: Double? = nil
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
