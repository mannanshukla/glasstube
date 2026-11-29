import Foundation
import CryptoKit

/// Player URLs include a version hash. Reuse only the exact URL, and invalidate on solver failure.
@available(iOS 13.0, watchOS 6.0, tvOS 13.0, macOS 10.15, *)
actor PlayerScriptCache {
    static let shared = PlayerScriptCache()
    private var memory: [URL: String] = [:]
    private var pending: [URL: Task<String, Error>] = [:]
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("GlassTubePlayer", isDirectory: true)
    private func path(_ url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("js")
    }
    func script(for url: URL) async throws -> String {
        if let value = memory[url] { return value }
        if let pending = pending[url] { return try await pending.value }
        let file = path(url)
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(date) < 86400 * 30, let value = try? String(contentsOf: file, encoding: .utf8), value.count > 1000 {
            memory[url] = value; return value
        }
        let task = Task {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200, let text = String(data: data, encoding: .utf8), text.count > 1000, !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else { throw YouTubeKitError.regexMatchError }
            return text
        }
        pending[url] = task
        defer { pending.removeValue(forKey: url) }
        let value = try await task.value
        if memory.count >= 3 { memory.removeAll() }
        memory[url] = value
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? value.write(to: file, atomically: true, encoding: .utf8)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for file in sorted.dropFirst(3) { try? FileManager.default.removeItem(at: file) }
        return value
    }
    func remove(_ url: URL) { memory.removeValue(forKey: url); try? FileManager.default.removeItem(at: path(url)) }
    func clear() { memory.removeAll(); try? FileManager.default.removeItem(at: directory) }
}
