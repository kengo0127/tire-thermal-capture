import CoreGraphics
import Foundation
import Vision

/// iOS 標準の Vision だけでタイヤの枠（Bounding Box）を求める。
/// 外部モデル・オープンソースライブラリを使わないため、FLIR SDK のライセンス条件（2.2(iii)）と競合しない。
///
/// 手順:
///   1. 顕著物体検出（VNGenerateObjectnessBasedSaliencyImageRequest）で、目立つ物体の枠を候補として出す
///   2. 各枠の内側を画像分類（VNClassifyImageRequest）にかけ、タイヤ系ラベルの confidence を枠ごとに求める
///   3. 画像全体も分類し、参考値として表示する
/// タイヤ専用の検出器ではないため、枠が車体全体などを囲むこともある（実機で要確認）。
final class TireDetector {
    /// 判定に使う分類ラベル（端末の分類器が対応するラベルから自動選択）
    let targetLabels: [String]

    /// 1フレームで分類する候補枠の最大数（処理時間の上限のため）
    private let maxCandidates = 4
    /// これより小さい候補枠（画像の 0.2% 未満）は無視する
    private let minCandidateArea: CGFloat = 0.002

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
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)

        // 画像全体の分類 と 候補枠の検出
        let whole = VNClassifyImageRequest()
        let saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
        try handler.perform([whole, saliency])

        let results = whole.results ?? []
        let top = results.prefix(3).map { ($0.identifier, $0.confidence) }
        let bestWhole = bestTire(in: results)

        // 候補枠ごとに、枠内だけを分類してタイヤの confidence を求める
        let objects: [VNRectangleObservation] = saliency.results?.first?.salientObjects ?? []
        var rects: [CGRect] = objects.map { $0.boundingBox }
        rects = rects.filter { (r: CGRect) -> Bool in r.width * r.height >= minCandidateArea }
        rects.sort { (a: CGRect, b: CGRect) -> Bool in a.width * a.height > b.width * b.height }
        let candidates: [CGRect] = Array(rects.prefix(maxCandidates))

        var boxes: [DetectedBox] = []
        if !candidates.isEmpty {
            let requests = candidates.map { bb -> VNClassifyImageRequest in
                let r = VNClassifyImageRequest()
                r.regionOfInterest = bb
                return r
            }
            try handler.perform(requests)
            for (bb, req) in zip(candidates, requests) {
                let best = bestTire(in: req.results ?? [])
                // Vision は原点左下 → 原点左上に変換
                let rect = CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
                boxes.append(DetectedBox(rect: rect,
                                         confidence: best?.confidence ?? 0,
                                         label: best?.identifier ?? "-"))
            }
        }

        return Detection(label: bestWhole?.identifier ?? "-",
                         confidence: bestWhole?.confidence ?? 0,
                         boxes: boxes,
                         topLabels: top)
    }

    private func bestTire(in results: [VNClassificationObservation]) -> VNClassificationObservation? {
        results
            .filter { targetLabels.contains($0.identifier) }
            .max { $0.confidence < $1.confidence }
    }
}
