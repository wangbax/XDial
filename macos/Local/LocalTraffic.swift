import Foundation

/// A session owns one engine. Rates use monotonic elapsed time so that a
/// delayed UI update cannot appear as a spike. No connection log is opened.
struct LocalTraffic {
    struct Pulse: Equatable {
        let start: TimeInterval
        let strength: Double
        static let travel = 0.92
        static let duration = travel + 0.96
    }

    private(set) var pulses: [Pulse] = []
    private(set) var region = ""
    private(set) var directBytes: Int64 = 0
    private(set) var totals = ProviderTrafficSnapshot(downloadBytes: 0, uploadBytes: 0)
    private(set) var downloads: [Double] = []
    private(set) var uploads: [Double] = []
    private var sampledAt: TimeInterval?
    static let capacity = 60

    var totalBytes: Double { Double(totals.downloadBytes) + Double(totals.uploadBytes) }
    var peak: Double { max(1, downloads.max() ?? 0, uploads.max() ?? 0) }
    var directShare: Double? {
        // The two engine counters can advance between reads.
        totalBytes > 0 ? min(1, max(0, Double(directBytes) / totalBytes)) : nil
    }

    mutating func sample(_ snapshot: ProviderTrafficSnapshot, at now: TimeInterval,
                         directBytes: Int64 = 0, region: String = "") {
        defer {
            totals = snapshot
            sampledAt = now
            self.directBytes = directBytes
            self.region = region
        }
        guard let previous = sampledAt, now > previous, now - previous < 5,
              snapshot.uploadBytes >= totals.uploadBytes,
              snapshot.downloadBytes >= totals.downloadBytes else {
            downloads.removeAll()
            uploads.removeAll()
            pulses.removeAll()
            return
        }
        // One arrival per active interval. Never replay bytes from another
        // region, a new engine, or time spent away from the dashboard.
        if region.isEmpty || self.region != region || directBytes < self.directBytes || now - previous > 2 {
            pulses.removeAll()
        } else {
            pulses.removeAll { now - $0.start >= Pulse.duration }
            if directBytes > self.directBytes {
                let rate = Double(directBytes - self.directBytes) / (now - previous)
                pulses.append(Pulse(start: now, strength: min(1, log10(1 + rate) / 6)))
            }
        }
        downloads.append(Double(snapshot.downloadBytes - totals.downloadBytes) / (now - previous))
        uploads.append(Double(snapshot.uploadBytes - totals.uploadBytes) / (now - previous))
        if downloads.count > Self.capacity {
            downloads.removeFirst()
            uploads.removeFirst()
        }
    }

    static func quantity(_ bytes: Double) -> (value: String, unit: String) {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var amount = bytes
        var index = 0
        while amount >= 1000, index < units.count - 1 { index += 1; amount /= 1000 }
        return (String(format: index == 0 || amount >= 100 ? "%.0f" : "%.1f", amount), units[index])
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}
