import Foundation

enum YouTubeRequestError: LocalizedError {
    case http(Int, String)
    var errorDescription: String? {
        switch self {
        case .http(404, let resource): return "\(resource) wasn’t found on YouTube (404)."
        case .http(403, _): return "YouTube refused this request (403). Try again later or on another connection."
        case .http(429, _): return "YouTube is limiting requests (429). Wait a few minutes before trying again."
        case .http(let code, let resource): return "\(resource) is unavailable from YouTube (\(code)). Try again shortly."
        }
    }
}

struct YouTubeConnectionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

actor YouTubeService {
    private static let channelURL: URL = {
        // Partial responses omit tracking, menus, animation, and website chrome.
        // Keep exactly the card data and continuations consumed by YouTubePages.
        let videos = "videoRenderer(videoId,title,lengthText,thumbnail,ownerText,longBylineText,shortBylineText),lockupViewModel(contentId,contentType,metadata(lockupMetadataViewModel(title)),contentImage(thumbnailViewModel(image(sources(url)),overlays(thumbnailBottomOverlayViewModel(badges(thumbnailBadgeViewModel(text)))))))"
        let items = "contents(continuationItemRenderer(continuationEndpoint(continuationCommand(token))),richItemRenderer(content(\(videos))))"
        let tabs = "tabs(tabRenderer(title,selected,endpoint(browseEndpoint(browseId,params)),content(richGridRenderer(\(items)))))"
        var url = URLComponents(string: "https://www.youtube.com/youtubei/v1/browse")!
        url.queryItems = [URLQueryItem(name: "prettyPrint", value: "false"), URLQueryItem(name: "fields", value: "metadata(channelMetadataRenderer(externalId,title,avatar(thumbnails(url)))),contents(twoColumnBrowseResultsRenderer(\(tabs)))")]
        return url.url!
    }()
    private let session: URLSession
    private let metadataCache: LocalCache
    private let searchCache: LocalCache
    private let commentCache: LocalCache
    private let requestCache: LocalCache
    private let channelCache: LocalCache
    private let playlistCache: LocalCache
    private let scheduler: RequestScheduler
    private let profileWork = SharedWork<Channel>()
    private(set) var cooldownUntil: Date?
    private var pages: [String: (html: String, date: Date)] = [:]

    init(session: URLSession? = nil, cacheDirectory: URL = URL.cachesDirectory.appendingPathComponent("GlassTube", isDirectory: true), scheduler: RequestScheduler = RequestScheduler()) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 3
        self.session = session ?? URLSession(configuration: configuration)
        self.scheduler = scheduler
        metadataCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Metadata"), limit: 1200)
        searchCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Search"), limit: 20)
        commentCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Comments"), limit: 30)
        requestCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Requests"), limit: 1)
        channelCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Channels"), limit: 200)
        playlistCache = LocalCache(directory: cacheDirectory.appendingPathComponent("Playlists"), limit: 30)
        cooldownUntil = requestCache.read("cooldown", as: Date.self)?.value
    }

    func holdBackground(_ id: UUID) async { await scheduler.holdBackground(id) }
    func resumeBackground(_ id: UUID) async { await scheduler.resumeBackground(id) }

    private func data(at url: URL, resource: String, body: Data? = nil, priority: RequestPriority = .interactive) async throws -> Data {
        try checkCooldown(resource: resource)
        return try await scheduler.run(priority: priority) {
            try await self.transfer(at: url, resource: resource, body: body, priority: priority)
        }
    }

    private func transfer(at url: URL, resource: String, body: Data?, priority: RequestPriority) async throws -> Data {
        try Task.checkCancellation()
        try checkCooldown(resource: resource)
        var request = URLRequest(url: url)
        request.networkServiceType = priority == .interactive ? .responsiveData : .background
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let body {
            request.httpMethod = "POST"; request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        }
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else { throw GlassTubeError.message("YouTube returned an invalid response.") }
            if response.statusCode == 429 {
                let deadline = YouTubeCooldown.deadline(retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
                cooldownUntil = max(cooldownUntil ?? .distantPast, deadline)
                requestCache.write(cooldownUntil!, key: "cooldown", ttl: cooldownUntil!.timeIntervalSinceNow)
            }
            guard (200..<300).contains(response.statusCode) else { throw YouTubeRequestError.http(response.statusCode, resource) }
            if let host = response.url?.host, !["www.youtube.com", "youtube.com", "m.youtube.com"].contains(host) {
                throw GlassTubeError.message("YouTube redirected to a consent or sign-in page. Try another connection.")
            }
            return data
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: throw YouTubeConnectionError(message: "You’re offline. Reconnect and try again.")
            case .timedOut: throw YouTubeConnectionError(message: "YouTube took too long to respond. Try again.")
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: throw YouTubeConnectionError(message: "This connection couldn’t reach youtube.com. Check your network or DNS settings.")
            default: throw YouTubeConnectionError(message: "Connection failed: \(error.localizedDescription)")
            }
        }
    }

    private func checkCooldown(resource: String) throws {
        if let cooldownUntil, cooldownUntil > Date() { throw YouTubeRequestError.http(429, resource) }
    }

    func resolveChannel(_ input: String) async throws -> ParsedFeed {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if VideoLink.isChannelID(value) { return try await feed(channelID: value) }
        let address = value.hasPrefix("@") ? "https://www.youtube.com/\(value)" : value
        guard let url = URL(string: address), url.scheme == "https", let host = url.host?.lowercased(), ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host), url.user == nil, url.password == nil else {
            throw GlassTubeError.message("Enter a channel’s @handle, YouTube channel link, or channel ID.")
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.first == "channel", let id = parts.dropFirst().first, VideoLink.isChannelID(id) { return try await feed(channelID: id) }
        if url.path == "/feeds/videos.xml", let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "channel_id" })?.value, VideoLink.isChannelID(id) { return try await feed(channelID: id) }
        guard parts.first?.hasPrefix("@") == true || (["c", "user"].contains(parts.first ?? "") && parts.count >= 2) else {
            throw GlassTubeError.message("Use a channel link here. Video links can be opened from Search.")
        }
        let base = parts.first!.hasPrefix("@") ? Array(parts.prefix(1)) : Array(parts.prefix(2))
        var components = URLComponents(string: "https://www.youtube.com")!
        components.path = "/" + base.joined(separator: "/") + "/videos"
        components.queryItems = [URLQueryItem(name: "hl", value: "en")]
        let html = String(decoding: try await data(at: components.url!, resource: "That channel"), as: UTF8.self)
        guard let id = WatchPage.channelID(in: html) else { throw GlassTubeError.message("Couldn’t find that channel. Check its handle or paste its channel link.") }
        return try await feed(channelID: id, pageHTML: html)
    }

    func feed(channelID: String, force: Bool = false, priority: RequestPriority = .interactive) async throws -> ParsedFeed {
        try await feed(channelID: channelID, pageHTML: nil, force: force, priority: priority)
    }

    func channelProfile(_ id: String) async throws -> Channel {
        if let cached = channelCache.read(id, as: ParsedFeed.self), cached.value.channel.avatarURL != nil,
           Date().timeIntervalSince(cached.savedAt) < 7 * 86400 { return cached.value.channel }
        return try await profileWork.value(for: id) {
            try await self.feed(channelID: id, force: true, priority: .background).channel
        }
    }

    private func feed(channelID: String, pageHTML: String?, force: Bool = false, priority: RequestPriority = .interactive) async throws -> ParsedFeed {
        guard VideoLink.isChannelID(channelID) else { throw GlassTubeError.message("Invalid channel ID.") }
        let cached = channelCache.read(channelID, as: ParsedFeed.self)
        if pageHTML == nil, !force, let cached, cached.isFresh() { return cached.value }
        // Reuse only browse parameters advertised by YouTube itself. Subsequent
        // refreshes fetch channel JSON instead of the entire website shell.
        if pageHTML == nil, let cached, Date().timeIntervalSince(cached.savedAt) < 7 * 86400,
           let context = cached.value.browseContext {
            do {
                let body = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": context.clientVersion, "hl": "en", "gl": "US"]], "browseId": channelID, "params": context.params])
                let bytes = try await data(at: Self.channelURL, resource: "The channel’s uploads", body: body, priority: priority)
                var parsed = try YouTubePages.channelResponse(bytes, expectedID: channelID, context: context)
                parsed.browseContext = parsed.browseContext ?? context
                channelCache.write(parsed, key: channelID, ttl: 900)
                return parsed
            } catch is CancellationError { throw CancellationError() }
            catch let error as YouTubeConnectionError { throw error }
            catch { try checkCooldown(resource: "The channel’s uploads") }
        }
        do {
            let html: String
            if let pageHTML { html = pageHTML }
            else { html = String(decoding: try await data(at: URL(string: "https://www.youtube.com/channel/\(channelID)/videos?hl=en")!, resource: "The channel’s Videos page", priority: priority), as: UTF8.self) }
            let parsed = try YouTubePages.channel(html, expectedID: channelID)
            channelCache.write(parsed, key: channelID, ttl: 900)
            return parsed
        } catch is CancellationError { throw CancellationError() }
        catch let error as YouTubeConnectionError { throw error }
        catch {
            let pageError = error
            do {
                let bytes = try await data(at: URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)")!, resource: "The channel’s RSS feed", priority: priority)
                let parsed = try FeedParser.parse(bytes, channelID: channelID)
                guard parsed.channel.id == channelID else { throw GlassTubeError.message("YouTube returned a different channel’s feed.") }
                channelCache.write(parsed, key: channelID, ttl: 900)
                return parsed
            } catch is CancellationError { throw CancellationError() }
            catch { throw pageError }
        }
    }

    private func watchHTML(_ id: String, force: Bool = false, priority: RequestPriority = .interactive) async throws -> String {
        guard VideoLink.isVideoID(id) else { throw GlassTubeError.message("Invalid video ID.") }
        if !force, let page = pages[id], Date().timeIntervalSince(page.date) < 300 { return page.html }
        let html = String(decoding: try await data(at: URL(string: "https://www.youtube.com/watch?v=\(id)&hl=en")!, resource: "This video", priority: priority), as: UTF8.self)
        if pages.count >= 6, let oldest = pages.min(by: { $0.value.date < $1.value.date })?.key { pages.removeValue(forKey: oldest) }
        pages[id] = (html, Date())
        return html
    }

    func details(for id: String, priority: RequestPriority = .interactive) async throws -> WatchDetails {
        let cached = metadataCache.read(id, as: WatchDetails.self)
        if let cached, cached.isFresh() { return cached.value }
        do {
            let details = try WatchPage.parse(await watchHTML(id, priority: priority), expectedID: id)
            metadataCache.write(details, key: id, ttl: 7 * 86400)
            return details
        } catch is CancellationError { throw CancellationError() }
        catch {
            if let cached, Date().timeIntervalSince(cached.savedAt) < 7 * 86400 { return cached.value }
            throw error
        }
    }

    /// Preserve source order. At most three watch-page requests run at a time.
    func longForm(_ videos: [Video], limit: Int = .max, verified: [String: Video] = [:], priority: RequestPriority = .interactive) async -> (videos: [Video], unverified: Int, shorts: Set<String>, remaining: [Video]) {
        var result: [Video] = [], unverified = 0, shorts = Set<String>()
        var retry: [Video] = []
        var cursor = 0
        while cursor < videos.count {
            if Task.isCancelled || result.count >= limit { break }
            if let cooldownUntil, cooldownUntil > Date() { break }
            let end = min(videos.count, cursor + min(3, limit - result.count))
            let batch = Array(videos[cursor..<end]); cursor = end
            var collected: [(Int, Video?, Bool, String?)] = []
            await withTaskGroup(of: (Int, Video?, Bool, String?).self) { group in
                for (index, video) in batch.enumerated() {
                    group.addTask {
                        if let known = verified[video.id], known.channelID == video.channelID { return (index, known, false, nil) }
                        do {
                            let details = try await self.details(for: video.id, priority: priority)
                            return (index, details.isShort ? nil : details.updating(video), false, details.isShort ? video.id : nil)
                        } catch { return (index, nil, true, nil) }
                    }
                }
                for await item in group { collected.append(item) }
            }
            for (index, video, failed, short) in collected.sorted(by: { $0.0 < $1.0 }) {
                if let video { result.append(video) }
                if failed { unverified += 1; retry.append(batch[index]) }
                if let short { shorts.insert(short) }
            }
            if let cooldownUntil, cooldownUntil > Date() {
                // Keep every failed candidate retryable after the cooldown.
                let accepted = Set(result.map(\.id)).union(shorts)
                return (result, unverified, shorts, videos.filter { !accepted.contains($0.id) })
            }
            // An offline connection or changed watch-page format should not cause
            // dozens of retries before the cached feed becomes usable.
            if collected.allSatisfy({ $0.2 }) { break }
        }
        return (result, unverified, shorts, retry + Array(videos.dropFirst(cursor)))
    }

    func verify(_ feed: ParsedFeed, limit: Int, known: [String: Video], priority: RequestPriority = .interactive) async -> VerifiedFeed {
        let checked = await longForm(feed.videos, limit: limit, verified: known, priority: priority)
        var next = feed.continuation ?? VideoContinuation()
        next.pending = checked.remaining + next.pending
        let result = ParsedFeed(channel: feed.channel, videos: checked.videos, continuation: next.hasMore ? next : nil, browseContext: feed.browseContext)
        return VerifiedFeed(feed: result, unverified: checked.unverified, shorts: checked.shorts)
    }

    func refreshedFeed(channelID: String, force: Bool, limit: Int, known: [String: Video]) async throws -> VerifiedFeed {
        let page = try await feed(channelID: channelID, force: force, priority: .background)
        let result = await verify(page, limit: limit, known: known, priority: .background)
        try Task.checkCancellation()
        return result
    }

    static func normalizedQuery(_ input: String) -> String {
        let stripped = input.replacingOccurrences(of: #"^ytsearch\d*:"#, with: "", options: [.regularExpression, .caseInsensitive])
        return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func search(_ input: String, force: Bool = false) async throws -> SearchResults {
        let query = Self.normalizedQuery(input)
        guard !query.isEmpty, query.count <= 200 else { throw GlassTubeError.message("Enter a search of 200 characters or fewer.") }
        let key = query.lowercased()
        let cached = searchCache.read(key, as: SearchResults.self)
        if !force, let cached, cached.isFresh(), cached.value.paginationReady == true { var value = cached.value; value.fromCache = true; return value }
        do {
            var components = URLComponents(string: "https://www.youtube.com/results")!
            components.queryItems = [URLQueryItem(name: "search_query", value: query), URLQueryItem(name: "sp", value: "EgIQAfABAQ=="), URLQueryItem(name: "hl", value: "en")]
            let html = String(decoding: try await data(at: components.url!, resource: "YouTube search"), as: UTF8.self)
            let page = try YouTubePages.searchPage(html)
            let checked = await longForm(page.videos, limit: 10)
            try Task.checkCancellation()
            if checked.videos.isEmpty { try checkCooldown(resource: "YouTube search") }
            if checked.videos.isEmpty && checked.unverified > 0 { throw GlassTubeError.message("Search loaded, but video details couldn’t be verified. Try again shortly.") }
            var next = page.continuation ?? VideoContinuation()
            next.pending = checked.remaining
            let value = SearchResults(query: query, videos: checked.videos, fetchedAt: Date(), notice: checked.unverified > 0 ? "Some results couldn’t be checked and were left out." : nil, continuation: next.hasMore ? next : nil)
            searchCache.write(value, key: key, ttl: 3600)
            return value
        } catch is CancellationError { throw CancellationError() }
        catch {
            if let cached, Date().timeIntervalSince(cached.savedAt) < 604800 {
                var value = cached.value; value.fromCache = true; value.notice = "Showing saved results. \(error.localizedDescription)"; return value
            }
            throw error
        }
    }

    private func nextPage(_ cursor: VideoContinuation, endpoint: String) async throws -> VideoPage {
        if !cursor.pending.isEmpty {
            var next = cursor; next.pending = []
            return VideoPage(videos: cursor.pending, continuation: next.hasMore ? next : nil)
        }
        guard let token = cursor.token, let version = cursor.clientVersion else { return VideoPage(videos: [], continuation: nil) }
        let body = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": version, "hl": "en", "gl": "US"]], "continuation": token])
        let bytes = try await data(at: URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")!, resource: "The next page", body: body)
        var page = try YouTubePages.videoContinuation(bytes, clientVersion: version)
        if page.continuation?.token == token { page.continuation = nil }
        return page
    }

    func moreSearch(_ previous: SearchResults) async throws -> SearchResults {
        var cursor = previous.continuation
        var videos: [Video] = [], unverified = 0, pages = 0
        var seen = Set(previous.videos.map(\.id))
        while let current = cursor, videos.count < 10, pages < 5 {
            let page = try await nextPage(current, endpoint: "search")
            let checked = await longForm(page.videos.filter { !seen.contains($0.id) }, limit: 10 - videos.count)
            try Task.checkCancellation()
            if checked.videos.isEmpty { try checkCooldown(resource: "The next page") }
            videos += checked.videos.filter { seen.insert($0.id).inserted }; unverified += checked.unverified; pages += 1
            var next = page.continuation ?? VideoContinuation(); next.pending = checked.remaining
            cursor = next.hasMore ? next : nil
        }
        return SearchResults(query: previous.query, videos: videos, fetchedAt: Date(), notice: unverified > 0 ? "Some results couldn’t be verified and were left out." : nil, continuation: cursor)
    }

    func moreUploads(channel: Channel, continuation: VideoContinuation) async throws -> ParsedFeed {
        let page = try await nextPage(continuation, endpoint: "browse")
        var next = page.continuation ?? VideoContinuation()
        next.pending = Array(page.videos.dropFirst(20))
        let videos = page.videos.prefix(20).map { item in
            var video = item; video.channelID = channel.id; video.channelName = channel.name; return video
        }
        return ParsedFeed(channel: channel, videos: videos, continuation: next.hasMore ? next : nil)
    }

    func playlist(_ id: String, force: Bool = false) async throws -> YouTubePlaylistPage {
        guard PlaylistLink.isID(id) else { throw GlassTubeError.message("Invalid playlist link.") }
        if !force, let cached = playlistCache.read(id, as: YouTubePlaylistPage.self), cached.isFresh() { return cached.value }
        let html = String(decoding: try await data(at: URL(string: "https://www.youtube.com/playlist?list=\(id)&hl=en")!, resource: "This playlist"), as: UTF8.self)
        let page = try YouTubePages.playlist(html, expectedID: id)
        playlistCache.write(page, key: id, ttl: 900)
        return page
    }

    func morePlaylist(_ continuation: VideoContinuation) async throws -> VideoPage {
        try await nextPage(continuation, endpoint: "browse")
    }

    func comments(for id: String, continuation: String? = nil, version: String? = nil, force: Bool = false) async throws -> CommentPage {
        guard VideoLink.isVideoID(id) else { throw GlassTubeError.message("Invalid video ID.") }
        let cached = continuation == nil ? commentCache.read(id, as: CommentPage.self) : nil
        if !force, let cached, cached.isFresh() { var value = cached.value; value.fromCache = true; return value }
        do {
            let token: String?, clientVersion: String
            if let continuation, let version { token = continuation; clientVersion = version }
            else { (token, clientVersion) = try YouTubePages.commentSeed(await watchHTML(id, force: force)) }
            guard let token else { return CommentPage(comments: [], notice: "Comments are turned off or unavailable for this video.") }
            let body = try JSONSerialization.data(withJSONObject: ["context": ["client": ["clientName": "WEB", "clientVersion": clientVersion, "hl": "en", "gl": "US"]], "continuation": token])
            let bytes = try await data(at: URL(string: "https://www.youtube.com/youtubei/v1/next")!, resource: "Comments", body: body)
            let page = try YouTubePages.comments(bytes, clientVersion: clientVersion)
            if continuation == nil { commentCache.write(page, key: id, ttl: 600) }
            return page
        } catch is CancellationError { throw CancellationError() }
        catch {
            if let cached, Date().timeIntervalSince(cached.savedAt) < 604800 {
                var value = cached.value; value.fromCache = true; value.notice = "Showing saved comments. \(error.localizedDescription)"; return value
            }
            throw error
        }
    }

    func clearCache() {
        metadataCache.clear(); searchCache.clear(); commentCache.clear(); channelCache.clear(); playlistCache.clear(); pages.removeAll()
    }
}
