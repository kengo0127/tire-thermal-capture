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

            Button(action: { c.isRunning ? c.stop() : c.start() }) {
                Text(c.isRunning ? "Stop" : "Start")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(c.isRunning ? .red : .blue)
        }
        .padding()
    }

    private var detectionText: String {
        guard let d = c.detection else { return "判定待ち" }
        let hit = d.confidence >= Float(c.threshold)
        return String(format: "%@ タイヤ %.2f (%@)", hit ? "●" : "○", d.confidence, d.label)
    }

    private var preview: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                if let img = c.preview {
                    let size = CGSize(width: img.width, height: img.height)
                    let fit = fitRect(size, in: geo.size)
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                    if let d = c.detection, let rect = d.rect {
                        let hit = d.confidence >= Float(c.threshold)
                        Rectangle()
                            .stroke(hit ? Color.green : Color.yellow, lineWidth: 3)
                            .frame(width: rect.width * fit.width, height: rect.height * fit.height)
                            .position(x: fit.minX + rect.midX * fit.width,
                                      y: fit.minY + rect.midY * fit.height)
                    }
                } else {
                    Text("カメラ待機中").foregroundStyle(.white)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                if let t = c.thermalPreview {
                    Image(decorative: t, scale: 1)
                        .resizable().aspectRatio(contentMode: .fit)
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
