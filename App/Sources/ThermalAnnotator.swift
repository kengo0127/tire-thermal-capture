import UIKit

/// 確認用の熱画像に、カラーバー・温度範囲・最高/最低/平均・最高温度位置を描き込む。
enum ThermalAnnotator {
    static func render(thermal: CGImage, scale: CGImage?, stats: ThermalStats?) -> CGImage? {
        let w = CGFloat(thermal.width), h = CGFloat(thermal.height)
        let barW = max(w * 0.06, 24)      // カラーバーの幅
        let side = barW + max(w * 0.16, 70) // 右側の帯（バー＋目盛り文字）
        let header = max(h * 0.06, 36)    // 上部の温度表示帯
        let size = CGSize(width: w + side, height: h + header)
        let fontSize = max(header * 0.5, 14)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            // 熱画像
            let imgRect = CGRect(x: 0, y: header, width: w, height: h)
            UIImage(cgImage: thermal).draw(in: imgRect)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: UIColor.white
            ]

            // 上部: 最高/最低/平均
            if let s = stats {
                let text = String(format: "最高 %.1f℃   最低 %.1f℃   平均 %.1f℃", s.max, s.min, s.average)
                (text as NSString).draw(at: CGPoint(x: 8, y: (header - fontSize) / 2 - 2), withAttributes: attrs)
            }

            // 最高温度の位置に十字マーク
            if let s = stats, let p = s.hotSpot {
                let c = CGPoint(x: p.x * w, y: header + p.y * h)
                let r = max(w * 0.025, 10)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: c.x - r, y: c.y)); path.addLine(to: CGPoint(x: c.x + r, y: c.y))
                path.move(to: CGPoint(x: c.x, y: c.y - r)); path.addLine(to: CGPoint(x: c.x, y: c.y + r))
                path.lineWidth = 3
                UIColor.black.setStroke(); path.stroke()
                path.lineWidth = 1.5
                UIColor.white.setStroke(); path.stroke()
                (String(format: "%.1f℃", s.max) as NSString)
                    .draw(at: CGPoint(x: min(c.x + r + 2, w - fontSize * 4), y: max(c.y - fontSize - 2, header)),
                          withAttributes: attrs)
            }

            // 右側: カラーバー（上が高温）と上下端の温度
            let barRect = CGRect(x: w + 8, y: header + fontSize * 1.5, width: barW, height: h - fontSize * 3)
            if let scale {
                let bar = UIImage(cgImage: scale)
                // 横長のスケール画像なら縦向きに回転して描く
                if scale.width > scale.height {
                    let cg = ctx.cgContext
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
                (String(format: "%.1f", hi) as NSString)
                    .draw(at: CGPoint(x: barRect.minX, y: header + 2), withAttributes: attrs)
                (String(format: "%.1f", lo) as NSString)
                    .draw(at: CGPoint(x: barRect.minX, y: barRect.maxY + 2), withAttributes: attrs)
                (String(format: "%.1f", (hi + lo) / 2) as NSString)
                    .draw(at: CGPoint(x: barRect.maxX + 4, y: barRect.midY - fontSize / 2), withAttributes: attrs)
            }
        }
        return img.cgImage
    }
}
