import XCTest
@testable import GlassTubeCore

private final class PlaylistStub: URLProtocol {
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
    override func stopLoading() { }
}

final class PlaylistTests: XCTestCase {
    private let id = "PLZHQObOWTQDPD3MizzM2xVFitgF8hE_ab"
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [PlaylistStub.self]
        return URLSession(configuration: config)
    }
    private func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func fixture() throws -> String {
        try String(contentsOf: Bundle.module.url(forResource: "playlist", withExtension: "html", subdirectory: "Fixtures")!)
    }
    func testPublicPlaylistLinksAndVideoLinksHaveDistinctIntent() throws {
        XCTAssertEqual(try PlaylistLink.parse(" https://www.youtube.com/playlist?list=\(id)&si=ignored "), id)
        XCTAssertEqual(try PlaylistLink.parse("https://www.youtube.com/watch?v=fNk_zzaMoSs&list=\(id)"), id)
        XCTAssertEqual(try VideoLink.parse("https://www.youtube.com/playlist?list=\(id)"), .playlist(id))
        XCTAssertEqual(try VideoLink.parse("https://www.youtube.com/watch?v=fNk_zzaMoSs&list=\(id)"), .youtube("fNk_zzaMoSs"))
        for link in ["https://youtube.com.evil.test/playlist?list=\(id)", "https://user@youtube.com/playlist?list=\(id)", "http://youtube.com/playlist?list=\(id)", "https://youtube.com/playlist?list=WL", "https://youtube.com/playlist?list=RDfNk_zzaMoSs", "https://youtube.com/shorts/fNk_zzaMoSs?list=\(id)"] {
            XCTAssertThrowsError(try PlaylistLink.parse(link))
        }
    }
    func testCurrentYouTubePlaylistLayoutPreservesOrderAndMetadata() throws {
        let result = try YouTubePages.playlist(fixture(), expectedID: id)
        XCTAssertEqual(result.title, "Essence of linear algebra")
        XCTAssertEqual(result.videos.map(\.id), ["fNk_zzaMoSs", "k7RM-ot2NWY", "kYB8IZa5AuE"])
        XCTAssertEqual(result.videos.first?.duration, 592)
        XCTAssertNil(result.continuation)
        XCTAssertThrowsError(try YouTubePages.playlist(fixture(), expectedID: "PLwrong000000000"))
    }
    func testLegacyPlaylistSkipsPrivateAdsAndShortsAndScopesContinuation() throws {
        func card(_ id: String, playable: Bool = true) -> [String: Any] { ["playlistVideoRenderer": ["videoId": id, "title": ["simpleText": id], "isPlayable": playable, "lengthText": ["simpleText": "10:00"]]] }
        let items: [[String: Any]] = [card("aaaaaaaaaaa"), card("private0000", playable: false), ["reelShelfRenderer": ["items": [card("short000000")]]], ["adSlotRenderer": card("advert00000")], card("bbbbbbbbbbb"), ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next-page"]]]]]
        let root: [String: Any] = ["header": ["playlistHeaderRenderer": ["playlistId": id, "title": ["simpleText": "Ordered"]]], "contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["selected": true, "content": ["playlistVideoListRenderer": ["playlistId": id, "contents": items]]]]]]], "sidebar": card("unrelated00")]
        let html = "var ytInitialData = " + String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self) + "; ytcfg.set({\"INNERTUBE_CONTEXT\":{\"client\":{\"clientVersion\":\"test\"}}});"
        let result = try YouTubePages.playlist(html, expectedID: id)
        XCTAssertEqual(result.videos.map(\.id), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(result.continuation?.token, "next-page")
        XCTAssertEqual(result.continuation?.clientVersion, "test")
    }
    func testLibraryMigrationAndPlaylistPersistencePreserveExistingData() throws {
        var library = try JSONDecoder().decode(LibraryData.self, from: Data(#"{"channels":[{"id":"old-channel","name":"Existing","addedAt":0}],"interests":"cars","saved":[],"importedSubscriptionBatches":["existing"]}"#.utf8))
        XCTAssertTrue(library.playlists.isEmpty)
        let before = library.channels
        var playlist = SavedPlaylist(name: "Learning", youtubeID: id)
        playlist.videos = [.youtube("fNk_zzaMoSs")]
        playlist.continuation = VideoContinuation(pending: [.youtube("k7RM-ot2NWY")], token: "cursor", clientVersion: "test")
        library.playlists = [playlist]
        let directory = temp(); defer { try? FileManager.default.removeItem(at: directory) }
        let disk = DiskLibrary(url: directory.appendingPathComponent("library.json"))
        try disk.save(library)
        let restored = try disk.load()
        XCTAssertEqual(restored.channels, before); XCTAssertEqual(restored.interests, "cars")
        XCTAssertEqual(restored.importedSubscriptionBatches, ["existing"])
        XCTAssertEqual(restored.playlists[0].videos.map(\.id), ["fNk_zzaMoSs"])
        XCTAssertEqual(restored.playlists[0].continuation?.pending.first?.id, "k7RM-ot2NWY")
        XCTAssertEqual(restored.playlists[0].continuation?.token, "cursor")
    }
    func testLocalPlaylistDeduplicationAndMultiselectionReorder() {
        var playlist = SavedPlaylist(name: "Local")
        let videos = ["a", "b", "c", "d", "e"].map(Video.youtube)
        playlist.append(videos + [videos[0]])
        XCTAssertEqual(playlist.videos.count, 5)
        playlist.move(from: IndexSet([1, 3]), to: 5)
        XCTAssertEqual(playlist.videos.map(\.id), ["a", "c", "e", "b", "d"])
        playlist.move(from: IndexSet([3, 4]), to: 0)
        XCTAssertEqual(playlist.videos.map(\.id), ["b", "d", "a", "c", "e"])
        playlist.move(from: IndexSet([99]), to: 0)
        XCTAssertEqual(playlist.videos.count, 5)
    }
    func testRemotePlaylistRestoresOrderAfterVerificationRetry() {
        var playlist = SavedPlaylist(name: "Remote", youtubeID: id)
        let videos = ["a", "b", "c"].map(Video.youtube)
        playlist.rememberOrder(videos)
        playlist.append([videos[1], videos[2]])
        playlist.append([videos[0], videos[1]])
        XCTAssertEqual(playlist.videos.map(\.id), ["a", "b", "c"])
        playlist.move(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(playlist.videos.map(\.id), ["a", "b", "c"])
    }
    func testQueueSelectionPaginationAndBoundaries() {
        let videos = ["a", "b", "c", "d"].map(Video.youtube)
        var queue = PlaybackQueue(title: "Test", videos: Array(videos.prefix(3)) + [videos[0]], startingAt: "b", source: .playlist("saved"))
        XCTAssertEqual(queue.current?.id, "b"); XCTAssertTrue(queue.hasPrevious)
        XCTAssertEqual(queue.next()?.id, "c"); XCTAssertFalse(queue.hasNext)
        XCTAssertNil(queue.next()); XCTAssertEqual(queue.current?.id, "c")
        queue.append([videos[2], videos[3]])
        XCTAssertEqual(queue.next()?.id, "d"); XCTAssertEqual(queue.videos.count, 4)
        XCTAssertEqual(queue.previous()?.id, "c")
        XCTAssertEqual(queue.select("a")?.id, "a"); XCTAssertNil(queue.previous())
        XCTAssertNil(queue.select("missing")); XCTAssertEqual(queue.current?.id, "a")
        let empty = PlaybackQueue(title: "Empty", videos: [], startingAt: "a")
        XCTAssertNil(empty.current); XCTAssertFalse(empty.hasNext); XCTAssertFalse(empty.hasPrevious)
    }
    private var catalog: Data {
        Data(#"[{"vid":"fNk_zzaMoSs","title":"Vectors","channel":"3Blue1Brown","duration_s":592,"published":"2016-08-06T00:05:49Z","summary":"This video was entirely AI-generated"},{"vid":"invalid","title":"Bad","channel":"Bad"}]"#.utf8)
    }
    func testQueueSkipsNewlyHiddenVideosWithoutChangingPositionAtEnd() {
        let videos = ["a", "b", "c", "d"].map(Video.youtube)
        var queue = PlaybackQueue(title: "Test", videos: videos, startingAt: "a")
        XCTAssertEqual(queue.next(where: { $0.id != "b" })?.id, "c")
        XCTAssertNil(queue.next(where: { _ in false }))
        XCTAssertEqual(queue.current?.id, "c")
        XCTAssertEqual(queue.previous(where: { $0.id != "b" })?.id, "a")
        XCTAssertNil(queue.previous(where: { _ in true }))
    }
    func testHackerTubeMetadataDoesNotTrainClassifierOnGeneratedSummaries() throws {
        let page = try HackerTubePage.decode(catalog, offset: 24, pageSize: 2)
        XCTAssertEqual(page.videos.map(\.id), ["fNk_zzaMoSs"])
        XCTAssertNil(page.videos[0].summary); XCTAssertNil(ContentFilter.disclosure(page.videos[0]))
        XCTAssertNotNil(page.videos[0].publishedAt)
        XCTAssertEqual(page.nextOffset, 26, "Advance by server rows, not filtered rows")
        XCTAssertNil(try HackerTubePage.decode(Data("[]".utf8), offset: 26, pageSize: 24).nextOffset)
    }
    func testHackerTubeCacheAndOfflineFallback() async throws {
        let directory = temp(); defer { try? FileManager.default.removeItem(at: directory) }
        var calls = 0
        let bytes = catalog
        PlaylistStub.respond = { request in
            calls += 1
            XCTAssertEqual(request.url?.host, "hackertube.org")
            XCTAssertTrue(request.url!.query!.contains("n=24"))
            return (200, bytes)
        }
        let service = HackerTubeService(session: session(), directory: directory)
        let first = try await service.page(offset: 0, sort: .recommended)
        _ = try await service.page(offset: 0, sort: .recommended)
        XCTAssertEqual(calls, 1); XCTAssertEqual(first.videos.count, 1)
        LocalCache(directory: directory).write(first, key: "hn:0", ttl: 1, now: Date().addingTimeInterval(-3600))
        PlaylistStub.respond = { _ in calls += 1; throw URLError(.notConnectedToInternet) }
        let fallback = try await service.page(offset: 0, sort: .recommended)
        XCTAssertEqual(fallback.videos.map(\.id), first.videos.map(\.id)); XCTAssertNotNil(fallback.notice)
        XCTAssertEqual(calls, 2)
    }
    func testYouTubePlaylistCachesListingAndReusesPendingWithoutNetwork() async throws {
        let directory = temp(); defer { try? FileManager.default.removeItem(at: directory) }
        let html = try fixture(); var calls = 0
        PlaylistStub.respond = { _ in calls += 1; return (200, Data(html.utf8)) }
        let service = YouTubeService(session: session(), cacheDirectory: directory, scheduler: RequestScheduler(interval: 0))
        let first = try await service.playlist(id)
        _ = try await service.playlist(id)
        XCTAssertEqual(calls, 1)
        let page = try await service.morePlaylist(VideoContinuation(pending: first.videos, token: "next", clientVersion: "test"))
        XCTAssertEqual(page.videos.map(\.id), first.videos.map(\.id)); XCTAssertEqual(calls, 1)
        XCTAssertEqual(page.continuation?.token, "next"); XCTAssertTrue(page.continuation?.pending.isEmpty == true)
    }
}
