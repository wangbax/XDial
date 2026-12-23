import Foundation

/// A session owns one engine. Rates use monotonic elapsed time so that a
/// delayed UI update cannot appear as a spike. No connection log is opened.
struct LocalTraffic {
    private(set) var totals = ProviderTrafficSnapshot(downloadBytes: 0, uploadBytes: 0)
    private(set) var downloads: [Double] = []
    private(set) var uploads: [Double] = []
    private var sampledAt: TimeInterval?
    static let capacity = 60

    mutating func sample(_ snapshot: ProviderTrafficSnapshot, at now: TimeInterval) {
        defer { totals = snapshot; sampledAt = now }
        guard let previous = sampledAt, now > previous, now - previous < 5,
              snapshot.uploadBytes >= totals.uploadBytes,
              snapshot.downloadBytes >= totals.downloadBytes else {
            downloads.removeAll()
            uploads.removeAll()
            return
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
