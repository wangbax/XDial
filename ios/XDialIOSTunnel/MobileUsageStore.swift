import Foundation

/// The app and extension share only local aggregates. Never read the phone's
/// history switch from a synced profile or include this directory in a backup.
enum MobileUsageStore {
    static var file: URL? {
        #if targetEnvironment(simulator)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        #else
        let base = XDialIdentity.sharedWritableContainerURL()
        #endif
        return base?.appendingPathComponent("TrafficHistory", isDirectory: true)
            .appendingPathComponent("usage.sqlite")
    }

    private static var marker: URL? { file?.deletingLastPathComponent().appendingPathComponent("enabled") }
    static var enabled: Bool { marker.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    static func open() throws -> UsageDatabase {
        guard let file else { throw UsageError.database }
        return try UsageDatabase(file: file)
    }

    static func setEnabled(_ value: Bool) throws {
        guard let marker else { throw UsageError.database }
        if value {
            _ = try open()
            try Data().write(to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if enabled {
            try FileManager.default.removeItem(at: marker)
        }
    }
}
