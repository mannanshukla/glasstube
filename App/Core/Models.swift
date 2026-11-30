import Foundation

struct Channel: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var name: String
    var addedAt = Date()
    var avatarURL: URL?
    var url: URL { URL(string: "https://www.youtube.com/channel/\(id)")! }

    mutating func updateProfile(from channel: Channel) {
        guard channel.id == id else { return }
        name = channel.name
        if let avatar = channel.avatarURL { avatarURL = avatar }
    }
}

struct Video: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var channelName: String
    var channelID: String?
    var publishedAt: Date?
    var thumbnailURL: URL?
    var duration: Double?
    var sourceURL: URL?
    var summary: String?
    var isYouTube: Bool { sourceURL == nil }
    var url: URL { resolvedSourceURL() ?? URL(string: "https://www.youtube.com/watch?v=\(id)")! }

    // iOS changes container identifiers during reinstalls/restores. App-owned
    // media keeps its filename; never persist an assumption about that root.
    func resolvedSourceURL(applicationSupport: URL = .applicationSupportDirectory) -> URL? {
        guard let sourceURL, sourceURL.isFileURL else { return sourceURL }
        let parent = sourceURL.standardizedFileURL.deletingLastPathComponent().pathComponents
        guard Array(parent.suffix(4)) == ["Library", "Application Support", "GlassTube", "Media"] else { return sourceURL }
        return applicationSupport.appendingPathComponent("GlassTube/Media", isDirectory: true).appendingPathComponent(sourceURL.lastPathComponent)
    }

    static func youtube(_ id: String) -> Video {
        Video(id: id, title: "YouTube video", channelName: "", thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"))
    }
}

struct WatchRecord: Codable, Identifiable, Sendable {
    var video: Video
    var watchedAt: Date
    var position: Double
    var duration: Double
    var watchedSeconds: Double?
    var id: String { video.id }
    var engagement: Double { min(1, max(0, (watchedSeconds ?? min(position, 60)) / max(1, duration))) }
    var isComplete: Bool { engagement >= 0.8 }
}

enum FeedbackKind: String, Codable, Sendable { case moreLikeThis, notInterested }
struct VideoFeedback: Codable, Sendable {
    var video: Video
    var kind: FeedbackKind
    var date = Date()
}

struct LibraryData: Codable, Sendable {
    var channels: [Channel] = []
    var feed: [Video] = []
    var saved: [Video] = []
    var history: [WatchRecord] = []
    var sponsorBlockEnabled = false
    var lastRefresh: Date?
    var feedback: [String: VideoFeedback] = [:]
    var imported: [Video] = []
    var recommendationsEnabled = false
    var subscriptionFeedDefaultApplied = true
    var backgroundPlayback = true
    var preferredResolution = 1080
    var playbackSpeed = 1.0
    var recommendationResetAt: Date?
    var interests = ""
    var adaptiveQuality = true
    var hideSyntheticContent = true
    var blockedChannels: [String: Channel] = [:]
    var contentOverrides: [String: ContentOverride] = [:]
    var impressions: [String: VideoImpression] = [:]
    var importedSubscriptionBatches: [String] = []
    var playlists: [SavedPlaylist] = []

