import SwiftUI

struct LocalOverview: View {
    @ObservedObject var model: LocalProxyModel
    @State private var traffic = LocalTraffic()
    @State private var now = Date()

    var body: some View {
        HStack(spacing: 0) {
            speed("下载速率", "arrow.down", XDialPalette.download,
                  traffic.downloads, traffic.totals.downloadBytes)
            divider
            speed("上传速率", "arrow.up", XDialPalette.upload,
                  traffic.uploads, traffic.totals.uploadBytes)
            divider
            total
            divider
            duration
        }
        .frame(height: 88)
        .localSurface()
        .task(id: model.diagnosticTransaction) {
            traffic = LocalTraffic()
            guard model.running else { return }
            while !Task.isCancelled {
                now = Date()
                if let snapshot = model.trafficSnapshot() {
                    traffic.sample(snapshot, at: ProcessInfo.processInfo.systemUptime)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(XDialPalette.divider).frame(width: 1)
    }

    private func metric<Detail: View>(_ name: String, _ icon: String, _ color: Color,
                                      _ value: String, _ unit: String,
                                      @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).font(.system(size: 12, weight: .medium))
                Spacer()
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 23, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(XDialPalette.textPrimary)
                if !unit.isEmpty { Text(unit).font(.system(size: 12)) }
            }
            detail().frame(height: 15)
        }
        .lineLimit(1)
        .font(.system(size: 11)).monospacedDigit().foregroundStyle(XDialPalette.textSecondary)
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func speed(_ title: String, _ icon: String, _ color: Color,
                       _ values: [Double], _ bytes: UInt64) -> some View {
        let current = LocalTraffic.quantity(values.last ?? 0)
        let sum = LocalTraffic.quantity(Double(bytes))
        return metric(title, icon, color, current.value, current.unit + "/s") {
            HStack(spacing: 8) {
                Text("累计 \(sum.value) \(sum.unit)").fixedSize()
                Sparkline(samples: values, color: color)
                    .frame(height: 28).offset(y: -6)
                    .help("最近 60 秒 · 每秒采样")
            }
        }
    }

    private var total: some View {
        let down = Double(traffic.totals.downloadBytes)
        let bytes = down + Double(traffic.totals.uploadBytes)
        let sum = LocalTraffic.quantity(bytes)
        let ratio = bytes == 0 ? 0 : down / bytes
        return metric("本次流量", "arrow.up.arrow.down", XDialPalette.accent, sum.value, sum.unit) {
            HStack(spacing: 10) {
                Text(bytes == 0 ? "暂无流量" : "下载占比 \(Int((ratio * 100).rounded()))%")
                    .fixedSize()
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(bytes == 0 ? XDialPalette.divider : XDialPalette.upload)
                        Rectangle().fill(XDialPalette.download).frame(width: proxy.size.width * ratio)
                    }.clipShape(Capsule())
                }.frame(height: 5)
            }
        }
    }

    private var duration: some View {
        let elapsed = model.startedAt.map { now.timeIntervalSince($0) } ?? 0
        return metric("运行时长", "clock", XDialPalette.duration, LocalTraffic.clock(elapsed), "") {
            if let start = model.startedAt {
                Text("启动于 \(start.formatted(date: .omitted, time: .standard))")
            } else {
                Text(model.connecting ? "正在建立连接" : "等待启动")
            }
        }
    }
}

private struct Sparkline: View {
    let samples: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            let peak = max(1, samples.max() ?? 0)
            let step = size.width / CGFloat(LocalTraffic.capacity - 1)
            let base = size.height - 1
            var line = Path()
            line.move(to: CGPoint(x: 0, y: base))
            if samples.count < LocalTraffic.capacity {
                let blank = LocalTraffic.capacity - samples.count - 1
                line.addLine(to: CGPoint(x: CGFloat(blank) * step, y: base))
            }
            for (index, value) in samples.enumerated() {
                let x = step * CGFloat(LocalTraffic.capacity - samples.count + index)
                let point = CGPoint(x: x, y: base - (base - 1) * value / peak)
                if index == 0 && samples.count == LocalTraffic.capacity { line.move(to: point) }
                else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: base))
            area.addLine(to: CGPoint(x: 0, y: base))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.26), color.opacity(0.05)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: base)))
            context.stroke(line, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}
