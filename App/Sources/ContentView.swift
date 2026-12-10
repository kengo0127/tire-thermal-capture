import SwiftUI

struct ContentView: View {
    @EnvironmentObject var c: CaptureController

    var body: some View {
        VStack(spacing: 10) {
            preview
                .frame(maxWidth: .infinity)
                .frame(maxHeight: .infinity)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            // 動作記録（新しい順・最大6件）と処理fps
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(c.log.prefix(6).enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(i == 0 ? .primary : .secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(String(format: "%.1f fps", c.fps)).font(.caption2).monospacedDigit()
                    if c.sourceKind == .flir {
                        Button("FLIR 再接続") { c.reconnect() }
                            .font(.caption)
                            .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Text(detectionText).monospacedDigit()
                Spacer()
                Text("撮影 \(c.captureCount) 件").monospacedDigit()
            }
            .font(.subheadline)

            // 分類上位3件（閾値・ラベル調整用）
            if let top = c.detection?.topLabels, !top.isEmpty {
                Text(top.map { String(format: "%@ %.2f", $0.0, $0.1) }.joined(separator: " / "))
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !c.lastCapture.isEmpty {
                Text("最終: \(c.lastCapture)")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            settings

            // 下部ボタン: 撮影中は STOP。停止中の START は画面中央のポップアップで出す
            if c.isRunning {
                Button(action: { c.stop() }) {
                    Text("Stop")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else if !c.cameraLive {
                Text("カメラ待機中…（認識すると START が表示されます）")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
        }
        .padding()
        .overlay {
            if !c.isRunning && c.cameraLive { startPopup }
        }
        .animation(.easeInOut(duration: 0.2), value: c.isRunning)
        .animation(.easeInOut(duration: 0.2), value: c.cameraLive)
    }

    /// カメラ認識後（再接続・STOP 後を含む）に画面中央に出す START ボタン
    private var startPopup: some View {
        VStack(spacing: 12) {
            Text("カメラを認識しました").font(.headline)
            Text(String(format: "撮影条件: confidence ≥ %.2f かつ 面積率 ≥ %.0f%%",
                        c.threshold, c.areaThreshold))
                .font(.caption).foregroundStyle(.secondary)
            Button(action: { c.start() }) {
                Text("START")
                    .font(.largeTitle.bold())
                    .frame(width: 200)
                    .padding(.vertical, 16)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 12)
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    /// ● = 撮影条件を満たす。枠は「confidence 閾値を超える最大の枠」（なければ confidence 最大の枠）
    private var detectionText: String {
        guard let d = c.detection else { return "判定待ち" }
        let th = Float(c.threshold)
        if let box = d.largestBox(minConfidence: th) {
            let hit = box.areaPercent >= c.areaThreshold
            return String(format: "%@ タイヤ %.2f 面積 %.1f%%", hit ? "●" : "○", box.confidence, box.areaPercent)
        }
        let best = d.boxes.max { $0.confidence < $1.confidence }
        return String(format: "○ タイヤ %.2f 面積 -（全体 %.2f）", best?.confidence ?? 0, d.confidence)
    }

    /// 可視光画像の上に候補枠を描く。撮影判定に使う枠（閾値超えの最大）は太線、
    /// その他の閾値超えは細い黄色、閾値未満は灰色。
    private func boxesOverlay(size: CGSize) -> some View {
        let boxes = c.detection?.boxes ?? []
        let th = Float(c.threshold)
        let target = c.detection?.largestBox(minConfidence: th)
        let regions = c.detection?.regions ?? []
        return ZStack(alignment: .topLeading) {
            // 元の候補枠（車体など）: 灰色の点線
            ForEach(Array(regions.enumerated()), id: \.offset) { _, g in
                Rectangle()
                    .stroke(Color.gray, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: g.width * size.width, height: g.height * size.height)
                    .position(x: g.midX * size.width, y: g.midY * size.height)
            }
            ForEach(Array(boxes.enumerated()), id: \.offset) { _, b in
                let r = CGRect(x: b.rect.minX * size.width, y: b.rect.minY * size.height,
                               width: b.rect.width * size.width, height: b.rect.height * size.height)
                let isTarget = target.map { $0.rect == b.rect } ?? false
                let hit = isTarget && b.areaPercent >= c.areaThreshold
                let color: Color = hit ? .green : (b.confidence >= th ? .yellow : .gray)
                Rectangle()
                    .stroke(color, lineWidth: isTarget ? 3 : 1)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                if isTarget {
                    Text(String(format: "%.2f / %.1f%%", b.confidence, b.areaPercent))
                        .font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(2)
                        .background(color)
                        .position(x: r.minX + 40, y: max(r.minY - 8, 8))
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// FLIR 接続中は熱画像をメイン表示（測定枠・中心スポット付き）、可視光を右上の小窓に。
    /// iPhoneカメラ（テスト）のときは可視光をメイン表示。
    private var preview: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                let main = c.thermalPreview ?? c.preview
                let inset = c.thermalPreview != nil ? c.preview : nil
                if let img = main {
                    let size = CGSize(width: img.width, height: img.height)
                    let fit = fitRect(size, in: geo.size)
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay {
                            if inset == nil {
                                GeometryReader { g in boxesOverlay(size: g.size) }
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    if c.thermalPreview != nil {
                        measurementOverlay(fit: fit, aspect: size.width / size.height)
                    }
                } else {
                    Text("カメラ待機中").foregroundStyle(.white)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if let v = inset {
                    Image(decorative: v, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
                        .overlay { GeometryReader { g in boxesOverlay(size: g.size) } }
                        .frame(width: geo.size.width * 0.3)
                        .border(Color.white, width: 1)
                        .padding(8)
                }
                if c.isRunning {
                    Text("● REC").font(.caption.bold()).foregroundStyle(.red)
                        .padding(6).background(.black.opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                }
            }
        }
    }

    /// 測定枠（タイヤを合わせる中央の四角）と中心スポットの十字・温度
    @ViewBuilder
    private func measurementOverlay(fit: CGRect, aspect: CGFloat) -> some View {
        let roi = MeasurementROI.normalizedRect(aspect: aspect)
        let cx = fit.midX, cy = fit.midY
        Rectangle()
            .stroke(Color.white, lineWidth: 2)
            .shadow(color: .black, radius: 1)
            .frame(width: roi.width * fit.width, height: roi.height * fit.height)
            .position(x: cx, y: cy)
        Path { p in
            p.move(to: CGPoint(x: cx - 12, y: cy)); p.addLine(to: CGPoint(x: cx + 12, y: cy))
            p.move(to: CGPoint(x: cx, y: cy - 12)); p.addLine(to: CGPoint(x: cx, y: cy + 12))
        }
        .stroke(Color.white, lineWidth: 2)
        .shadow(color: .black, radius: 1)
        if let t = c.spotTemp {
            Text(String(format: "%.1f℃", t))
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 2)
                .position(x: cx + 44, y: cy + 16)
        }
    }

    private var settings: some View {
        VStack(spacing: 6) {
            Picker("カメラ", selection: $c.sourceKind) {
                ForEach(SourceKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(c.isRunning)

            HStack {
                Text("閾値 \(c.threshold, specifier: "%.2f")").frame(width: 90, alignment: .leading)
                Slider(value: $c.threshold, in: 0.05...0.95, step: 0.05)
            }
            HStack {
                Text("面積 \(Int(c.areaThreshold))%").frame(width: 90, alignment: .leading)
                Slider(value: $c.areaThreshold, in: 0...50, step: 1)
            }
            HStack {
                Text("間隔 \(Int(c.cooldown))秒").frame(width: 90, alignment: .leading)
                Slider(value: $c.cooldown, in: 1...30, step: 1)
            }
        }
        .font(.subheadline)
    }

    private func fitRect(_ image: CGSize, in box: CGSize) -> CGRect {
        let scale = min(box.width / image.width, box.height / image.height)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }
}
