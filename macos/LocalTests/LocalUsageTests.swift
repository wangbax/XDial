import Foundation

@main
struct LocalUsageTests {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("test.sqlite")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 12))!
        let start = Int64(today.timeIntervalSince1970 / 60)
        func entry(_ minute: Int64, _ name: String, _ exit: String = "direct", _ down: Int64 = 100) -> UsageDelta {
            UsageDelta(minute: start + minute, host: name, exit: exit, downloadBytes: down, uploadBytes: 10)
        }
        func fileSize() throws -> Int64 {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes[.size] as! NSNumber).int64Value
        }
        do {
            let db = try UsageDatabase(file: url, calendar: cal)
            let empty = try db.report(.init(), now: today)
            precondition(empty.rows.isEmpty && empty.buckets.count == 24 && empty.limitMB == 50)
            try db.append([entry(-1,"prev.example"), entry(0,"abc.example"), entry(4,"abc.example"),
                           entry(55,"abc.example","myip"), entry(60,"","vpn"), entry(-7*1440,"old.example")])
            try db.append([entry(122,"abc.example","direct",500)])
            let daily = try db.report(.init(), now: today)
            precondition(daily.count == 3 && daily.total == UsageBytes(down: 900, up: 50))
            precondition(daily.buckets[0].bytes.down == 300 && daily.buckets[1].bytes.down == 100)
            precondition(daily.rows.first?.bytes.down == 700 && daily.peak == 730)
            let week = try db.report(.init(period: .week), now: today)
            precondition(week.buckets.count == 7 && week.total.down == 1000)
            let month = try db.report(.init(period: .month), now: today)
            precondition(month.buckets.count == 30 && month.total.down == 1100)
            let specific = try db.report(.init(exit: .selectedProxy, query: "ABC."), now: today)
            precondition(specific.rows.count == 1 && specific.total.down == 100)
            precondition(specific.rows[0].exit.label == "所选代理" && UsageExit.socks.label == "场景代理")
            let literal = try db.report(.init(query: "' OR 1=1 --"), now: today)
            precondition(literal.rows.isEmpty && literal.total.total == 0)
            do { try db.setLimit(0); fatalError("accepted zero") } catch UsageError.limit {}
            do { try db.setLimit(1025); fatalError("accepted oversized cap") } catch UsageError.limit {}
            try db.setLimit(5)
            for i in 0..<40 {
                try db.append((0..<1000).map { j in
                    entry(Int64(i*60), "test-\(i)-\(j).long-domain-name-for-storage-budget.example", "myip")
                })
            }
            let before = try fileSize()
            precondition(before > 1_000_000 && before <= 5_000_000)
            try db.setLimit(1)
            let after = try fileSize()
            precondition(after <= 1_000_000)
            let now = today.addingTimeInterval(48*3600)
            let trimmed = try db.report(.init(period:.all), now: now)
            precondition(trimmed.diskBytes == after && trimmed.oldest! > today && trimmed.count > 1000)
            let page2 = try db.report(.init(period:.all, page:1), now: now)
            precondition(page2.rows.count == 100 && page2.count == trimmed.count)
            precondition(Set(page2.rows.map(\.id)).isDisjoint(with: Set(trimmed.rows.map(\.id))))
            print("Shrink \(before) -> \(after) bytes, \(trimmed.count) retained")
            // Sustain writes after shrink, including a single hour over capacity.
            for i in 0..<25 {
                try db.append((0..<1000).map { j in entry(2500+Int64(i), "batch-\(i)-\(j).example.com") })
                let size = try fileSize()
                precondition(size <= 1_000_000)
            }
            let old = try db.report(.init(period:.all,query:"batch-0-"), now: now)
            let new = try db.report(.init(period:.all,query:"batch-24-"), now: now)
            precondition(old.count == 0 && new.count == 1000)
        }
        let reopened = try UsageDatabase(file:url, calendar:cal)
        let persisted = try reopened.report(.init(period:.all), now:today.addingTimeInterval(48*3600))
        precondition(persisted.limitMB == 1 && persisted.count >= 1000)
        try reopened.clear()
        let cleared = try reopened.report(.init(period:.all), now: today)
        precondition(cleared.count == 0 && cleared.limitMB == 1 && cleared.diskBytes < 50_000)

        var pacific = Calendar(identifier:.gregorian)
        pacific.timeZone = TimeZone(identifier:"America/Los_Angeles")!
        let dst = try UsageDatabase(file:root.appendingPathComponent("dst.sqlite"),calendar:pacific)
        let spring = try dst.report(.init(), now:pacific.date(from:DateComponents(year:2026,month:3,day:8))!)
        let fall = try dst.report(.init(), now:pacific.date(from:DateComponents(year:2026,month:11,day:1))!)
        precondition(spring.buckets.count == 23 && fall.buckets.count == 25)
        let writer = UsageHistory(file:root.appendingPathComponent("writer.sqlite"))
        let minute = Int64(Date().timeIntervalSince1970 / 60)
        let batch = #"[{"minute":\#(minute),"host":"test.example","exit":"myip","download_bytes":400,"upload_bytes":77}]"#
        writer.collect(batch)
        writer.resize(2)
        writer.clear()
        writer.collect(batch)
        await writer.finish()
        let final = try await writer.read(.init(period:.all))
        precondition(final.total.down == 400 && final.total.up == 77 && final.limitMB == 2)
        print("LocalUsageTests passed")
    }
}
