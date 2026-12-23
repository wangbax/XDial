import SwiftUI

struct TrafficStrip: View {
    let traffic: LocalTraffic

    var body: some View {
        HStack(spacing: 20) {
            rate("下载", "arrow.down", traffic.downloads.last, XDialPalette.download)
                .help(total(traffic.totals.downloadBytes))
            Rectangle().fill(XDialPalette.divider).frame(width: 1, height: 32)
            rate("上传", "arrow.up", traffic.uploads.last, XDialPalette.upload)
                .help(total(traffic.totals.uploadBytes))
            Canvas { context, size in
                let pitch = size.width / CGFloat(LocalTraffic.capacity)
                let width = min(pitch * 0.57, 5)
                let mid = size.height / 2
                let peak = max(1, traffic.downloads.max() ?? 0, traffic.uploads.max() ?? 0)
                let gap = LocalTraffic.capacity - traffic.downloads.count
                for i in 0..<LocalTraffic.capacity {
                    let x = pitch * (CGFloat(i) + 0.5) - width / 2
                    let down = i < gap ? 0 : traffic.downloads[i - gap]
                    let up = i < gap ? 0 : traffic.uploads[i - gap]
                    let height = (mid - 2) * down / peak
                    let depth = (mid - 2) * up / peak
                    let base = CGRect(x: x, y: mid - 1, width: width, height: 2)
                    context.fill(Path(roundedRect: base, cornerRadius: 1), with: .color(XDialPalette.divider))
                    if down > 0 {
                        let bar = CGRect(x: x, y: mid - 2 - height, width: width, height: max(1, height))
                        context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(XDialPalette.download))
                    }
                    if up > 0 {
                        let bar = CGRect(x: x, y: mid + 2, width: width, height: max(1, depth))
                        context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(XDialPalette.upload))
                    }
                }
            }.frame(height: 47).help("最近 60 次采样 · 上方为下载，下方为上传").accessibilityHidden(true)
        }.padding(.horizontal, 24)
    }

    private func total(_ bytes: UInt64) -> String {
        let sum = LocalTraffic.quantity(Double(bytes))
        return "本次累计 \(sum.value) \(sum.unit)"
    }

    private func rate(_ name: String, _ symbol: String, _ value: Double?, _ color: Color) -> some View {
        let current = LocalTraffic.quantity(value ?? 0)
        return VStack(alignment: .leading, spacing: 3) {
            Label(name, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(current.value).font(.system(size: 21, weight: .bold, design: .rounded)).monospacedDigit()
                Text(current.unit + "/s").font(.system(size: 11, weight: .medium)).foregroundStyle(XDialPalette.textSecondary)
            }
        }.frame(width: 105, alignment: .leading).accessibilityElement(children: .combine)
    }
}
