import CoreML
import Foundation
import Vision

enum DetectorError: LocalizedError {
    case modelNotFound
    var errorDescription: String? {
        "モデル(yoloe_tire.mlmodelc)がアプリに含まれていません"
    }
}

/// YOLOE(Core ML, NMSなし書き出し)の出力から、最も信頼度の高い 1 件だけを返す。
/// 「タイヤが写っているか」だけ分かればよいので NMS や追跡はしない。
final class TireDetector {
    let labels: [String]
    private let request: VNCoreMLRequest
    private let inputSize: Float

    init() throws {
        guard let url = Bundle.main.url(forResource: "yoloe_tire", withExtension: "mlmodelc") else {
            throw DetectorError.modelNotFound
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let mlModel = try MLModel(contentsOf: url, configuration: config)

        let meta = mlModel.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        labels = TireDetector.parseNames(meta?["names"])

        if let input = mlModel.modelDescription.inputDescriptionsByName.values.first,
           let c = input.imageConstraint {
            inputSize = Float(c.pixelsWide)
        } else {
            inputSize = 640
        }

        request = VNCoreMLRequest(model: try VNCoreMLModel(for: mlModel))
        request.imageCropAndScaleOption = .scaleFill
    }

    func detect(_ image: CGImage) throws -> Detection? {
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let arrays = (request.results as? [VNCoreMLFeatureValueObservation] ?? [])
            .compactMap { $0.featureValue.multiArrayValue }
        guard let pred = arrays.first(where: { $0.shape.count == 3 }) else { return nil }
        // セグメンテーション版は protos(4次元) が出力され、各候補に 32 個のマスク係数が付く
        let maskCoeffs = arrays.contains { $0.shape.count == 4 } ? 32 : 0
        return decode(pred, maskCoeffs: maskCoeffs)
    }

    private func decode(_ a: MLMultiArray, maskCoeffs: Int) -> Detection? {
        let shape = a.shape.map(\.intValue)
        let strides = a.strides.map(\.intValue)
        // 通常 [1, 4+nc(+32), N]。念のため [1, N, C] にも対応
        let channelsFirst = shape[1] < shape[2]
        let channels = channelsFirst ? shape[1] : shape[2]
        let count = channelsFirst ? shape[2] : shape[1]
        let cs = channelsFirst ? strides[1] : strides[2]
        let ns = channelsFirst ? strides[2] : strides[1]
        let nc = channels - 4 - maskCoeffs
        guard nc > 0 else { return nil }

        let read: (Int, Int) -> Float
        switch a.dataType {
        case .float32:
            let p = a.dataPointer.assumingMemoryBound(to: Float.self)
            read = { c, n in p[c * cs + n * ns] }
        case .float16:
            let p = a.dataPointer.assumingMemoryBound(to: Float16.self)
            read = { c, n in Float(p[c * cs + n * ns]) }
        case .double:
            let p = a.dataPointer.assumingMemoryBound(to: Double.self)
            read = { c, n in Float(p[c * cs + n * ns]) }
        default:
            return nil
        }

        var best: Float = 0
        var bestN = -1
        var bestC = 0
        for n in 0..<count {
            for c in 0..<nc {
                let s = read(4 + c, n)
                if s > best { best = s; bestN = n; bestC = c }
            }
        }
        guard bestN >= 0 else { return nil }

        let cx = read(0, bestN), cy = read(1, bestN), w = read(2, bestN), h = read(3, bestN)
        let rect = CGRect(
            x: CGFloat((cx - w / 2) / inputSize),
            y: CGFloat((cy - h / 2) / inputSize),
            width: CGFloat(w / inputSize),
            height: CGFloat(h / inputSize)
        )
        let label = bestC < labels.count ? labels[bestC] : "class\(bestC)"
        return Detection(label: label, confidence: best, rect: rect)
    }

    /// Ultralytics のメタデータ "{0: 'tire', 1: 'wheel'}" からクラス名を取り出す
    static func parseNames(_ s: String?) -> [String] {
        guard let s else { return [] }
        let regex = try? NSRegularExpression(pattern: "'([^']*)'")
        let range = NSRange(s.startIndex..., in: s)
        return regex?.matches(in: s, range: range).compactMap {
            Range($0.range(at: 1), in: s).map { String(s[$0]) }
        } ?? []
    }
}
