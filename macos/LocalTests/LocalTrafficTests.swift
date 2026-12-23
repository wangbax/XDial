import Foundation

@main
struct LocalTrafficTests {
    static func main() {
        var traffic = LocalTraffic()
        func sample(_ down: UInt64, _ up: UInt64, at time: Double) {
            traffic.sample(ProviderTrafficSnapshot(downloadBytes: down, uploadBytes: up), at: time)
        }

        // Opening a panel mid-session shows cumulative bytes without a spike.
        sample(1000, 500, at: 1)
        precondition(traffic.downloads.isEmpty && traffic.totals.uploadBytes == 500)
        sample(1600, 530, at: 2.5)
        precondition(traffic.downloads == [400] && traffic.uploads == [20])
        sample(1800, 530, at: 3)
        precondition(traffic.downloads == [400, 400] && traffic.uploads == [20, 0])

        // Suspend, duplicate samples and an engine restart all reset the baseline.
        sample(4000, 700, at: 10)
        precondition(traffic.downloads.isEmpty && traffic.uploads.isEmpty)
        sample(4000, 701, at: 10)
        precondition(traffic.uploads.isEmpty)
        sample(1, 0, at: 11)
        precondition(traffic.downloads.isEmpty)
        for i in 1...65 {
            sample(UInt64(1 + i * i), UInt64(i), at: Double(11 + i))
        }
        precondition(traffic.downloads.count == 60 && traffic.uploads.count == 60)
        precondition(traffic.downloads.first == 11 && traffic.downloads.last == 129)
        precondition(traffic.uploads.last == 1 && traffic.totals.downloadBytes == 4226)

        precondition(LocalTraffic.quantity(0) == ("0", "B"))
        precondition(LocalTraffic.quantity(1500) == ("1.5", "KB"))
        precondition(LocalTraffic.quantity(250_000_000) == ("250", "MB"))
        precondition(LocalTraffic.clock(-1) == "00:00:00")
        precondition(LocalTraffic.clock(90061) == "25:01:01")
        print("LocalTrafficTests passed")
    }
}
