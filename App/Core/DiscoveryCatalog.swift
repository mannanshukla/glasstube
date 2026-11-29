import Foundation

struct DiscoveryTopic: Identifiable, Sendable {
    let id: String
    let name: String
    let queries: [String]
    let keywords: String
    let creators: [String]
}

enum DiscoveryCatalog {
    // These are topic seeds, not a list of approved or supposedly AI-free creators.
    // Only these public search phrases leave the device, never the user's prose.
    static let topics: [DiscoveryTopic] = [
        .init(id: "cars", name: "Cars", queries: ["unusual cars detailed review", "classic car restoration engineering"], keywords: "car cars automotive driving restoration engine", creators: ["Doug DeMuro", "corsicar", "Kennan Rolsen", "Random Rebuilds", "Nick Roshon", "BackroadCruising"]),
        .init(id: "computing", name: "Computing", queries: ["computer science systems programming explained", "retro computer restoration linux"], keywords: "computer computers computing software programming linux code hardware", creators: ["Mental Outlaw", "Luke Smith", "Jacob Sorber", "bigboxSWE", "Caleb Writes Code", "NCommander", "clabretro", "Rutgers Student Linux User Group"]),
        .init(id: "science", name: "Science", queries: ["mathematics visual explanation", "machine learning research paper explained"], keywords: "math mathematics science research physics machine learning artificial intelligence", creators: ["ritvikmath", "Yannic Kilcher", "Trelis Research", "The Science Elf", "Animagraffs"]),
        .init(id: "games", name: "Games", queries: ["video game history documentary", "retro gaming hardware deep dive"], keywords: "game games gaming retro nintendo console", creators: ["Scott The Woz", "Modern Vintage Gamer", "Gaming Historian", "Tama Hero", "Green Ham Gaming"]),
        .init(id: "fitness", name: "Fitness", queries: ["strength training exercise science", "calisthenics mobility technique"], keywords: "fitness lifting strength health training exercise calisthenics bodybuilding", creators: ["Hybrid Calisthenics", "Jeff Nippard", "Natural Hypertrophy", "trainer winny", "The Sprint Project", "Intellectual Meathead"]),
        .init(id: "food", name: "Food", queries: ["cooking technique food science", "home cooking recipe explained"], keywords: "food cooking recipe kitchen baking", creators: ["Internet Shaquille", "Extranet Shaquille", "Rajiv Surendra"]),
        .init(id: "japan", name: "Japan", queries: ["Japanese listening conversation daily life", "Japan neighborhood walking tour"], keywords: "japan japanese language learning travel walking 日本 日本語", creators: ["Dogen", "Japanese Ammo with Misa", "もしもしゆうすけ", "Rambalac", "KONBINI CONFESSIONS"]),
        .init(id: "design", name: "Design", queries: ["user interface design critique", "street photography composition technique"], keywords: "design interface photography camera style fashion art", creators: ["Juxtopposed", "RICOH GR Photography", "snappiness", "Tim Dessaint", "charusharu"]),
        .init(id: "history", name: "History & Society", queries: ["urban planning transit documentary", "history geography culture explained"], keywords: "history geography politics society cities transit trains urban planning", creators: ["Alan Fisher", "J.J. McCullough", "Predictive History", "Peter Brook", "Aidan Millward"]),
        .init(id: "business", name: "Business", queries: ["business strategy case study documentary", "economics industry analysis"], keywords: "business economics industry strategy finance companies", creators: ["Modern MBA", "Varun Rana"]),
        .init(id: "technology", name: "Technology", queries: ["smartphone long term review", "repairable technology electronics review"], keywords: "technology tech phones smartphone electronics gadgets", creators: ["MrMobile [Michael Fisher]", "Jose Briones - Dumbphone Reviews"]),
        .init(id: "mind", name: "Mind & Philosophy", queries: ["psychology attention motivation lecture", "philosophy practical life discussion"], keywords: "mind psychology philosophy motivation meditation mental wellbeing", creators: ["HealthyGamerGG", "Edwin Bryant Official", "Nero Knowledge"])
    ]

