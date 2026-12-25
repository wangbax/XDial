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
        precondition(traffic.peak == 129 && traffic.totalBytes == 4291)
        var meters = LocalTraffic()
        precondition(meters.directShare == nil && meters.peak == 1)
        meters.sample(ProviderTrafficSnapshot(downloadBytes: 90, uploadBytes: 10), at: 1, directBytes: 63)
        precondition(meters.directShare == 0.63)
        meters.sample(ProviderTrafficSnapshot(downloadBytes: 91, uploadBytes: 40), at: 2, directBytes: 135)
        precondition(meters.directShare == 1 && meters.peak == 30)

        precondition(LocalTraffic.quantity(0) == ("0", "B"))
        precondition(LocalTraffic.quantity(1500) == ("1.5", "KB"))
        precondition(LocalTraffic.quantity(250_000_000) == ("250", "MB"))
        precondition(LocalTraffic.clock(-1) == "00:00:00")
        precondition(LocalTraffic.clock(90061) == "25:01:01")

        var map = LocalTraffic()
        func update(_ time: Double, _ direct: Int64, _ region: String = "SG") {
            map.sample(ProviderTrafficSnapshot(downloadBytes: UInt64(time * 1_000_000), uploadBytes: 100),
                       at: time, directBytes: direct, region: region)
        }
        update(1, 120)
        update(2, 120) // Other exits are active, but the direct counter has not moved.
        precondition(map.pulses.isEmpty)
        update(3, 121)
        update(4, 1_000_121)
        precondition(map.pulses.map(\.start) == [3, 4])
        precondition(map.pulses[0].strength < map.pulses[1].strength && map.pulses[1].strength == 1)
        update(5, 1_000_121)
        precondition(map.pulses.map(\.start) == [4])
        update(6, 1_000_121)
        precondition(map.pulses.isEmpty)
        update(7, 1_000_122)
        update(8, 1_000_123, "JP")
        precondition(map.pulses.isEmpty && map.region == "JP")
        update(9, 1_000_124, "JP")
        update(10, 0, "JP")
        precondition(map.pulses.isEmpty)
        update(11, 1, "JP")
        update(20, 200, "JP")
        precondition(map.pulses.isEmpty)
        update(21, 300, "")
        update(22, 400, "")
        precondition(map.pulses.isEmpty)
        print("LocalTrafficTests passed")
    }
}
