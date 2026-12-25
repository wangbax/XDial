import Foundation
import SQLite3

struct UsageDelta: Decodable {
    let minute: Int64
    let host, exit: String
    let downloadBytes, uploadBytes: Int64

    enum CodingKeys: String, CodingKey {
        case minute, host, exit
        case downloadBytes = "download_bytes"
        case uploadBytes = "upload_bytes"
    }
}

struct UsageBytes: Equatable {
    var down: Int64 = 0
    var up: Int64 = 0
    var total: Int64 { down + up }

    static func + (a: Self, b: Self) -> Self {
        Self(down: a.down + b.down, up: a.up + b.up)
    }
}

enum UsagePeriod: String, CaseIterable {
    case today = "今天", week = "近 7 天", month = "近 30 天", all = "全部"
}

enum UsageExit: String, CaseIterable {
    // Preserve the engine and SQLite key. Historical totals are grouped by
    // exit role and cannot be attributed to today's selected line.
    case direct, selectedProxy = "myip", socks, vpn, other
    var label: String {
        switch self {
        case .direct: "直连"
        case .selectedProxy: "所选代理"
        case .socks: "场景代理"
        case .vpn: "公司 VPN"
        case .other: "其他"
        }
    }
}

struct UsageFilter: Hashable {
    var period = UsagePeriod.today
    var exit: UsageExit?
    var query = ""
    var page = 0
    static let pageSize = 100
}

struct UsageReport {
    struct Destination: Identifiable {
        let host: String
        let exit: UsageExit
        let bytes: UsageBytes
        var id: String { exit.rawValue + "/" + host }
    }
    struct Bucket: Identifiable {
        let id: Date
        let label: String
        let bytes: UsageBytes
    }
    var buckets: [Bucket] = []
    var total = UsageBytes()
    var rows: [Destination] = []
    var count = 0
    var peak: Int64 = 0
    var diskBytes: Int64 = 0
    var limitMB = UsageDatabase.defaultMB
    var oldest: Date?
}

enum UsageError: Error { case database, limit }

/// Confined to the history writer's serial queue. Only the (hour, host, exit)
/// aggregate survives a drain. No per-connection records or request metadata.
final class UsageDatabase {
    static let defaultMB = 50
    static let allowedMB = 1...1024
    private var handle: OpaquePointer?
    private let calendar: Calendar

    init(file: URL, calendar: Calendar = .autoupdatingCurrent) throws {
        self.calendar = calendar
        var parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try parent.setResourceValues(flags)
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
        else { throw UsageError.database }
        sqlite3_busy_timeout(handle, 1000)
        // Return unused pages to the filesystem on commit. Avoid a persistent WAL.
        try exec("""
            PRAGMA auto_vacuum=FULL;
            PRAGMA journal_mode=DELETE;
            PRAGMA secure_delete=ON;
            PRAGMA temp_store=MEMORY;
            CREATE TABLE IF NOT EXISTS usage (
                hour INTEGER NOT NULL, host TEXT NOT NULL, exit TEXT NOT NULL,
                down INTEGER NOT NULL, up INTEGER NOT NULL, last_minute INTEGER NOT NULL,
                PRIMARY KEY(hour,host,exit)
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, mb INTEGER NOT NULL);
            INSERT OR IGNORE INTO settings VALUES(1,\(Self.defaultMB));
            """)
    }

