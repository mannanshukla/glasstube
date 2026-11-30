import XCTest
@testable import GlassTubeCore

private final class StubProtocol: URLProtocol {
    static var respond: (URLRequest) throws -> (Int, Data) = { _ in throw URLError(.notConnectedToInternet) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, data) = try Self.respond(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class DiscoveryTests: XCTestCase {
    func testRateLimitStopsRequestsAcrossRestartAndKeepsCandidatesRetryable() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        var calls = 0
        StubProtocol.respond = { _ in calls += 1; return (429, Data()) }
        let service = service(directory)
        do { _ = try await service.feed(channelID: id); XCTFail("Expected rate limit") } catch { }
        XCTAssertEqual(calls, 1, "A rate limit must not trigger an RSS fallback request")
        let restarted = self.service(directory)
        let candidates = [Video.youtube("aqz-KE-bpKQ"), Video.youtube("regular0000")]
        let checked = await restarted.longForm(candidates)
        XCTAssertTrue(checked.videos.isEmpty)
        XCTAssertEqual(checked.remaining.map(\.id), candidates.map(\.id))
        do { _ = try await restarted.details(for: candidates[0].id); XCTFail("Expected persistent cooldown") } catch { }
        XCTAssertEqual(calls, 1)
        let cache = LocalCache(directory: directory.appendingPathComponent("Metadata"))
        cache.write(WatchDetails(id: candidates[0].id, title: "Cached", channelName: "Test", channelID: nil, duration: 600, isShort: false), key: candidates[0].id, ttl: 1, now: Date().addingTimeInterval(-3600))
        let stale = try await restarted.details(for: candidates[0].id)
        XCTAssertEqual(stale.title, "Cached"); XCTAssertEqual(calls, 1)
    }
    func testCooldownHonorsRetryAfterSecondsAndHTTPDate() {
        let now = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(YouTubeCooldown.deadline(retryAfter: "120", now: now), now.addingTimeInterval(120))
        XCTAssertEqual(YouTubeCooldown.deadline(retryAfter: "Thu, 01 Jan 1970 00:05:00 GMT", now: now), now.addingTimeInterval(300))
        XCTAssertEqual(YouTubeCooldown.deadline(retryAfter: "bad", now: now), now.addingTimeInterval(900))
    }
    private let id = "UCVs5nj1ugalT4Le7f7--ABw"
    private func fixture(_ name: String, _ ext: String) throws -> Data { try Data(contentsOf: Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")!) }
    private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func service(_ directory: URL) -> YouTubeService {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        return YouTubeService(session: URLSession(configuration: config), cacheDirectory: directory)
    }
    func testKennanChannelUsesCurrentVideoCards() throws {
        let parsed = try YouTubePages.channel(String(decoding: fixture("channel", "html"), as: UTF8.self), expectedID: id)
        XCTAssertEqual(parsed.channel.name, "Kennan Rolsen")
        XCTAssertEqual(parsed.videos.count, 3)
        XCTAssertEqual(parsed.videos.first?.id, "zlAtAcD62RE")
        XCTAssertEqual(parsed.videos.first?.title, "I've Found My New Dream Ferrari")
        XCTAssertEqual(parsed.videos.first?.duration, 1385)
        XCTAssertTrue(parsed.videos.allSatisfy { $0.channelID == id && $0.thumbnailURL != nil })
        XCTAssertThrowsError(try YouTubePages.channel(String(decoding: fixture("channel", "html"), as: UTF8.self), expectedID: "UCBJycsmduvYEL83R_U4JriQ"))
    }
    func testFollowingHandleDoesNotDependOnRSS() async throws {
        let bytes = try fixture("channel", "html"), directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        StubProtocol.respond = { request in
            XCTAssertTrue(request.url!.path.contains("@KennanRolsen/videos"))
            return (200, bytes)
        }
        let feed = try await service(directory).resolveChannel("@KennanRolsen")
        XCTAssertEqual(feed.channel.id, id); XCTAssertEqual(feed.videos.count, 3)
    }
    func testBrokenChannelPageFallsBackToRSS() async throws {
        let rss = try fixture("feed", "xml"), directory = temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        StubProtocol.respond = { request in (request.url!.path == "/feeds/videos.xml" ? 200 : 503, request.url!.path == "/feeds/videos.xml" ? rss : Data()) }
        let feed = try await service(directory).feed(channelID: "UCBJycsmduvYEL83R_U4JriQ")
        XCTAssertEqual(feed.videos.count, 15)
    }
    func testBothSourcesFailWithSpecificReason() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        StubProtocol.respond = { _ in (429, Data()) }
        do { _ = try await service(directory).feed(channelID: id); XCTFail("Expected rate limit error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("429")); XCTAssertFalse(error.localizedDescription.contains("couldn’t be reached")) }
    }
    func testSearchParsesOrderAndExcludesAdsAndShortsShelves() throws {
        func card(_ id: String) -> [String: Any] { ["videoRenderer": ["videoId": id, "title": ["simpleText": id], "lengthText": ["simpleText": "10:15"]]] }
        let items: [Any] = [card("aqz-KE-bpKQ"), ["adSlotRenderer": card("advert00000")], ["reelShelfRenderer": ["items": [card("shorts00000")]]], card("regular0000"), card("aqz-KE-bpKQ")]
        let root: [String: Any] = ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": items]]]]]
        let html = "var ytInitialData = " + String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let videos = try YouTubePages.search(html)
        XCTAssertEqual(videos.map(\.id), ["aqz-KE-bpKQ", "regular0000"])
        XCTAssertEqual(videos.first?.duration, 615)
        XCTAssertEqual(YouTubeService.normalizedQuery("ytsearch10:  SwiftUI   tutorial "), "SwiftUI tutorial")
    }
    func testCachedSearchSurvivesOfflineAndExpiresForRefresh() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LocalCache(directory: directory.appendingPathComponent("Search"))
        let results = SearchResults(query: "cars", videos: [.youtube("aqz-KE-bpKQ")], fetchedAt: Date().addingTimeInterval(-7200))
        cache.write(results, key: "cars", ttl: 3600, now: Date().addingTimeInterval(-7200))
        StubProtocol.respond = { _ in throw URLError(.notConnectedToInternet) }
        let saved = try await service(directory).search("ytsearch:cars")
        XCTAssertTrue(saved.fromCache); XCTAssertEqual(saved.videos.count, 1); XCTAssertTrue(saved.notice?.contains("offline") == true)
    }
    func testModernCommentsAndPageContinuationIgnoreReplyTokens() throws {
        let json = #"{"frameworkUpdates":{"entityBatchUpdate":{"mutations":[{"payload":{"commentEntityPayload":{"properties":{"commentId":"first","content":{"content":"Hello there"},"publishedTime":"1 day ago"},"author":{"displayName":"Creator","isCreator":true},"toolbar":{"likeCountNotliked":"12"}}}}]}},"onResponseReceivedEndpoints":[{"reloadContinuationItemsCommand":{"continuationItems":[{"commentThreadRenderer":{"replies":{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"reply-token"}}}}}},{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"page-token"}}}}]}}]}"#
        let page = try YouTubePages.comments(Data(json.utf8), clientVersion: "test-version")
        XCTAssertEqual(page.comments.count, 1); XCTAssertEqual(page.comments[0].text, "Hello there"); XCTAssertTrue(page.comments[0].isCreator)
        XCTAssertEqual(page.continuation, "page-token")
        XCTAssertThrowsError(try YouTubePages.comments(Data("{\"error\":{}}".utf8), clientVersion: "test"))
    }
    func testCacheBoundsCorruptionAndExpiry() throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LocalCache(directory: directory, limit: 2)
        let now = Date()
        cache.write("first", key: "a", ttl: 10, now: now)
        XCTAssertTrue(cache.read("a", as: String.self)!.isFresh(at: now.addingTimeInterval(9)))
        XCTAssertFalse(cache.read("a", as: String.self)!.isFresh(at: now.addingTimeInterval(11)))
        cache.write("second", key: "b", ttl: 10); cache.write("third", key: "c", ttl: 10)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
        try Data("broken".utf8).write(to: cache.path("c")); XCTAssertNil(cache.read("c", as: String.self))
    }
    func testSignedStreamExpiryHasSafetyMarginAndUpperBound() {
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(StreamExpiry.date(for: [URL(string: "https://example.org/media?expire=1600")!], now: now), Date(timeIntervalSince1970: 1480))
        XCTAssertEqual(StreamExpiry.date(for: [URL(string: "https://example.org/media?expire=99999")!], now: now), now.addingTimeInterval(900))
        XCTAssertLessThan(StreamExpiry.date(for: [URL(string: "https://example.org/media?expire=1050")!], now: now), now)
    }
    func testContinuationReadsPageTokenAndSkipsAdsAndShorts() throws {
        let json = #"{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[{"videoRenderer":{"videoId":"regular0000","title":{"simpleText":"First"}}},{"reelShelfRenderer":{"items":[{"videoRenderer":{"videoId":"shorts00000"}}],"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"wrong"}}}}},{"adSlotRenderer":{"videoRenderer":{"videoId":"advert00000"}}},{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"regular0001","metadata":{"lockupMetadataViewModel":{"title":{"content":"Second"}}}}},{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next-page"}}}}]}}]}"#
        let page = try YouTubePages.videoContinuation(Data(json.utf8), clientVersion: "version")
        XCTAssertEqual(page.videos.map(\.id), ["regular0000", "regular0001"])
        XCTAssertEqual(page.continuation?.token, "next-page"); XCTAssertEqual(page.continuation?.clientVersion, "version")
        let end = try YouTubePages.videoContinuation(Data(#"{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[]}}]}"#.utf8), clientVersion: "version")
        XCTAssertNil(end.continuation)
        XCTAssertThrowsError(try YouTubePages.videoContinuation(Data("{}".utf8), clientVersion: "version"))
    }
    func testSearchPaginationPreservesPendingResultsAndFiltersShorts() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = LocalCache(directory: directory.appendingPathComponent("Metadata"))
        let candidates = (0..<15).map { Video.youtube(String(format: "video%06d", $0)) }
        for (index, video) in candidates.enumerated() {
            metadata.write(WatchDetails(id: video.id, title: video.id, channelName: "Test", channelID: nil, duration: 600, isShort: index == 1), key: video.id, ttl: 3600)
        }
        StubProtocol.respond = { request in
            XCTAssertEqual(request.url?.path, "/youtubei/v1/search"); XCTAssertEqual(request.httpMethod, "POST")
            return (200, Data(#"{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[{"videoRenderer":{"videoId":"video000014","title":{"simpleText":"Duplicate"}}}]}}]}"#.utf8))
        }
        let service = service(directory)
        let previous = SearchResults(query: "test", videos: [candidates[0]], fetchedAt: Date(), continuation: VideoContinuation(pending: candidates, token: "next", clientVersion: "version"))
        let next = try await service.moreSearch(previous)
        XCTAssertEqual(next.videos.map(\.id), Array(candidates[2...11]).map(\.id))
        XCTAssertEqual(next.continuation?.pending.map(\.id), Array(candidates[12...14]).map(\.id))
        let merged = SearchResults(query: "test", videos: previous.videos + next.videos, fetchedAt: Date(), continuation: next.continuation)
        let last = try await service.moreSearch(merged)
        XCTAssertEqual(last.videos.map(\.id), Array(candidates[12...14]).map(\.id)); XCTAssertNil(last.continuation)
    }
    func testCachedSearchContinuationRoundTripAndLegacyCompatibility() throws {
        let legacy = Data(#"{"query":"test","videos":[],"fetchedAt":0,"fromCache":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(SearchResults.self, from: legacy).continuation)
        let original = SearchResults(query: "test", videos: [], fetchedAt: Date(), continuation: VideoContinuation(pending: [.youtube("regular0000")], token: "token", clientVersion: "version"))
        let restored = try JSONDecoder().decode(SearchResults.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored.continuation?.identity, original.continuation?.identity)
    }

    func testChannelCacheSurvivesRestartAndRefreshUsesAdvertisedJSONEndpoint() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let source = try String(decoding: fixture("channel", "html"), as: UTF8.self)
        let html = source.replacingOccurrences(of: "\"selected\": true", with: "\"selected\": true, \"endpoint\": {\"browseEndpoint\": {\"browseId\": \"\(id)\", \"params\": \"videos-from-server\"}}")
            + #"<script>"INNERTUBE_CONTEXT":{"client":{"clientVersion":"test-version"}}</script>"#
        let json = try JSONSerialization.data(withJSONObject: WatchPage.object(in: html, after: "ytInitialData ="))
        var calls: [String] = []
        StubProtocol.respond = { request in
            calls.append(request.url!.path)
            if request.httpMethod == "POST" {
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items?.first(where: { $0.name == "prettyPrint" })?.value, "false")
                XCTAssertTrue(items?.first(where: { $0.name == "fields" })?.value?.contains("thumbnailBadgeViewModel(text)") == true)
                return (200, json)
            }
            return (200, Data(html.utf8))
        }
        let first = try await service(directory).feed(channelID: id)
        XCTAssertEqual(first.browseContext?.params, "videos-from-server")
        let restarted = service(directory)
        let cached = try await restarted.feed(channelID: id)
        XCTAssertEqual(cached.videos.map(\.id), first.videos.map(\.id)); XCTAssertEqual(calls.count, 1)
        let fresh = try await restarted.feed(channelID: id, force: true)
        XCTAssertEqual(fresh.videos.map(\.id), first.videos.map(\.id))
        XCTAssertEqual(calls, ["/channel/\(id)/videos", "/youtubei/v1/browse"])
    }

    func testVerifiedUploadsNeedNoWatchRequestsAndOlderCandidatesStayLazy() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let feed = try YouTubePages.channel(String(decoding: fixture("channel", "html"), as: UTF8.self), expectedID: id)
        var known = Dictionary(uniqueKeysWithValues: feed.videos.prefix(2).map { ($0.id, $0) })
        known[feed.videos[0].id]?.summary = "Previously verified description"
        StubProtocol.respond = { _ in XCTFail("A saved upload must not be downloaded again"); throw URLError(.notConnectedToInternet) }
        let result = await service(directory).verify(feed, limit: 2, known: known, priority: .background)
        XCTAssertEqual(result.feed.videos.count, 2); XCTAssertEqual(result.unverified, 0)
        XCTAssertEqual(result.feed.videos.first?.summary, "Previously verified description")
        XCTAssertEqual(result.feed.continuation?.pending.map(\.id), [feed.videos[2].id])
    }

    func testChannelAvatarBackfillsFromCompactResponseAndCachesProfile() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let context = ChannelBrowseContext(clientVersion: "test", params: "videos")
        LocalCache(directory: directory.appendingPathComponent("Channels")).write(
            ParsedFeed(channel: Channel(id: id, name: "Existing"), videos: [], browseContext: context), key: id, ttl: 900)
        let root: [String: Any] = ["metadata": ["channelMetadataRenderer": ["externalId": id, "title": "Creator", "avatar": ["thumbnails": [["url": "https://yt3.googleusercontent.com/avatar=s900-c-k-c0x00ffffff-no-rj"]]]]]]
        let bytes = try JSONSerialization.data(withJSONObject: root)
        var calls = 0
        StubProtocol.respond = { request in
            calls += 1
            XCTAssertEqual(request.url?.path, "/youtubei/v1/browse")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "fields" })?.value?.contains("avatar(thumbnails(url))") == true)
            return (200, bytes)
        }
        let service = self.service(directory)
        let profile = try await service.channelProfile(id)
        XCTAssertEqual(profile.avatarURL?.absoluteString, "https://yt3.googleusercontent.com/avatar=s160-c-k-c0x00ffffff-no-rj")
        XCTAssertEqual(profile.name, "Creator")
        let cached = try await self.service(directory).channelProfile(id)
        XCTAssertEqual(cached.avatarURL, profile.avatarURL); XCTAssertEqual(calls, 1)
    }

    func testAvatarMigrationAndRSSRefreshKeepExistingPictureAndFollowDate() throws {
        var channel = try JSONDecoder().decode(Channel.self, from: Data(#"{"id":"test","name":"Before","addedAt":100}"#.utf8))
        XCTAssertNil(channel.avatarURL)
        let addedAt = channel.addedAt
        channel.updateProfile(from: Channel(id: "test", name: "Updated", avatarURL: URL(string: "https://yt3.googleusercontent.com/profile=s160")))
        let avatar = channel.avatarURL
        channel.updateProfile(from: Channel(id: "test", name: "RSS name"))
        XCTAssertEqual(channel.avatarURL, avatar); XCTAssertEqual(channel.addedAt, addedAt)
        XCTAssertEqual(channel.name, "RSS name")
        channel.updateProfile(from: Channel(id: "another", name: "Wrong channel"))
        XCTAssertEqual(channel.name, "RSS name")
        XCTAssertEqual(try JSONDecoder().decode(Channel.self, from: JSONEncoder().encode(channel)), channel)
    }

    func testChannelAvatarRejectsUnexpectedHostsAndInsecureURLs() throws {
        for url in ["http://yt3.googleusercontent.com/avatar=s900", "https://yt3.googleusercontent.com.attacker.test/avatar=s900"] {
            let root: [String: Any] = ["metadata": ["channelMetadataRenderer": ["externalId": id, "title": "Creator", "avatar": ["thumbnails": [["url": url]]]]]]
            let data = try JSONSerialization.data(withJSONObject: root)
            let page = try YouTubePages.channelResponse(data, expectedID: id, context: ChannelBrowseContext(clientVersion: "test", params: "videos"))
            XCTAssertNil(page.channel.avatarURL)
        }
    }

    func testFailedShortVerificationStaysRetryableWithoutShowingTheVideo() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        StubProtocol.respond = { _ in throw URLError(.notConnectedToInternet) }
        let candidates = [Video.youtube("aqz-KE-bpKQ")]
        let result = await service(directory).longForm(candidates, limit: 2)
        XCTAssertTrue(result.videos.isEmpty); XCTAssertEqual(result.unverified, 1)
        XCTAssertEqual(result.remaining.map(\.id), candidates.map(\.id))
    }

    func testOfflineChannelStopsWithoutRetryingEverySource() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        var calls = 0
        StubProtocol.respond = { _ in calls += 1; throw URLError(.notConnectedToInternet) }
        do { _ = try await service(directory).feed(channelID: id); XCTFail("Expected offline error") }
        catch { XCTAssertTrue(error is YouTubeConnectionError) }
        XCTAssertEqual(calls, 1)
    }

    func testBrokenConnectionStopsVerificationAfterOneBatch() async throws {
        let directory = temporary(); defer { try? FileManager.default.removeItem(at: directory) }
        let lock = NSLock(); var calls = 0
        StubProtocol.respond = { _ in
            lock.lock(); calls += 1; lock.unlock()
            throw URLError(.timedOut)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let service = YouTubeService(session: URLSession(configuration: config), cacheDirectory: directory, scheduler: RequestScheduler(interval: 0))
        let candidates = (0..<20).map { Video.youtube(String(format: "video%06d", $0)) }
        let checked = await service.longForm(candidates)
        XCTAssertEqual(calls, 3); XCTAssertTrue(checked.videos.isEmpty)
        XCTAssertEqual(checked.remaining.map(\.id), candidates.map(\.id))
    }
}
