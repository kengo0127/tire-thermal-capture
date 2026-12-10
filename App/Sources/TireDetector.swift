import CoreGraphics
import Foundation
import Vision

/// iOS 標準の Vision だけでタイヤの枠（Bounding Box）を求める。
/// 外部モデル・オープンソースライブラリを使わないため、FLIR SDK のライセンス条件（2.2(iii)）と競合しない。
///
/// 手順:
///   1. 顕著物体検出（VNGenerateObjectnessBasedSaliencyImageRequest）で、目立つ物体の枠を候補として出す
///      （車が写ると、車体全体が 1 つの候補になることが多い）
///   2. 各候補の内側を画像分類（VNClassifyImageRequest）にかけ、タイヤ系ラベルの confidence を求める
///   3. 最大の候補（車体）の内側を、タイヤくらいの大きさの区画に分けて分類し、
///      confidence が閾値以上の区画をつなげて「タイヤ 1 本ごとの枠」にする
///   4. 画像全体も分類し、参考値として表示する
final class TireDetector {
    /// 判定に使う分類ラベル（端末の分類器が対応するラベルから自動選択）
    let targetLabels: [String]

    /// 1フレームで分類する候補枠の最大数（処理時間の上限のため）
    private let maxCandidates = 3
    /// これより小さい候補枠（画像の 0.2% 未満）は無視する
    private let minCandidateArea: CGFloat = 0.002

    // ---- 区画分け（タイヤの絞り込み）の設定 ----
    /// 区画の一辺 = 候補枠の短辺 × この値（横から見た車の高さに対するタイヤ径の目安）
    private let tileFraction: CGFloat = 0.5
    /// 区画の送り幅 = 区画の一辺 × この値（隣と少し重ねる）
    private let tileStride: CGFloat = 0.6
    /// 1フレームで分類する区画の最大数（fps を保つため）
    private let maxTiles = 16
    /// 区画の一辺がこれより小さい（画素）ときは絞り込まない
    private let minTilePixels: CGFloat = 48
    /// 横長（幅/高さ がこれ以上）の候補は車体とみなし、タイヤのある下側だけを調べる
    private let wideAspect: CGFloat = 1.3
    /// 横長の候補で調べる範囲（下からの割合）
    private let lowerBand: CGFloat = 0.6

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

    /// - Parameter minConfidence: 区画を「タイヤ」とみなす confidence（画面の閾値）
    func detect(_ image: CGImage, minConfidence: Float) throws -> Detection? {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let imageSize = CGSize(width: image.width, height: image.height)

        // 画像全体の分類 と 候補枠の検出
        let whole = VNClassifyImageRequest()
        let saliency = VNGenerateObjectnessBasedSaliencyImageRequest()
        try handler.perform([whole, saliency])

        let results = whole.results ?? []
        let top = results.prefix(3).map { ($0.identifier, $0.confidence) }
        let bestWhole = bestTire(in: results)

        // 候補枠（Vision 座標: 0〜1 正規化・原点左下）を大きい順に
        let objects: [VNRectangleObservation] = saliency.results?.first?.salientObjects ?? []
        var rects: [CGRect] = objects.map { $0.boundingBox }
        rects = rects.filter { (r: CGRect) -> Bool in r.width * r.height >= minCandidateArea }
        rects.sort { (a: CGRect, b: CGRect) -> Bool in a.width * a.height > b.width * b.height }
        let candidates: [CGRect] = Array(rects.prefix(maxCandidates))

        // 各候補の内側を分類
        let regionBoxes = try classify(regions: candidates, handler: handler)

        // 最大の候補の内側を区画に分けてタイヤを探す。見つかればその候補はタイヤの枠に置き換える
        var boxes: [DetectedBox] = []
        for (i, region) in regionBoxes.enumerated() {
            if i == 0 {
                let tires = try findTires(in: candidates[0], imageSize: imageSize,
                                          handler: handler, minConfidence: minConfidence)
                if !tires.isEmpty {
                    boxes.append(contentsOf: tires)
                    continue
                }
            }
            boxes.append(region)
        }

        return Detection(label: bestWhole?.identifier ?? "-",
                         confidence: bestWhole?.confidence ?? 0,
                         boxes: boxes,
                         regions: candidates.map(Self.topLeft),
                         topLabels: top)
    }

    // MARK: - 区画分け

