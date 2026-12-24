import Combine
import Foundation

/// All reads, writes, capacity changes and clears use one FIFO, including
/// the last batch from a stopped engine. The panel does not own the writer.
@MainActor
final class UsageHistory: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var error: String?

    private let queue = DispatchQueue(label: "XDial.Usage", qos: .utility)
    private let file: URL
    private let database: Store

    private final class Store: @unchecked Sendable {
        // Only accessed from queue.
        var open: UsageDatabase?
        func db(_ file: URL) throws -> UsageDatabase {
            if let open { return open }
            let db = try UsageDatabase(file: file)
            open = db
            return db
        }
    }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "XDial Personal/Usage/history.sqlite")) {
        self.file = file
        database = Store()
    }

    func collect(_ batch: String) {
        guard batch != "[]" else { return }
        write(failure: "本次流量未能保存，请检查磁盘空间。") { db in
            try db.append(JSONDecoder().decode([UsageDelta].self, from: Data(batch.utf8)))
        }
    }

    func resize(_ mb: Int) {
        write(failure: "未能修改容量上限。") { try $0.setLimit(mb) }
    }

    func clear() {
        write(failure: "未能清空流量历史。") { try $0.clear() }
    }

    private func write(failure: String, _ operation: @escaping @Sendable (UsageDatabase) throws -> Void) {
        queue.async { [database, file] in
            do {
                try operation(database.db(file))
                DispatchQueue.main.async { self.revision += 1 }
            } catch {
                DispatchQueue.main.async { self.error = failure }
            }
        }
    }

    func read(_ filter: UsageFilter) async throws -> UsageReport {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [database, file] in
                continuation.resume(with: Result { try database.db(file).report(filter) })
            }
        }
    }

    func dismissError() { error = nil }
    func finish() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}
