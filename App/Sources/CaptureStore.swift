import Foundation
import UIKit

struct CaptureRecord {
    let baseName: String
    let files: [String]
}

/// 撮影データを アプリの Documents/captures/yyyyMMdd/ に保存する。
/// 「ファイル」アプリ →「このiPhone内」→「タイヤ熱画像」から見られる。
/// ネット送信は一切しない。iCloud バックアップ対象からも外す。
final class CaptureStore {
    let root: URL

    private let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f
    }()

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func save(frame: SourceFrame, detection: Detection, box: DetectedBox?, at date: Date) throws -> CaptureRecord {
        let stamp = stampFormatter.string(from: date)
        let dayDir = root.appendingPathComponent(String(stamp.prefix(8)), isDirectory: true)
        try FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)

        var files: [String] = []

        // 1) RGB 画像
        let rgbName = "\(stamp)_rgb.jpg"
        try jpeg(frame.visual).write(to: dayDir.appendingPathComponent(rgbName))
        files.append(rgbName)

        // 2) 熱画像（放射 JPEG：温度データ入り）
        if let thermal = frame.thermal {
            let name = "\(stamp)_thermal.jpg"
            try thermal.saveRadiometric(to: dayDir.appendingPathComponent(name))
            files.append(name)
        }
        let stats = frame.thermal?.stats

        // 3) 熱画像（確認用：色付き＋カラーバー＋温度表示）
        if let preview = frame.thermalPreview {
            let name = "\(stamp)_thermal_view.jpg"
            let annotated = ThermalAnnotator.render(thermal: preview, scale: frame.scaleImage, stats: stats)
            try jpeg(annotated ?? preview).write(to: dayDir.appendingPathComponent(name))
            files.append(name)
        }

        try appendLog(dayDir: dayDir, stamp: stamp, detection: detection, box: box,
                      stats: stats, files: files)
        return CaptureRecord(baseName: stamp, files: files)
    }

    private func jpeg(_ image: CGImage) throws -> Data {
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// 撮影ごとの記録（日時・検知信頼度・温度統計・ファイル名）
    private func appendLog(dayDir: URL, stamp: String, detection: Detection, box: DetectedBox?,
                           stats: ThermalStats?, files: [String]) throws {
        // 列: 画像全体の判定・撮影判定に使った枠・中心スポット・測定枠（タイヤを合わせる中央の四角）・
        //     枠内最高温度の画素座標・画面全体
        let header = "timestamp,label,confidence,bbox_label,bbox_conf,bbox_area_pct,bbox_xywh,"
            + "spot_c,roi_max_c,roi_avg_c,roi_min_c,"
            + "roi_max_x,roi_max_y,frame_max_c,frame_avg_c,frame_min_c,"
            + "image_w,image_h,roi_rect_xywh,files"
        // 同じ日に旧版（枠の列なし）で撮った measurements.csv があれば、列がずれないよう別ファイルに書く
        var url = dayDir.appendingPathComponent("measurements.csv")
        if let existing = try? String(contentsOf: url, encoding: .utf8),
           existing.split(separator: "\n", maxSplits: 1).first.map(String.init) != header {
            url = dayDir.appendingPathComponent("measurements_bbox.csv")
        }
        func fmt(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
        func px(_ v: CGFloat?) -> String { v.map { String(Int($0.rounded())) } ?? "" }
        let roi = stats?.imageSize.map { MeasurementROI.pixelRect(width: $0.width, height: $0.height) }
        let line = [
            stamp, detection.label, String(format: "%.3f", detection.confidence),
            // 撮影の判定に使った枠（xywh は 0〜1 正規化・原点左上）
            box?.label ?? "",
            box.map { String(format: "%.3f", $0.confidence) } ?? "",
            box.map { String(format: "%.2f", $0.areaPercent) } ?? "",
            box.map { String(format: "%.4f %.4f %.4f %.4f",
                             $0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height) } ?? "",
            fmt(stats?.spot),
            fmt(stats?.roiMax), fmt(stats?.roiAvg), fmt(stats?.roiMin),
            px(stats?.roiHotSpotPx?.x), px(stats?.roiHotSpotPx?.y),
            fmt(stats?.max), fmt(stats?.average), fmt(stats?.min),
            px(stats?.imageSize?.width), px(stats?.imageSize?.height),
            roi.map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height))" } ?? "",
            files.joined(separator: " ")
        ].joined(separator: ",") + "\n"

        if !FileManager.default.fileExists(atPath: url.path) {
            try (header + "\n").data(using: .utf8)!.write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line.data(using: .utf8)!)
    }
}
