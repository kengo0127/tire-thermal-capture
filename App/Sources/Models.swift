import CoreGraphics
import Foundation

/// タイヤ候補の枠（Bounding Box）。rect は 0〜1 正規化・原点左上。
struct DetectedBox {
    let rect: CGRect
    /// この枠内のタイヤらしさ
    let confidence: Float
    let label: String

    /// タイヤ面積率[%] = 枠の面積 ÷ 画像全体の面積 × 100
    var areaPercent: Double { Double(rect.width * rect.height) * 100 }
}

/// 検知結果
struct Detection {
    /// 画像全体の分類でのタイヤ判定（参考表示用）
    let label: String
    let confidence: Float
    /// タイヤ候補の枠（それぞれ枠内を分類した confidence 付き）
    var boxes: [DetectedBox] = []
    /// 顕著物体検出の元の候補枠（車体など。画面に参考表示するだけ）
    var regions: [CGRect] = []
    /// 分類結果の上位（調整用に画面表示）
    var topLabels: [(String, Float)] = []

    /// confidence が閾値以上の枠のうち、面積が最大の枠（面積率の判定に使う）
    func largestBox(minConfidence: Float) -> DetectedBox? {
        boxes.filter { $0.confidence >= minConfidence }
            .max { $0.areaPercent < $1.areaPercent }
    }

    /// 自動撮影の条件: confidence 閾値を超える最大の枠の面積率が、面積率の閾値以上
    func shouldCapture(minConfidence: Float, minAreaPercent: Double) -> DetectedBox? {
        guard let box = largestBox(minConfidence: minConfidence),
              box.areaPercent >= minAreaPercent else { return nil }
        return box
    }
}

/// 撮影条件（画面で手入力する値。入力した文字のまま CSV に書く）
struct ShootingConditions {
    var distance = ""   // カメラ〜タイヤの距離 (m)
    var height = ""     // 地面〜カメラの高さ (m)
    var angle = ""      // タイヤに対する水平の角度 (°)。0 = 真横
    var memo = ""
}

/// 1 回の記録に付ける情報
struct CaptureMeta {
    /// "auto"（自動撮影）または "manual"（手動記録）
    let trigger: String
    /// その瞬間に自動撮影の条件を満たしていたか
    let autoConditionMet: Bool
    let conditions: ShootingConditions
    let tilt: CameraTilt?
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
