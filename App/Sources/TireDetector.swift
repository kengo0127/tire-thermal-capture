import Foundation
import Vision

/// iOS 標準の画像分類（Vision: VNClassifyImageRequest）でタイヤが写っているかを判定する。
/// 外部モデル・オープンソースライブラリを使わないため、FLIR SDK のライセンス条件（2.2(iii)）と競合しない。
/// 画像全体の分類なので位置（枠）は出ない。「タイヤが写っているか」の判定のみ。
final class TireDetector {
    /// 判定に使う分類ラベル（端末の分類器が対応するラベルから自動選択）
    let targetLabels: [String]

    /// "tire" / "wheel" を含むが、タイヤではないラベル
    private static let excluded = ["wheelchair", "steering", "ferris", "pinwheel", "water_wheel",
                                   "spinning", "wheelbarrow", "potter", "roulette"]

    init() throws {
        let probe = VNClassifyImageRequest()
        let supported = try probe.supportedIdentifiers()
        targetLabels = supported.filter { id in
            let l = id.lowercased()
            return (l.contains("tire") || l.contains("tyre") || l.contains("wheel"))
                && !TireDetector.excluded.contains { l.contains($0) }
        }
    }

    func detect(_ image: CGImage) throws -> Detection? {
        let request = VNClassifyImageRequest()
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let results = request.results ?? []

        let top = results.prefix(3).map { ($0.identifier, $0.confidence) }
        let best = results
            .filter { targetLabels.contains($0.identifier) }
            .max { $0.confidence < $1.confidence }

        return Detection(label: best?.identifier ?? "-",
                         confidence: best?.confidence ?? 0,
                         rect: nil,
                         topLabels: top)
    }
}
