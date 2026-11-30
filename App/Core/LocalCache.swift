import Foundation
import CryptoKit

struct CachedValue<Value: Codable>: Codable {
    let value: Value
    let savedAt: Date
    let expiresAt: Date
    func isFresh(at date: Date = Date()) -> Bool { date < expiresAt }
}

struct LocalCache: Sendable {
    let directory: URL
    let limit: Int
    private let maintenance = CacheMaintenance()
    init(directory: URL = URL.cachesDirectory.appendingPathComponent("GlassTube", isDirectory: true), limit: Int = 300) { self.directory = directory; self.limit = max(1, limit) }
    func path(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("json")
    }
    func read<T: Codable>(_ key: String, as type: T.Type) -> CachedValue<T>? {
        guard let data = try? Data(contentsOf: path(key)) else { return nil }
        return try? JSONDecoder().decode(CachedValue<T>.self, from: data)
    }
    func write<T: Codable>(_ value: T, key: String, ttl: TimeInterval, now: Date = Date()) {
        let item = CachedValue(value: value, savedAt: now, expiresAt: now.addingTimeInterval(ttl))
        guard let data = try? JSONEncoder().encode(item) else { return }
        maintenance.write(data, to: path(key), directory: directory, limit: limit)
    }
    func clear() { maintenance.clear(directory) }
}

/// One bounded index per cache owner. Copies share the lock and index. Rescan
/// periodically for external cache cleanup, rather than once per video write.
private final class CacheMaintenance: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Date] = [:]
    private var lastScan = Date.distantPast

    func write(_ data: Data, to url: URL, directory: URL, limit: Int) {
        lock.lock(); defer { lock.unlock() }
        let now = Date(), manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if now.timeIntervalSince(lastScan) >= 60 {
                let contents = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
                files = Dictionary(uniqueKeysWithValues: contents.filter { $0.pathExtension == "json" }.map {
                    ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                })
                lastScan = now
            }
            try data.write(to: url, options: .atomic)
            files[url.lastPathComponent] = now
            while files.count > limit, let oldest = files.min(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value })?.key {
                try? manager.removeItem(at: directory.appendingPathComponent(oldest))
                files.removeValue(forKey: oldest)
            }
        } catch { lastScan = .distantPast }
    }
    func clear(_ directory: URL) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
        files = [:]; lastScan = .distantPast
    }
}

enum StreamExpiry {
    static func date(for urls: [URL], now: Date = Date()) -> Date {
        let expirations = urls.compactMap { url -> Date? in
            guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "expire" })?.value, let seconds = Double(value), seconds.isFinite else { return nil }
            return Date(timeIntervalSince1970: seconds).addingTimeInterval(-120)
        }
        return ([now.addingTimeInterval(900)] + expirations).min()!
    }
}
