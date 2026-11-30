import Foundation

enum HackerTubeSort: String, CaseIterable, Identifiable, Codable, Sendable {
    case recommended = "hn", recent = "recent", uploaded = "date"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recommended: return "Most Recommended"
        case .recent: return "Recently Recommended"
        case .uploaded: return "Upload Date"
        }
    }
}

struct HackerTubePage: Codable, Sendable {
    var videos: [Video]
    var nextOffset: Int?
    var notice: String?

    static func decode(_ data: Data, offset: Int, pageSize: Int) throws -> Self {
        struct Entry: Decodable {
            var vid: String
            var title: String
            var channel: String
            var published: String?
            var duration_s: Double?
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        let date = ISO8601DateFormatter()
        var seen = Set<String>()
        let videos = entries.compactMap { entry -> Video? in
            guard VideoLink.isVideoID(entry.vid), seen.insert(entry.vid).inserted else { return nil }
            // Use factual metadata only. Catalog summaries are AI-written and
            // must never become evidence for our video-content classifier.
            return Video(id: entry.vid, title: entry.title, channelName: entry.channel,
                         publishedAt: entry.published.flatMap { date.date(from: $0) },
                         thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(entry.vid)/hqdefault.jpg"), duration: entry.duration_s)
        }
        return Self(videos: videos, nextOffset: entries.count >= pageSize ? offset + entries.count : nil)
    }
}

actor HackerTubeService {
    static let shared = HackerTubeService()
    static let pageSize = 24
    private let session: URLSession
    private let cache: LocalCache
    private let work = SharedWork<HackerTubePage>()

    init(session: URLSession? = nil, directory: URL = URL.cachesDirectory.appendingPathComponent("GlassTube/HackerTube")) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false; config.httpCookieAcceptPolicy = .never
        self.session = session ?? URLSession(configuration: config)
        cache = LocalCache(directory: directory, limit: 20)
    }
    func page(offset: Int, sort: HackerTubeSort, force: Bool = false) async throws -> HackerTubePage {
        let key = "\(sort.rawValue):\(offset)"
        return try await work.value(for: key + (force ? ":refresh" : "")) {
            try await self.fetch(offset: offset, sort: sort, force: force, key: key)
        }
    }
    private func fetch(offset: Int, sort: HackerTubeSort, force: Bool, key: String) async throws -> HackerTubePage {
        let cached = cache.read(key, as: HackerTubePage.self)
        if !force, let cached, cached.isFresh() { return cached.value }
        do {
            var url = URLComponents(string: "https://hackertube.org/api/list")!
            url.queryItems = [URLQueryItem(name: "offset", value: String(max(0, offset))), URLQueryItem(name: "n", value: String(Self.pageSize)), URLQueryItem(name: "sort", value: sort.rawValue)]
            let (data, response) = try await session.data(from: url.url!)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  response.url?.host == "hackertube.org" else { throw GlassTubeError.message("HackerTube is unavailable. Try again later.") }
            let page = try HackerTubePage.decode(data, offset: offset, pageSize: Self.pageSize)
            cache.write(page, key: key, ttl: 6 * 3600)
            return page
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let cached, Date().timeIntervalSince(cached.savedAt) < 7 * 86400 {
                var page = cached.value; page.notice = "Showing saved HackerTube videos. \(error.localizedDescription)"; return page
            }
            throw error
        }
    }
    func clearCache() { cache.clear() }
}
