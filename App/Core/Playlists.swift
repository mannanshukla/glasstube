import Foundation

struct SavedPlaylist: Identifiable, Codable, Sendable {
    var id = UUID().uuidString
    var name: String
    var youtubeID: String?
    var videos: [Video] = []
    var order: [String] = []
    var continuation: VideoContinuation?
    var refreshedAt: Date?
    var isLocal: Bool { youtubeID == nil }
    var hasMore: Bool { continuation?.hasMore == true }
    var url: URL? { youtubeID.flatMap { URL(string: "https://www.youtube.com/playlist?list=\($0)") } }

    mutating func append(_ items: [Video]) {
        var seen = Set(videos.map(\.id))
        videos += items.filter { seen.insert($0.id).inserted }
        if !isLocal {
            let positions = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
            videos.sort { positions[$0.id, default: .max] < positions[$1.id, default: .max] }
        }
    }
    mutating func rememberOrder(_ items: [Video]) {
        var seen = Set(order)
        order += items.map(\.id).filter { seen.insert($0).inserted }
    }
    mutating func move(from offsets: IndexSet, to destination: Int) {
        guard isLocal, destination >= 0, destination <= videos.count, offsets.allSatisfy({ videos.indices.contains($0) }) else { return }
        let moving = offsets.sorted().map { videos[$0] }
        let insertion = destination - offsets.filter { $0 < destination }.count
        videos = videos.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        videos.insert(contentsOf: moving, at: insertion)
    }
}

struct YouTubePlaylistPage: Codable, Sendable {
    let id: String
    let title: String
    var videos: [Video]
    var continuation: VideoContinuation?
}

enum PlaylistLink {
    static func isID(_ value: String) -> Bool {
        value.range(of: #"^(PL|UU|UULF|OLAK5uy_)[A-Za-z0-9_-]{10,100}$"#, options: .regularExpression) != nil
    }
    static func parse(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if isID(value) { return value }
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, VideoLink.youtubeHosts.contains(url.host?.lowercased() ?? ""),
              ["/playlist", "/watch"].contains(url.path),
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value, isID(id) else {
            throw GlassTubeError.message("Paste a public or unlisted YouTube playlist link. Private playlists and mixes require a YouTube account.")
        }
        return id
    }
}

enum PlaybackQueueSource: Equatable {
    case playlist(String), hackerTube(HackerTubeSort)
}

struct PlaybackQueue {
    var title: String
    var source: PlaybackQueueSource?
    private(set) var videos: [Video] = []
    private(set) var index = 0
    var current: Video? { videos.indices.contains(index) ? videos[index] : nil }
    var hasNext: Bool { index + 1 < videos.count }
    var hasPrevious: Bool { index > 0 }

    init(title: String, videos: [Video], startingAt id: String, source: PlaybackQueueSource? = nil) {
        self.title = title; self.source = source
        append(videos)
        index = self.videos.firstIndex(where: { $0.id == id }) ?? 0
    }
    mutating func append(_ items: [Video]) {
        var seen = Set(videos.map(\.id))
        videos += items.filter { seen.insert($0.id).inserted }
    }
    @discardableResult mutating func select(_ id: String) -> Video? {
        guard let index = videos.firstIndex(where: { $0.id == id }) else { return nil }
        self.index = index
        return current
    }
    @discardableResult mutating func next() -> Video? {
        guard hasNext else { return nil }; index += 1; return current
    }
    @discardableResult mutating func previous() -> Video? {
        guard hasPrevious else { return nil }; index -= 1; return current
    }
    @discardableResult mutating func next(where allowed: (Video) -> Bool) -> Video? {
        guard let next = videos.indices.dropFirst(index + 1).first(where: { allowed(videos[$0]) }) else { return nil }
        index = next; return current
    }
    @discardableResult mutating func previous(where allowed: (Video) -> Bool) -> Video? {
        guard let previous = videos.indices.prefix(index).reversed().first(where: { allowed(videos[$0]) }) else { return nil }
        index = previous; return current
    }
}