    deinit { sqlite3_close(handle) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw UsageError.database }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw UsageError.database
        }
        return statement
    }

    private func bind(_ text: String, at index: Int32, to statement: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, index, text, -1, transient) == SQLITE_OK else { throw UsageError.database }
    }

    private func scalar(_ sql: String) throws -> Int64 {
        let st = try prepare(sql)
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW else { throw UsageError.database }
        return sqlite3_column_int64(st, 0)
    }

    private func transaction(_ operation: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try operation()
            try prune()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func setLimit(_ mb: Int) throws {
        guard Self.allowedMB.contains(mb) else { throw UsageError.limit }
        try transaction { try exec("UPDATE settings SET mb=\(mb) WHERE id=1") }
    }

    func clear() throws { try transaction { try exec("DELETE FROM usage") } }

    private func prune() throws {
        let pages = try scalar("SELECT mb FROM settings WHERE id=1") * 1_000_000 / scalar("PRAGMA page_size")
        // FULL vacuum truncates the freelist at commit. Trim in chronological
        // batches, even when a single busy hour exceeds the entire budget.
        while true {
            let excess = try scalar("PRAGMA page_count") - scalar("PRAGMA freelist_count") - pages
            guard excess > 0 else { return }
            let count = min(65536, max(64, excess * 16))
            try exec("""
                DELETE FROM usage WHERE (hour,host,exit) IN (
                    SELECT hour,host,exit FROM usage ORDER BY hour,last_minute,host,exit LIMIT \(count)
                )
                """)
            guard sqlite3_changes(handle) > 0 else { throw UsageError.limit }
        }
    }

    func append(_ rows: [UsageDelta]) throws {
        guard !rows.isEmpty else { return }
        let st = try prepare("""
            INSERT INTO usage(hour,host,exit,down,up,last_minute) VALUES(?,?,?,?,?,?)
            ON CONFLICT(hour,host,exit) DO UPDATE SET
                down=down+excluded.down, up=up+excluded.up, last_minute=max(last_minute,excluded.last_minute)
            """)
        defer { sqlite3_finalize(st) }
        try transaction {
            var hours: [Int64: Int64] = [:]
            for row in rows {
                let hour: Int64
                if let cached = hours[row.minute] {
                    hour = cached
                } else {
                    let date = Date(timeIntervalSince1970: Double(row.minute) * 60)
                    guard let start = calendar.dateInterval(of: .hour, for: date)?.start else { throw UsageError.database }
                    hour = Int64(start.timeIntervalSince1970)
                    hours[row.minute] = hour
                }
                sqlite3_reset(st)
                sqlite3_bind_int64(st, 1, hour)
                try bind(row.host, at: 2, to: st)
                try bind(row.exit, at: 3, to: st)
                sqlite3_bind_int64(st, 4, row.downloadBytes)
                sqlite3_bind_int64(st, 5, row.uploadBytes)
                sqlite3_bind_int64(st, 6, row.minute)
                guard sqlite3_step(st) == SQLITE_DONE else { throw UsageError.database }
            }
        }
    }

    func report(_ filter: UsageFilter, now: Date = Date()) throws -> UsageReport {
        var report = UsageReport()
        report.diskBytes = try scalar("PRAGMA page_count") * scalar("PRAGMA page_size")
        report.limitMB = Int(try scalar("SELECT mb FROM settings WHERE id=1"))
        let first = try scalar("SELECT MIN(hour) FROM usage")
        if first > 0 { report.oldest = Date(timeIntervalSince1970: Double(first)) }
        let today = calendar.startOfDay(for: now)
        let start: Date
        switch filter.period {
        case .today: start = today
        case .week: start = calendar.date(byAdding: .day, value: -6, to: today)!
        case .month: start = calendar.date(byAdding: .day, value: -29, to: today)!
        case .all: start = calendar.startOfDay(for: min(today, report.oldest ?? today))
        }
        let end = calendar.date(byAdding: .day, value: 1, to: today)!
        let search = filter.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let predicate = """
            WHERE hour>=?1 AND hour<?2 AND (?3='' OR exit=?3)
              AND (?4='' OR instr(CASE WHEN host='' THEN '未识别域名' ELSE host END,?4)>0)
            """
        func query(_ sql: String, row: (OpaquePointer) -> Void) throws {
            let st = try prepare(sql)
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int64(st, 1, Int64(start.timeIntervalSince1970))
            sqlite3_bind_int64(st, 2, Int64(end.timeIntervalSince1970))
            try bind(filter.exit?.rawValue ?? "", at: 3, to: st)
            try bind(search, at: 4, to: st)
            while true {
                switch sqlite3_step(st) {
                case SQLITE_ROW: row(st)
                case SQLITE_DONE: return
                default: throw UsageError.database
                }
            }
        }

        let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
        let unit: Calendar.Component = filter.period == .today ? .hour : days <= 31 ? .day : days <= 1096 ? .month : .year
        var series: [Date: UsageBytes] = [:]
        try query("SELECT hour,sum(down),sum(up) FROM usage \(predicate) GROUP BY hour") { st in
            let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(st, 0)))
            let key = calendar.dateInterval(of: unit, for: date)!.start
            let bytes = UsageBytes(down: sqlite3_column_int64(st, 1), up: sqlite3_column_int64(st, 2))
            series[key] = (series[key] ?? UsageBytes()) + bytes
            report.total = report.total + bytes
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = unit == .hour ? "HH:mm" : unit == .day ? "M/d" : unit == .month ? "yy/MM" : "yyyy"
        var cursor = calendar.dateInterval(of: unit, for: start)!.start
        while cursor < end {
            report.buckets.append(.init(id: cursor, label: formatter.string(from: cursor), bytes: series[cursor] ?? UsageBytes()))
            cursor = calendar.date(byAdding: unit, value: 1, to: cursor)!
        }

        try query("""
            SELECT host,exit,sum(down),sum(up),count(*) OVER (),max(sum(down+up)) OVER ()
            FROM usage \(predicate) GROUP BY host,exit
            ORDER BY sum(down+up) DESC,host,exit LIMIT \(UsageFilter.pageSize) OFFSET \(filter.page * UsageFilter.pageSize)
            """) { st in
                let host = String(cString: sqlite3_column_text(st, 0))
                let exit = UsageExit(rawValue: String(cString: sqlite3_column_text(st, 1))) ?? .other
                report.rows.append(.init(host: host, exit: exit,
                                         bytes: UsageBytes(down: sqlite3_column_int64(st, 2), up: sqlite3_column_int64(st, 3))))
                report.count = Int(sqlite3_column_int64(st, 4))
                report.peak = sqlite3_column_int64(st, 5)
            }
        return report
    }
}
