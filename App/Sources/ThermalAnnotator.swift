import UIKit

/// 確認用の熱画像に、測定枠・中心スポット・枠内最高温度位置・カラーバー・温度を描き込む。
/// （FLIR 公式アプリと同様の表示）
enum ThermalAnnotator {
    static func render(thermal: CGImage, scale: CGImage?, stats: ThermalStats?) -> CGImage? {
        let w = CGFloat(thermal.width), h = CGFloat(thermal.height)
        let fontSize = max(w * 0.035, 14)
        let barW = max(w * 0.05, 20)
        let side = barW + fontSize * 4.2       // 右側の帯（バー＋目盛り文字）
        let header = fontSize * 3.4            // 上部の温度表示（2行）
        let size = CGSize(width: w + side, height: h + header)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            // 熱画像
            UIImage(cgImage: thermal).draw(in: CGRect(x: 0, y: header, width: w, height: h))

            let big: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            let small: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize * 0.8, weight: .regular),
                .foregroundColor: UIColor(white: 0.85, alpha: 1)
            ]

            // 上部: 1行目=中心・枠内、2行目=画面全体
            if let s = stats {
                var line1 = ""
                if let sp = s.spot { line1 += String(format: "中心 %.1f℃  ", sp) }
                if let mx = s.roiMax, let av = s.roiAvg, let mn = s.roiMin {
                    line1 += String(format: "枠内 最高 %.1f / 平均 %.1f / 最低 %.1f℃", mx, av, mn)
                }
                (line1 as NSString).draw(at: CGPoint(x: 8, y: fontSize * 0.3), withAttributes: big)
                let line2 = String(format: "画面全体 最高 %.1f / 平均 %.1f / 最低 %.1f℃", s.max, s.average, s.min)
                (line2 as NSString).draw(at: CGPoint(x: 8, y: fontSize * 1.8), withAttributes: small)
            }

            let cg = ctx.cgContext
            func outlinedStroke(_ path: UIBezierPath, width: CGFloat) {
                path.lineWidth = width + 2; UIColor.black.setStroke(); path.stroke()
                path.lineWidth = width; UIColor.white.setStroke(); path.stroke()
            }
            func outlinedText(_ text: String, at p: CGPoint) {
                var a = big; a[.strokeColor] = UIColor.black; a[.strokeWidth] = -4
                (text as NSString).draw(at: p, withAttributes: a)
            }

            // 測定枠
            let roiN = MeasurementROI.normalizedRect(aspect: w / h)
            let roi = CGRect(x: roiN.minX * w, y: header + roiN.minY * h, width: roiN.width * w, height: roiN.height * h)
            outlinedStroke(UIBezierPath(rect: roi), width: 2)

            // 中心スポット（十字）と温度
            let c = CGPoint(x: w / 2, y: header + h / 2)
            let r = max(w * 0.03, 10)
            let cross = UIBezierPath()
            cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
            cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
            outlinedStroke(cross, width: 2)
            if let sp = stats?.spot {
                outlinedText(String(format: "%.1f℃", sp), at: CGPoint(x: c.x + r + 4, y: c.y + 2))
            }

            // 枠内の最高温度位置（赤い三角）と温度
            if let s = stats, let p = s.roiHotSpot, let mx = s.roiMax {
                let hp = CGPoint(x: p.x * w, y: header + p.y * h)
                let t = max(w * 0.02, 8)
                let tri = UIBezierPath()
                tri.move(to: CGPoint(x: hp.x, y: hp.y))
                tri.addLine(to: CGPoint(x: hp.x - t, y: hp.y - t * 1.6))
                tri.addLine(to: CGPoint(x: hp.x + t, y: hp.y - t * 1.6))
                tri.close()
                UIColor.red.setFill(); tri.fill()
                outlinedStroke(tri, width: 1)
                outlinedText(String(format: "▲%.1f℃", mx),
                             at: CGPoint(x: min(hp.x + t, w - fontSize * 5), y: max(hp.y - t * 1.6 - fontSize * 1.3, header)))
            }

            // 右側: カラーバー（上が高温）と上下端の温度
            let barRect = CGRect(x: w + 8, y: header + fontSize * 1.5, width: barW, height: h - fontSize * 3)
            if let scale {
                let bar = UIImage(cgImage: scale)
                if scale.width > scale.height { // 横長なら縦向きに回転
                    cg.saveGState()
                    cg.translateBy(x: barRect.minX, y: barRect.maxY)
                    cg.rotate(by: -.pi / 2)
                    bar.draw(in: CGRect(x: 0, y: 0, width: barRect.height, height: barRect.width))
                    cg.restoreGState()
                } else {
                    bar.draw(in: barRect)
                }
            }
            if let s = stats, let lo = s.scaleMin, let hi = s.scaleMax {
                (String(format: "%.1f", hi) as NSString).draw(at: CGPoint(x: barRect.minX, y: header + 2), withAttributes: small)
                (String(format: "%.1f", lo) as NSString).draw(at: CGPoint(x: barRect.minX, y: barRect.maxY + 2), withAttributes: small)
                (String(format: "%.1f", (hi + lo) / 2) as NSString)
                    .draw(at: CGPoint(x: barRect.maxX + 4, y: barRect.midY - fontSize / 2), withAttributes: small)
            }
        }
        return img.cgImage
    }
}