    /// 候補枠（Vision 座標）の内側を区画に分けて分類し、閾値以上の区画をまとめたタイヤの枠を返す
    private func findTires(in region: CGRect, imageSize: CGSize,
                           handler: VNImageRequestHandler, minConfidence: Float) throws -> [DetectedBox] {
        let tiles = makeTiles(in: region, imageSize: imageSize)
        guard !tiles.isEmpty else { return [] }

        let tileBoxes = try classify(regions: tiles, handler: handler)
        let hits = tileBoxes.filter { $0.confidence >= minConfidence }
        guard !hits.isEmpty else { return [] }

        // 重なり合う区画どうしを 1 つのタイヤとしてまとめる
        return Self.clusters(of: hits).map(Self.merge)
    }

    /// 区画（Vision 座標）を作る。画素上で正方形になるようにする
    private func makeTiles(in region: CGRect, imageSize: CGSize) -> [CGRect] {
        let W = imageSize.width, H = imageSize.height
        let rx = region.minX * W, ry = region.minY * H   // 原点左下
        let rw = region.width * W, rh = region.height * H
        let side = min(rw, rh) * tileFraction
        guard side >= minTilePixels else { return [] }

        // 横長（車体）なら下側だけを調べる（原点左下なので y は下端から）
        let bandH = rw / rh >= wideAspect ? max(rh * lowerBand, side) : rh
        let step = side * tileStride
        var nx = max(1, Int(((rw - side) / step).rounded(.up)) + 1)
        var ny = max(1, Int(((bandH - side) / step).rounded(.up)) + 1)
        while nx * ny > maxTiles {
            if nx >= ny { nx -= 1 } else { ny -= 1 }
        }

        func positions(_ n: Int, start: CGFloat, length: CGFloat) -> [CGFloat] {
            n == 1 ? [start + (length - side) / 2]
                   : (0..<n).map { start + (length - side) * CGFloat($0) / CGFloat(n - 1) }
        }
        var tiles: [CGRect] = []
        for y in positions(ny, start: ry, length: bandH) {
            for x in positions(nx, start: rx, length: rw) {
                tiles.append(CGRect(x: x / W, y: y / H, width: side / W, height: side / H))
            }
        }
        return tiles
    }

    /// 重なり（面積あり）でつながる区画をグループにする
    private static func clusters(of boxes: [DetectedBox]) -> [[DetectedBox]] {
        var parent = Array(boxes.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let o = boxes[i].rect.intersection(boxes[j].rect)
                if !o.isNull && o.width > 0 && o.height > 0 { parent[root(j)] = root(i) }
            }
        }
        var groups: [Int: [DetectedBox]] = [:]
        for i in boxes.indices { groups[root(i), default: []].append(boxes[i]) }
        return Array(groups.values)
    }

    /// グループを 1 つの枠にまとめる（confidence で重み付けした平均の位置・大きさ）
    private static func merge(_ group: [DetectedBox]) -> DetectedBox {
        let total = group.reduce(Float(0)) { $0 + $1.confidence }
        var minX: CGFloat = 0, minY: CGFloat = 0, maxX: CGFloat = 0, maxY: CGFloat = 0
        for b in group {
            let w = CGFloat(b.confidence / max(total, 1e-6))
            minX += b.rect.minX * w; minY += b.rect.minY * w
            maxX += b.rect.maxX * w; maxY += b.rect.maxY * w
        }
        let best = group.max { $0.confidence < $1.confidence }!
        return DetectedBox(rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
                           confidence: best.confidence, label: best.label)
    }

    // MARK: - 共通

    /// 枠（Vision 座標）の内側を分類し、原点左上の DetectedBox にする
    private func classify(regions: [CGRect], handler: VNImageRequestHandler) throws -> [DetectedBox] {
        guard !regions.isEmpty else { return [] }
        let requests: [VNClassifyImageRequest] = regions.map { bb in
            let r = VNClassifyImageRequest()
            r.regionOfInterest = bb
            return r
        }
        try handler.perform(requests)
        var out: [DetectedBox] = []
        for (bb, req) in zip(regions, requests) {
            let best = bestTire(in: req.results ?? [])
            out.append(DetectedBox(rect: Self.topLeft(bb),
                                   confidence: best?.confidence ?? 0,
                                   label: best?.identifier ?? "-"))
        }
        return out
    }

    /// Vision 座標（原点左下）→ 原点左上
    private static func topLeft(_ bb: CGRect) -> CGRect {
        CGRect(x: bb.minX, y: 1 - bb.maxY, width: bb.width, height: bb.height)
    }

    private func bestTire(in results: [VNClassificationObservation]) -> VNClassificationObservation? {
        results
            .filter { targetLabels.contains($0.identifier) }
            .max { $0.confidence < $1.confidence }
    }
}