    init() {}
    enum CodingKeys: String, CodingKey {
        case channels, feed, saved, history, sponsorBlockEnabled, lastRefresh, feedback, imported
        case recommendationsEnabled, backgroundPlayback, preferredResolution, playbackSpeed, recommendationResetAt, interests
        case adaptiveQuality, hideSyntheticContent, blockedChannels, contentOverrides, impressions, importedSubscriptionBatches
        case subscriptionFeedDefaultApplied, playlists
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channels = try c.decodeIfPresent([Channel].self, forKey: .channels) ?? []
        feed = try c.decodeIfPresent([Video].self, forKey: .feed) ?? []
        saved = try c.decodeIfPresent([Video].self, forKey: .saved) ?? []
        history = try c.decodeIfPresent([WatchRecord].self, forKey: .history) ?? []
        sponsorBlockEnabled = try c.decodeIfPresent(Bool.self, forKey: .sponsorBlockEnabled) ?? false
        lastRefresh = try c.decodeIfPresent(Date.self, forKey: .lastRefresh)
        feedback = try c.decodeIfPresent([String: VideoFeedback].self, forKey: .feedback) ?? [:]
        imported = try c.decodeIfPresent([Video].self, forKey: .imported) ?? []
        recommendationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .recommendationsEnabled) ?? false
        subscriptionFeedDefaultApplied = try c.decodeIfPresent(Bool.self, forKey: .subscriptionFeedDefaultApplied) ?? false
        if !subscriptionFeedDefaultApplied { recommendationsEnabled = false; subscriptionFeedDefaultApplied = true }
        backgroundPlayback = try c.decodeIfPresent(Bool.self, forKey: .backgroundPlayback) ?? true
        preferredResolution = try c.decodeIfPresent(Int.self, forKey: .preferredResolution) ?? 1080
        playbackSpeed = try c.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1
        recommendationResetAt = try c.decodeIfPresent(Date.self, forKey: .recommendationResetAt)
        interests = try c.decodeIfPresent(String.self, forKey: .interests) ?? ""
        adaptiveQuality = try c.decodeIfPresent(Bool.self, forKey: .adaptiveQuality) ?? true
        hideSyntheticContent = try c.decodeIfPresent(Bool.self, forKey: .hideSyntheticContent) ?? true
        blockedChannels = try c.decodeIfPresent([String: Channel].self, forKey: .blockedChannels) ?? [:]
        contentOverrides = try c.decodeIfPresent([String: ContentOverride].self, forKey: .contentOverrides) ?? [:]
        impressions = try c.decodeIfPresent([String: VideoImpression].self, forKey: .impressions) ?? [:]
        importedSubscriptionBatches = try c.decodeIfPresent([String].self, forKey: .importedSubscriptionBatches) ?? []
        playlists = try c.decodeIfPresent([SavedPlaylist].self, forKey: .playlists) ?? []
    }
}

enum GlassTubeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
}

enum VideoLink: Equatable {
    case youtube(String)
    case playlist(String)
    case direct(URL)

    static let youtubeHosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "www.youtu.be"]
    static func parse(_ text: String) throws -> Self {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), let host = url.host?.lowercased(), url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else {
            throw GlassTubeError.message("Paste a complete HTTPS video link.")
        }
        if youtubeHosts.contains(host) {
            if url.path == "/playlist" { return .playlist(try PlaylistLink.parse(value)) }
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.first == "shorts" { throw GlassTubeError.message("Shorts are hidden in GlassTube.") }
            let id: String?
            if host == "youtu.be" || host == "www.youtu.be" { id = parts.first }
            else if url.path == "/watch" { id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value }
            else if ["live", "embed"].contains(parts.first ?? "") { id = parts.dropFirst().first }
            else { id = nil }
            guard let id, isVideoID(id) else { throw GlassTubeError.message("This link doesn’t point to a YouTube video.") }
            return .youtube(id)
        }
        guard ["mp4", "m4v", "mov", "mkv", "webm", "m3u8", "mp3", "m4a", "aac", "flac", "ogg"].contains(url.pathExtension.lowercased()) else {
            throw GlassTubeError.message("Use a YouTube link or a direct video or audio file URL.")
        }
        return .direct(url)
    }

    static func isVideoID(_ value: String) -> Bool { value.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil }
    static func isChannelID(_ value: String) -> Bool { value.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil }
}

struct DiskLibrary {
    let url: URL
    func load() throws -> LibraryData {
        guard FileManager.default.fileExists(atPath: url.path) else { return LibraryData() }
        return try JSONDecoder().decode(LibraryData.self, from: Data(contentsOf: url))
    }
    func save(_ library: LibraryData) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(library).write(to: url, options: .atomic)
    }
}

extension Double {
    var playbackTime: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let seconds = Int(self)
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
