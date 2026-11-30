import Foundation

struct ChannelBrowseContext: Codable, Sendable {
    let clientVersion: String
    let params: String
}

struct VideoContinuation: Codable, Sendable {
    var pending: [Video] = []
    var token: String?
    var clientVersion: String?
    var hasMore: Bool { !pending.isEmpty || (token != nil && clientVersion != nil) }
    var identity: String { (token ?? "") + pending.map(\.id).joined(separator: ",") }
}
struct VideoPage: Sendable {
    var videos: [Video]
    var continuation: VideoContinuation?
}
struct SearchResults: Codable, Sendable {
    let query: String
    let videos: [Video]
    let fetchedAt: Date
    var fromCache = false
    var notice: String?
    var continuation: VideoContinuation?
    var paginationReady: Bool? = true
}
struct VideoComment: Codable, Identifiable, Sendable {
    let id: String
    let author: String
    let text: String
    let published: String
    let likes: String
    let isCreator: Bool
}
struct CommentPage: Codable, Sendable {
    var comments: [VideoComment]
    var continuation: String?
    var clientVersion: String?
    var fetchedAt = Date()
    var fromCache = false
    var notice: String?
}

enum YouTubePages {
    static func objects(_ value: Any, key: String) -> [[String: Any]] {
        if let array = value as? [Any] { return array.flatMap { objects($0, key: key) } }
        guard let dict = value as? [String: Any] else { return [] }
        if let found = dict[key] as? [String: Any] { return [found] }
        return dict.keys.sorted().flatMap { objects(dict[$0]!, key: key) }
    }
    static func text(_ value: Any?) -> String {
        guard let dict = value as? [String: Any] else { return value as? String ?? "" }
        if let simple = dict["simpleText"] as? String { return simple }
        if let content = dict["content"] as? String { return content }
        return (dict["runs"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }
    static func videos(in value: Any) -> [Video] {
        var seen = Set<String>()
        func visit(_ value: Any) -> [Video] {
            if let array = value as? [Any] { return array.flatMap(visit) }
            guard let dict = value as? [String: Any] else { return [] }
            let excluded = ["adSlotRenderer", "promotedSparklesWebRenderer", "promotedVideoRenderer", "reelShelfRenderer", "shortsLockupViewModel", "richShelfRenderer", "inFeedAdLayoutRenderer"]
            if dict.keys.contains(where: { excluded.contains($0) }) { return [] }
            if let v = (dict["videoRenderer"] ?? dict["playlistVideoRenderer"]) as? [String: Any], let id = v["videoId"] as? String, VideoLink.isVideoID(id), seen.insert(id).inserted {
                guard v["isPlayable"] as? Bool != false else { return [] }
                let byline = v["ownerText"] ?? v["longBylineText"] ?? v["shortBylineText"]
                let channelID = objects(byline ?? [:], key: "browseEndpoint").first?["browseId"] as? String
                let thumbs = (v["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                let url = (thumbs?.last?["url"] as? String).flatMap(URL.init(string:))
                let duration = text(v["lengthText"]).split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
                return [Video(id: id, title: text(v["title"]), channelName: text(byline), channelID: channelID, thumbnailURL: url, duration: duration > 0 ? duration : nil)]
            }
            if let v = dict["lockupViewModel"] as? [String: Any] {
                guard v["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = v["contentId"] as? String, VideoLink.isVideoID(id), seen.insert(id).inserted else { return [] }
                let meta = objects(v["metadata"] ?? [:], key: "lockupMetadataViewModel").first ?? [:]
                let thumbnail = objects(v["contentImage"] ?? [:], key: "thumbnailViewModel").first ?? [:]
                let sources = (thumbnail["image"] as? [String: Any])?["sources"] as? [[String: Any]]
                let durationText = objects(thumbnail, key: "thumbnailBadgeViewModel").first?["text"] as? String ?? ""
                let duration = durationText.split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
                return [Video(id: id, title: text(meta["title"]), channelName: "", thumbnailURL: (sources?.last?["url"] as? String).flatMap(URL.init(string:)), duration: duration > 0 ? duration : nil)]
            }
            return dict.keys.sorted().flatMap { visit(dict[$0]!) }
        }
        return visit(value)
    }
    static func search(_ html: String) throws -> [Video] {
        try searchPage(html).videos
    }
    private static func clientVersion(_ html: String) -> String? {
        guard let context = try? WatchPage.object(in: html, after: "\"INNERTUBE_CONTEXT\":") else { return nil }
        return (context["client"] as? [String: Any])?["clientVersion"] as? String
    }
    private static func nextToken(_ value: Any) -> String? {
        objects(value, key: "continuationItemRenderer").compactMap { objects($0["continuationEndpoint"] ?? [:], key: "continuationCommand").first?["token"] as? String }.last
    }
    static func searchPage(_ html: String) throws -> VideoPage {
        let root = try WatchPage.object(in: html, after: "ytInitialData =")
        guard let renderer = objects(root, key: "twoColumnSearchResultsRenderer").first, let primary = renderer["primaryContents"] else {
            throw GlassTubeError.message("YouTube search returned an unexpected page. Try again later.")
        }
        let next = VideoContinuation(token: nextToken(primary), clientVersion: clientVersion(html))
        return VideoPage(videos: videos(in: primary), continuation: next.hasMore ? next : nil)
    }
    static func playlist(_ html: String, expectedID: String) throws -> YouTubePlaylistPage {
        let root = try WatchPage.object(in: html, after: "ytInitialData =")
        let header = objects(root, key: "playlistHeaderRenderer").first
        let legacy = objects(root, key: "playlistVideoListRenderer").first
        guard (header?["playlistId"] as? String ?? legacy?["playlistId"] as? String) == expectedID else {
            throw GlassTubeError.message("This playlist is private, unavailable, or couldn’t be read from YouTube.")
        }
        guard let tab = objects(root["contents"] ?? [:], key: "tabRenderer").first(where: { $0["selected"] as? Bool == true }), let content = tab["content"] else {
            throw GlassTubeError.message("YouTube didn’t return this playlist’s videos.")
        }
        let title = text(objects(root["metadata"] ?? [:], key: "playlistMetadataRenderer").first?["title"] ?? header?["title"])
        let next = VideoContinuation(token: nextToken(content), clientVersion: clientVersion(html))
        return YouTubePlaylistPage(id: expectedID, title: title.isEmpty ? "YouTube Playlist" : title, videos: videos(in: content), continuation: next.hasMore ? next : nil)
    }
    static func channel(_ html: String, expectedID: String) throws -> ParsedFeed {
        let root = try WatchPage.object(in: html, after: "ytInitialData =")
        return try channel(root, expectedID: expectedID, clientVersion: clientVersion(html))
    }
    static func channelResponse(_ data: Data, expectedID: String, context: ChannelBrowseContext) throws -> ParsedFeed {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GlassTubeError.message("YouTube returned an unreadable channel.") }
        return try channel(root, expectedID: expectedID, clientVersion: context.clientVersion)
    }
    private static func channel(_ root: [String: Any], expectedID: String, clientVersion: String?) throws -> ParsedFeed {
        guard let meta = objects(root, key: "channelMetadataRenderer").first, meta["externalId"] as? String == expectedID else { throw GlassTubeError.message("That YouTube channel couldn’t be found.") }
        let thumbnails = (meta["avatar"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
        let avatar = thumbnails.compactMap { item -> URL? in
            guard let text = item["url"] as? String, let url = URL(string: text), url.scheme == "https" else { return nil }
            guard ["yt3.googleusercontent.com", "yt3.ggpht.com"].contains(url.host?.lowercased() ?? "") else { return nil }
            // Channel metadata advertises a 900px image; a 48pt circle only needs 160px.
            return URL(string: text.replacingOccurrences(of: #"=s\d+(?=-|$)"#, with: "=s160", options: .regularExpression))
        }.first
        let channel = Channel(id: expectedID, name: meta["title"] as? String ?? "Channel", avatarURL: avatar)
        let tabs = objects(root, key: "tabRenderer")
        guard let videosTab = tabs.first(where: { ($0["title"] as? String)?.lowercased() == "videos" }) else {
            return ParsedFeed(channel: channel, videos: [])
        }
        guard videosTab["selected"] as? Bool == true, videosTab["content"] != nil else { throw GlassTubeError.message("YouTube didn’t return this channel’s uploads. Try again shortly.") }
        let videos = self.videos(in: videosTab["content"] ?? [:]).map { video in
            var result = video; result.channelID = expectedID; result.channelName = channel.name; return result
        }
        if videos.isEmpty, let grid = objects(videosTab, key: "richGridRenderer").first, let contents = grid["contents"] as? [Any], !contents.isEmpty {
            throw GlassTubeError.message("YouTube returned an unfamiliar channel layout. Try again later.")
        }
        let next = VideoContinuation(pending: Array(videos.dropFirst(20)), token: nextToken(videosTab["content"] ?? [:]), clientVersion: clientVersion)
        let endpoint = (videosTab["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
        var context: ChannelBrowseContext?
        if let clientVersion, let params = endpoint?["params"] as? String, !params.isEmpty,
           endpoint?["browseId"] as? String == expectedID {
            context = ChannelBrowseContext(clientVersion: clientVersion, params: params)
        }
        return ParsedFeed(channel: channel, videos: Array(videos.prefix(20)), continuation: next.hasMore ? next : nil, browseContext: context)
    }
    static func videoContinuation(_ data: Data, clientVersion: String) throws -> VideoPage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GlassTubeError.message("YouTube returned an unreadable page.") }
        let responses = root["onResponseReceivedActions"] ?? root["onResponseReceivedCommands"] ?? root["onResponseReceivedEndpoints"]
        let actions = objects(responses ?? [], key: "appendContinuationItemsAction") + objects(responses ?? [], key: "reloadContinuationItemsCommand")
        let items = actions.flatMap { $0["continuationItems"] as? [[String: Any]] ?? [] }
        guard !actions.isEmpty else { throw GlassTubeError.message("YouTube couldn’t load the next page. Try again.") }
        // A page-level token only; nested shelves can have their own unrelated continuations.
        let token = items.compactMap { $0["continuationItemRenderer"] }.compactMap { nextToken(["continuationItemRenderer": $0]) }.last
        let next = VideoContinuation(token: token, clientVersion: clientVersion)
        return VideoPage(videos: videos(in: items), continuation: next.hasMore ? next : nil)
    }
    static func commentSeed(_ html: String) throws -> (token: String?, version: String) {
        let root = try WatchPage.object(in: html, after: "ytInitialData =")
        let context = try WatchPage.object(in: html, after: "\"INNERTUBE_CONTEXT\":")
        guard let version = (context["client"] as? [String: Any])?["clientVersion"] as? String else { throw GlassTubeError.message("Comments couldn’t be loaded from this page.") }
        let section = objects(root, key: "itemSectionRenderer").first { $0["sectionIdentifier"] as? String == "comment-item-section" }
        let token = section.flatMap { objects($0["contents"] ?? [], key: "continuationCommand").first?["token"] as? String }
        return (token, version)
    }
    static func comments(_ data: Data, clientVersion: String) throws -> CommentPage {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["onResponseReceivedEndpoints"] != nil else { throw GlassTubeError.message("YouTube didn’t return comments for this video.") }
        let entities = objects(root, key: "commentEntityPayload")
        var seen = Set<String>()
        var comments: [VideoComment] = entities.compactMap { entity in
            guard let p = entity["properties"] as? [String: Any], let id = p["commentId"] as? String, seen.insert(id).inserted else { return nil }
            let a = entity["author"] as? [String: Any] ?? [:]
            let t = entity["toolbar"] as? [String: Any] ?? [:]
            let name = a["displayName"] as? String ?? ""
            return VideoComment(id: id, author: name.isEmpty ? "YouTube user" : name, text: text(p["content"]), published: p["publishedTime"] as? String ?? "", likes: t["likeCountNotliked"] as? String ?? t["likeCountA11y"] as? String ?? "", isCreator: a["isCreator"] as? Bool ?? false)
        }
        if comments.isEmpty {
            comments = objects(root, key: "commentRenderer").compactMap { c in
                guard let id = c["commentId"] as? String, seen.insert(id).inserted else { return nil }
                return VideoComment(id: id, author: text(c["authorText"]), text: text(c["contentText"]), published: text(c["publishedTimeText"]), likes: text(c["voteCount"]), isCreator: c["authorIsChannelOwner"] as? Bool ?? false)
            }
        }
        // Only the page-level continuation; never accidentally follow a reply thread.
        let actions = objects(root["onResponseReceivedEndpoints"] ?? [], key: "reloadContinuationItemsCommand") + objects(root["onResponseReceivedEndpoints"] ?? [], key: "appendContinuationItemsAction")
        let items = actions.flatMap { $0["continuationItems"] as? [[String: Any]] ?? [] }
        let next = items.compactMap { $0["continuationItemRenderer"] }.compactMap { objects($0, key: "continuationCommand").first?["token"] as? String }.last
        return CommentPage(comments: comments, continuation: next, clientVersion: clientVersion)
    }
}