    static func queries(library: LibraryData, topicID: String?, day: Int = Int(Date().timeIntervalSince1970 / 86400)) -> [String] {
        if let topicID, let topic = topics.first(where: { $0.id == topicID }) { return topic.queries }
        let interest = RecommendationRanker.tokens(library.interests)
        let channelNames = Set(library.channels.map { $0.name.lowercased() })
        let history = library.history.filter { ($0.watchedSeconds ?? 0) >= 30 && $0.watchedAt > (library.recommendationResetAt ?? .distantPast) }.prefix(30)
        let watched = RecommendationRanker.tokens(history.map { $0.video.title }.joined(separator: " "))
        let offset = abs(day % topics.count)
        let ordered = topics.enumerated().sorted { left, right in
            func affinity(_ topic: DiscoveryTopic) -> Int {
                let words = RecommendationRanker.tokens(topic.keywords)
                return interest.intersection(words).count * 8 + min(3, topic.creators.filter { channelNames.contains($0.lowercased()) }.count) * 2 + min(3, watched.intersection(words).count)
            }
            let a = affinity(left.element), b = affinity(right.element)
            return a == b ? (left.offset + offset) % topics.count < (right.offset + offset) % topics.count : a > b
        }.map(\.element)
        var chosen = Array(ordered.prefix(3))
        // One rotating topic broadens the candidate pool; relevance still determines rank.
        let unexplored = ordered.dropFirst(3)
        if !unexplored.isEmpty { chosen.append(Array(unexplored)[abs(day % unexplored.count)]) }
        let first = abs(day % 2)
        return chosen.map { $0.queries[first] } + chosen.map { $0.queries[1 - first] }
    }
}

struct DiscoverySource: Codable, Sendable {
    let query: String
    var started = false
    var continuation: VideoContinuation?
    var hasMore: Bool { !started || continuation?.hasMore == true }
}

struct DiscoverySnapshot: Codable, Sendable {
    var videos: [Video] = []
    var sources: [DiscoverySource]
    var nextSource = 0
    var updatedAt = Date()
    var hasMore: Bool { sources.contains(where: \.hasMore) }

    mutating func merge(_ result: SearchResults, at index: Int) {
        var seen = Set(videos.map(\.id))
        videos += result.videos.filter { seen.insert($0.id).inserted }
        sources[index].started = true
        sources[index].continuation = result.continuation
        nextSource = (index + 1) % max(1, sources.count)
        updatedAt = Date()
    }
}

actor DiscoveryLoader {
    private let service: YouTubeService
    private let cache: LocalCache
    init(service: YouTubeService, cacheDirectory: URL = URL.cachesDirectory.appendingPathComponent("GlassTube/Discover")) {
        self.service = service; cache = LocalCache(directory: cacheDirectory, limit: 10)
    }
    func cached(_ key: String) -> CachedValue<DiscoverySnapshot>? { cache.read(key, as: DiscoverySnapshot.self) }
    func clear() { cache.clear() }
    func next(_ previous: DiscoverySnapshot, key: String, force: Bool = false) async throws -> DiscoverySnapshot {
        guard !previous.sources.isEmpty else { return previous }
        for offset in previous.sources.indices {
            let index = (previous.nextSource + offset) % previous.sources.count
            let source = previous.sources[index]
            guard source.hasMore else { continue }
            let result: SearchResults
            if source.started {
                result = try await service.moreSearch(SearchResults(query: source.query, videos: previous.videos, fetchedAt: previous.updatedAt, continuation: source.continuation))
            } else { result = try await service.search(source.query, force: force) }
            try Task.checkCancellation()
            var next = previous
            next.merge(result, at: index)
            var saved = next
            saved.videos = Array(saved.videos.prefix(300))
            cache.write(saved, key: key, ttl: 6 * 3600)
            return next
        }
        return previous
    }
}
