import Foundation
import UIKit

struct CaptureRecord {
    let baseName: String
    let files: [String]
    /// 手動記録か
    var manual = false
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

    func save(frame: SourceFrame, detection: Detection, box: DetectedBox?,
              meta: CaptureMeta, at date: Date) throws -> CaptureRecord {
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

        try appendLog(dayDir: dayDir, stamp: stamp, detection: detection, box: box, meta: meta,
                      stats: stats, files: files)
        return CaptureRecord(baseName: stamp, files: files, manual: meta.trigger == "manual")
    }

    private func jpeg(_ image: CGImage) throws -> Data {
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    /// 撮影ごとの記録（日時・検知信頼度・温度統計・ファイル名）
    private func appendLog(dayDir: URL, stamp: String, detection: Detection, box: DetectedBox?,
                           meta: CaptureMeta, stats: ThermalStats?, files: [String]) throws {
        // 列: 記録の種類・撮影条件（手入力）・カメラの傾き・画像全体の判定・判定に使った枠・
        //     中心スポット・測定枠（タイヤを合わせる中央の四角）・枠内最高温度の画素座標・画面全体
        let header = "timestamp,trigger,auto_condition_met,distance_m,height_m,angle_deg,"
            + "cam_pitch_deg,cam_roll_deg,memo,"
            + "label,confidence,bbox_label,bbox_conf,bbox_area_pct,bbox_xywh,"
            + "spot_c,roi_max_c,roi_avg_c,roi_min_c,"
            + "roi_max_x,roi_max_y,frame_max_c,frame_avg_c,frame_min_c,"
            + "image_w,image_h,roi_rect_xywh,files"
        let url = csvURL(dayDir: dayDir, header: header)
        func fmt(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
        func px(_ v: CGFloat?) -> String { v.map { String(Int($0.rounded())) } ?? "" }
        let roi = stats?.imageSize.map { MeasurementROI.pixelRect(width: $0.width, height: $0.height) }
        func f1(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }

        // 記録の種類・撮影条件・傾き
        var cols: [String] = [stamp, meta.trigger, meta.autoConditionMet ? "1" : "0"]
        let k = meta.conditions
        cols += [csv(k.distance), csv(k.height), csv(k.angle)]
        cols += [f1(meta.tilt?.pitch), f1(meta.tilt?.roll), csv(k.memo)]

        // 画像全体の判定
        cols += [detection.label, String(format: "%.3f", detection.confidence)]

        // 撮影の判定に使った枠（xywh は 0〜1 正規化・原点左上）
        if let b = box {
            let r: CGRect = b.rect
            let xywh = String(format: "%.4f %.4f %.4f %.4f", r.minX, r.minY, r.width, r.height)
            cols += [b.label, String(format: "%.3f", b.confidence), String(format: "%.2f", b.areaPercent), xywh]
        } else {
            cols += ["", "", "", ""]
        }

        // 温度
        cols += [fmt(stats?.spot), fmt(stats?.roiMax), fmt(stats?.roiAvg), fmt(stats?.roiMin)]
        cols += [px(stats?.roiHotSpotPx?.x), px(stats?.roiHotSpotPx?.y)]
        cols += [fmt(stats?.max), fmt(stats?.average), fmt(stats?.min)]
        cols += [px(stats?.imageSize?.width), px(stats?.imageSize?.height)]
        var roiText = ""
        if let r = roi {
            roiText = "\(Int(r.minX)) \(Int(r.minY)) \(Int(r.width)) \(Int(r.height))"
        }
        cols += [roiText, files.joined(separator: " ")]
        let line: String = cols.joined(separator: ",") + "\n"

        if !FileManager.default.fileExists(atPath: url.path) {
            // Excel で日本語（メモ）が文字化けしないよう BOM 付き UTF-8 にする
            try ("\u{FEFF}" + header + "\n").data(using: .utf8)!.write(to: url)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line.data(using: .utf8)!)
    }

    /// 列の構成が同じ CSV を探す。同じ日に旧版で作った CSV（列が違う）があれば、
    /// 列がずれないよう measurements_2.csv, _3 … に書く。
    private func csvURL(dayDir: URL, header: String) -> URL {
        for n in 1...50 {
            let name = n == 1 ? "measurements.csv" : "measurements_\(n).csv"
            let url = dayDir.appendingPathComponent(name)
            guard let existing = try? String(contentsOf: url, encoding: .utf8) else { return url }
            var first = existing.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            if first.hasPrefix("\u{FEFF}") { first.removeFirst() }
            if first == header { return url }
        }
        return dayDir.appendingPathComponent("measurements_new.csv")
    }

    /// 手入力の文字を CSV の 1 項目にする（カンマ・引用符を含むときは "..." で囲む）
    private func csv(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard t.contains(",") || t.contains("\"") else { return t }
        return "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
