import Foundation
import CryptoKit

struct CachedValue<Value: Codable>: Codable {
    let value: Value
    let savedAt: Date
    let expiresAt: Date
    func isFresh(at date: Date = Date()) -> Bool { date < expiresAt }
}

struct LocalCache {
    let directory: URL
    let limit: Int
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
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let item = CachedValue(value: value, savedAt: now, expiresAt: now.addingTimeInterval(ttl))
        if let data = try? JSONEncoder().encode(item) { try? data.write(to: path(key), options: .atomic) }
        prune()
    }
    private func prune() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles).filter({ $0.pathExtension == "json" }), files.count > limit else { return }
        let sorted = files.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for file in sorted.dropFirst(limit) { try? FileManager.default.removeItem(at: file) }
    }
    func clear() { try? FileManager.default.removeItem(at: directory) }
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
